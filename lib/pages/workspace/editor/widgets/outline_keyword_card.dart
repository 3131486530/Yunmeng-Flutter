import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/models/outline_keyword.dart';
import 'package:yunmeng/core/services/cache_services/custom_color_cache_service.dart';
import 'package:yunmeng/core/utils/color_utils.dart';
import 'package:yunmeng/pages/workspace/editor/widgets/outline_color_palette.dart';
import 'package:yunmeng/pages/workspace/editor/widgets/outline_color_swatch_menu.dart';
import 'package:yunmeng/shared/widgets/press_scale.dart';
import 'package:yunmeng/shared/widgets/qw_dialogs.dart';
import 'package:yunmeng/shared/widgets/qw_tooltip.dart';
import 'package:yunmeng/shared/widgets/qw_text_field.dart';

/// 大纲节点关键词编辑弹窗
///
/// 以居中弹窗展示（弹窗外区域变暗），用于为节点增删关键词并设置颜色；
/// 每次增删改都立即回调 [onChanged] 写入节点并触发自动保存。
class OutlineKeywordCard extends StatefulWidget {
  /// 弹窗宽度
  static const double width = 400;

  /// 弹窗最大高度
  static const double maxHeight = 560;

  /// 节点当前绑定的关键词
  final List<OutlineKeyword> keywords;

  /// 关键词变化回调，返回被拒绝的关键词（已被其他节点绑定）
  final Set<String> Function(List<OutlineKeyword> keywords) onChanged;

  const OutlineKeywordCard({
    super.key,
    required this.keywords,
    required this.onChanged,
  });

  /// 弹出居中的关键词编辑弹窗
  static Future<void> show({
    required BuildContext context,
    required List<OutlineKeyword> keywords,
    required Set<String> Function(List<OutlineKeyword> keywords) onChanged,
  }) {
    return showDialogBase<void>(
      context: context,
      title: '节点关键词',
      subtitle: '同一关键词只能绑定一个节点',
      titleIcon: Icons.sell_outlined,
      titleAction: _buildHelpButton(context),
      titleFontSize: 15,
      width: width,
      // 高度随关键词数量自适应，超出该高度时内容整体滚动
      height: maxHeight,
      adaptiveHeight: true,
      content: OutlineKeywordCard(keywords: keywords, onChanged: onChanged),
    );
  }

