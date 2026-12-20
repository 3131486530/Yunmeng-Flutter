import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/services/writing_stats_service.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/core/utils/word_count_utils.dart';

/// 码字热力图（按年）
///
/// 用「月份为行、日期为列」的格子矩阵铺满整年，颜色深浅代表当天字数强弱，
/// 配合年度汇总行快速看出这一年的码字节奏（哪几个月断了、哪段最密）。
/// 移动端不采用按周的 53 列排布：那套布局在手机宽度下每格只有 4~5 像素，
/// 既看不清也点不中；改为 12 行 × 31 列后每格约 8~11 像素，观感明显更好。
class WritingHeatmap extends StatelessWidget {
  /// 展示的年份
  final int year;

  /// 该年每日统计（服务层已按天补齐空记录）
  final List<DailyStat> heatmapStats;

  /// 当前选中的日期（在格子上描边高亮）
  final DateTime selectedDate;

  /// 每日码字目标（字），0 表示不设目标；设目标后颜色按达成度分档
  final int dailyWordGoal;

  /// 上一年回调
  final VoidCallback onPreviousYear;

  /// 下一年回调，为空表示不可再往后翻
  final VoidCallback? onNextYear;

  /// 回到今年，为空表示当前已在本年
  final VoidCallback? onBackToThisYear;

  /// 点击月份标签回调（跳到该年该月）
  final ValueChanged<DateTime>? onMonthSelected;

