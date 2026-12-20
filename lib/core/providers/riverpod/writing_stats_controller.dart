import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/chapter_word_count_controller.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/services/writing_stats_service.dart';

/// 图表区间模式
enum ChartRangeMode {
  /// 本周
  week,
  /// 本月
  month,
  /// 近 30 天
  last30Days,
}

/// 码字统计状态快照
///
/// 不可变值对象：每次变更整体替换实例，由 Riverpod 通过 == 判断是否需要
/// 重建监听组件，避免可变字段 + 自我赋值导致界面不刷新。
@immutable
class WritingStatsState {
  WritingStatsState({
    this.selectedBookUuid = '',
    required this.selectedDate,
    required this.calendarMonth,
    this.chartRangeMode = ChartRangeMode.week,
    this.includePasteWords = true,
    this.includeSettingWords = true,
    this.chapterWordCountEnabled = false,
    this.idleThresholdSeconds = 30,
    this.dailyWordGoal = 0,
    this.heatmapYear = 0,
    DailyStat? rawSelectedDateStat,
    List<DailyStat> rawCalendarStats = const <DailyStat>[],
    List<DailyStat> rawHeatmapStats = const <DailyStat>[],
    List<DailyStat> rawChartStats = const <DailyStat>[],
    List<DailyStat> rawPrevChartStats = const <DailyStat>[],
    OverviewStats? rawOverviewStats,
    this.consecutiveDays = 0,
    this.isLoading = false,
  })  : rawSelectedDateStat = rawSelectedDateStat ?? _emptyDailyStat,
        rawCalendarStats = rawCalendarStats,
        rawHeatmapStats = rawHeatmapStats,
        rawChartStats = rawChartStats,
        rawPrevChartStats = rawPrevChartStats,
        rawOverviewStats = rawOverviewStats ?? OverviewStats.empty();

  /// 未加载到数据时使用的空单日统计
  static final DailyStat _emptyDailyStat = DailyStat(
    date: DateTime(2000),
    wordsAdded: 0,
    typedWords: 0,
    durationSeconds: 0,
  );

  // ================= 筛选状态 =================

  /// 书籍筛选 UUID，空字符串表示"全部书籍"
  final String selectedBookUuid;

  /// 选中日期（用于今日数据卡片展示）
  final DateTime selectedDate;

  /// 日历当前查看的月份（指向该月第一天）
  final DateTime calendarMonth;

  /// 图表区间模式
  final ChartRangeMode chartRangeMode;

  /// 是否包含粘贴字数（仅影响统计界面的显示，不影响实际数据录入）
  final bool includePasteWords;

  /// 是否包含设定字数（同时决定设定编辑是否参与码字时长计时）
  final bool includeSettingWords;

  /// 是否按章节记录今日字数
  final bool chapterWordCountEnabled;

  /// 空闲判定阈值（秒）
  final int idleThresholdSeconds;

  /// 每日码字目标（字），0 表示不设目标
  final int dailyWordGoal;

  /// 是否已设定每日码字目标
  bool get hasDailyWordGoal => dailyWordGoal > 0;

  /// 热力图展示的年份（默认当前年，仅允许翻阅到当前年为止）
  final int heatmapYear;

  // ================= 加载的数据（原始） =================

  /// 选中日期的统计数据（原始，含粘贴字数）
  final DailyStat rawSelectedDateStat;

  /// 日历月份的每日统计（原始）
  final List<DailyStat> rawCalendarStats;

  /// 热力图整年每日统计（原始，已按天补齐空记录）
  final List<DailyStat> rawHeatmapStats;

  /// 图表数据（原始，字数与时长共用同一份数据）
  final List<DailyStat> rawChartStats;

  /// 上一周期图表数据（原始，与当前区间等长且紧邻其前，用于环比）
  final List<DailyStat> rawPrevChartStats;

  /// 数据总览（原始）
  final OverviewStats rawOverviewStats;

  /// 连续码字天数
  final int consecutiveDays;

  /// 是否正在加载
  final bool isLoading;

  // ================= 转换后的数据（供 UI 使用） =================

