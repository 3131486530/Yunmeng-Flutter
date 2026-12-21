import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:yunmeng/core/services/app_paths.dart';

/// 书籍化封面下载层
///
/// 把地址直接交给 Image.network 有两个坑：一是没有超时，连接半开时请求会一
/// 直挂着，界面上既不报错也不出图，就是一块空灰；二是十几张图同时发出去，
/// 慢网下排在后面的迟迟轮不到，滚动时一片一片空着。
///
/// 这里统一收口：同一地址的并发请求合并成一次、同时在跑的请求限个数、单请求
/// 带超时与一次重试，成功的字节留在内存里，翻回来不用再下一遍。是否显示交给
/// 组件判断，这里只负责"要么给图，要么明确给失败"。
///
/// 内存缓存关掉应用就没了，所以再往下垫一层磁盘：下好的字节顺手写到应用缓存
/// 目录，下次冷启动先读本地文件、读不到才连网。这样封面翻过的书再打开是直接
/// 出图，断网时也能显示，还省掉了重复的流量。
///
/// 磁盘这层不设容量上限、也不按时间淘汰：省下的那点存储远不如重下一遍封面
/// 费事，翻过的书永远留着。内存里仍旧只留最近的一批，占用不会跟着变大。
class KakuyomuCoverCache {
  KakuyomuCoverCache._();

  /// 全局单例：列表页和详情页共用一份缓存，同一个封面只下一次
  static final KakuyomuCoverCache instance = KakuyomuCoverCache._();

  /// 同时最多几个封面在下载。一屏通常铺十几张，压到 6 个既能把前几张快速
  /// 填满，又不会把带宽摊成一片空白
  static const int _maxConcurrent = 6;

  /// 内存里最多留几张：500 宽的图一张五十来 KB，120 张也就五六兆
  static const int _maxEntries = 120;

  /// 单张图的整体超时，超了当失败处理，界面才给得出重试的入口
  static const Duration _timeout = Duration(seconds: 20);

  /// 磁盘缓存目录，放在应用缓存目录下，设置页统计缓存占用时会一并算进来
  static const String _diskDirName = 'kakuyomu_cover';

  /// 磁盘缓存文件后缀
  static const String _diskFileSuffix = '.img';

  /// 冷启动预热的上限：读回内存的条数与字节数都压住，别为了首屏把内存吃满
  ///
  /// 这只是内存侧的取舍：磁盘不设上限、也不主动淘汰，翻过的封面一直留着，
  /// 要腾空间由设置页的清理缓存统一处理。
  static const int _warmUpMaxEntries = 24;
  static const int _warmUpMaxBytes = 6 * 1024 * 1024;