  /// 构建标题栏的帮助按钮，点击弹出功能说明
  static Widget _buildHelpButton(BuildContext context) {
    return CursorTooltipTarget(
      tooltipContent: const Text('功能说明'),
      // 采用紧凑按钮与最小内边距，使图标与标题文字基线视觉对齐
      child: IconButton(
        onPressed: () => _showHelp(context),
        icon: const Icon(Icons.help_outline_rounded, size: 16),
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
        visualDensity: VisualDensity.compact,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }

  /// 弹出功能说明弹窗
  ///
  /// 说明在正文编辑器中按住 Ctrl 键悬停关键词即可预览所绑定的节点信息，
  /// 并以动图演示该交互效果。
  static Future<void> _showHelp(BuildContext context) {
    return showDialogBase<void>(
      context: context,
      title: '功能说明',
      subtitle: '在正文编辑器中快速查看绑定了关键词的节点信息',
      titleIcon: Icons.lightbulb_outline_rounded,
      titleFontSize: 15,
      width: 600,
      height: 620,
      adaptiveHeight: true,
      content: const _KeywordPreviewHelpContent(),
    );
  }

  @override
  State<OutlineKeywordCard> createState() => _OutlineKeywordCardState();
}

/// 功能说明内容
///
/// 说明关键词预览的操作方式。
class _KeywordPreviewHelpContent extends StatelessWidget {
  const _KeywordPreviewHelpContent();

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text.rich(
            TextSpan(
              style: TextStyle(
                fontSize: 13,
                height: 1.6,
                color: colorScheme.onSurface.withValues(alpha: 0.85),
              ),
              children: [
                const TextSpan(text: '为节点绑定关键词后，可在正文编辑器中按住 '),
                // 键名渲染为按键样式，与正文文字区分
                WidgetSpan(
                  alignment: PlaceholderAlignment.middle,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.surfaceContainerLowest,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: colorScheme.outlineVariant),
                    ),
                    child: Text(
                      'Ctrl',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                        letterSpacing: 0.3,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                const TextSpan(text: ' 键，将鼠标移到关键词上，预览所绑定的节点信息：'),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OutlineKeywordCardState extends State<OutlineKeywordCard> {
  /// 输入行控件高度，输入框与添加按钮保持一致
  static const double _controlHeight = 40;

  /// 关键词输入框控制器
  final TextEditingController _inputController = TextEditingController();

  /// 输入框焦点
  final FocusNode _inputFocusNode = FocusNode();

  /// 弹窗内维护的关键词列表（与节点保持同步）
  late List<OutlineKeyword> _keywords;

  /// 新关键词默认使用的颜色
  Color _selectedColor = OutlineColorPalette.colors.first.foreground;

  /// 冲突提示
  String? _message;

  @override
  void initState() {
    super.initState();
    _keywords = List<OutlineKeyword>.of(widget.keywords);
    // 打开弹窗后直接聚焦输入框，便于立即输入关键词
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _inputFocusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _inputController.dispose();
    _inputFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
          child: _buildInputRow(colorScheme),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: _buildColorRow(),
        ),
        if (_message != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
            child: Row(
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  size: 14,
                  color: colorScheme.error,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _message!,
                    style: TextStyle(fontSize: 12, color: colorScheme.error),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 14),
        Divider(
          height: 1,
          color: colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
        _buildKeywordList(colorScheme),
      ],
    );
  }

  /// 构建输入行：关键词输入框 + 添加按钮
  Widget _buildInputRow(ColorScheme colorScheme) {
    return Row(
      children: [
        Expanded(
          child: QwTextField(
              controller: _inputController,
              focusNode: _inputFocusNode,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _addKeyword(),
              onChanged: _onInputChanged,
              maxLines: 1,
              textAlignVertical: TextAlignVertical.center,
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                isDense: true,
                hintText: '输入关键词',
                hintStyle: TextStyle(
                  fontSize: 13,
                  color: colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
                ),
                filled: true,
                fillColor: colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.6,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 12,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(
                    color: colorScheme.primary,
                    width: 1.4,
                  ),
                ),
              ),
            ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          height: _controlHeight,
          child: FilledButton(
            onPressed: _addKeyword,
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              minimumSize: Size.zero,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
              textStyle: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            child: const Text('添加'),
          ),
        ),
      ],
    );
  }

  /// 构建新关键词的默认色面板（与字体、字底色选单一致）
  Widget _buildColorRow() {
    return OutlineColorSwatchMenu(
      scene: CustomColorCacheService.sceneOutlineKeyword,
      presetSwatches: [
        for (final color in OutlineColorPalette.colors)
          (color: color.foreground, name: color.name),
      ],
      pickerInitialColor: _selectedColor,
      currentColor: _selectedColor,
      enabled: true,
      pickerTitle: '自定义关键词颜色',
      showNoneSwatch: false,
      onSelected: (Color? color) {
        if (color == null) return;
        setState(() => _selectedColor = color);
      },
    );
  }

  /// 构建已绑定关键词列表
  Widget _buildKeywordList(ColorScheme colorScheme) {
    if (_keywords.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 26),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.sell_outlined,
              size: 26,
              color: colorScheme.onSurfaceVariant.withValues(alpha: 0.35),
            ),
            const SizedBox(height: 8),
            Text(
              '暂未绑定关键词',
              style: TextStyle(
                fontSize: 12,
                color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
              ),
            ),
          ],
        ),
      );
    }