  /// 选中日期的统计数据（根据 [includePasteWords] 决定是否包含粘贴字数）
  DailyStat get selectedDateStat => _filterStat(rawSelectedDateStat);

  /// 日历月份的每日统计（根据 [includePasteWords] 决定是否包含粘贴字数）
  List<DailyStat> get calendarStats =>
      rawCalendarStats.map(_filterStat).toList();

  /// 热力图整年每日统计（根据 [includePasteWords] 决定是否包含粘贴字数）
  List<DailyStat> get heatmapStats =>
      rawHeatmapStats.map(_filterStat).toList();

  /// 字数图表数据（根据 [includePasteWords] 决定是否包含粘贴字数）
  List<DailyStat> get wordCountChartStats =>
      rawChartStats.map(_filterStat).toList();

  /// 时长图表数据（时长不受粘贴字数开关影响，直接返回原始数据）
  List<DailyStat> get durationChartStats => rawChartStats;

  /// 上一周期字数数据（与字数图同口径过滤粘贴字数）
  List<DailyStat> get previousPeriodWordStats =>
      rawPrevChartStats.map(_filterStat).toList();

  /// 上一周期字数合计（与当前区间口径一致）
  int get previousPeriodWords =>
      previousPeriodWordStats.fold(0, (sum, stat) => sum + stat.wordsAdded);

  /// 上一周期时长合计（秒）
  int get previousPeriodDurationSeconds =>
      rawPrevChartStats.fold(0, (sum, stat) => sum + stat.durationSeconds);

  /// 选中日期是否已达成每日目标
  bool get selectedDateGoalReached =>
      hasDailyWordGoal && selectedDateStat.wordsAdded >= dailyWordGoal;

  /// 日历当月达成每日目标的天数（未设目标时为 0）
  int get calendarGoalReachedDays {
    if (!hasDailyWordGoal) return 0;
    return calendarStats
        .where((stat) => stat.wordsAdded >= dailyWordGoal)
        .length;
  }

  /// 数据总览（根据 [includePasteWords] 决定是否包含粘贴字数）
  OverviewStats get overviewStats => _filterOverview(rawOverviewStats);

  /// 根据 [includePasteWords] 过滤单日统计数据
  ///
  /// 关闭粘贴字数时，将 [DailyStat.wordsAdded] 替换为 [DailyStat.typedWords]，
  /// 使 UI 层读取 wordsAdded 时得到的是不含粘贴的字数。
  DailyStat _filterStat(DailyStat stat) {
    if (includePasteWords) return stat;
    return DailyStat(
      date: stat.date,
      wordsAdded: stat.typedWords,
      typedWords: stat.typedWords,
      durationSeconds: stat.durationSeconds,
    );
  }

  /// 根据 [includePasteWords] 过滤总览数据
  ///
  /// 关闭粘贴字数时，将累计字数和单日最高字数替换为基于键盘输入的值。
  OverviewStats _filterOverview(OverviewStats stats) {
    if (includePasteWords) return stats;
    return OverviewStats(
      writingDays: stats.writingDays,
      totalBooks: stats.totalBooks,
      totalWordsAdded: stats.totalTypedWords,
      totalTypedWords: stats.totalTypedWords,
      maxDayWords: stats.maxDayTypedWords,
      maxDayTypedWords: stats.maxDayTypedWords,
      maxDayDuration: stats.maxDayDuration,
      longestStreakDays: stats.longestStreakDays,
      totalDurationSeconds: stats.totalDurationSeconds,
    );
  }

