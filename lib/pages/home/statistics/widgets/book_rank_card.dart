import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/core/utils/word_count_utils.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 单本书的码字字数
class BookWordEntry {
  const BookWordEntry({required this.title, required this.words});

  /// 书名
  final String title;

  /// 累计码字字数
  final int words;
}

/// 作品字数排行卡片
///
/// 「排行」按累计字数从多到少列出各书并画横条，
/// 「分布」用环形图看各书占比；两档共用同一份数据，只换展示方式。
class BookRankCard extends StatelessWidget {
  const BookRankCard({
    required this.entries,
    required this.tabLabels,
    required this.tabIndex,
    required this.onTabChanged,
    this.tooltip,
    super.key,
  });

  /// 书籍字数列表（内部会再按字数降序排一次，避免依赖调用方顺序）
  final List<BookWordEntry> entries;

  /// 视图标签（排行/分布）
  final List<String> tabLabels;

  /// 当前视图下标
  final int tabIndex;

  /// 视图切换回调
  final ValueChanged<int> onTabChanged;

  /// 标题右侧的说明文案
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final sorted = _sortedEntries();
    final int total = sorted.fold(0, (sum, entry) => sum + entry.words);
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
                  '作品字数排行',
                  style: context.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                if (tooltip != null) ...[
                  const SizedBox(width: 4),
                  CursorTooltipTarget(
                    showTooltip: true,
                    tooltipContent: Text(tooltip!, style: context.bodySmall),
                    child: Icon(
                      Icons.info_outline_rounded,
                      size: 14,
                      color: context.iconTintOr(colorScheme.onSurfaceVariant),
                    ),
                  ),
                ],
                const Spacer(),
                SizedBox(
                  width: 112,
                  child: SegmentedControl(
                    labels: tabLabels,
                    selectedIndex: tabIndex,
                    height: 28,
                    onChanged: onTabChanged,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (sorted.isEmpty)
              SizedBox(
                height: 120,
                child: Center(
                  child: Text(
                    '书架里还没有书',
                    style: context.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              )
            else if (tabIndex == 0)
              _buildRankList(context, sorted, total)
            else
              _buildDistribution(context, sorted, total),
          ],
        ),
      ),
    );
  }

  /// 按字数降序，字数相同时按书名排，保证每次渲染顺序稳定
  List<BookWordEntry> _sortedEntries() {
    final list = List<BookWordEntry>.from(entries);
    list.sort((a, b) {
      final int byWords = b.words.compareTo(a.words);
      return byWords != 0 ? byWords : a.title.compareTo(b.title);
    });
    return list;
  }

  /// 排行视图：序号 + 书名 + 字数 + 占比横条
  Widget _buildRankList(
    BuildContext context,
    List<BookWordEntry> sorted,
    int total,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final int maxWords = sorted.first.words;
    return Column(
      children: [
        for (int i = 0; i < sorted.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 18,
                child: Text(
                  '${i + 1}',
                  style: context.bodySmall?.copyWith(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: i < 3
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            sorted[i].title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.bodySmall?.copyWith(fontSize: 12),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${WordCountUtils.formatWordCountShort(sorted[i].words, wanThreshold: 100000)} 字',
                          style: context.bodySmall?.copyWith(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: SizedBox(
                        height: 6,
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: Container(
                                color: colorScheme.surfaceContainerHighest,
                              ),
                            ),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: FractionallySizedBox(
                                widthFactor: maxWords <= 0
                                    ? 0
                                    : (sorted[i].words / maxWords)
                                        .clamp(0.0, 1.0),
                                heightFactor: 1,
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: colorScheme.primary,
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: Text(
            '合计 ${WordCountUtils.formatWordCountShort(total, wanThreshold: 100000)} 字'
            ' · ${sorted.length} 本',
            style: context.bodySmall?.copyWith(
              fontSize: 11,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  /// 分布视图：环形图 + 图例
  Widget _buildDistribution(
    BuildContext context,
    List<BookWordEntry> sorted,
    int total,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final colors = _buildColors(colorScheme);
    return Column(
      children: [
        SizedBox(
          height: 156,
          child: Stack(
            alignment: Alignment.center,
            children: [
              CustomPaint(
                size: const Size(156, 156),
                painter: _BookSharePiePainter(
                  values: [for (final entry in sorted) entry.words],
                  colors: colors,
                  emptyColor: colorScheme.surfaceContainerHighest,
                ),
              ),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    WordCountUtils.formatWordCountShort(total,
                        wanThreshold: 100000),
                    style: context.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    '总字数',
                    style: context.bodySmall?.copyWith(
                      fontSize: 10,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        for (int i = 0; i < sorted.length; i++) ...[
          if (i > 0) const SizedBox(height: 6),
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: colors[i % colors.length],
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  sorted[i].title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.bodySmall?.copyWith(fontSize: 11),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '${WordCountUtils.formatWordCountShort(sorted[i].words, wanThreshold: 100000)} 字'
                ' · ${_formatPercent(sorted[i].words, total)}',
                style: context.bodySmall?.copyWith(
                  fontSize: 11,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  /// 占比文案：总字数为 0 时不做除法
  String _formatPercent(int words, int total) {
    if (total <= 0) return '0%';
    return '${(words * 100 / total).round()}%';
  }

  /// 环形图配色：先取主题三色，再补三档浅色，书多时循环复用
  List<Color> _buildColors(ColorScheme colorScheme) {
    return <Color>[
      colorScheme.primary,
      colorScheme.tertiary,
      colorScheme.secondary,
      colorScheme.primary.withValues(alpha: 0.55),
      colorScheme.tertiary.withValues(alpha: 0.55),
      colorScheme.secondary.withValues(alpha: 0.55),
    ];
  }
}

/// 作品字数占比环形图
class _BookSharePiePainter extends CustomPainter {
  _BookSharePiePainter({
    required this.values,
    required this.colors,
    required this.emptyColor,
  });

  final List<int> values;
  final List<Color> colors;
  final Color emptyColor;

  @override
  void paint(Canvas canvas, Size size) {
    final total = values.fold<int>(0, (sum, value) => sum + value);
    final Offset center = Offset(size.width / 2, size.height / 2);
    final double radius = math.min(size.width, size.height) / 2 - 6;
    final double strokeWidth = radius * 0.46;
    final Rect rect = Rect.fromCircle(
      center: center,
      radius: radius - strokeWidth / 2,
    );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    if (total <= 0) {
      paint.color = emptyColor;
      canvas.drawCircle(center, radius - strokeWidth / 2, paint);
      return;
    }
    var start = -math.pi / 2;
    for (var i = 0; i < values.length; i++) {
      if (values[i] <= 0) continue;
      final double sweep = values[i] / total * 2 * math.pi;
      paint.color = colors[i % colors.length];
      canvas.drawArc(rect, start, sweep, false, paint);
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _BookSharePiePainter oldDelegate) {
    return !listEquals(oldDelegate.values, values) ||
        !listEquals(oldDelegate.colors, colors) ||
        oldDelegate.emptyColor != emptyColor;
  }
}