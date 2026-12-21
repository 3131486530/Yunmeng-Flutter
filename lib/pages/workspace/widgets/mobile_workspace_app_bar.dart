import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/constants/material_icons.dart';
import 'package:yunmeng/core/providers/workspace_provider.dart';
import 'package:yunmeng/pages/workspace/toolbar/widgets/mobile_format_card.dart';
import 'package:yunmeng/pages/workspace/toolbar/widgets/mobile_tools_card.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/workspace_controller.dart';

/// 顶栏槽位图标需要展示的标签状态
///
/// 标签栏在移动端隐藏后，当前停留在哪个槽位、该槽位是否还有未保存的修改，
/// 都由顶栏图标承担表达；[title] 仅用于读屏时指明该槽位当前承载的标签。
typedef SlotTabInfo = ({String title, bool isActive, bool isModified});

/// 移动端工作台顶部操作栏
///
/// 不承载标题，仅作为操作入口条：左侧为返回书架与目录，右侧依次为格式设置、
/// 撤销、恢复、目录、工具。所有入口平时都是无边框、无底色的裸图标按钮，左右留白对称，
/// 并关闭水波纹与按压高亮，保持与主页面一致的简洁观感；
/// 入口对应的卡片或抽屉处于打开状态时，该入口以主色高亮显示。
/// 格式设置与工具入口会分别在顶部操作栏下方弹出对应卡片。
///
/// 移动端不显示标签栏，标签切换改由顶栏的章节、设定两个槽位图标承担：
/// 选中的槽位高亮，有未保存修改时图标带圆点；与其余图标一致，长按只弹出图标名称。
class MobileWorkspaceAppBar extends ConsumerStatefulWidget {
  /// 内容区高度（不含顶部状态栏安全区）
  static const double contentHeight = 52;

  /// 图标按钮的点击热区边长
  static const double _buttonSize = 44;

  /// 图标大小
  static const double _iconSize = 22;

  /// 操作栏左右留白
  static const double _horizontalPadding = 4;

  /// 不可用状态下图标的透明度
  static const double _disabledOpacity = 0.38;

  /// 卡片与顶部操作栏之间的间距
  static const double _cardGap = 0;

  /// 卡片与屏幕底部之间的留白，作为卡片高度自适应时的下边界
  static const double _cardBottomMargin = 24;

  /// 返回书架
  final VoidCallback onBack;

  /// 撤销
  final VoidCallback onUndo;

  /// 恢复
  final VoidCallback onRedo;

  /// 打开目录抽屉
  final VoidCallback onContents;

  /// 当前是否可撤销，false 时撤销按钮呈禁用态
  final bool canUndo;

  /// 当前是否可重做，false 时恢复按钮呈禁用态
  final bool canRedo;

  /// 目录抽屉当前是否打开，打开时目录入口高亮
  final bool isContentsSelected;

  /// 章节槽位的标签状态，null 表示该槽位没有打开的标签（图标灰显且不可点）
  final SlotTabInfo? chapterSlot;

  /// 设定槽位的标签状态，null 表示该槽位没有打开的标签（图标灰显且不可点）
  final SlotTabInfo? settingSlot;

  /// 切到章节槽位的标签
  final VoidCallback? onSwitchChapter;

  /// 切到设定槽位的标签
  final VoidCallback? onSwitchSetting;

  const MobileWorkspaceAppBar({
    super.key,
    required this.onBack,
    required this.onUndo,
    required this.onRedo,
    required this.onContents,
    this.canUndo = false,
    this.canRedo = false,
    this.isContentsSelected = false,
    this.chapterSlot,
    this.settingSlot,
    this.onSwitchChapter,
    this.onSwitchSetting,
  });

  @override
  ConsumerState<MobileWorkspaceAppBar> createState() => _MobileWorkspaceAppBarState();
}

class _MobileWorkspaceAppBarState extends ConsumerState<MobileWorkspaceAppBar> {
  /// 格式设置卡片是否打开，打开期间格式设置入口保持高亮
  bool _isFormatCardOpen = false;

  /// 工具卡片是否打开，打开期间工具入口保持高亮
  bool _isToolsCardOpen = false;