  WritingStatsState copyWith({
    String? selectedBookUuid,
    DateTime? selectedDate,
    DateTime? calendarMonth,
    ChartRangeMode? chartRangeMode,
    bool? includePasteWords,
    bool? includeSettingWords,
    bool? chapterWordCountEnabled,
    int? idleThresholdSeconds,
    int? dailyWordGoal,
    int? heatmapYear,
    DailyStat? rawSelectedDateStat,
    List<DailyStat>? rawCalendarStats,
    List<DailyStat>? rawHeatmapStats,
    List<DailyStat>? rawChartStats,
    List<DailyStat>? rawPrevChartStats,
    OverviewStats? rawOverviewStats,
    int? consecutiveDays,
    bool? isLoading,
  }) {
    return WritingStatsState(
      selectedBookUuid: selectedBookUuid ?? this.selectedBookUuid,
      selectedDate: selectedDate ?? this.selectedDate,
      calendarMonth: calendarMonth ?? this.calendarMonth,
      chartRangeMode: chartRangeMode ?? this.chartRangeMode,
      includePasteWords: includePasteWords ?? this.includePasteWords,
      includeSettingWords: includeSettingWords ?? this.includeSettingWords,
      chapterWordCountEnabled:
          chapterWordCountEnabled ?? this.chapterWordCountEnabled,
      idleThresholdSeconds:
          idleThresholdSeconds ?? this.idleThresholdSeconds,
      dailyWordGoal: dailyWordGoal ?? this.dailyWordGoal,
      heatmapYear: heatmapYear ?? this.heatmapYear,
      rawSelectedDateStat: rawSelectedDateStat ?? this.rawSelectedDateStat,
      rawCalendarStats: rawCalendarStats ?? this.rawCalendarStats,
      rawHeatmapStats: rawHeatmapStats ?? this.rawHeatmapStats,
      rawChartStats: rawChartStats ?? this.rawChartStats,
      rawPrevChartStats: rawPrevChartStats ?? this.rawPrevChartStats,
      rawOverviewStats: rawOverviewStats ?? this.rawOverviewStats,
      consecutiveDays: consecutiveDays ?? this.consecutiveDays,
      isLoading: isLoading ?? this.isLoading,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WritingStatsState &&
          other.selectedBookUuid == selectedBookUuid &&
          other.selectedDate == selectedDate &&
          other.calendarMonth == calendarMonth &&
          other.chartRangeMode == chartRangeMode &&
          other.includePasteWords == includePasteWords &&
          other.includeSettingWords == includeSettingWords &&
          other.chapterWordCountEnabled == chapterWordCountEnabled &&
          other.idleThresholdSeconds == idleThresholdSeconds &&
          other.dailyWordGoal == dailyWordGoal &&
          other.heatmapYear == heatmapYear &&
          other.rawSelectedDateStat == rawSelectedDateStat &&
          listEquals(other.rawCalendarStats, rawCalendarStats) &&
          listEquals(other.rawHeatmapStats, rawHeatmapStats) &&
          listEquals(other.rawChartStats, rawChartStats) &&
          listEquals(other.rawPrevChartStats, rawPrevChartStats) &&
          other.rawOverviewStats == rawOverviewStats &&
          other.consecutiveDays == consecutiveDays &&
          other.isLoading == isLoading;

  @override
  int get hashCode => Object.hash(
        selectedBookUuid,
        selectedDate,
        calendarMonth,
        chartRangeMode,
        includePasteWords,
        includeSettingWords,
        chapterWordCountEnabled,
        idleThresholdSeconds,
        dailyWordGoal,
        heatmapYear,
        rawSelectedDateStat,
        Object.hashAll(rawCalendarStats),
        Object.hashAll(rawHeatmapStats),
        Object.hashAll(rawChartStats),
        Object.hashAll(rawPrevChartStats),
        rawOverviewStats,
        consecutiveDays,
        isLoading,
      );
}

/// 码字统计状态容器
final writingStatsProvider =
    NotifierProvider<WritingStatsController, WritingStatsState>(
  WritingStatsController.new,
);

/// 码字统计状态管理
///
/// 管理统计页面的筛选条件与加载的数据：
/// - 书籍筛选（全部或指定书籍）
/// - 日历查看月份
/// - 选中日期（用于"今日数据"卡片，可通过点击日历切换）
/// - 图表区间模式（本周/本月）
/// - 是否包含粘贴字数（仅影响统计界面的显示，不影响实际数据录入）
/// - 是否包含设定字数（决定设定编辑的字数与时长是否计入统计）
/// - 空闲判定阈值（秒）
class WritingStatsController extends Notifier<WritingStatsState> {
  @override
  WritingStatsState build() {
    final DateTime today = _normalizeDate(DateTime.now());
    final settings = SettingsService.instance;
    return WritingStatsState(
      selectedDate: today,
      calendarMonth: DateTime(today.year, today.month),
      includePasteWords: settings.statsIncludePasteWords,
      includeSettingWords: settings.statsIncludeSettingWords,
      chapterWordCountEnabled: settings.statsChapterWordCountEnabled,
      idleThresholdSeconds: settings.statsIdleThresholdSeconds,
      dailyWordGoal: settings.statsDailyWordGoal,
      heatmapYear: today.year,
    );
  }

  // ================= 状态变更方法 =================

  /// 设置书籍筛选
  Future<void> setSelectedBook(String bookUuid) async {
    if (state.selectedBookUuid == bookUuid) return;
    state = state.copyWith(selectedBookUuid: bookUuid);
    await _loadAll();
  }

  /// 设置选中日期（点击日历日期时调用）
  Future<void> setSelectedDate(DateTime date) async {
    final normalized = _normalizeDate(date);
    if (state.selectedDate == normalized) return;
    // 从热力图点选跨月日期时，日历需要跟着翻到该月，
    // 否则"选中日期"与日历展示月份脱节，用户还得手动翻月核对
    final bool monthChanged = state.calendarMonth.year != normalized.year ||
        state.calendarMonth.month != normalized.month;
    state = state.copyWith(
      selectedDate: normalized,
      calendarMonth:
          monthChanged ? DateTime(normalized.year, normalized.month) : null,
    );
    await Future.wait([
      _loadSelectedDateStat(),
      if (monthChanged) _loadCalendarStats(),
    ]);
  }

  /// 回到今天：选中日期与日历月份同时复位
  ///
  /// 日历翻到历史月份后，仅设置选中日期不会切回当前月，
  /// 因此这里统一复位两个状态，并按需重新加载对应数据。
  Future<void> backToToday() async {
    final today = _normalizeDate(DateTime.now());
    final bool monthChanged = state.calendarMonth.year != today.year ||
        state.calendarMonth.month != today.month;
    final bool dateChanged = state.selectedDate != today;
    if (!monthChanged && !dateChanged) return;

    state = state.copyWith(
      selectedDate: today,
      calendarMonth: DateTime(today.year, today.month),
    );

    await Future.wait([
      if (dateChanged) _loadSelectedDateStat(),
      if (monthChanged) _loadCalendarStats(),
    ]);
  }

  /// 切换日历月份（-1 上月，1 下月）
  Future<void> changeCalendarMonth(int delta) async {
    final DateTime nextMonth = DateTime(
      state.calendarMonth.year,
      state.calendarMonth.month + delta,
    );
    // 日历跨年翻动时热力图同步年份：两张图指向不同年份会让人无法对照
    final bool yearChanged = nextMonth.year != state.heatmapYear;
    state = state.copyWith(
      calendarMonth: nextMonth,
      heatmapYear: yearChanged ? nextMonth.year : null,
    );
    await Future.wait([
      _loadCalendarStats(),
      if (yearChanged && nextMonth.year <= DateTime.now().year)
        _loadHeatmapStats(),
    ]);
  }

  /// 跳到指定月份（点击热力图月份标签时调用）
  ///
  /// 目标月份可能在未来（今年尚未到来的月份），此时日历无数据可展示，
  /// 直接忽略，避免日历翻到一片空白的月份。
  Future<void> setCalendarMonth(DateTime month) async {
    final DateTime target = DateTime(month.year, month.month);
    final DateTime today = _normalizeDate(DateTime.now());
    if (target.isAfter(DateTime(today.year, today.month))) return;
    if (state.calendarMonth == target) return;
    state = state.copyWith(calendarMonth: target);
    await _loadCalendarStats();
  }

  /// 切换热力图年份（-1 上一年，1 下一年）
  ///
  /// 不允许翻到未来年份：未来没有码字记录，翻过去只会得到整片空白。
  Future<void> changeHeatmapYear(int delta) async {
    final int nextYear = state.heatmapYear + delta;
    final int currentYear = DateTime.now().year;
    if (nextYear > currentYear || nextYear < 2000) return;
    if (nextYear == state.heatmapYear) return;
    state = state.copyWith(heatmapYear: nextYear);
    await _loadHeatmapStats();
  }

  /// 热力图回到今年
  Future<void> backToThisYear() async {
    final int currentYear = DateTime.now().year;
    if (state.heatmapYear == currentYear) return;
    state = state.copyWith(heatmapYear: currentYear);
    await _loadHeatmapStats();
  }

  /// 设置图表区间模式
  Future<void> setChartRangeMode(ChartRangeMode mode) async {
    if (state.chartRangeMode == mode) return;
    state = state.copyWith(chartRangeMode: mode);
    await _loadChartStats();
  }

  /// 切换是否包含粘贴字数（仅影响统计界面的显示）
  void toggleIncludePasteWords() {
    final bool next = !state.includePasteWords;
    state = state.copyWith(includePasteWords: next);
    SettingsService.instance.updateStatsIncludePasteWords(next);
  }

  /// 设置是否包含设定字数
  ///
  /// 开启后设定项的编辑字数计入码字统计，设定编辑也参与码字时长计时；
  /// 关闭后两者均不计入
  void setIncludeSettingWords(bool include) {
    if (state.includeSettingWords == include) return;
    state = state.copyWith(includeSettingWords: include);
    SettingsService.instance.updateStatsIncludeSettingWords(include);
  }

  /// 设置是否按章节记录今日字数
  ///
  /// 开启后编辑器会把每个章节的当日净增字数写入今日章节字数清单，
  /// 关闭后不再记录，已有数据保留到当天结束
  void setChapterWordCountEnabled(bool enabled) {
    if (state.chapterWordCountEnabled == enabled) return;
    state = state.copyWith(chapterWordCountEnabled: enabled);
    SettingsService.instance.updateStatsChapterWordCountEnabled(enabled);
    if (enabled) {
      ref.read(chapterWordCountProvider.notifier).ensureLoaded(forceNotify: true);
    }
  }

  /// 设置空闲判定阈值（秒）
  void setIdleThresholdSeconds(int seconds) {
    if (seconds <= 0 || state.idleThresholdSeconds == seconds) return;
    state = state.copyWith(idleThresholdSeconds: seconds);
    SettingsService.instance.updateStatsIdleThresholdSeconds(seconds);
  }

  /// 设置每日码字目标（字）
  ///
  /// 传 0 表示取消目标；负数按 0 处理，避免出现无意义的负目标
  void setDailyWordGoal(int goal) {
    final int next = goal < 0 ? 0 : goal;
    if (state.dailyWordGoal == next) return;
    state = state.copyWith(dailyWordGoal: next);
    SettingsService.instance.updateStatsDailyWordGoal(next);
  }

  /// 刷新全部数据
  Future<void> refresh() async {
    await _loadAll();
  }

  // ================= 数据加载方法 =================

  /// 加载所有统计数据
  Future<void> _loadAll() async {
    state = state.copyWith(isLoading: true);

    try {
      await Future.wait([
        _loadSelectedDateStat(),
        _loadCalendarStats(),
        _loadHeatmapStats(),
        _loadChartStats(),
        _loadOverview(),
        _loadConsecutiveDays(),
      ]);
    } catch (error) {
      // 统计查询失败不应打断页面：记录后保留上一轮数据，由 finally 复位加载态
      debugPrint('加载码字统计失败: $error');
    } finally {
      // 任一子查询抛错也必须复位：否则刷新按钮会永久停在禁用+转圈状态，
      // 后续切回本页、下拉刷新、点刷新都再也触发不了加载。
      state = state.copyWith(isLoading: false);
    }
  }

  /// 加载选中日期的统计
  Future<void> _loadSelectedDateStat() async {
    final stat = await WritingStatsService.instance.getDailyStat(
      state.selectedBookUuid,
      state.selectedDate,
    );
    state = state.copyWith(rawSelectedDateStat: stat);
  }

  /// 加载日历月份的每日统计
  Future<void> _loadCalendarStats() async {
    final stats = await WritingStatsService.instance.getMonthlyDailyStats(
      state.selectedBookUuid,
      state.calendarMonth.year,
      state.calendarMonth.month,
    );
    state = state.copyWith(rawCalendarStats: stats);
  }

  /// 加载热力图整年每日统计
  ///
  /// 一次取满整年（365/366 条），服务层会按天补齐空记录，
  /// 热力图可直接按下标取格子，无需再做日期对齐。
  Future<void> _loadHeatmapStats() async {
    final int year = state.heatmapYear;
    final stats = await WritingStatsService.instance.getDailyStatsForRange(
      state.selectedBookUuid,
      DateTime(year, 1, 1),
      DateTime(year, 12, 31),
    );
    state = state.copyWith(rawHeatmapStats: stats);
  }

  /// 加载图表数据（本周 / 本月 / 近 30 天）及用于环比的上一周期数据
  Future<void> _loadChartStats() async {
    final now = DateTime.now();
    DateTime start;
    final DateTime end = now;

    switch (state.chartRangeMode) {
      case ChartRangeMode.week:
        // 本周：从周一到今天
        // 用日历构造而非 subtract(Duration)：夏令时切换周会让减固定时长落到前一天
        final weekday = now.weekday; // 周一为 1
        start = DateTime(now.year, now.month, now.day - (weekday - 1));
        break;
      case ChartRangeMode.month:
        // 本月：从月初到今天
        start = DateTime(now.year, now.month);
        break;
      case ChartRangeMode.last30Days:
        // 近 30 天：含今天在内向前 30 天，月初时也能看出趋势
        start = DateTime(now.year, now.month, now.day - 29);
        break;
    }

    // 环比取与本期等长、紧邻其前的区间：本周对上周同段、本月对上月同段，
    // 避免拿「本月至今」去比「上月整月」这种口径不一致的对比
    final int spanDays = _dayDiff(end, start) + 1;
    final DateTime prevEnd = _addDays(start, -1);
    final DateTime prevStart = _addDays(prevEnd, -(spanDays - 1));

    final List<List<DailyStat>> results = await Future.wait([
      WritingStatsService.instance.getDailyStatsForRange(
        state.selectedBookUuid,
        start,
        end,
      ),
      WritingStatsService.instance.getDailyStatsForRange(
        state.selectedBookUuid,
        prevStart,
        prevEnd,
      ),
    ]);
    state = state.copyWith(
      rawChartStats: results[0],
      rawPrevChartStats: results[1],
    );
  }

  /// 加载数据总览
  Future<void> _loadOverview() async {
    final stats = await WritingStatsService.instance.getOverviewStats(
      state.selectedBookUuid,
    );
    state = state.copyWith(rawOverviewStats: stats);
  }

  /// 加载连续码字天数
  Future<void> _loadConsecutiveDays() async {
    final days = await WritingStatsService.instance.getConsecutiveWritingDays(
      state.selectedBookUuid,
    );
    state = state.copyWith(consecutiveDays: days);
  }

  // ================= 工具方法 =================

  /// 将日期归一化为当天零点
  DateTime _normalizeDate(DateTime date) =>
      DateTime(date.year, date.month, date.day);

  /// 日期加减天数（用日历构造，跨月与跨年由 DateTime 自动归一化）
  DateTime _addDays(DateTime date, int days) =>
      DateTime(date.year, date.month, date.day + days);

  /// 两个日期相差的天数
  ///
  /// 统一换算到 UTC 再相减：直接用本地时间差，夏令时切换日会得到 23/25 小时，
  /// inDays 截断后少算一天，环比区间就会错位
  int _dayDiff(DateTime later, DateTime earlier) {
    final utcLater = DateTime.utc(later.year, later.month, later.day);
    final utcEarlier = DateTime.utc(earlier.year, earlier.month, earlier.day);
    return utcLater.difference(utcEarlier).inDays;
  }
}