    return ListView.builder(
      shrinkWrap: true,
      // 列表不单独滚动，内容超出弹窗最大高度时由弹窗外壳统一滚动
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      itemCount: _keywords.length,
      itemBuilder: (context, index) {
        final OutlineKeyword keyword = _keywords[index];
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Container(
            padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                _buildKeywordColorDot(keyword, index),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    keyword.keyword,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: colorScheme.onSurface,
                    ),
                  ),
                ),
                CursorTooltipTarget(
                  tooltipContent: const Text('移除关键词'),
                  child: IconButton(
                    onPressed: () => _removeKeyword(index),
                    icon: const Icon(Icons.close_rounded, size: 16),
                    visualDensity: VisualDensity.compact,
                    color: colorScheme.onSurfaceVariant,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 30,
                      minHeight: 30,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 构建关键词颜色圆点（点击弹出颜色选择卡片）
  Widget _buildKeywordColorDot(OutlineKeyword keyword, int index) {
    return Builder(
      builder: (dotContext) => CursorTooltipTarget(
        tooltipContent: const Text('修改颜色'),
        child: PressScale(
          onTap: () => _showColorPicker(dotContext, keyword, index),
          child: Container(
            width: 16,
            height: 16,
            decoration: BoxDecoration(
              color: keyword.color,
              shape: BoxShape.circle,
            ),
          ),
        ),
      ),
    );
  }

  /// 弹出颜色选择卡片
  ///
  /// 卡片以颜色圆点为锚点向上展开，使用与字体、字底色一致的颜色选单。
  void _showColorPicker(
    BuildContext dotContext,
    OutlineKeyword keyword,
    int index,
  ) {
    final RenderBox dotBox = dotContext.findRenderObject() as RenderBox;
    final Rect anchor = dotBox.localToGlobal(Offset.zero) & dotBox.size;

    showGeneralDialog<void>(
      context: dotContext,
      barrierDismissible: true,
      barrierLabel: '关闭颜色选择',
      barrierColor: Colors.transparent,
      transitionDuration: Duration.zero,
      pageBuilder: (dialogContext, animation, secondaryAnimation) =>
          CustomSingleChildLayout(
            delegate: _ColorPickerLayout(anchor: anchor),
            child: FadeTransition(
              opacity: animation,
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.9, end: 1).animate(
                  CurvedAnimation(
                    parent: animation,
                    curve: Curves.easeOutCubic,
                  ),
                ),
                // 以卡片底部中心为缩放原点，使卡片从颜色圆点一侧展开
                alignment: Alignment.bottomCenter,
                child: _buildColorPickerCard(dialogContext, keyword, index),
              ),
            ),
          ),
    );
  }

