import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/bookshelf_controller.dart';
import 'package:yunmeng/core/providers/riverpod/chapter_word_count_controller.dart';
import 'package:yunmeng/core/providers/riverpod/home_state_controller.dart';
import 'package:yunmeng/core/providers/riverpod/writing_stats_controller.dart';
import 'package:yunmeng/core/services/writing_stats_service.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/core/utils/word_count_utils.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';
import 'stats_range_providers.dart';
import 'widgets/widgets.dart';

/// 字数统计页面
///
/// 展示今日概览、码字日历、字数趋势、速度与时长、作品字数排行与分布。
/// 顶部提供书籍筛选（全部或指定书籍），所有区块联动该筛选。
class StatsPage extends ConsumerStatefulWidget {
  const StatsPage({super.key});

  @override
  ConsumerState<StatsPage> createState() => _StatsPageState();
}

class _StatsPageState extends ConsumerState<StatsPage>
    with WidgetsBindingObserver {
  /// 日历区域的展示方式：0 = 日历，1 = 热力图
  ///
  /// 两者都是"按天看码字强弱"的视图，合并到同一张卡片里切换，
  /// 避免同屏出现两张时间维度重复的大卡片。
  int _dayViewIndex = 0;

  /// 今日概览的统计区间：0 = 今日，1 = 本周，2 = 本月，3 = 今年
  int _overviewIndex = 0;

  /// 字数趋势的视图：0 = 码字，1 = 变化，2 = 总字数
  int _trendIndex = 0;

  /// 字数趋势的时间窗口：0 = 近 7 天，1 = 近 30 天
  int _trendRangeIndex = 0;

  /// 速度与时长的视图：0 = 速度，1 = 时长
  int _speedIndex = 0;

  /// 速度与时长的时间窗口：0 = 近 7 天，1 = 近 30 天
  int _speedRangeIndex = 0;

  /// 作品字数的视图：0 = 排行，1 = 分布
  int _rankIndex = 0;

  /// 今日概览的区间文案与对应窗口标识
  static const List<String> _overviewLabels = ['今日', '本周', '本月', '今年'];
  static const List<String> _overviewWindows = [
    'today',
    'week',
    'month',
    'year',
  ];

  /// 趋势与速度卡片共用的近期窗口
  static const List<String> _recentLabels = ['近 7 天', '近 30 天'];
  static const List<String> _recentWindows = ['last7', 'last30'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 页面初始化后加载数据
    WidgetsBinding.instance.addPostFrameCallback((_) => _refreshIfActive());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 从后台回到前台时数据可能已被其他写入更新，重新拉取一次
    if (state == AppLifecycleState.resumed) {
      _refreshIfActive();
    }
  }

  /// 仅在字数统计页为当前选中页时刷新，避免其它页面切换引发无谓查询
  void _refreshIfActive() {
    if (!mounted) return;
    if (ref.read(homeStateProvider).selectedIndex !=
        HomePageEnum.stats.pageIndex) {
      return;
    }
    ref.read(writingStatsProvider.notifier).refresh();
    // 区间查询与作品排行走独立的异步数据源，一并失效避免展示旧值
    ref.invalidate(statsRangeProvider);
    ref.invalidate(bookWordRankProvider);
    // 今日章节字数由独立服务缓存，同步强制重载避免展示旧数据
    ref.read(chapterWordCountProvider.notifier).ensureLoaded(forceNotify: true);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 首页以页面栈保留各页状态，切回本页不会重新触发 initState，
    // 因此监听导航索引变化，切到字数统计时主动拉取一次最新数据
    ref.listen(
      homeStateProvider.select((state) => state.selectedIndex),
      (previous, next) {
        if (next == HomePageEnum.stats.pageIndex && previous != next) {
          _refreshIfActive();
        }
      },
    );

    final stats = ref.watch(writingStatsProvider);
    final bookshelf = ref.watch(bookshelfProvider);

    // 窄屏使用单列纵向排布
    return _buildMobileLayout(context, stats, bookshelf);
  }

  /// 移动端布局：单列纵向排布，各区块独占整行避免横向挤压
  Widget _buildMobileLayout(
    BuildContext context,
    WritingStatsState stats,
    BookshelfState bookshelf,
  ) {
    final colorScheme = Theme.of(context).colorScheme;

    // 趋势与速度卡片的按天数据（按窗口缓存，切换标签不重复查询）
    final trendRange = ref.watch(
      statsRangeProvider(
        StatsRangeRequest(
          bookUuid: stats.selectedBookUuid,
          window: _recentWindows[_trendRangeIndex],
        ),
      ),
    );
    final speedRange = ref.watch(
      statsRangeProvider(
        StatsRangeRequest(
          bookUuid: stats.selectedBookUuid,
          window: _recentWindows[_speedRangeIndex],
        ),
      ),
    );
    // 今日概览选「今日」时直接用已加载的当日记录，不必再查一次区间
    final overviewRange = _overviewIndex == 0
        ? null
        : ref.watch(
            statsRangeProvider(
              StatsRangeRequest(
                bookUuid: stats.selectedBookUuid,
                window: _overviewWindows[_overviewIndex],
              ),
            ),
          );
    final rankAsync = ref.watch(bookWordRankProvider);

    final List<DailyStat> trendStats =
        trendRange.asData?.value ?? const <DailyStat>[];
    final List<DailyStat> speedStats =
        speedRange.asData?.value ?? const <DailyStat>[];
    final List<DailyStat>? overviewStats = overviewRange?.asData?.value;
    final List<BookWordEntry> rankEntries =
        rankAsync.asData?.value ?? const <BookWordEntry>[];

    return RefreshIndicator(
      onRefresh: () async {
        await ref.read(writingStatsProvider.notifier).refresh();
        ref.invalidate(statsRangeProvider);
        ref.invalidate(bookWordRankProvider);
        // 章节字数由独立服务缓存，下拉刷新时同步重载
        await ref.read(chapterWordCountProvider.notifier).ensureLoaded(forceNotify: true);
      },
      child: ListView(
        // 内容不足一屏时也允许下拉，保证刷新手势始终可用
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          // 顶部标题栏：标题居左，统计设置图标靠右
        Row(
          children: [
            // 统计页作为子页面从书架右上角进入，标题左侧提供返回入口
            IconButton(
              icon: const Icon(Icons.arrow_back_rounded),
              tooltip: '返回书架',
              iconSize: 20,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              onPressed: () =>
                  ref.read(homeStateProvider.notifier).backToRootPage(),
            ),
            const SizedBox(width: 4),
            Text('字数统计', style: context.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
            const Spacer(),
            _buildStatsSettingsButton(
              context,
              iconSize: 20,
              offset: const Offset(0, -1),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // 书籍筛选下拉框（占满剩余宽度）+ 刷新按钮
        Row(
          children: [
            Expanded(
              child: CustomDropdown(
                width: double.infinity,
                value: stats.selectedBookUuid,
                items: _buildBookItems(bookshelf),
                onChanged: (value) => ref.read(writingStatsProvider.notifier).setSelectedBook(value),
              ),
            ),
            const SizedBox(width: 8),
            _buildRefreshButton(context, stats),
          ],
        ),
        const SizedBox(height: 16),

        // 今日概览：四指标 + 今日/本周/本月/今年 切换
        TodayOverviewCard(
          title: _overviewTitle(stats),
          metrics: _buildOverviewMetrics(stats, overviewStats),
          rangeLabels: _overviewLabels,
          rangeIndex: _overviewIndex,
          onRangeChanged: (index) => setState(() => _overviewIndex = index),
          tooltip: '码字字数含粘贴与设定字数，速度只按键盘字数计算',
        ),
        // 今日章节字数（仅开关开启时展示）
        if (stats.chapterWordCountEnabled) ...[
          const SizedBox(height: 12),
          const TodayChapterWordCountCard(),
        ],
        const SizedBox(height: 12),

        // 码字日历 / 热力图：同一张卡片，标题右侧分段切换
        _buildDayViewCard(stats),
        const SizedBox(height: 12),

        // 字数趋势：码字/变化/总字数 三档 + 近 7 天/近 30 天 切换
        WordTrendCard(
          stats: trendStats,
          tabLabels: const ['码字', '变化', '总字数'],
          tabIndex: _trendIndex,
          onTabChanged: (index) => setState(() => _trendIndex = index),
          rangeLabels: _recentLabels,
          rangeIndex: _trendRangeIndex,
          onRangeChanged: (index) => setState(() => _trendRangeIndex = index),
          tooltip: '码字为当天净增字数，变化为较前一天多写或少写的字数',
        ),
        const SizedBox(height: 12),

        // 速度与时长：速度/时长 两档，共用同一份按天统计
        SpeedDurationCard(
          stats: speedStats,
          tabLabels: const ['速度', '时长'],
          tabIndex: _speedIndex,
          onTabChanged: (index) => setState(() => _speedIndex = index),
          rangeLabels: _recentLabels,
          rangeIndex: _speedRangeIndex,
          onRangeChanged: (index) => setState(() => _speedRangeIndex = index),
          tooltip: '速度按每小时键盘字数计算，粘贴字数不计入',
        ),
        const SizedBox(height: 12),

        // 作品字数排行 / 分布：排行看横向条形，分布看占比环形图
        BookRankCard(
          entries: rankEntries,
          tabLabels: const ['排行', '分布'],
          tabIndex: _rankIndex,
          onTabChanged: (index) => setState(() => _rankIndex = index),
          tooltip: '按各书累计码字字数统计，不含章节设定字数',
        ),
        ],
      ),
    );
  }

  /// 概览卡片标题：非「今日」区间用区间名；选「今日」但选中日期不是今天时
  /// 按实际选中日期命名，避免标题与数据口径不一致。
  String _overviewTitle(WritingStatsState stats) {
    if (_overviewIndex != 0) {
      return '${_overviewLabels[_overviewIndex]}概览';
    }
    final DateTime now = DateTime.now();
    final DateTime selected = stats.selectedDate;
    final bool isToday = selected.year == now.year &&
        selected.month == now.month &&
        selected.day == now.day;
    return isToday ? '今日概览' : '${selected.month}月${selected.day}日概览';
  }

  /// 今日概览的四个指标
  ///
  /// 选「今日」时直接用控制器已加载的当日记录；选其它区间时累加区间内每日记录，
  /// 数据尚未返回时先给 0，避免卡片高度在加载前后跳动。
  List<OverviewMetric> _buildOverviewMetrics(
    WritingStatsState stats,
    List<DailyStat>? rangeStats,
  ) {
    var wordsAdded = 0;
    var typedWords = 0;
    var durationSeconds = 0;
    if (_overviewIndex == 0) {
      final stat = stats.selectedDateStat;
      wordsAdded = stat.wordsAdded;
      typedWords = stat.typedWords;
      durationSeconds = stat.durationSeconds;
    } else if (rangeStats != null) {
      for (final stat in rangeStats) {
        wordsAdded += stat.wordsAdded;
        typedWords += stat.typedWords;
        durationSeconds += stat.durationSeconds;
      }
    }
    return [
      OverviewMetric(
        label: '码字字数',
        value: WordCountUtils.formatWordCountShort(wordsAdded, wanThreshold: 100000),
      ),
      OverviewMetric(label: '码字时长', value: _formatDurationText(durationSeconds)),
      OverviewMetric(label: '码字速度', value: _formatSpeedText(typedWords, durationSeconds)),
      OverviewMetric(label: '连续码字', value: '${stats.consecutiveDays} 天'),
    ];
  }

  /// 速度文案：没记时长时不写 0 字/时，避免和"写了但很慢"混为一谈
  String _formatSpeedText(int typedWords, int durationSeconds) {
    if (durationSeconds <= 0) return '—';
    return '${(typedWords * 3600 / durationSeconds).round()} 字/时';
  }

  /// 构建字数统计设置入口
  ///
  /// 点击打开设置弹窗，集中管理粘贴字数、设定字数与空闲判定时间。
  /// [iconSize] 控制图标大小，[offset] 用于微调图标的视觉位置
  Widget _buildStatsSettingsButton(
    BuildContext context, {
    double iconSize = 16,
    Offset offset = const Offset(0, 1),
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return Transform.translate(
      offset: offset,
      child: CursorTooltipTarget(
        showTooltip: true,
        tooltipContent: Text('统计设置', style: context.bodySmall),
        child: IconButton(
          icon: const Icon(Icons.settings_rounded),
          iconSize: iconSize,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          color: colorScheme.onSurfaceVariant,
          onPressed: () => showWritingStatsSettingsDialog(
            context: context,
          ),
        ),
      ),
    );
  }

  /// 构建刷新按钮
  Widget _buildRefreshButton(BuildContext context, WritingStatsState stats) {
    final colorScheme = Theme.of(context).colorScheme;
    // 刷新中禁用按钮并切换为进度指示，避免连续点击触发重复查询
    final bool isLoading = stats.isLoading;
    return CursorTooltipTarget(
      showTooltip: true,
      tooltipContent: Text(isLoading ? '刷新中' : '刷新', style: context.bodySmall),
      child: IconButton(
        icon: isLoading
            ? SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(colorScheme.primary),
                ),
              )
            : const Icon(Icons.refresh_rounded),
        onPressed: isLoading ? null : () => ref.read(writingStatsProvider.notifier).refresh(),
      ),
    );
  }

  /// 构建日历 / 热力图卡片
  ///
  /// 日历看单月明细（带号数与达标勾），热力图看近一年的连续节奏，
  /// 两者共用选中日期，切换时今日概览跟随同一个日期。
  Widget _buildDayViewCard(WritingStatsState stats) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  '码字日历',
                  style: context.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const Spacer(),
                SizedBox(
                  width: 156,
                  child: SegmentedControl(
                    labels: const ['日历', '热力图'],
                    selectedIndex: _dayViewIndex,
                    onChanged: (index) => setState(() => _dayViewIndex = index),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (_dayViewIndex == 0)
              WritingCalendar(
                embedded: true,
                month: stats.calendarMonth,
                calendarStats: stats.calendarStats,
                selectedDate: stats.selectedDate,
                onDateSelected: (date) =>
                    ref.read(writingStatsProvider.notifier).setSelectedDate(date),
                onPreviousMonth: () =>
                    ref.read(writingStatsProvider.notifier).changeCalendarMonth(-1),
                onNextMonth: () =>
                    ref.read(writingStatsProvider.notifier).changeCalendarMonth(1),
                onBackToToday: () =>
                    ref.read(writingStatsProvider.notifier).backToToday(),
                dailyWordGoal: stats.dailyWordGoal,
              )
            else
              WritingHeatmap(
                embedded: true,
                stats: stats.heatmapStats,
                selectedDate: stats.selectedDate,
                dailyWordGoal: stats.dailyWordGoal,
                onDateSelected: (date) =>
                    ref.read(writingStatsProvider.notifier).setSelectedDate(date),
              ),
          ],
        ),
      ),
    );
  }

  /// 构建书籍筛选选项列表（含"全部书籍"）
  List<DropdownItem> _buildBookItems(BookshelfState bookshelf) {
    final items = <DropdownItem>[const DropdownItem(displayText: '全部书籍', value: '')];
    for (final book in bookshelf.books) {
      items.add(DropdownItem(displayText: book.title, value: book.uuid));
    }
    return items;
  }

  /// 汇总用时长文案（秒 -> "X 时 Y 分" / "Y 分" / "不足 1 分"）
  String _formatDurationText(int seconds) {
    if (seconds <= 0) return '0 分';
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    if (hours > 0) return '$hours 时 $minutes 分';
    if (minutes == 0) return '不足 1 分';
    return '$minutes 分';
  }
}