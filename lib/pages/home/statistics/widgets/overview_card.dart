import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/services/writing_stats_service.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/core/utils/word_count_utils.dart';

/// 数据总览卡片
///
/// 展示累计创作数据：创作天数、累计创作书籍数、累计字数、累计时长、
/// 单日最高码字、单日最高时长、日均字数、码字速度、最长连续。
class OverviewCard extends StatelessWidget {
  /// 总览数据
  final OverviewStats stats;

  const OverviewCard({required this.stats, super.key});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // 日均按有码字活动的天数计算，没有活动时给 0，避免除零
    final int dailyAverage =
        stats.writingDays > 0 ? stats.totalWordsAdded ~/ stats.writingDays : 0;

    // 码字速度用累计字数换算成「字/时」：旧数据没有时长时按未知处理，
    // 直接显示 0 字/时会让人误以为码字速度为零
    final int speedPerHour = stats.totalDurationSeconds > 0
        ? stats.totalWordsAdded * 3600 ~/ stats.totalDurationSeconds
        : 0;
    final String speedText = speedPerHour > 0 ? '$speedPerHour 字/时' : '—';

    final items = <Widget>[
      _buildItem(context, '创作天数', '${stats.writingDays} 天', Icons.calendar_today_outlined),
      _buildItem(context, '累计创作', '${stats.totalBooks} 本', Icons.menu_book_rounded),
      _buildItem(
        context,
        '累计字数',
        WordCountUtils.formatWordCount(stats.totalWordsAdded),
        Icons.text_fields,
      ),
      _buildItem(
        context,
        '累计时长',
        _formatDuration(stats.totalDurationSeconds),
        Icons.schedule_rounded,
      ),
      _buildItem(
        context,
        '单日最高码字',
        WordCountUtils.formatWordCount(stats.maxDayWords),
        Icons.trending_up_rounded,
      ),
      _buildItem(
        context,
        '单日最高时长',
        _formatDuration(stats.maxDayDuration),
        Icons.timer_rounded,
      ),
      _buildItem(
        context,
        '日均字数',
        WordCountUtils.formatWordCount(dailyAverage),
        Icons.equalizer_rounded,
      ),
      _buildItem(
        context,
        '码字速度',
        speedText,
        Icons.speed_rounded,
      ),
      _buildItem(
        context,
        '最长连续',
        '${stats.longestStreakDays} 天',
        Icons.local_fire_department_outlined,
      ),
    ];

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.data_usage_rounded, size: 18, color: Theme.of(context).colorScheme.primary),
                const SizedBox(width: 6),
                Text('数据总览', style: context.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
              ],
            ),
            const SizedBox(height: 12),
            // 每行 2 项：数值与四字标签都不会被挤压
            ..._buildGrid(items, perRow: 2),
            // 全空时给一句引导，避免一排 0 看不出接下来会有什么
            if (stats.writingDays == 0 &&
                stats.totalWordsAdded == 0 &&
                stats.totalDurationSeconds == 0) ...[
              const SizedBox(height: 14),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.lightbulb_outline_rounded, size: 16, color: colorScheme.outline),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '开始码字后，这里会自动累积创作天数、累计字数与累计时长',
                      style: context.bodySmall?.copyWith(color: colorScheme.outline),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 把数据项排成等宽网格
  ///
  /// 末行不足时用空白占位，保证各列宽度与其余各行一致。
  List<Widget> _buildGrid(List<Widget> items, {required int perRow}) {
    final rows = <Widget>[];
    for (int i = 0; i < items.length; i += perRow) {
      final end = i + perRow < items.length ? i + perRow : items.length;
      final rowItems = items.sublist(i, end);
      rows.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final item in rowItems) Expanded(child: item),
            for (int k = rowItems.length; k < perRow; k++) const Expanded(child: SizedBox()),
          ],
        ),
      );
      if (i + perRow < items.length) {
        rows.add(const SizedBox(height: 20));
      }
    }
    return rows;
  }

  /// 构建单个统计项
  Widget _buildItem(BuildContext context, String label, String value, IconData icon) {
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Icon(icon, size: 22, color: colorScheme.primary),
        const SizedBox(height: 8),
        Text(
          value,
          // 移动端列宽较窄，数值字号适当收小以保证完整显示
          style: (context.titleMedium)
              ?.copyWith(fontWeight: FontWeight.bold),
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: context.labelSmall?.copyWith(color: colorScheme.onSurfaceVariant),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  /// 格式化时长（秒 -> "X 时 Y 分" / "Y 分" / "不足 1 分"）
  String _formatDuration(int seconds) {
    if (seconds <= 0) return '0 分';
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    if (hours > 0) {
      return '$hours 时 $minutes 分';
    }
    if (minutes == 0) return '不足 1 分';
    return '$minutes 分';
  }
}