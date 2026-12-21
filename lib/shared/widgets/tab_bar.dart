import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:yunmeng/core/constants/constants.dart';
import 'package:yunmeng/core/providers/workspace_provider.dart';
import 'package:yunmeng/core/theme/tab_colors.dart';
import 'package:yunmeng/core/utils/tab_close_guard.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/shared/widgets/qw_tooltip.dart';

// ============================================================
// 标签页组件模块
// ============================================================

// ============================================================
// 1. HoverableTabButton - 带修改标记的标签页按钮
// ============================================================

/// 标签页按钮
///
/// 根据标签页的修改状态显示不同的内容：
/// - 已修改时：优先显示修改标记（圆点），悬停在按钮上时变成关闭按钮
/// - 未修改时：标签页悬停或按钮悬停时显示关闭按钮，否则显示空白占位
class HoverableTabButton extends StatefulWidget {
  /// 是否已修改
  final bool isModified;

  /// 是否选中
  final bool isSelected;

  /// 整个标签页是否被悬停
  final bool isTabHovered;

  /// 正常状态颜色
  final Color normalColor;

  /// 悬停状态颜色（关闭按钮悬停时的背景色）
  final Color hoverColor;

  /// 关闭回调
  final VoidCallback onClose;

  /// 是否使用紧凑尺寸（移动端窄屏下整体收缩按钮）
  final bool compact;

  const HoverableTabButton({
    super.key,
    required this.isModified,
    required this.isSelected,
    required this.isTabHovered,
    required this.normalColor,
    required this.hoverColor,
    required this.onClose,
    this.compact = false,
  });

  @override
  State<HoverableTabButton> createState() => _HoverableTabButtonState();
}

class _HoverableTabButtonState extends State<HoverableTabButton> {
  /// 按钮是否被悬停
  bool _isButtonHovered = false;

  /// 按钮尺寸
  double get _buttonSize => widget.compact ? 20 : 24;

  /// 关闭图标尺寸
  double get _closeIconSize => widget.compact ? 12 : 12;

  /// 关闭按钮悬停背景圆尺寸
  double get _hoverCircleSize => widget.compact ? 16 : 16;

  @override
  Widget build(BuildContext context) {
    // 判断是否应该显示关闭按钮
    // 1. 选中的标签页始终显示关闭按钮
    // 2. 按钮本身被悬停时显示关闭按钮
    // 3. 非选中标签页被悬停且未修改时显示关闭按钮
    // 选中标签不再显示关闭按钮（×），避免与"隐藏选中标签标题"后的窄条挤出按钮；
    // 关闭仍可通过鼠标中键完成。
    final shouldShowClose =
        !widget.isSelected && (_isButtonHovered || (widget.isTabHovered && !widget.isModified));

    if (widget.isModified && !_isButtonHovered) {
      // 已修改状态：优先显示修改标记，只有按钮悬停时才变成关闭按钮
      return _buildModifiedMark();
    } else if (shouldShowClose) {
      // 需要显示关闭按钮
      return _buildCloseButton();
    } else {
      // 其他情况显示空白占位
      return _buildPlaceholder();
    }
  }

  /// 构建修改标记位置
  ///
  /// 未保存不再绘制圆点，只保留与按钮等大的空白命中区：
  /// 标签宽度不随保存状态变化，悬停时仍可切换到关闭按钮
  Widget _buildModifiedMark() {
    return MouseRegion(
      onEnter: (_) => setState(() => _isButtonHovered = true),
      onExit: (_) => setState(() => _isButtonHovered = false),
      child: GestureDetector(
        onTap: widget.onClose,
        child: SizedBox(width: _buttonSize, height: _buttonSize),
      ),
    );
  }

