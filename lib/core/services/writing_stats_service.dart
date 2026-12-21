import 'package:flutter/foundation.dart';
import 'package:yunmeng/core/data/drift_store.dart';
import 'package:yunmeng/core/models/writing_stat.dart';

/// 单日字数统计结果
class DailyStat {
  /// 统计日期（归一化为当天零点）
  final DateTime date;

  /// 当日净增字数（含粘贴）
  final int wordsAdded;

  /// 当日键盘输入字数（不含粘贴，用于计算码字速度）
  final int typedWords;

  /// 当日码字时长（秒）
  final int durationSeconds;

  const DailyStat({
    required this.date,
    required this.wordsAdded,
    required this.typedWords,
    required this.durationSeconds,
  });

  /// 空记录
  factory DailyStat.empty(DateTime date) => DailyStat(
        date: date,
        wordsAdded: 0,
        typedWords: 0,
        durationSeconds: 0,
      );

  /// 值相等：列表比较（listEquals）与状态判等都依赖元素相等，
  /// 若按引用比较，每次查询重建的实例都会让状态恒不相等、整页重复重建
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DailyStat &&
          other.date == date &&
          other.wordsAdded == wordsAdded &&
          other.typedWords == typedWords &&
          other.durationSeconds == durationSeconds;

  @override
  int get hashCode =>
      Object.hash(date, wordsAdded, typedWords, durationSeconds);
}

/// 数据总览结果
class OverviewStats {
  /// 创作天数（有码字活动的天数）
  final int writingDays;

  /// 累计创作书籍数
  final int totalBooks;

  /// 累计码字字数（含粘贴）
  final int totalWordsAdded;

  /// 累计键盘输入字数（不含粘贴）
  final int totalTypedWords;

  /// 单日最高码字数（含粘贴）
  final int maxDayWords;

  /// 单日最高键盘输入字数（不含粘贴）
  final int maxDayTypedWords;

  /// 单日最高码字时长（秒）
  final int maxDayDuration;

  /// 累计码字时长（秒）
  final int totalDurationSeconds;

  /// 历史最长连续码字天数
  ///
  /// 与「当前连续」不同：中途断更后当前连续会归零，这里保留历史最好成绩
  final int longestStreakDays;

  const OverviewStats({
    required this.writingDays,
    required this.totalBooks,
    required this.totalWordsAdded,
    required this.totalTypedWords,
    required this.maxDayWords,
    required this.maxDayTypedWords,
    required this.maxDayDuration,
    required this.totalDurationSeconds,
    required this.longestStreakDays,
  });

  /// 空总览
  factory OverviewStats.empty() => const OverviewStats(
        writingDays: 0,
        totalBooks: 0,
        totalWordsAdded: 0,
        totalTypedWords: 0,
        maxDayWords: 0,
        maxDayTypedWords: 0,
        maxDayDuration: 0,
        totalDurationSeconds: 0,
        longestStreakDays: 0,
      );

  /// 值相等：状态判等直接比较该对象，引用比较会让每次查询都判定为「有变化」
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OverviewStats &&
          other.writingDays == writingDays &&
          other.totalBooks == totalBooks &&
          other.totalWordsAdded == totalWordsAdded &&
          other.totalTypedWords == totalTypedWords &&
          other.maxDayWords == maxDayWords &&
          other.maxDayTypedWords == maxDayTypedWords &&
          other.maxDayDuration == maxDayDuration &&
          other.totalDurationSeconds == totalDurationSeconds &&
          other.longestStreakDays == longestStreakDays;

  @override
  int get hashCode => Object.hash(
        writingDays,
        totalBooks,
        totalWordsAdded,
        totalTypedWords,
        maxDayWords,
        maxDayTypedWords,
        maxDayDuration,
        totalDurationSeconds,
        longestStreakDays,
      );
}

