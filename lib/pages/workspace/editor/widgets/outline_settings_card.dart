import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/settings_controller.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/shared/widgets/qw_switch.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 大纲编辑器布局设置卡片
///
/// 由大纲编辑器顶部工具栏的齿轮入口在工具栏下方弹出，
/// 集中提供大纲编辑器的顶边距、左右边距、底边距、节点间距与页面视图设置。
/// 卡片宽度、圆角、内边距与分组标签样式与顶部操作栏的下弹卡片保持一致
class OutlineEditorSettingsCard extends StatelessWidget {
  /// 卡片最大宽度
  static const double maxWidth = 240;

  /// 卡片与屏幕左右边缘的最小留白
  static const double screenMargin = 16;

  /// 卡片与齿轮按钮之间的垂直间距
  static const double anchorGap = 8;

  /// 卡片与编辑器左边缘之间的间距
  static const double editorGap = 12;

  /// 卡片内容的内边距
  static const double _padding = 16;

  /// 设置项之间的间距
  static const double _rowSpacing = 10;

  /// 分组标签与设置项之间的间距
  static const double _labelSpacing = 12;


  const OutlineEditorSettingsCard({super.key});

  /// 在锚点按钮下方弹出设置卡片
  ///
  /// [anchorRect] 为齿轮按钮在屏幕坐标系中的矩形，用于确定卡片的上边缘；
  /// [editorLeft] 为编辑器左边缘的屏幕横坐标，卡片与其保持固定间距。
  /// 卡片以透明遮罩的弹窗承载，点击卡片之外的区域仅关闭卡片，
  /// 并拦截该次点击，避免误触浮层下方的编辑器
  static Future<void> show({
    required BuildContext context,
    required Rect anchorRect,
    required double editorLeft,
  }) {
    final screenSize = MediaQuery.sizeOf(context);
    final cardWidth = math.min(maxWidth, screenSize.width - screenMargin * 2);

    // 卡片左边缘与编辑器左边缘保持固定间距，并限制在屏幕范围内
    final double left =
        (editorLeft + editorGap).clamp(0.0, math.max(0.0, screenSize.width - cardWidth));
    final double top = anchorRect.bottom + anchorGap;
    // 可用高度取锚点下方到屏幕底部之间的空间，超出时卡片内容自行滚动；
    // 窗口被压到很矮时该差值会为负，BoxConstraints 不接受负上限，这里兜底为 0
    final double maxHeight = math.max(0.0, screenSize.height - top - screenMargin);

    return showGeneralDialog<void>(
      transitionDuration: Duration.zero,
      context: context,
      barrierDismissible: true,
      barrierColor: Colors.transparent,
      barrierLabel: '关闭大纲编辑器设置',
      pageBuilder: (_, _, _) => Stack(
        children: [
          Positioned(
            left: left,
            top: top,
            child: SizedBox(
              width: cardWidth,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxHeight),
                child: const OutlineEditorSettingsCard(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    // 以 Material 承载卡片底色与阴影，同时为内部的水波纹控件提供材质层
    return Material(
      color: colorScheme.surface,
      elevation: 8,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: Consumer(
        builder: (context, ref, _) {
          // 设置变化后重建，使各设置项始终回显当前设置
          ref.watch(settingsProvider.select((state) => state.revision));
          final settings = SettingsService.instance;

          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(_padding, _padding, _padding, _padding + 2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildGroupLabel(context, '间距'),
                const SizedBox(height: _labelSpacing),
                _buildSliderRow(
                  context,
                  icon: Icons.text_fields_rounded,
                  label: '字间距',
                  value: settings.outlineLetterSpacing,
                  unit: 'px',
                  min: -2,
                  max: 6,
                  // 0.1 为最小步长：8 / 0.1 = 80
                  divisions: 80,
                  onChanged: (value) => settings.updateOutlineLetterSpacing(value, debounce: true),
                ),
                const SizedBox(height: _rowSpacing),
                _buildSliderRow(
                  context,
                  icon: Icons.format_line_spacing_rounded,
                  label: '行间距',
                  value: settings.outlineLineHeight,
                  unit: '×',
                  min: 1.0,
                  max: 3.0,
                  // 0.1 为最小步长：2.0 / 0.1 = 20
                  divisions: 20,
                  onChanged: (value) => settings.updateOutlineLineHeight(value, debounce: true),
                ),
                _buildDivider(colorScheme),
                _buildGroupLabel(context, '布局'),
                const SizedBox(height: _labelSpacing),
                _buildSliderRow(
                  context,
                  icon: Icons.vertical_align_top_outlined,
                  label: '顶边距',
                  value: settings.outlineTopMargin,
                  unit: '%',
                  min: 0,
                  max: 50,
                  divisions: 100,
                  onChanged: (value) => settings.updateOutlineTopMargin(value, debounce: true),
                ),
                const SizedBox(height: _rowSpacing),
                _buildSliderRow(
                  context,
                  icon: Icons.swap_horiz,
                  label: '左右边距',
                  value: settings.outlineHorizontalMargin,
                  unit: '%',
                  min: 0,
                  max: 40,
                  divisions: 80,
                  onChanged: (value) => settings.updateOutlineHorizontalMargin(value, debounce: true),
                ),
                const SizedBox(height: _rowSpacing),
                _buildSliderRow(
                  context,
                  icon: Icons.vertical_align_bottom_outlined,
                  label: '底边距',
                  value: settings.outlineBottomMargin,
                  unit: '%',
                  min: 0,
                  max: 100,
                  divisions: 100,
                  onChanged: (value) => settings.updateOutlineBottomMargin(value, debounce: true),
                ),
                const SizedBox(height: _rowSpacing),
                // 节点之间的纵向间隔与页面边距同属布局
                _buildSliderRow(
                  context,
                  icon: Icons.swap_vert_rounded,
                  label: '节点间距',
                  value: settings.outlineNodeSpacing,
                  unit: 'px',
                  min: 0,
                  max: 20,
                  divisions: 20,
                  onChanged: (value) => settings.updateOutlineNodeSpacing(value, debounce: true),
                ),
                // 页面视图固定为默认表现
                
                _buildDivider(colorScheme),
                _buildGroupLabel(context, '显示'),
                const SizedBox(height: _labelSpacing),
                _buildSwitchRow(
                  context,
                  icon: Icons.title_rounded,
                  label: '显示标题',
                  value: settings.outlineShowTitle,
                  onChanged: (value) => settings.updateOutlineShowTitle(value),
                ),
                const SizedBox(height: _rowSpacing),
                // 句子首字加粗放大：只作用于大纲正文，白板与只读白板同步生效
                _buildSwitchRow(
                  context,
                  icon: Icons.format_size_rounded,
                  label: '首字加粗放大',
                  value: settings.outlineSentenceLeadEnabled,
                  onChanged: (value) => settings.updateOutlineSentenceLeadEnabled(value),
                ),
                const SizedBox(height: _rowSpacing),
                // 专注模式：只保留光标所在节点保持原色，其余节点淡化
                _buildSwitchRow(
                  context,
                  icon: Icons.center_focus_strong_rounded,
                  label: '专注模式',
                  value: settings.outlineFocusModeEnabled,
                  onChanged: (value) => settings.updateOutlineFocusModeEnabled(value),
                ),
                // 底部快捷键提示没有物理键盘，保持隐藏
                
              ],
            ),
          );
        },
      ),
    );
  }

  /// 构建分组标签（主色竖条 + 名称）
  Widget _buildGroupLabel(BuildContext context, String text) {
    final colorScheme = Theme.of(context).colorScheme;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 3,
          height: 14,
          decoration: BoxDecoration(
            color: colorScheme.primary,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          text,
          style: Theme.of(context).textTheme.titleSmall?.copyWith(
                color: colorScheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
        ),
      ],
    );
  }

  /// 构建滑块设置项
  ///
  /// 图标、设置名称与当前数值占一行，滑块独占其下一行
  Widget _buildSliderRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    required double value,
    required String unit,
    required double min,
    required double max,
    required int divisions,
    required ValueChanged<double> onChanged,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    // 历史配置或手工改过的配置文件可能落在区间外，Slider 对越界值直接断言失败，
    // 这里先钳制到合法区间，保证设置卡片能正常打开
    final double safeValue = value.isNaN ? min : value.clamp(min, max);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 18, color: context.iconTintOr(colorScheme.onSurfaceVariant)),
            const SizedBox(width: 6),
            Text(
              label,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
            ),
            const Spacer(),
            // 当前数值标签
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: colorScheme.primaryContainer.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                '${safeValue.toStringAsFixed(1)}$unit',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colorScheme.primary,
                      fontWeight: FontWeight.w500,
                    ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        SliderTheme(
          data: SliderThemeData(
            trackHeight: 2,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            activeTrackColor: colorScheme.primary,
            inactiveTrackColor: colorScheme.surfaceContainerHighest,
            thumbColor: colorScheme.primary,
            overlayColor: colorScheme.primary.withValues(alpha: 0.12),
          ),
          child: Slider(
            value: safeValue,
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }

  /// 构建开关设置项
  ///
  /// 图标与设置名称居左，开关居右
  Widget _buildSwitchRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final colorScheme = Theme.of(context).colorScheme;

    return Row(
      children: [
        Icon(icon, size: 18, color: context.iconTintOr(colorScheme.onSurfaceVariant)),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            label,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
          ),
        ),
        QwSwitch(value: value, onChanged: onChanged),
      ],
    );
  }

  /// 构建分组之间的分隔线
  Widget _buildDivider(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Divider(height: 1, color: colorScheme.outlineVariant.withValues(alpha: 0.4)),
    );
  }
}