  @override
  Widget build(BuildContext context) {
    // 顶栏用 Material 3 卡片承载，与统计页等卡片保持同一视觉语言；
    // 它与状态栏、编辑区上下相连，所以去掉卡片圆角，仅保留卡片底色与投影
    return Card(
      margin: EdgeInsets.zero,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.zero),
      child: SafeArea(
        top: true,
        bottom: false,
        left: false,
        right: false,
        child: SizedBox(
          height: MobileWorkspaceAppBar.contentHeight,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: MobileWorkspaceAppBar._horizontalPadding),
            // 八个入口在 360dp 及更窄的屏幕上按可用宽度等比收缩，避免固定热区把行挤溢出
            child: LayoutBuilder(
              builder: (context, constraints) {
                const int buttonCount = 8;
                // 这里的 maxWidth 已是扣掉左右留白后的可用宽度
                final double available = math.max(0.0, constraints.maxWidth);
                final double buttonWidth = math.min(
                  MobileWorkspaceAppBar._buttonSize,
                  available / buttonCount,
                );

                return Row(
                  children: [
                    // 返回书架
                    _BarIconButton(
                      icon: Icons.arrow_back,
                      tooltip: '返回书架',
                      width: buttonWidth,
                      onPressed: widget.onBack,
                    ),

                    // 目录入口：与撤销/恢复同处左侧
                    _BarIconButton(
                      icon: Icons.article_outlined,
                      tooltip: '目录',
                      width: buttonWidth,
                      isSelected: widget.isContentsSelected,
                      onPressed: widget.onContents,
                    ),

                    const Spacer(),

                    // 右侧操作入口，等距排列
                    _BarIconButton(
                      icon: Icons.text_fields_rounded,
                      tooltip: '格式设置',
                      width: buttonWidth,
                      isSelected: _isFormatCardOpen,
                      onPressed: () => _showFormatCard(context),
                    ),
                    _BarIconButton(
                      icon: MaterialIcons.undo,
                      tooltip: '撤销',
                      width: buttonWidth,
                      onPressed: widget.canUndo
                          ? () {
                              widget.onUndo();
                              _restoreEditorFocus();
                            }
                          : null,
                    ),
                    _BarIconButton(
                      icon: MaterialIcons.redo,
                      tooltip: '恢复',
                      width: buttonWidth,
                      onPressed: widget.canRedo
                          ? () {
                              widget.onRedo();
                              _restoreEditorFocus();
                            }
                          : null,
                    ),
                    // 章节槽位：标签栏隐藏后由它承担「当前章节」的身份反馈与切换
                    _SlotIconButton(
                      icon: Icons.menu_book_outlined,
                      label: '章节',
                      width: buttonWidth,
                      slot: widget.chapterSlot,
                      onTap: widget.onSwitchChapter,
                    ),
                    // 设定槽位：图标沿用大纲编辑器入口，历史备份预览按来源归入所在槽位
                    _SlotIconButton(
                      icon: Icons.account_tree_outlined,
                      label: '设定',
                      width: buttonWidth,
                      slot: widget.settingSlot,
                      onTap: widget.onSwitchSetting,
                    ),
                    _BarIconButton(
                      icon: Icons.dashboard_rounded,
                      tooltip: '工具',
                      width: buttonWidth,
                      isSelected: _isToolsCardOpen,
                      onPressed: () => _showToolsCard(context),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  /// 顶部快捷键操作结束后把光标还给编辑器
  ///
  /// 撤销、恢复、格式卡片关闭等操作会因点击按钮而使编辑器失焦，
  /// 这里统一按最近一次聚焦的编辑位置恢复，键盘随之重新弹出。
  void _restoreEditorFocus() {
    if (!mounted) return;
    ref.read(workspaceStateProvider).instance.restoreEditorFocus();
  }

  /// 计算卡片在顶部操作栏下方的弹出位置与可用高度
  ///
  /// 卡片靠屏幕右侧显示，顶端对齐顶部操作栏的下边缘；
  /// [maxWidth] 为卡片声明的最大宽度，[screenMargin] 为卡片与屏幕左右边缘的最小留白。
  /// 可用高度取操作栏下边缘与屏幕底部留白之间的剩余空间，超出部分由卡片内部滚动
  ({double left, double top, double maxHeight})? _resolveCardLayout(
    BuildContext context, {
    required double maxWidth,
    required double screenMargin,
  }) {
    final barBox = context.findRenderObject() as RenderBox?;
    if (barBox == null) return null;

    final screenSize = MediaQuery.sizeOf(context);
    final cardWidth = math.min(maxWidth, screenSize.width - screenMargin * 2);
    final cardTop =
        barBox.localToGlobal(Offset(0, barBox.size.height)).dy + MobileWorkspaceAppBar._cardGap;

    // 卡片下边缘最多落到「屏幕底部减去留白」处，保证卡片不会超出屏幕
    final double maxHeight =
        math.max(0.0, screenSize.height - cardTop - MobileWorkspaceAppBar._cardBottomMargin);

    return (
      left: screenSize.width - screenMargin - cardWidth,
      top: cardTop,
      maxHeight: maxHeight,
    );
  }

  /// 在顶部操作栏下方弹出格式设置卡片
  ///
  /// 卡片以透明遮罩的弹窗承载：点击卡片之外的区域仅关闭卡片，
  /// 并拦截该次点击，避免误触浮层下方的编辑器。
  /// 卡片打开期间对应入口保持高亮，关闭后恢复
  Future<void> _showFormatCard(BuildContext context) async {
    final layout = _resolveCardLayout(
      context,
      maxWidth: MobileFormatCard.maxWidth,
      screenMargin: MobileFormatCard.screenMargin,
    );
    if (layout == null) return;

    // 当前标签页是否使用大纲编辑器，决定卡片作用于正文还是大纲
    final bool isOutline = ref.read(workspaceStateProvider).instance.currentTab?.usesOutlineEditor ?? false;
    final customHighlightService = ref.read(workspaceStateProvider).instance.customHighlightService;

    setState(() => _isFormatCardOpen = true);
    await showGeneralDialog<void>(
      transitionDuration: Duration.zero,
      context: context,
      barrierDismissible: true,
      barrierColor: Colors.transparent,
      barrierLabel: '关闭格式设置',
      pageBuilder: (_, _, _) => Stack(
        children: [
          Positioned(
            left: layout.left,
            top: layout.top,
            child: MobileFormatCard(
              isOutline: isOutline,
              maxHeight: layout.maxHeight,
              customHighlightService: customHighlightService,
            ),
          ),
        ],
      ),
    );
    if (!mounted) return;
    setState(() => _isFormatCardOpen = false);
    // 卡片收起后把光标还给编辑器，避免点过顶部快捷键就无法继续输入
    _restoreEditorFocus();
  }

  /// 在顶部操作栏下方弹出工具卡片
  ///
  /// 卡片以透明遮罩的弹窗承载：点击卡片之外的区域仅关闭卡片，并拦截该次点击，
  /// 避免误触浮层下方的编辑器。卡片打开期间对应入口保持高亮，
  /// 卡片关闭后执行所选动作
  Future<void> _showToolsCard(BuildContext context) async {
    final layout = _resolveCardLayout(
      context,
      maxWidth: MobileToolsCard.maxWidth,
      screenMargin: MobileToolsCard.screenMargin,
    );
    if (layout == null) return;

    // 卡片通过弹窗返回值回传所选动作，遮罩点击关闭时返回 null
    // 弹窗卡片的 context 不在工作台 Provider 之下，故由操作栏读取标签页类型后透传，
    // 供卡片决定章节专属动作是否可用
    final bool isChapterTab =
        ref.read(workspaceStateProvider).instance.currentTab?.type == EditorTabType.chapter;
    setState(() => _isToolsCardOpen = true);
    final action = await showGeneralDialog<MobileToolAction>(
      transitionDuration: Duration.zero,
      context: context,
      barrierDismissible: true,
      barrierColor: Colors.transparent,
      barrierLabel: '关闭工具',
      pageBuilder: (dialogContext, _, _) => Stack(
        children: [
          Positioned(
            left: layout.left,
            top: layout.top,
            child: MobileToolsCard(
              onSelected: (selected) => Navigator.of(dialogContext).pop(selected),
              isChapterTab: isChapterTab,
              maxHeight: layout.maxHeight,
            ),
          ),
        ],
      ),
    );
    if (!mounted) return;
    setState(() => _isToolsCardOpen = false);

    // 点遮罩仅关闭卡片：光标归位；选中动作则由动作自身决定焦点去向
    if (action == null || !context.mounted) {
      _restoreEditorFocus();
      // 卡片关闭动画未结束时请求的焦点会被路由吞掉，稍后补一次
      await Future<void>.delayed(const Duration(milliseconds: 32));
      if (mounted) _restoreEditorFocus();
      return;
    }
    await handleMobileToolAction(context, action);
  }
}

/// 顶栏图标按钮
///
/// 统一点击热区与图标尺寸，仅展示图标本身：无边框、无底色、无分隔线，
/// 并关闭 Material 原生的水波纹、按压高亮与悬停色。
/// [onPressed] 为 null 时自动进入禁用态，图标降低不透明度以示不可用；
/// [isSelected] 为 true 时图标以主色显示表示选中
class _BarIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool isSelected;

  /// 热区宽度，窄屏时由顶栏按可用宽度收缩后传入
  final double width;

  const _BarIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.isSelected = false,
    this.width = MobileWorkspaceAppBar._buttonSize,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return IconButton(
      icon: Icon(icon, size: MobileWorkspaceAppBar._iconSize),
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      constraints: BoxConstraints.tightFor(
        width: width,
        height: MobileWorkspaceAppBar._buttonSize,
      ),
      style: ButtonStyle(
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          // 选中态使用主色
          if (isSelected) return colorScheme.primary;
          // 不可用状态降低不透明度，与可用状态形成区分
          if (states.contains(WidgetState.disabled)) {
            return colorScheme.onSurfaceVariant.withValues(alpha: MobileWorkspaceAppBar._disabledOpacity);
          }
          return colorScheme.onSurfaceVariant;
        }),
        // 关闭水波纹、按压高亮与悬停色，点击时不出现任何 Material 原生动效
        splashFactory: NoSplash.splashFactory,
        overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
      onPressed: onPressed,
    );
  }
}

/// 顶栏槽位图标按钮（章节 / 设定）
///
/// 与 [_BarIconButton] 共用热区与配色规则，但语义不同：它代表一个可切换的内容槽位，
/// 因此额外承担三项反馈 —— 停留在该槽位时高亮、有未保存修改时带圆点、空槽灰显不可点。
/// 长按行为与顶栏其余图标保持一致：只由 [Tooltip] 浮出图标名称，不再弹出关闭标签的面板。
class _SlotIconButton extends StatelessWidget {
  final IconData icon;

  /// 无障碍标签前缀（章节 / 设定），有标签时再拼上标签标题
  final String label;

  /// 热区宽度，窄屏时由顶栏按可用宽度收缩后传入
  final double width;

  /// 槽位状态，null 表示该槽位没有打开的标签
  final SlotTabInfo? slot;

  final VoidCallback? onTap;

  const _SlotIconButton({
    required this.icon,
    required this.label,
    required this.width,
    required this.slot,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final info = slot;
    final bool enabled = info != null;

    // 空槽用与禁用态相同的不透明度灰显；有标签时选中态取主色
    final Color color = info == null
        ? colorScheme.onSurfaceVariant.withValues(
            alpha: MobileWorkspaceAppBar._disabledOpacity,
          )
        : (info.isActive ? colorScheme.primary : colorScheme.onSurfaceVariant);

    return Tooltip(
      // 与顶栏其余图标一致：长按只浮出图标名称，不承载任何关闭动作
      message: label,
      excludeFromSemantics: true,
      child: SizedBox(
        width: width,
        height: MobileWorkspaceAppBar._buttonSize,
        child: Semantics(
          label: info == null ? label : '$label：${info.title}',
          button: true,
          enabled: enabled,
          child: Stack(
            alignment: Alignment.center,
            children: [
              InkWell(
                onTap: enabled ? onTap : null,
                splashFactory: NoSplash.splashFactory,
                highlightColor: Colors.transparent,
                hoverColor: Colors.transparent,
                child: SizedBox.expand(
                  child: Icon(
                    icon,
                    size: MobileWorkspaceAppBar._iconSize,
                    color: color,
                  ),
                ),
              ),
              // 未保存圆点：标签栏隐藏后，这是唯一还能表达「有改动没保存」的位置
              if (info?.isModified ?? false)
                Positioned(
                  top: 8,
                  right: 8,
                  child: Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: colorScheme.primary,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
