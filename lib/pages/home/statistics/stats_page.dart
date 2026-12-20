import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/bookshelf_controller.dart';
import 'package:yunmeng/core/providers/riverpod/chapter_word_count_controller.dart';
import 'package:yunmeng/core/providers/riverpod/home_state_controller.dart';
import 'package:yunmeng/core/providers/riverpod/writing_stats_controller.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/core/utils/word_count_utils.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';
import 'widgets/widgets.dart';

/// 码字统计页面
///
/// 展示码字日历、今日数据、创作字数/时长折线图、数据总览。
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

  /// 仅在码字统计页为当前选中页时刷新，避免其它页面切换引发无谓查询
  void _refreshIfActive() {
    if (!mounted) return;
    if (ref.read(homeStateProvider).selectedIndex !=
        HomePageEnum.stats.pageIndex) {
      return;
    }
    ref.read(writingStatsProvider.notifier).refresh();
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
    // 因此监听导航索引变化，切到码字统计时主动拉取一次最新数据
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

    return RefreshIndicator(
      onRefresh: () async {
        await ref.read(writingStatsProvider.notifier).refresh();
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
            Text('码字统计', style: context.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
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

        // 今日数据卡片
        TodayStatsCard(
          stat: stats.selectedDateStat,
          consecutiveDays: stats.consecutiveDays,
          includePasteWords: stats.includePasteWords,
          dailyWordGoal: stats.dailyWordGoal,
        ),
        // 今日章节字数（仅开关开启时展示）
        if (stats.chapterWordCountEnabled) ...[
          const SizedBox(height: 12),
          const TodayChapterWordCountCard(),
        ],
        const SizedBox(height: 12),

        // 码字日历 / 热力图：同一张卡片，标题右侧分段切换
        _buildDayViewCard(stats),
        const SizedBox(height: 20),

        // 本周/本月切换
        Row(
          children: [
            Text('创作趋势', style: context.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
            const Spacer(),
            SizedBox(width: 200, child: _buildRangeSelector(stats)),
          ],
        ),
        const SizedBox(height: 12),

        // 字数统计图表 / 时长统计图表（纵向堆叠，保证图表绘图区宽度）
        _buildWordCountChart(context, stats, colorScheme),
        const SizedBox(height: 12),
        _buildDurationChart(context, stats, colorScheme),
        const SizedBox(height: 16),

        // 数据总览
          OverviewCard(stats: stats.overviewStats),
        ],
      ),
    );
  }

  /// 构建码字统计设置入口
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
  /// 两者共用选中日期，切换时今日数据卡片跟随同一个日期。
  Widget _buildDayViewCard(WritingStatsState stats) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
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
            const SizedBox(height: 8),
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

  /// 构建本周/本月切换控件
  Widget _buildRangeSelector(WritingStatsState stats) {
    final int selectedIndex = switch (stats.chartRangeMode) {
      ChartRangeMode.week => 0,
      ChartRangeMode.month => 1,
      ChartRangeMode.last30Days => 2,
    };
    return SegmentedControl(
      labels: const ['本周', '本月', '30 天'],
      selectedIndex: selectedIndex,
      onChanged: (index) => ref
          .read(writingStatsProvider.notifier)
          .setChartRangeMode(switch (index) {
            0 => ChartRangeMode.week,
            1 => ChartRangeMode.month,
            _ => ChartRangeMode.last30Days,
          }),
    );
  }

  /// 构建创作字数统计图表
  Widget _buildWordCountChart(
    BuildContext context,
    WritingStatsState stats,
    ColorScheme colorScheme,
  ) {
    return StatsChartCard(
      title: '创作字数统计',
      icon: Icons.show_chart_rounded,
      points: _toWordCountPoints(stats.wordCountChartStats),
      summaryText: _buildWordSummary(stats),
      lineColor: colorScheme.primary,
      valueLabel: '字数',
      valueFormatter: _formatWordCountAxis,
      tooltipValueFormatter: (v) => WordCountUtils.formatWordCountShort(v, wanThreshold: 100000),
      // 设定每日目标后，在字数图上画出达标线，直观看出哪几天没写到
      referenceValue: stats.hasDailyWordGoal ? stats.dailyWordGoal : null,
      referenceLabel: '目标',
    );
  }

  /// 构建创作时长统计图表
  Widget _buildDurationChart(
    BuildContext context,
    WritingStatsState stats,
    ColorScheme colorScheme,
  ) {
    return StatsChartCard(
      title: '创作时长统计',
      icon: Icons.timeline_rounded,
      points: _toDurationPoints(stats.durationChartStats),
      summaryText: _buildDurationSummary(stats),
      lineColor: colorScheme.tertiary,
      valueLabel: '时长',
      valueFormatter: _formatDurationAxis,
      // 字数图已区分轴与提示：时长图若不区分，短时长在提示框里会落到「0m」
      tooltipValueFormatter: _formatDurationTooltip,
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

  /// 将每日统计转为字数折线图数据点
  List<ChartPoint> _toWordCountPoints(List stats) {
    return stats.map((stat) {
      return ChartPoint(label: '${stat.date.month}/${stat.date.day}', value: stat.wordsAdded);
    }).toList();
  }

  /// 将每日统计转为时长折线图数据点
  List<ChartPoint> _toDurationPoints(List stats) {
    return stats.map((stat) {
      return ChartPoint(label: '${stat.date.month}/${stat.date.day}', value: stat.durationSeconds);
    }).toList();
  }

  /// 区间字数汇总：产量一行、质量与对比一行
  ///
  /// 折线只能看出形状，把结论直接写出来，避免每次都要靠肉眼估算；
  /// 分成两行是因为单行塞下合计/日均/最高/有效/达标/环比后，窄屏会折成三行，
  /// 环比数字混在数字堆里也很难一眼看出涨跌
  String _buildWordSummary(WritingStatsState state) {
    final stats = state.wordCountChartStats;
    if (stats.isEmpty) return '';
    final int dailyWordGoal = state.dailyWordGoal;
    var total = 0;
    var peak = 0;
    var activeDays = 0;
    var goalReachedDays = 0;
    for (final stat in stats) {
      total += stat.wordsAdded;
      if (stat.wordsAdded > 0) activeDays++;
      if (stat.wordsAdded > peak) peak = stat.wordsAdded;
      if (dailyWordGoal > 0 && stat.wordsAdded >= dailyWordGoal) goalReachedDays++;
    }
    // 图表自身有空态提示，这里再写一遍会重复
    if (total == 0) return '';
    final average = total ~/ stats.length;
    final goalText = dailyWordGoal > 0 ? ' · 达标 $goalReachedDays 天' : '';
    final changeText = _buildChangeSuffix(total, state.previousPeriodWords);
    return '合计 ${WordCountUtils.formatWordCountShort(total, wanThreshold: 100000)} 字'
        ' · 日均 ${WordCountUtils.formatWordCountShort(average, wanThreshold: 100000)} 字'
        '\n最高 ${WordCountUtils.formatWordCountShort(peak, wanThreshold: 100000)} 字'
        ' · 有效 $activeDays 天$goalText$changeText';
  }

  /// 区间时长汇总：合计与日均一行，最长单日与环比一行
  String _buildDurationSummary(WritingStatsState state) {
    final stats = state.durationChartStats;
    if (stats.isEmpty) return '';
    var total = 0;
    var peak = 0;
    for (final stat in stats) {
      total += stat.durationSeconds;
      if (stat.durationSeconds > peak) peak = stat.durationSeconds;
    }
    // 图表自身有空态提示，这里再写一遍会重复
    if (total == 0) return '';
    final average = total ~/ stats.length;
    final changeText =
        _buildChangeSuffix(total, state.previousPeriodDurationSeconds);
    return '合计 ${_formatDurationText(total)}'
        ' · 日均 ${_formatDurationText(average)}'
        '\n最长 ${_formatDurationText(peak)}$changeText';
  }

  /// 环比文案：与上一周期等长区间比较的增减幅度
  ///
  /// 上期没有产出时百分比没有意义（除以 0），改为直接标注「上期无记录」；
  /// 变化不足 1% 时四舍五入会得到 0%，写成「+0%」会让人误以为数据没刷新
  String _buildChangeSuffix(int current, int previous) {
    if (previous <= 0) return ' · 上期无记录';
    final int diff = current - previous;
    if (diff == 0) return ' · 较上期持平';
    final int percent = (diff * 100 / previous).round();
    if (percent == 0) return ' · 较上期持平';
    final String sign = percent > 0 ? '+' : '';
    return ' · 较上期 $sign$percent%';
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

  /// Y 轴字数格式化（十万以上显示万）
  ///
  /// 阈值必须与 tooltip、区间汇总保持一致：默认的 1 万阈值会让同一张图里
  /// 刻度显示「1.2万」而提示框显示「12000」，对照刻度估读时容易误判量级。
  String _formatWordCountAxis(int value) =>
      WordCountUtils.formatWordCountShort(value, wanThreshold: 100000);

  /// Y 轴时长格式化（秒 -> 秒/分钟/小时）
  ///
  /// 不足 1 分钟不能整除成 0 分钟：刻度会退化成多个重复的「0m」，
  /// 而 4 等分后小于 60 秒的刻度在短时长下很常见。
  String _formatDurationAxis(int value) {
    if (value <= 0) return '0';
    if (value >= 3600) {
      final hours = value / 3600.0;
      return '${hours.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '')}h';
    }
    if (value < 60) return '${value}s';
    return '${value ~/ 60}m';
  }

  /// 时长 tooltip：不足 1 分钟保留秒，其余与区间汇总同口径
  String _formatDurationTooltip(int value) {
    if (value < 60) return '$value 秒';
    return _formatDurationText(value);
  }
}
