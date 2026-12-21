import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/settings_controller.dart';
import 'package:yunmeng/core/providers/riverpod/font_service_controller.dart';
import 'package:yunmeng/core/services/font_service.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/services/workspace/custom_highlight_service.dart';
import 'package:yunmeng/core/utils/color_utils.dart';
import 'package:yunmeng/pages/workspace/right_sidebar/widgets/custom_highlight_dialog.dart';
import 'package:yunmeng/shared/dialogs/color_picker_dialog.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';
import 'package:yunmeng/core/providers/riverpod/workspace_controller.dart';

/// 移动端格式设置卡片
///
/// 由顶部操作栏的格式入口在操作栏下方弹出，每个设置项独占一行，
/// 正文提供字体、字号、样式（字体颜色、加粗、斜体、下划线），
/// 标题提供字号、对齐方式与颜色。样式与颜色按钮复用同一套工具栏按钮组件。
/// 当前标签页为大纲编辑器时，仅字体与字号作用于大纲，其余设置项不可用
class MobileFormatCard extends ConsumerStatefulWidget {
  /// 卡片最大宽度
  static const double maxWidth = 240;

  /// 卡片与屏幕左右边缘的最小留白
  static const double screenMargin = 16;

  /// 当前标签页是否为大纲编辑器
  final bool isOutline;

  /// 卡片的最大高度
  ///
  /// 由弹出方按操作栏下方的屏幕剩余空间给出，内容超出该高度时转为内部纵向滚动，
  /// 避免横屏等纵向空间紧张的场景下设置项被截断
  final double maxHeight;

  /// 卡片期望宽度
  final double width;

  /// 自定义高亮服务
  ///
  /// 卡片由 showGeneralDialog 在根 Navigator 上弹出，此时卡片 context 位于
  /// 工作台页面之上，读不到 WorkspaceProvider；因此由弹出方显式传入，
  /// 避免「自定义高亮」点击时抛 ProviderNotFoundException 而无任何反应
  final CustomHighlightService? customHighlightService;

  const MobileFormatCard({
    super.key,
    required this.isOutline,
    required this.maxHeight,
    this.width = maxWidth,
    this.customHighlightService,
  });

  @override
  ConsumerState<MobileFormatCard> createState() => _MobileFormatCardState();
}

class _MobileFormatCardState extends ConsumerState<MobileFormatCard> {
  /// 卡片内容的内边距
  static const double _padding = 16;

  /// 下拉框宽度
  static const double _dropdownWidth = 130;

  /// 字体下拉框中「选择字体文件」选项的值，用于与真实字体名区分
  static const String _pickFontValue = '__pick_font__';

  /// 字号下拉框中「默认」选项的值，用于与真实字号区分
  static const String _defaultSizeValue = '__default_size__';

  /// 字体下拉框的重建标记，用于在选择「选择字体文件」后强制重建下拉框
  int _fontDropdownNonce = 0;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // 卡片宽度取最大宽度与「屏幕宽度减去两侧留白」中的较小值，避免贴近屏幕边缘
    final cardWidth = math.min(
      widget.width,
      MediaQuery.sizeOf(context).width - MobileFormatCard.screenMargin * 2,
    );