/// 字数统计服务
///
/// 单例模式，负责读写 [WritingStatModel] 数据：
/// - 记录章节保存时的字数增量
/// - 累积码字时长
/// - 提供按日、按区间、按书籍的聚合查询
///
/// [bookUuid] 为空字符串时表示"全部书籍"，由服务层汇总所有书籍数据。
class WritingStatsService {
  // ================= 单例模式 =================
  static final WritingStatsService instance = WritingStatsService._internal();
  WritingStatsService._internal();


  // ================= 写入方法 =================

  /// 记录字数增量到指定书籍的当日统计
  ///
  /// [bookUuid] 书籍 UUID
  /// [totalDelta] 总字数增量（含粘贴，可为负值，负值表示码字过程中的删除）
  /// [typedDelta] 键盘输入字数增量（不含粘贴，可为负值）
  Future<void> recordWordsAdded(String bookUuid, int totalDelta, int typedDelta) async {
    if (bookUuid.isEmpty) return;
    final today = _normalizeDate(DateTime.now());

    await DriftStore.instance.runTxn(() async {
      final existing =
          await DriftStore.instance.writingStatOfDay(bookUuid, today);

      if (existing != null) {
        existing.wordsAdded += totalDelta;
        existing.typedWords += typedDelta;
        existing.updatedAt = DateTime.now();
        await DriftStore.instance.saveWritingStat(existing);
      } else {
        final stat = WritingStatModel()
          ..bookUuid = bookUuid
          ..date = today
          ..wordsAdded = totalDelta
          ..typedWords = typedDelta
          ..durationSeconds = 0
          ..updatedAt = DateTime.now();
        await DriftStore.instance.saveWritingStat(stat);
      }
    });
  }

  /// 累积码字时长到指定书籍的当日统计
  ///
  /// [bookUuid] 书籍 UUID；[seconds] 时长增量（秒）。
  Future<void> addDuration(String bookUuid, int seconds) async {
    if (seconds <= 0 || bookUuid.isEmpty) return;
    final today = _normalizeDate(DateTime.now());

    await DriftStore.instance.runTxn(() async {
      final existing =
          await DriftStore.instance.writingStatOfDay(bookUuid, today);

      if (existing != null) {
        existing.durationSeconds += seconds;
        existing.updatedAt = DateTime.now();
        await DriftStore.instance.saveWritingStat(existing);
      } else {
        final stat = WritingStatModel()
          ..bookUuid = bookUuid
          ..date = today
          ..wordsAdded = 0
          ..durationSeconds = seconds
          ..updatedAt = DateTime.now();
        await DriftStore.instance.saveWritingStat(stat);
      }
    });
  }

  /// 清空所有字数统计数据
  ///
  /// 删除全部书籍的历史统计记录，操作不可恢复
  Future<void> clearAllStats() async {
    await DriftStore.instance.clearWritingStats();
    debugPrint('已清空所有字数统计数据');
  }

  // ================= 查询方法 =================

  /// 获取指定书籍某日的统计
  ///
  /// [bookUuid] 为空字符串时汇总全部书籍。
  Future<DailyStat> getDailyStat(String bookUuid, DateTime date) async {
    final normalized = _normalizeDate(date);

    if (bookUuid.isEmpty) {
      // 全部书籍：汇总当日所有记录
      final stats =
          await DriftStore.instance.writingStatsBetween(normalized, normalized);
      return DailyStat(
        date: normalized,
        wordsAdded: stats.fold(0, (s, e) => s + e.wordsAdded),
        typedWords: stats.fold(0, (s, e) => s + e.typedWords),
        durationSeconds: stats.fold(0, (s, e) => s + e.durationSeconds),
      );
    }

    // 历史数据中可能存在未归一化的同日多条记录（如旧版本或跨设备同步写入），
    // 此处统一按整天范围查询并累加，避免只取第一条导致与日历/总览数字不一致。
    final stats = await DriftStore.instance
        .writingStatsBetween(normalized, normalized, bookUuid: bookUuid);

    if (stats.isEmpty) return DailyStat.empty(normalized);
    return DailyStat(
      date: normalized,
      wordsAdded: stats.fold(0, (s, e) => s + e.wordsAdded),
      typedWords: stats.fold(0, (s, e) => s + e.typedWords),
      durationSeconds: stats.fold(0, (s, e) => s + e.durationSeconds),
    );
  }