  const WritingHeatmap({
    required this.year,
    required this.heatmapStats,
    required this.selectedDate,
    required this.onPreviousYear,
    this.onNextYear,
    this.onBackToThisYear,
    this.onMonthSelected,
    this.dailyWordGoal = 0,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final DateTime today = _normalizeDate(DateTime.now());
    final DateTime selected = _normalizeDate(selectedDate);

    // 汇总整年战绩：未来日期不参与统计，否则今年会被一堆"0 字"的日子稀释
    final Map<int, int> wordsByDay = <int, int>{};
    int totalWords = 0;
    int activeDays = 0;
    int goalReachedDays = 0;
    int maxWords = 0;
    int streak = 0;
    int longestStreak = 0;
    for (final stat in heatmapStats) {
      final DateTime day = _normalizeDate(stat.date);
      if (day.year != year || day.isAfter(today)) continue;
      wordsByDay[day.month * 100 + day.day] = stat.wordsAdded;
      if (stat.wordsAdded > 0) {
        totalWords += stat.wordsAdded;
        activeDays += 1;
        streak += 1;
        if (streak > longestStreak) longestStreak = streak;
        if (stat.wordsAdded > maxWords) maxWords = stat.wordsAdded;
        if (dailyWordGoal > 0 && stat.wordsAdded >= dailyWordGoal) {
          goalReachedDays += 1;
        }
      } else {
        streak = 0;
      }
    }

    final bool hasGoal = dailyWordGoal > 0;

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildHeader(context, colorScheme),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) {
                const double labelWidth = 22;
                const double gap = 2;
                final double usable = constraints.maxWidth - labelWidth;
                // 31 列固定：缺少的日期（如 2 月 30 日）留空，保证各列日期对齐
                final double cell =
                    ((usable - gap * 30) / 31).clamp(5.0, 11.0).toDouble();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildDayScale(context, colorScheme, cell, labelWidth),
                    const SizedBox(height: 4),
                    for (int month = 1; month <= 12; month++) ...[
                      _buildMonthRow(
                        context,
                        colorScheme,
                        month: month,
                        cell: cell,
                        labelWidth: labelWidth,
                        wordsByDay: wordsByDay,
                        maxWords: maxWords,
                        today: today,
                        selected: selected,
                      ),
                      const SizedBox(height: gap),
                    ],
                  ],
                );
              },
            ),
            const SizedBox(height: 2),
            Divider(
              height: 1,
              color: colorScheme.outlineVariant.withValues(alpha: 0.4),
            ),
            const SizedBox(height: 8),
            _buildSummary(context, colorScheme,
                totalWords: totalWords,
                activeDays: activeDays,
                goalReachedDays: goalReachedDays,
                maxWords: maxWords,
                longestStreak: longestStreak,
                hasGoal: hasGoal),
          ],
        ),
      ),
    );
  }

  /// 标题行：年份导航 + 回今年
  Widget _buildHeader(BuildContext context, ColorScheme colorScheme) {
    return Row(
      children: [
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
          '年度热力图',
          style: context.titleMedium?.copyWith(fontWeight: FontWeight.bold),
        ),
        const Spacer(),
        _buildNavButton(
          context,
          icon: Icons.chevron_left_rounded,
          onPressed: onPreviousYear,
        ),
        GestureDetector(
          onTap: onBackToThisYear,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '$year',
              style: context.labelMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: colorScheme.onSurface,
              ),
            ),
          ),
        ),
        _buildNavButton(
          context,
          icon: Icons.chevron_right_rounded,
          onPressed: onNextYear,
        ),
      ],
    );
  }

  /// 日期刻度：只标 1 日与 5 的倍数，避免 31 个数字挤成一片
  Widget _buildDayScale(
    BuildContext context,
    ColorScheme colorScheme,
    double cell,
    double labelWidth,
  ) {
    return Row(
      children: [
        SizedBox(width: labelWidth),
        for (int day = 1; day <= 31; day++)
          SizedBox(
            width: cell,
            child: day == 1 || day % 5 == 0
                ? FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '$day',
                      style: context.labelSmall?.copyWith(
                        fontSize: 8,
                        color: colorScheme.onSurfaceVariant
                            .withValues(alpha: 0.7),
                      ),
                    ),
                  )
                : null,
          ),
      ],
    );
  }

  /// 单月一行：月份标签 + 31 个日期格
  Widget _buildMonthRow(
    BuildContext context,
    ColorScheme colorScheme, {
    required int month,
    required double cell,
    required double labelWidth,
    required Map<int, int> wordsByDay,
    required int maxWords,
    required DateTime today,
    required DateTime selected,
  }) {
    final bool monthSelected =
        selected.year == year && selected.month == month;
    return Row(
      children: [
        SizedBox(
          width: labelWidth,
          child: GestureDetector(
            onTap: onMonthSelected == null
                ? null
                : () => onMonthSelected!(DateTime(year, month)),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                '$month月',
                style: context.labelSmall?.copyWith(
                  fontSize: 9,
                  color: monthSelected
                      ? colorScheme.primary
                      : colorScheme.onSurfaceVariant,
                  fontWeight:
                      monthSelected ? FontWeight.w600 : FontWeight.normal,
                ),
              ),
            ),
          ),
        ),
        for (int day = 1; day <= 31; day++)
          _buildCell(
            colorScheme,
            month: month,
            day: day,
            size: cell,
            wordsByDay: wordsByDay,
            maxWords: maxWords,
            today: today,
            selected: selected,
          ),
      ],
    );
  }

  /// 单个日期格
  Widget _buildCell(
    ColorScheme colorScheme, {
    required int month,
    required int day,
    required double size,
    required Map<int, int> wordsByDay,
    required int maxWords,
    required DateTime today,
    required DateTime selected,
  }) {
    final DateTime date = DateTime(year, month, day);
    // 该月没有这一天（如 2 月 30 日）或日期在未来：留空占位
    if (date.month != month || date.isAfter(today)) {
      return SizedBox(width: size, height: size);
    }
    final int words = wordsByDay[month * 100 + day] ?? 0;
    final double alpha = _heatAlpha(words, maxWords);
    final bool isSelected = date == selected;
    final String message = words > 0
        ? '$month月$day日 · ${WordCountUtils.formatWordCount(words, wanThreshold: 100000)} 字'
        : '$month月$day日 · 无记录';
    return SizedBox(
      width: size,
      height: size,
      child: Tooltip(
        message: message,
        waitDuration: const Duration(milliseconds: 250),
        child: Container(
          margin: const EdgeInsets.all(0.5),
          decoration: BoxDecoration(
            color: alpha <= 0
                ? colorScheme.onSurfaceVariant.withValues(alpha: 0.08)
                : colorScheme.primary.withValues(alpha: alpha),
            borderRadius: BorderRadius.circular(1.5),
            border: isSelected
                ? Border.all(color: colorScheme.primary, width: 1)
                : null,
          ),
        ),
      ),
    );
  }

  /// 年度汇总行：与网格形成"明细 + 合计"的闭环
  Widget _buildSummary(
    BuildContext context,
    ColorScheme colorScheme, {
    required int totalWords,
    required int activeDays,
    required int goalReachedDays,
    required int maxWords,
    required int longestStreak,
    required bool hasGoal,
  }) {
    final String goalText = hasGoal ? ' · 达标 $goalReachedDays 天' : '';
    final String summary = totalWords > 0
        ? '$year 年 ${WordCountUtils.formatWordCountShort(totalWords, wanThreshold: 100000)} 字'
            ' · $activeDays 天有记录$goalText'
            '\n最长连续 $longestStreak 天'
        : '$year 年暂无码字记录';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          Icons.edit_calendar_outlined,
          size: 14,
          color: colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            summary,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style:
                context.labelSmall?.copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ),
        if (maxWords > 0)
          Text(
            '最高 ${WordCountUtils.formatWordCountShort(maxWords, wanThreshold: 100000)} 字',
            style: context.labelSmall?.copyWith(
              color: colorScheme.primary.withValues(alpha: 0.85),
            ),
          ),
      ],
    );
  }

  /// 年份切换按钮
  Widget _buildNavButton(
    BuildContext context, {
    required IconData icon,
    VoidCallback? onPressed,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return IconButton(
      icon: Icon(icon, size: 18),
      onPressed: onPressed,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
      color: onPressed == null
          ? colorScheme.onSurfaceVariant.withValues(alpha: 0.3)
          : colorScheme.onSurfaceVariant,
    );
  }

  /// 按当日字数返回热力背景透明度
  ///
  /// 设了目标就按"达成度"分档：目标是可执行的尺度，深浅直接回答"这天写到不到位"；
  /// 没设目标时退回按全年最高值分档，保证任何一年都能看出相对强弱。
  double _heatAlpha(int words, int maxWords) {
    if (words <= 0) return 0;
    if (dailyWordGoal > 0) {
      if (words >= dailyWordGoal) return 0.85;
      final double ratio = words / dailyWordGoal;
      if (ratio >= 0.66) return 0.5;
      if (ratio >= 0.33) return 0.32;
      return 0.16;
    }
    if (maxWords <= 0) return 0.16;
    final double ratio = words / maxWords;
    if (ratio >= 0.6) return 0.7;
    if (ratio >= 0.3) return 0.45;
    return 0.22;
  }

  /// 将日期归一化为当天零点
  DateTime _normalizeDate(DateTime date) =>
      DateTime(date.year, date.month, date.day);
}