    // 以 Material 承载卡片底色与阴影，同时为内部的水波纹控件提供材质层
    return Material(
      color: colorScheme.surface,
      elevation: 8,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: cardWidth,
        // 卡片高度限制在可用空间内，空间不足时内容转为内部纵向滚动，保证设置项都能触达
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: widget.maxHeight),
          child: Consumer(
            builder: (context, ref, _) {
              // 设置变化后重建，使各设置项始终回显当前设置
              ref.watch(settingsProvider.select((state) => state.revision));
              // 字体导入或下载完成后同步字体下拉候选
              ref.watch(fontProvider.select((state) => state.revision));
              return SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(_padding, 16, _padding, 18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildGroupLabel('文字', colorScheme),
                      const SizedBox(height: 12),
                      _buildSettingRow(Icons.text_fields_rounded, '字体', _buildFontDropdown()),
                      const SizedBox(height: 10),
                      _buildSettingRow(Icons.format_size_rounded, '字号', _buildFontSizeDropdown()),
                      // 大纲正文颜色与大纲字体字号同组展示
                      if (widget.isOutline) ...[
                        const SizedBox(height: 10),
                        _buildOutlineContentColorRow(colorScheme),
                      ],
                      const SizedBox(height: 10),
                      _wrapDisabled(_buildStyleRow()),
                      // 句子首字强调只作用于小说正文与阅读模式，大纲编辑器不展示该开关
                      if (!widget.isOutline) ...[
                        const SizedBox(height: 10),
                        _buildSwitchRow(
                          icon: Icons.text_format_rounded,
                          label: '句子首字加粗放大',
                          value: SettingsService.instance.sentenceLeadEmphasisEnabled,
                          onChanged: (value) =>
                              SettingsService.instance.updateSentenceLeadEmphasisEnabled(value),
                        ),
                      ],
                      // 大纲编辑器展示「大纲标题」样式，小说编辑器展示「章节标题」样式
                      if (widget.isOutline) ...[
                        _buildDivider(colorScheme),
                        _buildGroupLabel('大纲标题', colorScheme),
                        const SizedBox(height: 12),
                        _buildSettingRow(
                          Icons.font_download_rounded,
                          '字体',
                          _buildOutlineTitleFontDropdown(),
                        ),
                        const SizedBox(height: 10),
                        _buildSettingRow(
                          Icons.format_size_rounded,
                          '字号',
                          _buildOutlineTitleFontSizeDropdown(),
                        ),
                        const SizedBox(height: 10),
                        _buildSettingRow(
                          Icons.format_align_left_rounded,
                          '对齐',
                          _buildOutlineTitleAlignmentControl(),
                        ),
                        const SizedBox(height: 10),
                        _buildOutlineTitleColorRow(colorScheme),
                        const SizedBox(height: 10),
                        // 间距与布局设置：原顶栏齿轮卡片并入本卡片，
                        // 移动端顶栏不再单独提供设置入口
                        _buildDivider(colorScheme),
                        _buildGroupLabel('间距', colorScheme),
                        const SizedBox(height: 12),
                        _buildSliderRow(
                          icon: Icons.text_fields_rounded,
                          label: '字间距',
                          value: SettingsService.instance.outlineLetterSpacing,
                          unit: 'px',
                          min: -2,
                          max: 6,
                          divisions: 80,
                          onChanged: (value) => SettingsService.instance
                              .updateOutlineLetterSpacing(value, debounce: true),
                        ),
                        const SizedBox(height: 10),
                        _buildSliderRow(
                          icon: Icons.format_line_spacing_rounded,
                          label: '行间距',
                          value: SettingsService.instance.outlineLineHeight,
                          unit: '×',
                          min: 1.0,
                          max: 3.0,
                          divisions: 20,
                          onChanged: (value) => SettingsService.instance
                              .updateOutlineLineHeight(value, debounce: true),
                        ),
                        _buildDivider(colorScheme),
                        _buildGroupLabel('布局', colorScheme),
                        const SizedBox(height: 12),
                        _buildSliderRow(
                          icon: Icons.vertical_align_top_outlined,
                          label: '顶边距',
                          value: SettingsService.instance.outlineTopMargin,
                          unit: '%',
                          min: 0,
                          max: 50,
                          divisions: 100,
                          onChanged: (value) => SettingsService.instance
                              .updateOutlineTopMargin(value, debounce: true),
                        ),
                        const SizedBox(height: 10),
                        _buildSliderRow(
                          icon: Icons.swap_horiz,
                          label: '左右边距',
                          value: SettingsService.instance.outlineHorizontalMargin,
                          unit: '%',
                          min: 0,
                          max: 40,
                          divisions: 80,
                          onChanged: (value) => SettingsService.instance
                              .updateOutlineHorizontalMargin(value, debounce: true),
                        ),
                        const SizedBox(height: 10),
                        _buildSliderRow(
                          icon: Icons.vertical_align_bottom_outlined,
                          label: '底边距',
                          value: SettingsService.instance.outlineBottomMargin,
                          unit: '%',
                          min: 0,
                          max: 100,
                          divisions: 100,
                          onChanged: (value) => SettingsService.instance
                              .updateOutlineBottomMargin(value, debounce: true),
                        ),
                        const SizedBox(height: 10),
                        // 节点之间的纵向间隔与页面边距同属布局
                        _buildSliderRow(
                          icon: Icons.swap_vert_rounded,
                          label: '节点间距',
                          value: SettingsService.instance.outlineNodeSpacing,
                          unit: 'px',
                          min: 0,
                          max: 20,
                          divisions: 20,
                          onChanged: (value) => SettingsService.instance
                              .updateOutlineNodeSpacing(value, debounce: true),
                        ),
                        _buildDivider(colorScheme),
                        _buildGroupLabel('显示', colorScheme),
                        const SizedBox(height: 12),
                        _buildSwitchRow(
                          icon: Icons.title_rounded,
                          label: '显示标题',
                          value: SettingsService.instance.outlineShowTitle,
                          onChanged: (value) =>
                              SettingsService.instance.updateOutlineShowTitle(value),
                        ),
                        const SizedBox(height: 10),
                        // 句子首字加粗放大：作用于大纲正文与白板（含只读白板）
                        _buildSwitchRow(
                          icon: Icons.format_size_rounded,
                          label: '首字加粗放大',
                          value: SettingsService.instance.outlineSentenceLeadEnabled,
                          onChanged: (value) => SettingsService.instance
                              .updateOutlineSentenceLeadEnabled(value),
                        ),
                        const SizedBox(height: 10),
                        // 专注模式：只保留光标所在节点保持原色，其余节点淡化
                        _buildSwitchRow(
                          icon: Icons.center_focus_strong_rounded,
                          label: '专注模式',
                          value: SettingsService.instance.outlineFocusModeEnabled,
                          onChanged: (value) => SettingsService.instance
                              .updateOutlineFocusModeEnabled(value),
                        ),
                        const SizedBox(height: 10),
                        // 底部符号栏（快捷输入面板）默认展开状态
                        _buildSwitchRow(
                          icon: Icons.keyboard_alt_outlined,
                          label: '符号栏默认展开',
                          value: SettingsService.instance.outlineQuickInputPanelOpen,
                          onChanged: (value) => SettingsService.instance
                              .updateOutlineQuickInputPanelOpen(value),
                        ),
                      ] else ...[
                        _buildDivider(colorScheme),
                        _buildGroupLabel('标题', colorScheme),
                        const SizedBox(height: 12),
                        _wrapDisabled(_buildSettingRow(Icons.font_download_rounded, '字体', _buildTitleFontDropdown())),
                        const SizedBox(height: 10),
                        _wrapDisabled(_buildSettingRow(Icons.format_size_rounded, '字号', _buildTitleFontSizeDropdown())),
                        const SizedBox(height: 10),
                        _wrapDisabled(_buildSettingRow(Icons.format_align_left_rounded, '对齐', _buildTitleAlignmentControl())),
                        const SizedBox(height: 10),
                        _wrapDisabled(_buildTitleColorRow(colorScheme)),
                        // 间距：与正文排版面板一致，0.1 为最小步长
                        _buildDivider(colorScheme),
                        _buildGroupLabel('间距', colorScheme),
                        const SizedBox(height: 12),
                        _buildSliderRow(
                          icon: Icons.text_fields_rounded,
                          label: '字间距',
                          value: SettingsService.instance.letterSpacing,
                          unit: 'px',
                          min: -2,
                          max: 10,
                          divisions: 120,
                          onChanged: (value) =>
                              SettingsService.instance.updateLetterSpacing(value, debounce: true),
                        ),
                        const SizedBox(height: 10),
                        _buildSliderRow(
                          icon: Icons.format_line_spacing_rounded,
                          label: '行间距',
                          value: SettingsService.instance.lineHeight,
                          unit: '×',
                          min: 1.0,
                          max: 3.0,
                          divisions: 20,
                          onChanged: (value) =>
                              SettingsService.instance.updateLineHeight(value, debounce: true),
                        ),
                        // 段落：首行缩进及其缩进方式、段间空行
                        _buildDivider(colorScheme),
                        _buildGroupLabel('段落', colorScheme),
                        const SizedBox(height: 12),
                        _buildSwitchRow(
                          icon: Icons.format_indent_increase_rounded,
                          label: '首行缩进',
                          value: SettingsService.instance.isFirstLineIndentEnabled,
                          onChanged: (value) =>
                              SettingsService.instance.updateIsFirstLineIndentEnabled(value),
                        ),
                        const SizedBox(height: 10),
                        _buildSwitchRow(
                          icon: Icons.space_bar_rounded,
                          label: '使用空格缩进',
                          value: SettingsService.instance.isFullWidthSpaceIndentEnabled,
                          // 首行缩进关闭时缩进方式无意义
                          enabled: SettingsService.instance.isFirstLineIndentEnabled,
                          onChanged: (value) =>
                              SettingsService.instance.updateIsFullWidthSpaceIndentEnabled(value),
                        ),
                        const SizedBox(height: 10),
                        _buildSwitchRow(
                          icon: Icons.wrap_text,
                          label: '自动空行',
                          value: SettingsService.instance.autoLineBreak,
                          onChanged: (value) =>
                              SettingsService.instance.updateAutoLineBreak(value),
                        ),
                        // 页面布局：原右侧栏「布局设置」并入章节格式设置
                        _buildDivider(colorScheme),
                        _buildGroupLabel('布局', colorScheme),
                        const SizedBox(height: 12),
                        _buildSwitchRow(
                          icon: Icons.title_outlined,
                          label: '显示章节标题',
                          value: SettingsService.instance.showChapterTitle,
                          onChanged: (value) =>
                              SettingsService.instance.updateShowChapterTitle(value),
                        ),
                        if (SettingsService.instance.showChapterTitle) ...[
                          const SizedBox(height: 10),
                          _buildSliderRow(
                            icon: Icons.vertical_align_top_outlined,
                            label: '章节标题顶边距',
                            value: SettingsService.instance.chapterTitleTopMargin,
                            unit: 'px',
                            min: 0,
                            max: 50,
                            divisions: 100,
                            onChanged: (value) => SettingsService.instance
                                .updateChapterTitleTopMargin(value, debounce: true),
                          ),
                        ],
                        const SizedBox(height: 10),
                        _buildSwitchRow(
                          icon: Icons.unfold_more,
                          label: '滚动条常驻',
                          value: SettingsService.instance.scrollbarAlwaysVisible,
                          onChanged: (value) =>
                              SettingsService.instance.updateScrollbarAlwaysVisible(value),
                        ),
                        const SizedBox(height: 10),
                        _buildSliderRow(
                          icon: Icons.vertical_align_top_outlined,
                          label: '顶边距',
                          value: SettingsService.instance.topMargin,
                          unit: '%',
                          min: 0,
                          max: 50,
                          divisions: 100,
                          onChanged: (value) =>
                              SettingsService.instance.updateTopMargin(value, debounce: true),
                        ),
                        const SizedBox(height: 10),
                        _buildSliderRow(
                          icon: Icons.swap_horiz,
                          label: '左右边距',
                          value: SettingsService.instance.horizontalMargin,
                          unit: '%',
                          min: 0,
                          max: 40,
                          divisions: 80,
                          onChanged: (value) => SettingsService.instance
                              .updateHorizontalMargin(value, debounce: true),
                        ),
                        const SizedBox(height: 10),
                        _buildSliderRow(
                          icon: Icons.vertical_align_bottom_outlined,
                          label: '底边距',
                          value: SettingsService.instance.bottomMargin,
                          unit: '%',
                          min: 0,
                          max: 100,
                          divisions: 100,
                          onChanged: (value) =>
                              SettingsService.instance.updateBottomMargin(value, debounce: true),
                        ),
                        // 移动端不提供纸张模式：SettingsService 在移动端读取该设置恒为关闭，
                        // 展示出来会是点击无效果的开关，因此隐藏该项
                        
                        // 显示：行间线条与高亮效果
                        _buildDivider(colorScheme),
                        _buildGroupLabel('显示', colorScheme),
                        const SizedBox(height: 12),
                        _buildSwitchRow(
                          icon: Icons.view_headline_rounded,
                          label: '行间线条',
                          value: SettingsService.instance.showLineSeparator,
                          onChanged: (value) =>
                              SettingsService.instance.updateShowLineSeparator(value),
                        ),
                        if (SettingsService.instance.showLineSeparator) ...[
                          const SizedBox(height: 10),
                          _buildSettingRow(
                            Icons.horizontal_rule,
                            '线条样式',
                            SizedBox(
                              width: _dropdownWidth,
                              child: SegmentedControl(
                                labels: const ['虚线', '实线'],
                                selectedIndex:
                                    SettingsService.instance.lineSeparatorStyle == 'solid' ? 1 : 0,
                                height: 32,
                                onChanged: (index) => SettingsService.instance
                                    .updateLineSeparatorStyle(index == 0 ? 'dashed' : 'solid'),
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          _buildSliderRow(
                            icon: Icons.opacity_outlined,
                            label: '线条不透明度',
                            value: SettingsService.instance.lineSeparatorOpacity,
                            unit: '',
                            min: 0.0,
                            max: 1.0,
                            divisions: 100,
                            onChanged: (value) => SettingsService.instance
                                .updateLineSeparatorOpacity(value, debounce: true),
                          ),
                        ],
                        const SizedBox(height: 10),
                        _buildSwitchRow(
                          icon: Icons.format_quote_rounded,
                          label: '对话高亮',
                          value: SettingsService.instance.dialogueHighlightEnabled,
                          onChanged: (value) =>
                              SettingsService.instance.updateDialogueHighlightEnabled(value),
                        ),
                        if (SettingsService.instance.dialogueHighlightEnabled) ...[
                          const SizedBox(height: 8),
                          _buildDialogueHighlightColorRow(colorScheme),
                        ],
                        const SizedBox(height: 10),
                        _buildSwitchRow(
                          icon: Icons.format_bold_rounded,
                          label: '高亮加粗',
                          value: SettingsService.instance.highlightBoldEnabled,
                          onChanged: (value) =>
                              SettingsService.instance.updateHighlightBoldEnabled(value),
                        ),
                        const SizedBox(height: 6),
                        _buildCustomHighlightRow(colorScheme),
                        const SizedBox(height: 10),
                        // 专注模式只有段落一种效果：打开即淡化非当前段落，
                        // 关闭时不产生任何淡化
                        _buildSwitchRow(
                          icon: Icons.center_focus_strong_rounded,
                          label: '专注模式',
                          value: SettingsService.instance.focusModeEnabled,
                          onChanged: (value) =>
                              SettingsService.instance.updateFocusModeEnabled(value),
                        ),
                      ],
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  /// 构建分组标签（主色竖条 + 标题文字）
  Widget _buildGroupLabel(String text, ColorScheme colorScheme) {
    return Row(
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

  /// 构建设置行（行首图标 + 设置名称，行尾控件）
  Widget _buildSettingRow(IconData icon, String label, Widget control) {
    final colorScheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: colorScheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Text(
              label,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
            ),
          ],
        ),
        control,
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

  /// 构建滑块设置项（图标 + 名称 + 当前数值，滑块独占下一行）
  Widget _buildSliderRow({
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

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 18, color: colorScheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Text(
              label,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
            ),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: colorScheme.primaryContainer.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                '${value.toStringAsFixed(1)}$unit',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colorScheme.primary,
                      fontWeight: FontWeight.w500,
                    ),
              ),
            ),
          ],
        ),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          onChanged: onChanged,
        ),
      ],
    );
  }

