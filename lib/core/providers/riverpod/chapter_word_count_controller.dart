import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 单个章节的今日字数记录
@immutable
class ChapterWordCountItem {
  const ChapterWordCountItem({
    required this.chapterId,
    required this.title,
    required this.words,
  });

  /// 章节唯一标识（与编辑器标签页 id 一致）
  final String chapterId;

  /// 章节标题（记录时的快照）
  final String title;

  /// 今日该章节净增字数
  final int words;

  ChapterWordCountItem copyWith({String? title, int? words}) {
    return ChapterWordCountItem(
      chapterId: chapterId,
      title: title ?? this.title,
      words: words ?? this.words,
    );
  }

  Map<String, dynamic> toJson() => {
    'chapterId': chapterId,
    'title': title,
    'words': words,
  };

  static ChapterWordCountItem? fromJson(Map<String, dynamic> json) {
    final id = json['chapterId'];
    if (id is! String || id.isEmpty) return null;
    return ChapterWordCountItem(
      chapterId: id,
      title: (json['title'] as String?) ?? '',
      words: (json['words'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChapterWordCountItem &&
          other.chapterId == chapterId &&
          other.title == title &&
          other.words == words;

  @override
  int get hashCode => Object.hash(chapterId, title, words);
}

/// 今日章节字数状态快照（不可变）
///
/// 只保存「当天」各章节的净增字数：数据里带日期标记，日期变化时整体清空，
/// 因此天然满足「只记录今日所有章节字数」的语义，不产生历史累计。
/// [items] 已按字数降序排列并过滤掉零值条目，[totalWords] 为合计值，
/// 两者都在数据变更时一次性算出，消费方读取不再做排序与累加。
@immutable
class ChapterWordCountState {
  const ChapterWordCountState({
    this.dateKey = '',
    this.items = const <ChapterWordCountItem>[],
    this.totalWords = 0,
    this.entryCount = 0,
    this.isLoaded = false,
    this.revision = 0,
  });

  /// 当前数据所属日期（yyyy-MM-dd）
  final String dateKey;

  /// 今日章节字数列表（按字数从多到少）
  final List<ChapterWordCountItem> items;

  /// 今日章节字数合计
  final int totalWords;

  /// 今日有条目的章节数量（含零值条目，用于「今日是否有记录」判定）
  final int entryCount;

  /// 是否已完成首次载入
  final bool isLoaded;

  /// 修订号：每次数据变更自增，供依赖方判重
  final int revision;

  /// 今日是否已有章节数据
  bool get isEmpty => entryCount == 0;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChapterWordCountState &&
          other.revision == revision &&
          other.dateKey == dateKey &&
          other.entryCount == entryCount;

  @override
  int get hashCode => Object.hash(dateKey, entryCount, revision);
}

/// 今日章节字数控制器
///
/// 数据量很小，使用 SharedPreferences 以 JSON 形式持久化；编辑器高频累加时
/// 通知与写盘都会合并，避免逐键重建统计页卡片与逐键 IO。
class ChapterWordCountController extends Notifier<ChapterWordCountState> {
  static const String _prefKey = 'chapter_word_count_today';

  /// 权威数据：以 map 保存，[ChapterWordCountState] 每次变更时整体重建
  final Map<String, ChapterWordCountItem> _items =
      <String, ChapterWordCountItem>{};

  String _dateKey = '';
  bool _loaded = false;
  bool _disposed = false;

  /// 写盘合并定时器
  Timer? _persistTimer;

  /// 通知合并定时器：把高频变更合并成一次 UI 刷新
  Timer? _notifyTimer;

  int _revision = 0;

  @override
  ChapterWordCountState build() {
    ref.onDispose(() {
      _disposed = true;
      _persistTimer?.cancel();
      _persistTimer = null;
      _notifyTimer?.cancel();
      _notifyTimer = null;
    });
    // 首次被读取时自动载入今日数据，等价迁移前各页面 initState 里的 ensureLoaded()
    unawaited(Future<void>.microtask(() => ensureLoaded()));
    return const ChapterWordCountState();
  }

  static String _todayKey() {
    final now = DateTime.now();
    final month = now.month.toString().padLeft(2, '0');
    final day = now.day.toString().padLeft(2, '0');
    return '${now.year}-$month-$day';
  }

  /// 载入今日数据（跨天时自动清空旧数据）
  Future<void> ensureLoaded({bool forceNotify = false}) async {
    final today = _todayKey();
    if (_loaded && _dateKey == today) {
      if (forceNotify) _publishNow();
      return;
    }
    _loaded = true;
    _dateKey = today;
    _items.clear();

    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic> && decoded['date'] == today) {
          final list = decoded['items'];
          if (list is List) {
            for (final entry in list) {
              if (entry is Map<String, dynamic>) {
                final item = ChapterWordCountItem.fromJson(entry);
                if (item != null && item.words != 0) {
                  _items[item.chapterId] = item;
                }
              }
            }
          }
        } else {
          // 非今日数据：直接丢弃，只保留当天记录
          await prefs.remove(_prefKey);
        }
      }
    } catch (e) {
      debugPrint('读取今日章节字数失败: $e');
    }
    _publishNow();
  }

  /// 累加某章节今日字数
  ///
  /// [delta] 为本次净增字数（可为负，表示删除今日新写的内容）。
  Future<void> addWords({
    required String chapterId,
    required String title,
    required int delta,
  }) async {
    if (chapterId.isEmpty || delta == 0) return;
    // 快路径：已载入且日期未变时直接同步累加，避免每次按键都走 await/异步队列
    if (!_loaded || _dateKey != _todayKey()) {
      await ensureLoaded();
      if (_disposed) return;
    }
    final existing = _items[chapterId];
    final int next = (existing?.words ?? 0) + delta;
    if (next <= 0) {
      if (existing == null) return;
      _items.remove(chapterId);
    } else {
      final base =
          existing ??
          ChapterWordCountItem(chapterId: chapterId, title: title, words: 0);
      _items[chapterId] = base.copyWith(title: title, words: next);
    }
    _scheduleNotify();
    _schedulePersist();
  }

  /// 同步章节标题（章节改名后更新清单显示）
  void updateTitle(String chapterId, String title) {
    final item = _items[chapterId];
    if (item == null || item.title == title) return;
    _items[chapterId] = item.copyWith(title: title);
    _scheduleNotify();
    _schedulePersist();
  }

  /// 清空今日记录
  ///
  /// 重置码字统计数据时一并调用：今日章节字数是独立持久化的一份记录，
  /// 不随码字统计主库一起清空，必须显式重置。
  Future<void> clear() async {
    // 取消挂起的写盘，避免清空后定时器又把数据写回
    _persistTimer?.cancel();
    _persistTimer = null;
    _items.clear();
    // 视为已载入今日数据：清空后若马上继续码字，无需再从磁盘读取旧值
    _loaded = true;
    _dateKey = _todayKey();
    _publishNow();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefKey);
    } catch (e) {
      debugPrint('清空今日章节字数失败: $e');
    }
  }

  /// 合并通知：编辑时每个按键都会累加字数，逐次刷新会让统计页卡片
  /// 随按键重建；这里合并到 120ms 一次，肉眼不可感知且大幅减少重建次数。
  void _scheduleNotify() {
    if (_disposed || (_notifyTimer?.isActive ?? false)) return;
    _notifyTimer = Timer(const Duration(milliseconds: 120), () {
      _notifyTimer = null;
      _publish();
    });
  }

  /// 立即刷新（用于载入、清空等低频且需要即时生效的场景）
  void _publishNow() {
    _notifyTimer?.cancel();
    _notifyTimer = null;
    _publish();
  }

  void _publish() {
    if (_disposed) return;
    final list = _items.values.where((item) => item.words != 0).toList()
      ..sort((a, b) => b.words.compareTo(a.words));
    int total = 0;
    for (final item in _items.values) {
      total += item.words;
    }
    state = ChapterWordCountState(
      dateKey: _dateKey,
      items: List<ChapterWordCountItem>.unmodifiable(list),
      totalWords: total,
      entryCount: _items.length,
      isLoaded: _loaded,
      revision: ++_revision,
    );
  }

  /// 合并写盘，避免编辑过程高频 IO
  void _schedulePersist() {
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 800), () {
      _persist();
    });
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_items.isEmpty) {
        await prefs.remove(_prefKey);
        return;
      }
      await prefs.setString(
        _prefKey,
        jsonEncode({
          'date': _dateKey,
          'items': _items.values.map((item) => item.toJson()).toList(),
        }),
      );
    } catch (e) {
      debugPrint('保存今日章节字数失败: $e');
    }
  }
}

/// 今日章节字数全局 Provider（由根部 ProviderScope 提供）
final NotifierProvider<ChapterWordCountController, ChapterWordCountState>
chapterWordCountProvider =
    NotifierProvider<ChapterWordCountController, ChapterWordCountState>(
      ChapterWordCountController.new,
    );