  /// 获取指定书籍在日期区间内每日的统计列表
  ///
  /// 返回区间内每一天的记录（无数据的天返回空记录），便于图表直接绘制。
  /// [bookUuid] 为空字符串时汇总全部书籍。
  Future<List<DailyStat>> getDailyStatsForRange(
    String bookUuid,
    DateTime start,
    DateTime end,
  ) async {
    final normalizedStart = _normalizeDate(start);
    final normalizedEnd = _normalizeDate(end);

    // 拉取区间内的原始记录
    final rawStats = await DriftStore.instance.writingStatsBetween(
      normalizedStart,
      normalizedEnd,
      bookUuid: bookUuid,
    );

    // 按日期聚合（全部书籍场景下同一天可能有多条记录）
    final Map<DateTime, DailyStat> aggregated = {};
    for (final stat in rawStats) {
      final day = _normalizeDate(stat.date);
      final existing = aggregated[day];
      if (existing != null) {
        aggregated[day] = DailyStat(
          date: day,
          wordsAdded: existing.wordsAdded + stat.wordsAdded,
          typedWords: existing.typedWords + stat.typedWords,
          durationSeconds: existing.durationSeconds + stat.durationSeconds,
        );
      } else {
        aggregated[day] = DailyStat(
          date: day,
          wordsAdded: stat.wordsAdded,
          typedWords: stat.typedWords,
          durationSeconds: stat.durationSeconds,
        );
      }
    }

    // 按天补齐空记录，保证图表横轴连续
    final result = <DailyStat>[];
    var cursor = normalizedStart;
    while (!cursor.isAfter(normalizedEnd)) {
      result.add(aggregated[cursor] ?? DailyStat.empty(cursor));
      cursor = _addDays(cursor, 1);
    }
    return result;
  }

  /// 获取指定书籍当月的每日统计（用于码字日历）
  ///
  /// [bookUuid] 为空字符串时汇总全部书籍。
  Future<List<DailyStat>> getMonthlyDailyStats(
    String bookUuid,
    int year,
    int month,
  ) async {
    final start = DateTime(year, month);
    final end = DateTime(year, month + 1, 0); // 当月最后一天
    return getDailyStatsForRange(bookUuid, start, end);
  }

