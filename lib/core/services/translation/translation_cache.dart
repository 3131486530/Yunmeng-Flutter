import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:yunmeng/core/services/app_paths.dart';

/// 译文缓存
///
/// 内存里一张表，外加缓存目录下的一个追加式文件。
///
/// 容量上限已取消：一本轻小说动辄十几万字，按条目或字数限流等于让用户
/// 重看时再花一遍请求额度重译，省下的那点存储远不如浪费的额度值钱。
/// 现在只有用户自己点「清空译文缓存」才会删。
///
/// 落盘改成 JSON Lines 追加：每行一条 `[key, value]`，新译文只往后追加，
/// 不再每 6 秒把整份缓存重新编码一遍，单次写盘开销跟新增量成正比。
/// 同一段被重新翻译会产生重复行，读取时后面的覆盖前面的，重复行攒多了
/// 自动压缩重写一次。
class TranslationCache {
  static const String _fileName = 'kakuyomu_translation_cache.jsonl';

  /// 旧版整份 JSON 的文件名，首次启动时迁到新文件
  static const String _legacyFileName = 'kakuyomu_translation_cache.json';

  /// 兜底行的键前缀：`~` 开头的行只写原文摘要与译文
  static const String _fallbackPrefix = '~';

  /// 落盘合并窗口：一段正文会连着产生几十条译文，攒一小会儿再写一次
  static const Duration _flushDelay = Duration(seconds: 2);

  /// 两次真正写盘的最小间隔
  static const Duration _minWriteInterval = Duration(seconds: 6);

  /// 插入顺序即写入顺序，取用不再调整顺序（没有淘汰，无需 LRU）
  final Map<String, String> _entries = <String, String>{};

  /// 原文摘要 → 译文
  ///
  /// 精确键里带着配置指纹，换模型或改提示词后精确键全部失效。若只认精确键，
  /// 用户重看旧书就得整本重译。这里按原文摘要留一份索引：精确键没命中时
  /// 先用旧译文顶上，同时照常排队按新配置重译，重看不会一片日文。
  final Map<String, String> _fallback = <String, String>{};

  /// 还没落盘的行
  final List<List<String>> _pendingLines = <List<String>>[];

  /// 已经写进文件的行数（含重复行），用来判断该不该压缩
  int _appendedLines = 0;

  File? _file;
  File? _legacyFile;
  bool _loaded = false;
  bool _dirty = false;
  bool _compactNeeded = false;
  Timer? _flushTimer;
  DateTime? _lastWrite;
  int _chars = 0;

  /// 当前缓存的条目数
  int get length => _entries.length;

  /// 缓存占用的大致字符数（原文 + 译文）
  int get charCount => _chars;

