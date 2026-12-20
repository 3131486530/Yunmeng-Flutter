import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';

/// 书籍化封面下载层
///
/// 把地址直接交给 Image.network 有两个坑：一是没有超时，连接半开时请求会一
/// 直挂着，界面上既不报错也不出图，就是一块空灰；二是十几张图同时发出去，
/// 慢网下排在后面的迟迟轮不到，滚动时一片一片空着。
///
/// 这里统一收口：同一地址的并发请求合并成一次、同时在跑的请求限个数、单请求
/// 带超时与一次重试，成功的字节留在内存里，翻回来不用再下一遍。是否显示交给
/// 组件判断，这里只负责"要么给图，要么明确给失败"。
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

  /// 已经缓存的字节，没有就返回 null
  ///
  /// 组件首帧用它判断能否直接出图，命中时不用再走一次异步。
  Uint8List? peek(String url) {
    if (url.isEmpty) return null;
    return _memory[url];
  }

  /// 取一张封面的字节，失败返回 null（调用方据此显示重试）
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

  Future<Uint8List?> _fetch(String url) async {
    await _acquire();
    try {
      // 第一次失败隔一会儿再试一次；还不行就交给界面给重试入口
      for (int attempt = 0; attempt < 2; attempt++) {
        final Uint8List? bytes = await _fetchOnce(url);
        if (bytes != null) return bytes;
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
}