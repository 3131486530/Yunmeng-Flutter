import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/services/writing_stats_service.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/core/utils/word_count_utils.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 码字热力图（按周为列、星期为行，可横向滑动）
///
/// 布局参考常见的年度贡献图：7 行代表周一到周日，每一列是一周，
/// 顶部按月份打标签，配色分四档并用「少 → 多」图例说明。
/// 与早期版本的区别是只铺最近约 12 个月而不是硬塞整年，
/// 格子从 8 像素放大到 16 像素，一屏只看 3 个月左右，其余靠横滑查看，
/// 这样手机上既能看清深浅，也不至于密集到看不出哪天是哪天。
class WritingHeatmap extends StatelessWidget {
  /// 每日统计（需覆盖最近 12 个月，服务层已按天补齐空记录）
  final List<DailyStat> stats;

  /// 当前选中日期
  final DateTime selectedDate;

  /// 每日码字目标（字），0 表示不设目标
  final int dailyWordGoal;

  /// 点击某个日期格
  final ValueChanged<DateTime>? onDateSelected;

  /// 展示的周数（默认 53 周，约 12 个月）
  final int weeks;

  /// 是否嵌入外部卡片
  ///
  /// 统计页把日历与热力图合并到同一张卡片里用分段控件切换，
  /// 此时由调用方提供卡片外壳与标题，本组件只保留图例。
  final bool embedded;

  const WritingHeatmap({
    required this.stats,
    required this.selectedDate,
    this.dailyWordGoal = 0,
    this.onDateSelected,
    this.weeks = 53,
    this.embedded = false,
    super.key,
  });

  /// 格子边长
  static const double _cell = 16;

  /// 格子间距
  static const double _gap = 3;

  /// 星期标签（周一到周日，与日历表头一致）
  static const List<String> _weekLabels = <String>['一', '二', '三', '四', '五', '六', '日'];

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final DateTime today = _normalizeDate(DateTime.now());
    final DateTime selected = _normalizeDate(selectedDate);

    // 以「本周周一」为右端，向前推 weeks-1 周作为起始周
    final DateTime thisWeekStart =
        today.subtract(Duration(days: today.weekday - 1));
    final DateTime startWeek =
        thisWeekStart.subtract(Duration(days: 7 * (weeks - 1)));

    final Map<int, int> wordsByDate = <int, int>{};
    int maxWords = 0;
    int lastMonthTotal = 0;
    int lastMonthActiveDays = 0;
    int lastMonthGoalDays = 0;
    int periodTotal = 0;
    int periodActiveDays = 0;
    for (final stat in stats) {
      final DateTime day = _normalizeDate(stat.date);
      wordsByDate[_dateKey(day)] = stat.wordsAdded;
      if (stat.wordsAdded > maxWords) maxWords = stat.wordsAdded;
      if (stat.wordsAdded <= 0) continue;
      periodTotal += stat.wordsAdded;
      periodActiveDays += 1;
      if (day.year == today.year && day.month == today.month) {
        lastMonthTotal += stat.wordsAdded;
        lastMonthActiveDays += 1;
        if (dailyWordGoal > 0 && stat.wordsAdded >= dailyWordGoal) {
          lastMonthGoalDays += 1;
        }
      }
    }