  /// 获取数据总览
  ///
  /// [bookUuid] 为空字符串时汇总全部书籍。
  Future<OverviewStats> getOverviewStats(String bookUuid) async {
    // 累计创作书籍数：统计历史所有有过码字记录的书籍（含已删除的书）
    final allStats = await DriftStore.instance.allWritingStats();
    final totalBooks = allStats.map((s) => s.bookUuid).toSet().length;

    final stats = allStats
        .where((s) => bookUuid.isEmpty || s.bookUuid == bookUuid)
        .toList();

    if (stats.isEmpty) {
      return OverviewStats(
        writingDays: 0,
        totalBooks: totalBooks,
        totalWordsAdded: 0,
        totalTypedWords: 0,
        maxDayWords: 0,
        maxDayTypedWords: 0,
        maxDayDuration: 0,
        totalDurationSeconds: 0,
        longestStreakDays: 0,
      );
    }

    // 按日期聚合，统计有活动的天数
    final Map<DateTime, DailyStat> aggregated = {};
    for (final stat in stats) {
      final day = _normalizeDate(stat.date);
      final existing = aggregated[day];
      if (existing != null) {
        aggregated[day] = DailyStat(
          date: day,
          wordsAdded: existing.wordsAdded + stat.wordsAdded,
          typedWords: existing.typedWords + stat.typedWords,
          durationSeconds: existing.durationSeconds + stat.durationSeconds,
        );
      } else {
        aggregated[day] = DailyStat(
          date: day,
          wordsAdded: stat.wordsAdded,
          typedWords: stat.typedWords,
          durationSeconds: stat.durationSeconds,
        );
      }
    }

    // 最长连续码字天数：只按「有活动」的日期排序后扫描，
    // 中间断更即重新计数，取历史最长值
    final List<DateTime> activeDayList = aggregated.values
        .where((day) => day.wordsAdded > 0 || day.durationSeconds > 0)
        .map((day) => day.date)
        .toList()
      ..sort();
    int longestStreak = 0;
    int runningStreak = 0;
    DateTime? previousActiveDay;
    for (final day in activeDayList) {
      // 用日历加减判断相邻，避免依赖 Duration 差在某些时区被算成 23/25 小时
      if (previousActiveDay != null && _addDays(previousActiveDay, 1) == day) {
        runningStreak++;
      } else {
        runningStreak = 1;
      }
      if (runningStreak > longestStreak) longestStreak = runningStreak;
      previousActiveDay = day;
    }

    int writingDays = 0;
    int totalWords = 0;
    int totalTyped = 0;
    int maxDayWords = 0;
    int maxDayTypedWords = 0;
    int maxDayDuration = 0;
    int totalDuration = 0;

    for (final day in aggregated.values) {
      // 有码字活动：字数或时长大于 0
      if (day.wordsAdded > 0 || day.durationSeconds > 0) {
        writingDays++;
      }
      totalWords += day.wordsAdded;
      totalTyped += day.typedWords;
      totalDuration += day.durationSeconds;
      if (day.wordsAdded > maxDayWords) maxDayWords = day.wordsAdded;
      if (day.typedWords > maxDayTypedWords) maxDayTypedWords = day.typedWords;
      if (day.durationSeconds > maxDayDuration) maxDayDuration = day.durationSeconds;
    }

    return OverviewStats(
      writingDays: writingDays,
      totalBooks: totalBooks,
      totalWordsAdded: totalWords,
      totalTypedWords: totalTyped,
      maxDayWords: maxDayWords,
      maxDayTypedWords: maxDayTypedWords,
      maxDayDuration: maxDayDuration,
      totalDurationSeconds: totalDuration,
      longestStreakDays: longestStreak,
    );
  }

  /// 获取连续码字天数
  ///
  /// 从今日向前回溯，遇到无活动的日期即停止。
  /// [bookUuid] 为空字符串时汇总全部书籍。
  Future<int> getConsecutiveWritingDays(String bookUuid) async {
    final today = _normalizeDate(DateTime.now());

    // 一次性拉取最近三年的记录用于回溯，避免逐日查询；
    // 仅回溯 365 天会让连续写作满一年的用户被截断在 365。
    final start = _addDays(today, -365 * 3);
    final stats = await DriftStore.instance
        .writingStatsBetween(start, today, bookUuid: bookUuid);

    final Map<DateTime, bool> activeDays = {};
    for (final stat in stats) {
      final day = _normalizeDate(stat.date);
      final hasActivity = stat.wordsAdded > 0 || stat.durationSeconds > 0;
      if (hasActivity) {
        activeDays[day] = true;
      }
    }

    int streak = 0;
    var cursor = today;
    // 今日无活动时，从昨日开始计算连续天数（避免今日尚未码字时显示 0）
    if (!activeDays.containsKey(today)) {
      cursor = _addDays(today, -1);
    }
    while (activeDays.containsKey(cursor)) {
      streak++;
      cursor = _addDays(cursor, -1);
    }
    return streak;
  }

  // ================= 工具方法 =================

  /// 将日期归一化为当天零点
  DateTime _normalizeDate(DateTime date) => DateTime(date.year, date.month, date.day);
}


/// 在本地日历上加减天数
///
/// 不能用 `add(const Duration(days: 1))`：夏令时切换当天只有 23 小时或 25 小时，
/// 加减固定时长会落到 23:00 / 01:00，与「当天零点」的日期键对不上，
/// 结果是区间查询漏掉当天尾部记录、连续天数在切换日断链。
DateTime _addDays(DateTime date, int days) =>
    DateTime(date.year, date.month, date.day + days);