  /// 同时最多几个文件在读：一屏十几张一起读盘，不限个数会在读盘回调上
  /// 同时堆一批大字节数组，主 isolate 跟着抖一下
  static const int _maxDiskConcurrent = 6;

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 15),
      responseType: ResponseType.bytes,
      headers: <String, String>{
        'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36',
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      },
    ),
  );

  /// 已经下好的字节，按地址存
  final Map<String, Uint8List> _memory = <String, Uint8List>{};

  /// 先进先出的淘汰顺序，只留最近的一批
  final List<String> _order = <String>[];

  /// 正在下的请求：同一个地址被多个格子同时要时只发一次
  final Map<String, Future<Uint8List?>> _pending = <String, Future<Uint8List?>>{};

  int _running = 0;

  /// 排队等名额的请求
  final List<Completer<void>> _waiting = <Completer<void>>[];

  /// 磁盘缓存目录，拿不到时为 null（功能退回只走内存）
  Directory? _diskDir;

  /// 目录初始化中的任务，避免多处同时去建目录
  Future<void>? _diskInit;

  /// 预热任务，重复调用只跑一次
  Future<void>? _warmUpTask;

  /// 正在读盘的个数与排队队列
  int _diskRunning = 0;
  final List<Completer<void>> _diskWaiting = <Completer<void>>[];

  /// 已经缓存的字节，没有就返回 null
  ///
  /// 组件首帧用它判断能否直接出图，命中时不用再走一次异步。
  Uint8List? peek(String url) {
    if (url.isEmpty) return null;
    return _memory[url];
  }

  /// 取一张封面的字节，失败返回 null（调用方据此显示重试）
  ///
  /// 顺序是内存、磁盘、网络：翻过的书重新打开时直接读本地文件，不用再连一次
  /// 网。磁盘是加速层，读写失败一律当作没有，不影响原有的下载与重试逻辑。
  Future<Uint8List?> load(String url) {
    if (url.isEmpty) return Future<Uint8List?>.value();
    final Uint8List? cached = _memory[url];
    if (cached != null) return Future<Uint8List?>.value(cached);
    final Future<Uint8List?>? running = _pending[url];
    if (running != null) return running;
    final Future<Uint8List?> task = _fetch(url).whenComplete(() {
      _pending.remove(url);
    });
    _pending[url] = task;
    return task;
  }

  /// 冷启动预热：把磁盘里最近用过的封面读回内存
  ///
  /// 列表一进来就是十几张图，逐个等一次异步读盘，首帧会先闪一层加载指示。
  /// 启动后（首帧之后）先把最近的一批读进内存，组件首帧就能直接用上。
  /// 重复调用只跑第一次，读盘失败只是少省一点时间，不影响出图。
  Future<void> warmUp() async {
    final Future<void>? running = _warmUpTask;
    if (running != null) return running;
    final Future<void> task = _warmUp();
    _warmUpTask = task;
    try {
      await task;
    } on Object catch (error) {
      debugPrint('预热封面缓存失败: $error');
    } finally {
      if (identical(_warmUpTask, task)) _warmUpTask = null;
    }
  }

  Future<Uint8List?> _fetch(String url) async {
    final Uint8List? local = await _readFromDisk(url);
    if (local != null) {
      // 磁盘命中同样占一个内存名额，后面翻回来就不必再读盘
      _remember(url, local);
      return local;
    }
    await _acquire();
    try {
      // 第一次失败隔一会儿再试一次；还不行就交给界面给重试入口
      for (int attempt = 0; attempt < 2; attempt++) {
        final Uint8List? bytes = await _fetchOnce(url);
        if (bytes != null) {
          // 落盘不挡返回：图先显示出来，写文件在后台慢慢做
          unawaited(_writeToDisk(url, bytes));
          return bytes;
        }
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
      }
      return null;
    } finally {
      _release();
    }
  }

  /// 单次尝试：拿到非空字节就算成功，其余一律返回 null
  Future<Uint8List?> _fetchOnce(String url) async {
    try {
      final Response<List<int>> resp =
          await _dio.get<List<int>>(url).timeout(_timeout);
      final List<int>? data = resp.data;
      if (resp.statusCode == 200 && data != null && data.isNotEmpty) {
        final Uint8List bytes = Uint8List.fromList(data);
        _remember(url, bytes);
        return bytes;
      }
      return null;
    } on Object {
      return null;
    }
  }

  /// 存进内存并按上限淘汰最早的
  void _remember(String url, Uint8List bytes) {
    if (_memory.containsKey(url)) {
      _order.remove(url);
    } else if (_order.length >= _maxEntries) {
      _memory.remove(_order.removeAt(0));
    }
    _memory[url] = bytes;
    _order.add(url);
  }

  Future<void> _acquire() {
    if (_running < _maxConcurrent) {
      _running++;
      return Future<void>.value();
    }
    final Completer<void> completer = Completer<void>();
    _waiting.add(completer);
    return completer.future;
  }

  void _release() {
    // 名额直接转给排队的那个，不先减再加，避免中间被别的请求插队
    if (_waiting.isNotEmpty) {
      _waiting.removeAt(0).complete();
      return;
    }
    if (_running > 0) _running--;
  }

  Future<void> _acquireDisk() {
    if (_diskRunning < _maxDiskConcurrent) {
      _diskRunning++;
      return Future<void>.value();
    }
    final Completer<void> completer = Completer<void>();
    _diskWaiting.add(completer);
    return completer.future;
  }

  void _releaseDisk() {
    if (_diskWaiting.isNotEmpty) {
      _diskWaiting.removeAt(0).complete();
      return;
    }
    if (_diskRunning > 0) _diskRunning--;
  }

  /// 预热：按最后使用时间从新到旧，把前若干张读回内存
  Future<void> _warmUp() async {
    final Directory? dir = await _obtainDiskDir();
    if (dir == null) return;
    try {
      final List<_DiskEntry> entries = <_DiskEntry>[];
      await for (final FileSystemEntity entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        if (!entity.path.endsWith(_diskFileSuffix)) continue;
        final FileStat stat = await entity.stat();
        entries.add(_DiskEntry(entity, stat.modified));
      }
      entries.sort(
        (_DiskEntry a, _DiskEntry b) => b.modified.compareTo(a.modified),
      );
      int loaded = 0;
      int bytes = 0;
      for (final _DiskEntry entry in entries) {
        if (loaded >= _warmUpMaxEntries || bytes >= _warmUpMaxBytes) break;
        final (String, Uint8List)? parsed = await _readFile(entry.file);
        if (parsed == null) continue;
        final (String url, Uint8List data) = parsed;
        if (_memory.containsKey(url)) continue;
        _remember(url, data);
        loaded++;
        bytes += data.lengthInBytes;
      }
    } on Object catch (error) {
      debugPrint('预热封面缓存失败: $error');
    }
  }

  /// 按地址读磁盘缓存，没有或读坏返回 null
  Future<Uint8List?> _readFromDisk(String url) async {
    final Directory? dir = await _obtainDiskDir();
    if (dir == null) return null;
    final File file = File(_filePathOf(dir, url));
    try {
      if (!await file.exists()) return null;
    } on Object {
      return null;
    }
    final (String, Uint8List)? parsed = await _readFile(file);
    if (parsed == null) return null;
    final (String storedUrl, Uint8List bytes) = parsed;
    // 文件头里的地址对不上说明哈希撞了（概率极低），当没命中，别把别的封面贴上去
    if (storedUrl != url) return null;
    // 记下最近使用时间，下次冷启动预热时优先挑最近翻过的
    unawaited(_touch(file));
    return bytes;
  }

  /// 写磁盘缓存：先写临时文件再改名，避免写到一半被杀留下半张图
  ///
  /// 文件格式是「地址一行 + 图片字节」，地址只是为了预热时能还原回内存键，
  /// 纯哈希文件名反推不出原来的地址。
  Future<void> _writeToDisk(String url, Uint8List bytes) async {
    final Directory? dir = await _obtainDiskDir();
    if (dir == null) return;
    final String path = _filePathOf(dir, url);
    final File temp = File('$path.tmp');
    try {
      final BytesBuilder builder = BytesBuilder(copy: false)
        ..add(utf8.encode(url))
        ..addByte(0x0A)
        ..add(bytes);
      await temp.writeAsBytes(builder.takeBytes(), flush: false);
      await temp.rename(path);
    } on Object catch (error) {
      debugPrint('写入封面缓存失败: $error');
      await _deleteQuietly(temp);
    }
  }

  /// 读一个缓存文件，返回「地址 + 图片字节」；文件头坏了顺手删掉
  Future<(String, Uint8List)?> _readFile(File file) async {
    await _acquireDisk();
    try {
      final Uint8List raw = await file.readAsBytes();
      final int split = raw.indexOf(0x0A);
      if (split <= 0 || split >= raw.length - 1) {
        unawaited(_deleteQuietly(file));
        return null;
      }
      final String url = utf8.decode(raw.sublist(0, split), allowMalformed: true);
      if (url.isEmpty) {
        unawaited(_deleteQuietly(file));
        return null;
      }
      // 复制一份干净的图片字节：文件头还留在原缓冲里，交给解码的必须是独立的
      // 一块数据，不能是带着偏移的视图
      return (url, raw.sublist(split + 1));
    } on Object catch (error) {
      debugPrint('读取封面缓存失败: $error');
      return null;
    } finally {
      _releaseDisk();
    }
  }

  /// 取磁盘缓存目录，必要时补建
  ///
  /// 设置页的清理缓存会把整个 cache 目录删掉，所以这里每次都确认目录还在。
  Future<Directory?> _obtainDiskDir() async {
    Directory? dir = _diskDir;
    if (dir == null) {
      await _ensureDiskDir();
      dir = _diskDir;
      if (dir == null) return null;
    }
    try {
      if (!await dir.exists()) await dir.create(recursive: true);
    } on Object catch (error) {
      debugPrint('封面缓存目录不可用: $error');
      _diskDir = null;
      return null;
    }
    return dir;
  }

  Future<void> _ensureDiskDir() async {
    if (_diskDir != null) return;
    final Future<void>? running = _diskInit;
    if (running != null) {
      await running;
      return;
    }
    final Future<void> task = _initDiskDir();
    _diskInit = task;
    try {
      await task;
    } finally {
      _diskInit = null;
    }
  }

  Future<void> _initDiskDir() async {
    try {
      final String base = await AppPaths.instance.getCachePath();
      final Directory dir =
          Directory('$base${Platform.pathSeparator}$_diskDirName');
      if (!await dir.exists()) await dir.create(recursive: true);
      _diskDir = dir;
    } on Object catch (error) {
      // 拿不到目录就当没有磁盘缓存：退回只走内存，不影响出图
      debugPrint('封面缓存目录初始化失败: $error');
    }
  }

  /// 缓存文件的绝对路径：文件名取地址的哈希
  String _filePathOf(Directory dir, String url) {
    final String name = '${md5.convert(utf8.encode(url))}$_diskFileSuffix';
    return '${dir.path}${Platform.pathSeparator}$name';
  }

  Future<void> _touch(File file) async {
    try {
      await file.setLastModified(DateTime.now());
    } on Object {
      // 更新时间只影响预热挑选顺序，失败可以忽略
    }
  }

  Future<bool> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
      return true;
    } on Object {
      return false;
    }
  }
}

/// 磁盘上的一个缓存文件及其最后使用时间
class _DiskEntry {
  _DiskEntry(this.file, this.modified);

  final File file;
  final DateTime modified;
}