    final Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
            _buildHeader(context, colorScheme, embedded: embedded),
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildWeekLabels(context, colorScheme),
                const SizedBox(width: 4),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    // reverse：初始停在最近一周，往左滑看更早
                    reverse: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildMonthLabels(
                          context,
                          colorScheme,
                          startWeek: startWeek,
                          today: today,
                        ),
                        const SizedBox(height: 4),
                        _buildGrid(
                          context,
                          colorScheme,
                          startWeek: startWeek,
                          today: today,
                          selected: selected,
                          wordsByDate: wordsByDate,
                          maxWords: maxWords,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Divider(
              height: 1,
              color: colorScheme.outlineVariant.withValues(alpha: 0.4),
            ),
            const SizedBox(height: 8),
            _buildSummary(
              context,
              colorScheme,
              monthTotal: lastMonthTotal,
              monthActiveDays: lastMonthActiveDays,
              monthGoalDays: lastMonthGoalDays,
              periodTotal: periodTotal,
              periodActiveDays: periodActiveDays,
            ),
      ],
    );

    if (embedded) return body;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        child: body,
      ),
    );
  }

  /// 标题行 + 图例
  Widget _buildHeader(
    BuildContext context,
    ColorScheme colorScheme, {
    bool embedded = false,
  }) {
    return Row(
      children: [
        // 嵌入外部卡片时标题由调用方提供，这里只留图例
        if (!embedded) ...[
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: colorScheme.primary.withValues(alpha: 0.7),
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '码字热力图',
            style: context.titleMedium?.copyWith(fontWeight: FontWeight.bold),
          ),
        ],
        const Spacer(),
        Text(
          '少',
          style: context.labelSmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
            fontSize: 9,
          ),
        ),
        const SizedBox(width: 4),
        for (final double alpha in _legendAlphas) ...[
          Container(
            width: 9,
            height: 9,
            margin: const EdgeInsets.only(right: 2),
            decoration: BoxDecoration(
              color: colorScheme.primary.withValues(alpha: alpha),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ],
        Text(
          '多',
          style: context.labelSmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
            fontSize: 9,
          ),
        ),
      ],
    );
  }

  /// 左侧星期标签：周一到周日全部标出，与日历表头保持一致
  Widget _buildWeekLabels(BuildContext context, ColorScheme colorScheme) {
    final double rowHeight = _cell + _gap;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        // 与月份标签行等高对齐
        const SizedBox(height: 16),
        for (int weekday = 0; weekday < 7; weekday++)
          SizedBox(
            height: rowHeight,
            child: Align(
              alignment: Alignment.centerRight,
              child: Text(
                _weekLabels[weekday],
                style: context.labelSmall?.copyWith(
                  fontSize: 9,
                  color: colorScheme.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 顶部月份标签：按列所在周的周一月份打点
  Widget _buildMonthLabels(
    BuildContext context,
    ColorScheme colorScheme, {
    required DateTime startWeek,
    required DateTime today,
  }) {
    return SizedBox(
      height: 16,
      child: Row(
        children: [
          for (int week = 0; week < weeks; week++)
            SizedBox(
              width: _cell + _gap,
              child: _isMonthStartWeek(startWeek, week)
                  ? Text(
                      '${startWeek.add(Duration(days: week * 7)).month}月',
                      style: context.labelSmall?.copyWith(
                        fontSize: 9,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    )
                  : null,
            ),
        ],
      ),
    );
  }

  /// 该列是否为某月第一周（用于打月份标签）
  bool _isMonthStartWeek(DateTime startWeek, int week) {
    if (week == 0) return true;
    final DateTime current = startWeek.add(Duration(days: week * 7));
    final DateTime previous = startWeek.add(Duration(days: (week - 1) * 7));
    return current.month != previous.month;
  }

  /// 格子矩阵：每列一周，每行一个 weekday
  Widget _buildGrid(
    BuildContext context,
    ColorScheme colorScheme, {
    required DateTime startWeek,
    required DateTime today,
    required DateTime selected,
    required Map<int, int> wordsByDate,
    required int maxWords,
  }) {
    return Row(
      children: [
        for (int week = 0; week < weeks; week++)
          Column(
            children: [
              for (int weekday = 0; weekday < 7; weekday++)
                _buildCell(
                  context,
                  colorScheme,
                  date: startWeek.add(Duration(days: week * 7 + weekday)),
                  today: today,
                  selected: selected,
                  wordsByDate: wordsByDate,
                  maxWords: maxWords,
                ),
            ],
          ),
      ],
    );
  }

  /// 单个日期格
  Widget _buildCell(
    BuildContext context,
    ColorScheme colorScheme, {
    required DateTime date,
    required DateTime today,
    required DateTime selected,
    required Map<int, int> wordsByDate,
    required int maxWords,
  }) {
    final bool isFuture = date.isAfter(today);
    final int words = wordsByDate[_dateKey(date)] ?? 0;
    final double alpha = isFuture ? 0 : _heatAlpha(words, maxWords);
    final Color background = alpha <= 0
        ? colorScheme.onSurfaceVariant.withValues(alpha: isFuture ? 0.03 : 0.06)
        : colorScheme.primary.withValues(alpha: alpha);
    final bool isSelected = date == selected;
    final String message = isFuture
        ? '${date.month}月${date.day}日 · 未到'
        : '${date.month}月${date.day}日 · ${words > 0 ? '${WordCountUtils.formatWordCount(words, wanThreshold: 100000)} 字' : '无记录'}';
    return Padding(
      padding: const EdgeInsets.only(bottom: _gap, right: _gap),
      child: GestureDetector(
        onTap: isFuture || onDateSelected == null
            ? null
            : () => onDateSelected!(date),
        child: Tooltip(
          message: message,
          waitDuration: const Duration(milliseconds: 250),
          child: Container(
            width: _cell,
            height: _cell,
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(2.5),
              border: isSelected
                  ? Border.all(color: colorScheme.primary, width: 1.4)
                  : null,
            ),
          ),
        ),
      ),
    );
  }

  /// 汇总行：本月 + 近一年
  Widget _buildSummary(
    BuildContext context,
    ColorScheme colorScheme, {
    required int monthTotal,
    required int monthActiveDays,
    required int monthGoalDays,
    required int periodTotal,
    required int periodActiveDays,
  }) {
    final bool hasGoal = dailyWordGoal > 0;
    final String monthText = monthTotal > 0
        ? '本月 ${WordCountUtils.formatWordCountShort(monthTotal, wanThreshold: 100000)} 字 · $monthActiveDays 天有记录${hasGoal ? ' · 达标 $monthGoalDays 天' : ''}'
        : '本月暂无码字记录';
    final String periodText = periodTotal > 0
        ? '近一年 ${WordCountUtils.formatWordCountShort(periodTotal, wanThreshold: 100000)} 字 · $periodActiveDays 天有记录'
        : '近一年暂无码字记录';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.edit_calendar_outlined,
              size: 14,
              color: context.iconTintOr(colorScheme.onSurfaceVariant),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                monthText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.labelSmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          periodText,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.labelSmall?.copyWith(
            color: colorScheme.onSurfaceVariant.withValues(alpha: 0.8),
          ),
        ),
      ],
    );
  }

  /// 图例使用的三档透明度（与参考图一致：浅 / 中 / 深）
  static const List<double> _legendAlphas = <double>[0.3, 0.58, 0.9];

  /// 单日热度三档：设了目标按达成度，否则按区间最高值
  double _heatAlpha(int words, int maxWords) {
    if (words <= 0) return 0;
    if (dailyWordGoal > 0) {
      if (words >= dailyWordGoal) return 0.9;
      final double ratio = words / dailyWordGoal;
      if (ratio >= 0.5) return 0.58;
      return 0.3;
    }
    if (maxWords <= 0) return 0.3;
    final double ratio = words / maxWords;
    if (ratio >= 0.66) return 0.9;
    if (ratio >= 0.33) return 0.58;
    return 0.3;
  }

  /// 日期数值键，便于按天查表
  int _dateKey(DateTime date) => date.year * 10000 + date.month * 100 + date.day;

  /// 将日期归一化为当天零点
  DateTime _normalizeDate(DateTime date) =>
      DateTime(date.year, date.month, date.day);
}