  /// 构建开关设置项（图标 + 名称 + 开关）
  ///
  /// [enabled] 为 false 时置灰并拦截点击，用于存在前置依赖的选项
  Widget _buildSwitchRow({
    required IconData icon,
    required String label,
    required bool value,
    required ValueChanged<bool> onChanged,
    bool enabled = true,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final Widget row = Row(
      children: [
        Icon(icon, size: 18, color: colorScheme.onSurfaceVariant),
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
    if (enabled) return row;
    return IgnorePointer(
      child: Opacity(opacity: 0.38, child: row),
    );
  }

  /// 构建对话高亮颜色行（设置名称 + 颜色指示器）
  Widget _buildDialogueHighlightColorRow(ColorScheme colorScheme) {
    return InkWell(
      onTap: () => ColorPickerDialog.show(
        context: context,
        title: '选择对话高亮颜色',
        initialColorHex: ColorUtils.getDialogueHighlightColorHexForTheme(context),
        onColorSelected: (colorHex) =>
            ColorUtils.updateDialogueHighlightColorForTheme(context, colorHex),
      ),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.color_lens_outlined, size: 18, color: colorScheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Text(
                  '高亮颜色',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
            Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: ColorUtils.getDialogueHighlightColorForTheme(context),
                shape: BoxShape.circle,
                border: Border.all(color: colorScheme.outline.withValues(alpha: 0.3)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 构建自定义高亮管理入口
  Widget _buildCustomHighlightRow(ColorScheme colorScheme) {
    return InkWell(
      onTap: () {
        // 优先使用弹出方传入的服务：卡片挂在根 Navigator 上，直接读 Provider 会失败
        final service = widget.customHighlightService ??
            ref.read(workspaceStateProvider).instance.customHighlightService;
        showCustomHighlightDialog(context: context, service: service);
      },
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.highlight_alt_rounded, size: 18, color: colorScheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Text(
                  '自定义高亮',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
            Icon(Icons.chevron_right_rounded, size: 18, color: colorScheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  /// 按大纲编辑器的可用性包装设置项
  ///
  /// 大纲编辑器下仅字体与字号生效，其余设置项拦截点击并降低不透明度
  Widget _wrapDisabled(Widget child) {
    if (!widget.isOutline) return child;
    return IgnorePointer(
      child: Opacity(opacity: 0.38, child: child),
    );
  }

  /// 当前生效的字体（大纲编辑器读取大纲字体）
  String get _currentFontFamily {
    final settings = SettingsService.instance;
    return widget.isOutline ? settings.outlineFontFamily : settings.fontFamily;
  }

  /// 当前生效的字号（大纲编辑器读取大纲字号）
  String get _currentFontSize {
    final settings = SettingsService.instance;
    final double size = widget.isOutline ? settings.outlineFontSize : settings.fontSize;
    return size.toStringAsFixed(0);
  }

  /// 构建字体下拉框（默认 + 已导入字体 + 选择字体文件）
  Widget _buildFontDropdown() {
    return CustomDropdown(
      // 通过重建标记，使「选择字体文件」后下拉框回退显示当前字体
      key: ValueKey('mobile-font-$_fontDropdownNonce'),
      width: _dropdownWidth,
      height: 36,
      value: _currentFontFamily,
      items: [
        // 顶部的「默认」项，用于恢复系统默认字体
        DropdownItem(displayText: '默认', value: SettingsService.instance.defaultFontFamily),
        ...FontService().userFonts.map(
              (font) => DropdownItem(displayText: font.displayName, value: font.fontFamily),
            ),
        const DropdownItem(displayText: '选择字体文件…', value: _pickFontValue),
      ],
      onChanged: _onFontChanged,
    );
  }

  /// 构建正文字号下拉框（默认 + 连续字号）
  Widget _buildFontSizeDropdown() {
    return CustomDropdown(
      width: _dropdownWidth,
      height: 36,
      value: _currentFontSize,
      items: _buildSizeItems(minSize: widget.isOutline ? 10 : 5),
      onChanged: _onFontSizeChanged,
    );
  }

  /// 章节标题字体下拉框中「系统默认」选项的取值
  static const String _systemFontValue = '__system_font__';

  /// 当前生效的章节标题字体（null 显示为「系统默认」）
  String get _currentTitleFontFamily =>
      SettingsService.instance.chapterTitleFontFamily ?? _systemFontValue;

  /// 构建章节标题字体下拉框（系统默认 + 已导入字体 + 选择字体文件）
  ///
  /// 标题字体独立于正文字体与界面字体，默认使用系统字体
  Widget _buildTitleFontDropdown() {
    return CustomDropdown(
      // 通过重建标记，使「选择字体文件」后下拉框回退显示当前字体
      key: ValueKey('mobile-title-font-$_fontDropdownNonce'),
      width: _dropdownWidth,
      height: 36,
      value: _currentTitleFontFamily,
      items: [
        const DropdownItem(displayText: '系统默认', value: _systemFontValue),
        ...FontService().userFonts.map(
              (font) => DropdownItem(displayText: font.displayName, value: font.fontFamily),
            ),
        const DropdownItem(displayText: '选择字体文件…', value: _pickFontValue),
      ],
      onChanged: _onTitleFontChanged,
    );
  }

  /// 处理章节标题字体选择
  Future<void> _onTitleFontChanged(String value) async {
    if (value == _pickFontValue) {
      await _pickTitleFontFile();
      return;
    }
    // 选择「系统默认」时清空字体，恢复跟随系统
    await SettingsService.instance.updateChapterTitleFontFamily(
      value == _systemFontValue ? null : value,
    );
  }

  /// 构建标题字号下拉框（默认 + 连续字号）
  Widget _buildTitleFontSizeDropdown() {
    return CustomDropdown(
      width: _dropdownWidth,
      height: 36,
      value: SettingsService.instance.chapterTitleFontSize.toStringAsFixed(0),
      items: _buildSizeItems(minSize: 12, maxSize: 48),
      onChanged: _onTitleFontSizeChanged,
    );
  }

  /// 构建标题对齐方式分段选择器（居中 / 向左）
  Widget _buildTitleAlignmentControl() {
    // 向左对齐位于分段选择器的第二个选项
    final bool isLeftAligned = SettingsService.instance.isChapterTitleLeftAligned;
    return SizedBox(
      width: _dropdownWidth,
      child: SegmentedControl(
        labels: const ['居中', '向左'],
        selectedIndex: isLeftAligned ? 1 : 0,
        height: 32,
        onChanged: (index) => SettingsService.instance.updateChapterTitleAlignment(index == 1),
      ),
    );
  }

  /// 构建字号选项（默认 + [minSize] 到 [maxSize] 的连续整数字号）
  List<DropdownItem> _buildSizeItems({required int minSize, int maxSize = 72}) {
    return [
      const DropdownItem(displayText: '默认', value: _defaultSizeValue),
      ...List.generate(maxSize - minSize + 1, (index) {
        final size = (index + minSize).toString();
        return DropdownItem(displayText: size, value: size);
      }),
    ];
  }

  /// 处理字体选择
  Future<void> _onFontChanged(String value) async {
    if (value == _pickFontValue) {
      await _pickFontFile();
      return;
    }
    final settings = SettingsService.instance;
    if (widget.isOutline) {
      await settings.updateOutlineFontFamily(value);
    } else {
      await settings.updateFontFamily(value);
    }
  }

  /// 处理正文字号选择
  Future<void> _onFontSizeChanged(String value) async {
    final settings = SettingsService.instance;
    final double size = value == _defaultSizeValue
        ? (widget.isOutline ? settings.defaultOutlineFontSize : settings.defaultFontSize)
        : (double.tryParse(value) ?? 0);
    if (size <= 0) return;
    if (widget.isOutline) {
      await settings.updateOutlineFontSize(size);
    } else {
      await settings.updateFontSize(size);
    }
  }

  /// 处理标题字号选择
  Future<void> _onTitleFontSizeChanged(String value) async {
    final settings = SettingsService.instance;
    final double size = value == _defaultSizeValue
        ? settings.defaultChapterTitleFontSize
        : (double.tryParse(value) ?? 0);
    if (size <= 0) return;

    await settings.updateChapterTitleFontSize(size);
  }

  /// 唤起系统文件选择器导入字体文件，返回导入后的字体名称
  ///
  /// 用户取消或字体无法解析时返回 null
  Future<String?> _importFontFile() async {
    // 先重建下拉框，避免其把「选择字体文件」当作已选项停留在触发器上
    setState(() => _fontDropdownNonce++);

    PlatformFile? result;
    try {
      result = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['ttf', 'otf', 'ttc'],
      );
    } catch (e) {
      if (mounted) SnackBarService.show(context, '无法打开文件选择器');
      return null;
    }

    // 选择器可能返回空列表，此时取 single 会抛 StateError，按「未选择」处理
    final path =
        result?.path;
    if (path == null) return null; // 用户取消了选择

    final info = await ref.read(fontProvider.notifier).importFontFile(path);
    if (!mounted) return null;
    if (info == null) {
      SnackBarService.show(context, '字体文件无法解析，请更换字体文件');
      return null;
    }
    return info.fontFamily;
  }

  /// 唤起系统文件选择器导入字体文件并应用到当前编辑器
  Future<void> _pickFontFile() async {
    final family = await _importFontFile();
    if (family == null) return;
    final settings = SettingsService.instance;
    if (widget.isOutline) {
      await settings.updateOutlineFontFamily(family);
    } else {
      await settings.updateFontFamily(family);
    }
  }

  /// 唤起系统文件选择器导入字体文件并应用到章节标题
  Future<void> _pickTitleFontFile() async {
    final family = await _importFontFile();
    if (family == null) return;
    await SettingsService.instance.updateChapterTitleFontFamily(family);
  }

  /// 构建正文样式按钮行（字体颜色、加粗、斜体、下划线）
  ///
  /// 复用工具栏的按钮组件，四个按钮等距铺满整行
  Widget _buildStyleRow() {
    final settings = SettingsService.instance;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        ColorToolButton(
          tooltip: '字体颜色',
          color: ColorUtils.getFontColorForTheme(context),
          onPressed: _showFontColorPicker,
        ),
        ToggleToolButton(
          icon: Icons.format_bold_rounded,
          tooltip: '加粗',
          isSelected: settings.isBold,
          onChanged: (value) => settings.updateIsBold(value),
        ),
        ToggleToolButton(
          icon: Icons.format_italic_rounded,
          tooltip: '斜体',
          isSelected: settings.isItalic,
          onChanged: (value) => settings.updateIsItalic(value),
        ),
        ToggleToolButton(
          icon: Icons.format_underlined_rounded,
          tooltip: '下划线',
          isSelected: settings.isUnderline,
          onChanged: (value) => settings.updateIsUnderline(value),
        ),
      ],
    );
  }

  /// 构建标题颜色行（设置名称 + 颜色指示器）
  Widget _buildTitleColorRow(ColorScheme colorScheme) {
    return InkWell(
      onTap: _showTitleColorPicker,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.color_lens_outlined, size: 18, color: colorScheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Text(
                  '颜色',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
            // 颜色指示器
            Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: ColorUtils.getChapterTitleColorForTheme(context),
                shape: BoxShape.circle,
                border: Border.all(color: colorScheme.outline.withValues(alpha: 0.3)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 打开正文字体颜色选择器
  void _showFontColorPicker() {
    ColorPickerDialog.show(
      context: context,
      title: '选择正文字体颜色',
      initialColorHex: ColorUtils.getFontColorHexForTheme(context),
      onColorSelected: (colorHex) => ColorUtils.updateFontColorForTheme(context, colorHex),
    );
  }

  /// 打开章节标题颜色选择器
  void _showTitleColorPicker() {
    ColorPickerDialog.show(
      context: context,
      title: '选择章节标题颜色',
      initialColorHex: ColorUtils.getChapterTitleColorHexForTheme(context),
      onColorSelected: (colorHex) => ColorUtils.updateChapterTitleColorForTheme(context, colorHex),
    );
  }

  /// 大纲标题字体下拉框中「跟随大纲」选项的取值
  static const String _outlineFollowValue = '__outline_follow__';

  /// 当前生效的大纲标题字体（null 显示为「跟随大纲」）
  String get _currentOutlineTitleFontFamily =>
      SettingsService.instance.outlineTitleFontFamily ?? _outlineFollowValue;

  /// 构建大纲标题字体下拉框（跟随大纲 + 已导入字体 + 选择字体文件）
  Widget _buildOutlineTitleFontDropdown() {
    return CustomDropdown(
      key: ValueKey('mobile-outline-title-font-$_fontDropdownNonce'),
      width: _dropdownWidth,
      height: 36,
      value: _currentOutlineTitleFontFamily,
      items: [
        const DropdownItem(displayText: '跟随大纲', value: _outlineFollowValue),
        ...FontService().userFonts.map(
              (font) => DropdownItem(displayText: font.displayName, value: font.fontFamily),
            ),
        const DropdownItem(displayText: '选择字体文件…', value: _pickFontValue),
      ],
      onChanged: _onOutlineTitleFontChanged,
    );
  }

  /// 处理大纲标题字体选择
  Future<void> _onOutlineTitleFontChanged(String value) async {
    if (value == _pickFontValue) {
      await _pickOutlineTitleFontFile();
      return;
    }
    // 选择「跟随大纲」时清空独立字体，恢复跟随大纲编辑器字体
    await SettingsService.instance.updateOutlineTitleFontFamily(
      value == _outlineFollowValue ? null : value,
    );
  }

  /// 唤起系统文件选择器导入字体文件并应用到大纲标题
  Future<void> _pickOutlineTitleFontFile() async {
    final family = await _importFontFile();
    if (family == null) return;
    await SettingsService.instance.updateOutlineTitleFontFamily(family);
  }

  /// 构建大纲标题字号下拉框
  Widget _buildOutlineTitleFontSizeDropdown() {
    return CustomDropdown(
      width: _dropdownWidth,
      height: 36,
      value: SettingsService.instance.outlineTitleFontSize.toStringAsFixed(0),
      items: _buildSizeItems(minSize: 12, maxSize: 48),
      onChanged: _onOutlineTitleFontSizeChanged,
    );
  }

  /// 处理大纲标题字号选择
  Future<void> _onOutlineTitleFontSizeChanged(String value) async {
    final settings = SettingsService.instance;
    final double size = value == _defaultSizeValue
        ? settings.defaultOutlineTitleFontSize
        : (double.tryParse(value) ?? 0);
    if (size <= 0) return;
    await settings.updateOutlineTitleFontSize(size);
  }

  /// 构建大纲标题对齐方式分段选择器（居中 / 向左）
  Widget _buildOutlineTitleAlignmentControl() {
    final bool isLeftAligned = SettingsService.instance.isOutlineTitleLeftAligned;
    return SizedBox(
      width: _dropdownWidth,
      child: SegmentedControl(
        labels: const ['居中', '向左'],
        selectedIndex: isLeftAligned ? 1 : 0,
        height: 32,
        onChanged: (index) => SettingsService.instance.updateOutlineTitleAlignment(index == 1),
      ),
    );
  }

  /// 构建大纲标题颜色设置行
  Widget _buildOutlineTitleColorRow(ColorScheme colorScheme) {
    return InkWell(
      onTap: _showOutlineTitleColorPicker,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.color_lens_outlined, size: 18, color: colorScheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Text(
                  '颜色',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
            // 颜色指示器
            Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: ColorUtils.getOutlineTitleColorForTheme(context, colorScheme.onSurface),
                shape: BoxShape.circle,
                border: Border.all(color: colorScheme.outline.withValues(alpha: 0.3)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 打开大纲标题颜色选择器
  void _showOutlineTitleColorPicker() {
    ColorPickerDialog.show(
      context: context,
      title: '选择大纲标题颜色',
      initialColorHex: ColorUtils.getOutlineTitleColorHexForTheme(context),
      onColorSelected: (colorHex) => ColorUtils.updateOutlineTitleColorForTheme(context, colorHex),
    );
  }

  /// 构建大纲正文颜色设置行
  Widget _buildOutlineContentColorRow(ColorScheme colorScheme) {
    return InkWell(
      onTap: _showOutlineContentColorPicker,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.color_lens_outlined, size: 18, color: colorScheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Text(
                  '颜色',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
            // 颜色指示器
            Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: ColorUtils.getOutlineContentColorForTheme(context, colorScheme.onSurface),
                shape: BoxShape.circle,
                border: Border.all(color: colorScheme.outline.withValues(alpha: 0.3)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 打开大纲正文颜色选择器
  void _showOutlineContentColorPicker() {
    ColorPickerDialog.show(
      context: context,
      title: '选择大纲正文颜色',
      initialColorHex: ColorUtils.getOutlineContentColorHexForTheme(context),
      onColorSelected: (colorHex) => ColorUtils.updateOutlineContentColorForTheme(context, colorHex),
    );
  }

}