  /// 构建颜色选择卡片
  Widget _buildColorPickerCard(
    BuildContext dialogContext,
    OutlineKeyword keyword,
    int index,
  ) {
    final ColorScheme colorScheme = Theme.of(dialogContext).colorScheme;

    return Material(
      color: colorScheme.surfaceContainerHigh,
      elevation: 8,
      shadowColor: Colors.black.withValues(alpha: 0.25),
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: OutlineColorSwatchMenu(
          scene: CustomColorCacheService.sceneOutlineKeyword,
          presetSwatches: [
            for (final color in OutlineColorPalette.colors)
              (color: color.foreground, name: color.name),
          ],
          pickerInitialColor: keyword.color,
          currentColor: keyword.color,
          enabled: true,
          pickerTitle: '自定义关键词颜色',
          showNoneSwatch: false,
          onSelected: (Color? color) {
            if (color == null || !dialogContext.mounted) return;
            _updateColor(index, color);
            Navigator.of(dialogContext).pop();
          },
        ),
      ),
    );
  }

  /// 输入内容变化时清除上一次的冲突提示
  ///
  /// 提示只对触发它的那次输入有效，否则用户改写输入后旧红字会一直挂着。
  void _onInputChanged(String value) {
    if (_message == null) return;
    setState(() => _message = null);
  }

  /// 添加关键词
  ///
  /// 空值与当前节点内的重复关键词直接忽略；已被其他节点绑定的关键词被拒绝并提示。
  void _addKeyword() {
    final String text = _inputController.text.trim();
    if (text.isEmpty) return;
    if (_keywords.any((keyword) => keyword.keyword == text)) {
      // 与「已被其他节点绑定」保持一致的提示，避免用户误以为添加成功
      setState(() => _message = '该关键词已存在于当前节点');
      _inputController.clear();
      return;
    }

    final List<OutlineKeyword> candidate = [
      ..._keywords,
      OutlineKeyword(keyword: text, colorHex: ColorUtils.toHex(_selectedColor)),
    ];
    final Set<String> rejected = widget.onChanged(candidate);
    if (rejected.contains(text)) {
      setState(() => _message = '该关键词已被其他节点绑定');
      return;
    }

    setState(() {
      _keywords = candidate;
      _message = null;
    });
    _inputController.clear();
    _inputFocusNode.requestFocus();
  }

  /// 移除关键词
  ///
  /// 被移除的关键词不在候选列表内，必然从节点上删除；候选列表里若仍有
  /// 被其他节点抢占的关键词，它依然留在节点上，因此必须保留在列表中显示，
  /// 不能按返回值把它从列表里剔除，否则弹窗显示与节点数据不一致。
  void _removeKeyword(int index) {
    final List<OutlineKeyword> candidate = List<OutlineKeyword>.of(_keywords)
      ..removeAt(index);
    final Set<String> rejected = widget.onChanged(candidate);
    setState(() {
      _keywords = candidate;
      _message = rejected.isEmpty ? null : '部分关键词已被其他节点绑定，未能写入';
    });
  }

  /// 修改指定关键词的颜色
  ///
  /// 与增删一致地处理拒绝结果：写入失败时回退本地列表，避免弹窗展示的颜色
  /// 与节点上实际保存的颜色不一致。
  void _updateColor(int index, Color color) {
    if (index < 0 || index >= _keywords.length) return;
    final List<OutlineKeyword> candidate = List<OutlineKeyword>.of(_keywords);
    candidate[index] = candidate[index].copyWith(
      colorHex: ColorUtils.toHex(color),
    );
    final Set<String> rejected = widget.onChanged(candidate);
    setState(() {
      _keywords = candidate
          .where((keyword) => !rejected.contains(keyword.keyword))
          .toList();
      _message = rejected.isEmpty ? null : '该关键词已被其他节点绑定';
    });
  }
}

/// 颜色选择卡片的定位委托
///
/// 卡片以颜色圆点为锚点：默认位于圆点上方且水平居中，上方空间不足时翻到下方，
/// 并始终限制在屏幕范围内。
class _ColorPickerLayout extends SingleChildLayoutDelegate {
  /// 锚点（颜色圆点）的全局矩形
  final Rect anchor;

  /// 卡片与锚点之间的间距
  static const double _gap = 8;

  /// 卡片与屏幕边缘的最小间距
  static const double _margin = 12;

  const _ColorPickerLayout({required this.anchor});

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final double maxLeft = math.max(
      _margin,
      size.width - childSize.width - _margin,
    );
    final double left = (anchor.center.dx - childSize.width / 2)
        .clamp(_margin, maxLeft)
        .toDouble();
    final double above = anchor.top - childSize.height - _gap;
    final double below = anchor.bottom + _gap;
    // 上方空间不足时翻到圆点下方；上下两个落点都要限制在屏幕内，
    // 否则靠近屏幕底部的颜色圆点会把卡片顶出可视区域而无法点击
    final double maxTop = math.max(
      _margin,
      size.height - childSize.height - _margin,
    );
    final double top = (above >= _margin ? above : below)
        .clamp(_margin, maxTop)
        .toDouble();
    return Offset(left, top);
  }

  @override
  bool shouldRelayout(_ColorPickerLayout oldDelegate) =>
      oldDelegate.anchor != anchor;
}