  /// 构建关闭按钮
  Widget _buildCloseButton() {
    return MouseRegion(
      onEnter: (_) => setState(() => _isButtonHovered = true),
      onExit: (_) => setState(() => _isButtonHovered = false),
      child: GestureDetector(
        onTap: widget.onClose,
        child: SizedBox(
          width: _buttonSize,
          height: _buttonSize,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Icon(Icons.close, size: _closeIconSize, color: widget.normalColor),
              AnimatedContainer(
                duration: Duration.zero,
                width: _isButtonHovered ? _hoverCircleSize : 0,
                height: _isButtonHovered ? _hoverCircleSize : 0,
                decoration: BoxDecoration(shape: BoxShape.circle, color: widget.hoverColor.withAlpha(25)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 构建空白占位
  Widget _buildPlaceholder() {
    return SizedBox(width: _buttonSize);
  }
}

// ============================================================
// 2. TabItem - 单个标签页项
// ============================================================

/// 标签页项组件
///
/// 显示单个标签页，包括：
/// - 标签页选中状态、悬停样式
/// - 修改标记显示
///
/// 配色方案说明：
/// - 选中状态：使用主色调高亮，顶部有明显的彩色指示条
/// - 未选中状态：使用柔和的灰色，视觉上退居次要位置
/// - 悬停状态：背景色微变，提供交互反馈
class TabItem extends StatefulWidget {
  /// 标签页数据
  final EditorTab tab;

  /// 标签页索引
  final int index;

  /// 是否选中
  final bool isSelected;

  /// 工作区提供者
  final WorkspaceProvider provider;

  /// 用于获取标签页位置和大小的全局键
  final GlobalKey tabKey;

  /// 是否使用紧凑尺寸（移动端窄屏下整体收缩标签页）
  final bool compact;

  /// 标签页固定宽度（紧凑模式下由父级按可用宽度均分得出：移动端为屏幕可用宽度的一半）
  final double maxWidth;

  const TabItem({
    super.key,
    required this.tab,
    required this.index,
    required this.isSelected,
    required this.provider,
    required this.tabKey,
    this.compact = false,
    this.maxWidth = 200,
  });

  @override
  State<TabItem> createState() => _TabItemState();
}

class _TabItemState extends State<TabItem> {
  /// 标签页是否被悬停
  bool _isHovered = false;

  /// 上次点击的时间戳，用于手动检测双击
  int _lastTapTime = 0;

  @override
  Widget build(BuildContext context) {
    // 从主题获取标签页配色方案
    final colors = TabColors.of(context);

    // 根据状态确定当前使用的颜色
    final bgColor = widget.isSelected ? colors.selectedBg : (_isHovered ? colors.hoverBg : colors.unselectedBg);

    final fgColor = widget.isSelected ? colors.selectedFg : (_isHovered ? colors.hoverFg : colors.unselectedFg);

    final borderColor = widget.isSelected ? colors.selectedBorder : colors.unselectedBorder;


    // 紧凑模式（移动端窄屏）使用更小的宽度约束、内边距与图标，整体收缩标签页
    // 标签页整体固定宽度：由父级统一给定，移动端为可用宽度的一半，
    // 定宽后长短标题都不再改变标签宽度，切换标签时整排零位移
    final tabWidth = widget.maxWidth;
    final paddingLeft = widget.compact ? 8.0 : 10.0;
    final iconSize = widget.compact ? 14.0 : 16.0;
    final iconGap = widget.compact ? 4.0 : 6.0;

    return MouseRegion(
      key: widget.tabKey,
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: Listener(
        onPointerDown: (event) {
          // 监听鼠标中键（滚轮）按下事件
          if (event.buttons == kMiddleMouseButton) {
            // 中键关闭同样需要走未保存确认流程
            TabCloseGuard.confirmCloseTab(
              context: context,
              provider: widget.provider,
              tabId: widget.tab.id,
            );
          }
        },
        child: GestureDetector(
          onTap: () {
            // 手动检测双击：两次点击间隔小于阈值视为双击
            final now = DateTime.now().millisecondsSinceEpoch;
            if (now - _lastTapTime < GlobalConstants.doubleTapThreshold) {
              // 双击：如果是预览模式，退出预览模式转为固定状态
              if (widget.tab.isPreview) {
                widget.provider.pinTab(widget.tab.id);
              }
              _lastTapTime = 0;
            } else {
              // 单击：切换到该标签页
              _lastTapTime = now;
              widget.provider.switchToTab(widget.index);
            }
          },
          child: AnimatedContainer(
            duration: Duration.zero,
            curve: Curves.easeOut,
            width: tabWidth,
            decoration: BoxDecoration(
              color: bgColor,
              border: Border(
                // 选中指示条已移除；保留 2 像素透明边框，维持选中/未选中标签高度一致
                top: const BorderSide(color: Colors.transparent, width: 2),
                right: BorderSide(color: borderColor, width: 1),
                bottom: BorderSide(color: widget.isSelected ? bgColor : borderColor, width: 1),
              ),
            ),
            padding: EdgeInsets.only(left: paddingLeft),
            child: Row(
              mainAxisSize: MainAxisSize.max,
              children: [
                // 图标：章节与设定标签只显示名称，不再展示前导图标；
                // 备份预览仍保留图标，用于区分只读标签
                if (widget.tab.type == EditorTabType.backupPreview) ...[
                  Icon(widget.tab.icon ?? widget.tab.defaultIcon, size: iconSize, color: fgColor),
                  SizedBox(width: iconGap),
                ],
                // 标题（鼠标悬停显示完整章节名）
                // 移动端不再注册长按提示手势，避免抢占点按与滚动
                // 标题区填满标签页剩余的固定宽度：标签整体已定宽，
                // 长短标题都不再撑开标签宽度，切换标签时整排标签零位移；
                // 超出部分省略号截断，鼠标悬停可查看完整标题。
                Expanded(
                  child: CursorTooltipTarget(
                    tooltipContent: Text(widget.tab.title),
                    showTooltip: !widget.compact,
                    child: widget.isSelected
                        ? const SizedBox.shrink()
                        : Transform(
                            transform: widget.tab.isPreview
                                ? Matrix4.skewX(-0.2)
                                : Matrix4.identity(),
                            child: Text(
                              widget.tab.title,
                              style: context.titleSmall?.copyWith(
                                color: fgColor,
                                fontWeight: FontWeight.normal,
                                fontSize: widget.tab.isPreview
                                    ? (context.titleSmall?.fontSize ?? 14) - 1
                                    : null,
                                height: 1.2,
                              ),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                          ),
                  ),
                ),
                // 修改标记或关闭按钮
                HoverableTabButton(
                  key: ValueKey('${widget.tab.id}_${widget.tab.isModified}'),
                  isModified: widget.tab.isModified,
                  isSelected: widget.isSelected,
                  isTabHovered: _isHovered,
                  normalColor: widget.isSelected ? colors.selectedFg : colors.modifiedMark,
                  hoverColor: colors.closeHoverBg,
                  compact: widget.compact,
                  // 关闭按钮：若标签页已修改，弹窗确认是否保存
                  onClose: () {
                    TabCloseGuard.confirmCloseTab(
                      context: context,
                      provider: widget.provider,
                      tabId: widget.tab.id,
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

}

// ============================================================
// 3. TabBarWidget - 标签栏整体布局
// ============================================================

/// 标签栏组件
///
/// 左右固定两栏：左栏为章节槽位、右栏为大纲设定槽位，
/// 每栏最多一个标签，各占可用宽度一半，不再横向滚动与拖拽排序：
/// - 只有一个标签时也固定停在所属一侧
/// - 标签背景铺满槽位，无外边距缝隙
class TabBarWidget extends StatefulWidget {
  /// 工作区提供者
  final WorkspaceProvider provider;

  const TabBarWidget({super.key, required this.provider});

  @override
  State<TabBarWidget> createState() => _TabBarWidgetState();
}

class _TabBarWidgetState extends State<TabBarWidget> {
  /// 标签页的 GlobalKey 映射表（标签页ID -> GlobalKey）
  final Map<String, GlobalKey> _tabKeys = {};

  /// 获取或创建标签页的 GlobalKey
  GlobalKey _getTabKey(String tabId) {
    return _tabKeys.putIfAbsent(tabId, () => GlobalKey());
  }

  @override
  Widget build(BuildContext context) {
    // 从 AppTheme 获取标签页颜色配置
    final colorScheme = Theme.of(context).colorScheme;

    // 移动端窄屏下收缩标签栏高度，整体压缩标签页的纵向尺寸
    final barHeight = 30.0;

    // 左栏固定为章节槽位、右栏固定为大纲设定槽位：
    // 每个槽位最多只有一个标签，顺序由槽位而非用户拖拽决定，
    // 因此标签栏不再需要横向滚动，也不再需要拖拽排序
    final chapterTab = widget.provider.chapterSlotTab;
    final settingTab = widget.provider.settingSlotTab;

    return Container(
      height: barHeight,
      color: colorScheme.surface,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 左右两栏各占可用宽度的一半：只有一个标签时也固定停在所属一侧
          final slotWidth = constraints.maxWidth / 2;

          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: slotWidth, child: _buildSlot(context, chapterTab, slotWidth)),
              SizedBox(width: slotWidth, child: _buildSlot(context, settingTab, slotWidth)),
            ],
          );
        },
      ),
    );
  }

  /// 构建单个标签槽位
  ///
  /// 每个槽位最多渲染一个标签；槽位空闲时保持空白占位，
  /// 保证左右栏宽度恒定、章节标签永远在左、大纲设定标签永远在右
  Widget _buildSlot(BuildContext context, EditorTab? tab, double slotWidth) {
    if (tab == null) return const SizedBox.shrink();

    final index = widget.provider.openedTabs.indexOf(tab);
    if (index < 0) return const SizedBox.shrink();

    return TabItem(
      tab: tab,
      index: index,
      isSelected: widget.provider.currentTabIndex == index,
      provider: widget.provider,
      tabKey: _getTabKey(tab.id),
      compact: true,
      maxWidth: slotWidth,
    );
  }

}