  /// 从磁盘读回缓存，重复调用只生效一次
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final String dir = await AppPaths.instance.getCachePath();
      final String sep = Platform.pathSeparator;
      final File file = File('$dir$sep$_fileName');
      final File legacy = File('$dir$sep$_legacyFileName');
      _file = file;
      _legacyFile = legacy;
      if (await file.exists()) {
        await _loadAppended(file);
      } else if (await legacy.exists()) {
        await _loadLegacy(legacy);
      }
      _recount();
    } catch (error) {
      debugPrint('读取翻译缓存失败: $error');
    }
  }

  /// 逐行读追加式文件，后写的行覆盖先写的
  ///
  /// 解析放到后台 isolate：缓存不设上限，翻过几本长篇后启动时要过几万行，
  /// 逐行 jsonDecode 留在主线程会让首页卡一下。
  Future<void> _loadAppended(File file) async {
    final String raw = await file.readAsString();
    if (raw.trim().isEmpty) return;
    final List<Object> parsed = await compute(_parseAppendedLines, raw);
    final Map<String, String> entries = parsed[0] as Map<String, String>;
    _appendedLines = parsed[1] as int;
    entries.forEach((String key, String value) {
      _accept(key, value);
    });
    // 重复行太多（同一段被反复重译过）就重写一遍，把文件收干净
    if (_appendedLines > _entries.length + 1000) _compactNeeded = true;
  }

  /// 迁移旧版整份 JSON
  Future<void> _loadLegacy(File file) async {
    final String raw = await file.readAsString();
    if (raw.trim().isEmpty) return;
    final Object? decoded = jsonDecode(raw);
    if (decoded is! Map) return;
    decoded.forEach((Object? key, Object? value) {
      if (key is String && value is String && value.isNotEmpty) {
        _accept(key, value);
      }
    });
    // 顺手写成新的追加式文件，旧文件随后删掉
    _compactNeeded = true;
    _dirty = true;
    await flush();
    try {
      if (await file.exists()) await file.delete();
    } catch (error) {
      debugPrint('删除旧缓存文件失败: $error');
    }
  }

  /// 收下一条记录：普通键同时更新兜底索引
  void _accept(String key, String value) {
    if (key.startsWith(_fallbackPrefix)) {
      _fallback[key.substring(_fallbackPrefix.length)] = value;
      return;
    }
    _entries[key] = value;
    final String hash = _hashPartOf(key);
    if (hash.isNotEmpty) _fallback[hash] = value;
  }

  /// 精确键形如 `指纹:原文摘要`，取出后半段的摘要
  String _hashPartOf(String key) {
    final int sep = key.indexOf(':');
    if (sep < 0) return '';
    return key.substring(sep + 1);
  }

  /// 取译文
  String? get(String key) => _entries[key];

  /// 按原文摘要取任意配置下译过的旧译文，没有返回 null
  String? staleOf(String hash) {
    if (hash.isEmpty) return null;
    return _fallback[hash];
  }

  /// 写入一条译文，稍后合并落盘
  void put(String key, String value) {
    if (key.isEmpty || value.isEmpty) return;
    final String? old = _entries[key];
    if (old == value) return;
    if (old != null) _chars -= key.length + old.length;
    _entries[key] = value;
    _chars += key.length + value.length;
    final String hash = _hashPartOf(key);
    if (hash.isNotEmpty) _fallback[hash] = value;
    _pendingLines.add(<String>[key, value]);
    _dirty = true;
    _scheduleFlush();
  }

  /// 安排一次落盘：攒一小会儿，但两次写盘之间至少隔 [_minWriteInterval]
  void _scheduleFlush() {
    _flushTimer?.cancel();
    Duration delay = _flushDelay;
    final DateTime? last = _lastWrite;
    if (last != null) {
      final Duration since = DateTime.now().difference(last);
      if (since < _minWriteInterval) {
        final Duration wait = _minWriteInterval - since;
        if (wait > delay) delay = wait;
      }
    }
    _flushTimer = Timer(delay, () {
      unawaited(flush());
    });
  }

  /// 立即把内存里的新译文写到磁盘
  Future<void> flush() async {
    final File? file = _file;
    if (file == null || !_dirty) return;
    _dirty = false;
    _lastWrite = DateTime.now();
    try {
      if (_compactNeeded) {
        _pendingLines.clear();
        _appendedLines = _entries.length;
        _compactNeeded = false;
        await file.writeAsString(_allLines().join('\n'));
        return;
      }
      if (_pendingLines.isEmpty) return;
      final int count = _pendingLines.length;
      final String payload =
          _pendingLines.map((List<String> line) => jsonEncode(line)).join('\n');
      _pendingLines.clear();
      _appendedLines += count;
      await file.writeAsString('$payload\n', mode: FileMode.append, flush: true);
    } catch (error) {
      // 写失败下次还要写，把脏标记放回去
      _dirty = true;
      debugPrint('写入翻译缓存失败: $error');
    }
  }

  Iterable<String> _allLines() sync* {
    for (final MapEntry<String, String> entry in _entries.entries) {
      yield jsonEncode(<String>[entry.key, entry.value]);
    }
  }

  /// 把整份缓存编码成可直接上传的字节，用于云同步备份
  Uint8List encodeBytes() {
    return Uint8List.fromList(utf8.encode(jsonEncode(_entries)));
  }

  /// 把云端备份合并进本地缓存，返回真正新增的条数
  ///
  /// 只补本地没有的键：本地已有的译文是当前配置下算出来的，优先保留。
  int mergeBytes(Uint8List bytes) {
    if (bytes.isEmpty) return 0;
    int added = 0;
    try {
      final Object? decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) return 0;
      decoded.forEach((Object? key, Object? value) {
        if (key is String && value is String && value.isNotEmpty) {
          if (_entries.containsKey(key)) return;
          _entries[key] = value;
          _chars += key.length + value.length;
          final String hash = _hashPartOf(key);
          if (hash.isNotEmpty) _fallback[hash] = value;
          _pendingLines.add(<String>[key, value]);
          added++;
        }
      });
      if (added > 0) {
        _dirty = true;
        _scheduleFlush();
      }
    } catch (error) {
      debugPrint('合并云端译文缓存失败: $error');
      return 0;
    }
    return added;
  }

  /// 清空缓存，设置页的「清空译文缓存」用
  ///
  /// 连文件一起删：只清内存的话，下次启动又会把磁盘上的旧译文读回来。
  Future<void> clear() async {
    _entries.clear();
    _fallback.clear();
    _chars = 0;
    _pendingLines.clear();
    _appendedLines = 0;
    _compactNeeded = false;
    _dirty = false;
    _lastWrite = null;
    _flushTimer?.cancel();
    _flushTimer = null;
    for (final File? file in <File?>[_file, _legacyFile]) {
      if (file == null) continue;
      try {
        if (await file.exists()) await file.delete();
      } catch (error) {
        debugPrint('删除译文缓存文件失败: $error');
      }
    }
  }

  void _recount() {
    int total = 0;
    _entries.forEach((String key, String value) {
      total += key.length + value.length;
    });
    _chars = total;
  }
}

/// 在后台 isolate 里把追加式文件内容解析成「键 → 译文」
///
/// 返回 `[条目表, 非空行数]`：行数用来判断文件里攒了多少重复行，
/// 超过条目数一定量就压缩重写一次。
List<Object> _parseAppendedLines(String raw) {
  final Map<String, String> entries = <String, String>{};
  int lines = 0;
  for (final String line in const LineSplitter().convert(raw)) {
    if (line.trim().isEmpty) continue;
    lines++;
    Object? decoded;
    try {
      decoded = jsonDecode(line);
    } catch (_) {
      // 写到一半被打断的残行直接跳过，不影响其它条目
      continue;
    }
    if (decoded is List && decoded.length >= 2) {
      final Object? key = decoded[0];
      final Object? value = decoded[1];
      if (key is String && value is String && value.isNotEmpty) {
        entries[key] = value;
      }
    }
  }
  return <Object>[entries, lines];
}