import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/utils/bottom_overlay.dart';
import 'package:yunmeng/core/utils/soft_keyboard.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/shared/widgets/qw_text_field.dart';

/// 普通标题栏关闭按钮的图标尺寸
///
/// 普通标题栏只有一行标题，使用小号关闭按钮保持标题栏紧凑
const double _closeIconSize = 20;

/// 普通标题栏关闭按钮的内边距
///
/// 为水波纹留出少量空间，避免悬浮与点击外轮廓紧贴图标
const EdgeInsets _closePadding = EdgeInsets.all(2);

/// 含图标或副标题的标题栏关闭按钮的图标尺寸
///
/// 该结构下标题区域纵向较高，使用大号关闭按钮与标题保持视觉平衡
const double _largeCloseIconSize = 22;

/// 含图标或副标题的标题栏关闭按钮的内边距
const EdgeInsets _largeClosePadding = EdgeInsets.all(3);

/// 通用弹窗外壳
///
/// 提供可拖拽、圆角、阴影的弹窗容器
/// [adaptiveHeight] 是否自适应高度，为 true 时 height 作为最大高度（移动端放宽至屏幕可用高度）
/// [anchorTop] 是否锚定顶部，为 true 时高度变化仅调整底部，顶部位置不变（需配合 adaptiveHeight 使用）
/// [draggable] 是否允许拖拽，默认为 true；移动端始终禁用拖拽
/// [dialogInteractiveNotifier] 动态控制对话框的交互状态（拖拽和关闭），为 false 时禁止拖拽和点击遮罩关闭
/// [titleIcon] 标题栏图标，为空时标题栏只显示主标题
/// [titleAction] 标题文字右侧的操作组件（如帮助按钮），为空时不显示
/// [subtitle] 标题栏副标题，为空时不显示副标题
///
/// 移动端会将弹窗宽度收窄至左右两侧各留出 固定 的间距
Future<T?> showDialogBase<T>({
  required BuildContext context,
  required String title,
  required Widget content,
  IconData? titleIcon,
  Widget? titleAction,
  String? subtitle,
  double width = 400,
  double height = 300,
  bool showCloseButton = true,
  bool adaptiveHeight = false,
  bool anchorTop = false,
  double borderRadius = 12,
  double titleFontSize = 16,
  bool barrierDismissible = true,
  bool draggable = true,
  ValueListenable<bool>? dialogInteractiveNotifier,
}) async {
  // 移动端统一改为底部浮动面板：样式与随机取名面板完全一致（贴底、四周留白、
  // 圆角 14、elevation 4、淡入），从屏幕底部浮出，单手可达，关闭后光标归位。
  // 所有浮层统一走焦点保护：先挂起输入框的取焦能力、收起输入法并等
  // 键盘占位真正归零再弹，否则面板会被输入法顶起又落下；关闭后按打开前的
  // 节点归还焦点，避免退回正文把标题刚拿到的焦点抢走。
  {
    return _showMobileFloatingPanel<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      child: _MobileDialogSheet(
        title: title,
        content: content,
        titleIcon: titleIcon,
        titleAction: titleAction,
        subtitle: subtitle,
        height: height,
        showCloseButton: showCloseButton,
        adaptiveHeight: adaptiveHeight,
        titleFontSize: titleFontSize,
        dialogInteractiveNotifier: dialogInteractiveNotifier,
      ),
    );
  }

}

/// 移动端浮动面板的四周留白
///
/// 面板不贴边，左右与底部各留出该间距，与随机取名面板保持一致
const double _mobilePanelMargin = 12;

/// 移动端浮动面板的圆角
const double _mobilePanelRadius = 14;

/// 移动端浮动面板的最大宽度
const double _mobilePanelMaxWidth = 520;

/// 移动端浮动面板的最大高度占屏幕高度的比例
const double _mobilePanelMaxHeightRatio = 0.68;

/// 移动端浮动面板的开合动画时长
///
/// 全局要求界面进出不带过渡动画，因此时长置零，
/// 面板与随键盘上移的间距变化都直接到位
const Duration _mobilePanelTransition = Duration.zero;

/// 显示移动端浮动面板
///
/// 外观与随机取名面板完全一致：贴底浮出、四周留白 [_mobilePanelMargin]、
/// 圆角 [_mobilePanelRadius]、elevation 4、160ms 淡入、黑色 12% 浅遮罩，
/// 并随输入法高度整体上移，保证输入框与底部按钮不被遮挡。
Future<T?> _showMobileFloatingPanel<T>({
  required BuildContext context,
  required Widget child,
  bool barrierDismissible = true,
}) {
  return runWithOverlayFocusGuard<T>(
    context: context,
    present: (BuildContext overlayContext) => showGeneralDialog<T>(
      context: overlayContext,
      barrierDismissible: barrierDismissible,
      barrierLabel: '关闭面板',
      barrierColor: Colors.black.withValues(alpha: 0.12),
      transitionDuration: _mobilePanelTransition,
      pageBuilder:
          (
            BuildContext dialogContext,
            Animation<double> animation,
            Animation<double> secondaryAnimation,
          ) {
            final Size screen = MediaQuery.sizeOf(dialogContext);
            final double keyboard = MediaQuery.viewInsetsOf(dialogContext)
                .bottom;
            return Align(
              alignment: Alignment.bottomCenter,
              child: AnimatedPadding(
                duration: Duration.zero,
                curve: Curves.easeOut,
                padding: EdgeInsets.only(
                  left: _mobilePanelMargin,
                  right: _mobilePanelMargin,
                  // 键盘弹起时整体上移到键盘顶部之上
                  bottom: _mobilePanelMargin + keyboard,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: _mobilePanelMaxWidth,
                    maxHeight: screen.height * _mobilePanelMaxHeightRatio,
                  ),
                  child: Material(
                    color: Theme.of(dialogContext).colorScheme.surface,
                    elevation: 4,
                    borderRadius: BorderRadius.circular(_mobilePanelRadius),
                    clipBehavior: Clip.antiAlias,
                    child: child,
                  ),
                ),
              ),
            );
          },
      transitionBuilder:
          (
            BuildContext context,
            Animation<double> animation,
            Animation<double> secondaryAnimation,
            Widget dialogChild,
          ) => FadeTransition(
            opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
            child: dialogChild,
          ),
    ),
  );
}

/// 移动端底部浮动面板外壳
///
/// 由 [showDialogBase] 在移动端使用：从屏幕底部滑出、顶部圆角、带拖拽指示条，
/// 标题栏与弹窗保持一致（标题、图标、副标题、右侧操作与关闭按钮），
/// 内容区按 [adaptiveHeight] 决定自适应高度还是填满面板高度。
class _MobileDialogSheet extends StatelessWidget {
  final String title;
  final Widget content;
  final IconData? titleIcon;
  final Widget? titleAction;
  final String? subtitle;
  final double height;
  final bool showCloseButton;
  final bool adaptiveHeight;
  final double titleFontSize;
  final ValueListenable<bool>? dialogInteractiveNotifier;

  const _MobileDialogSheet({
    required this.title,
    required this.content,
    this.titleIcon,
    this.titleAction,
    this.subtitle,
    required this.height,
    required this.showCloseButton,
    required this.adaptiveHeight,
    required this.titleFontSize,
    this.dialogInteractiveNotifier,
  });

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final Size screenSize = MediaQuery.sizeOf(context);

    // 面板最高不超过屏幕的 68%，与外壳（随机取名面板同款）的高度上限保持一致
    final double maxHeight = math.max(
      120,
      screenSize.height * _mobilePanelMaxHeightRatio,
    );
    final double panelHeight = math.min(height, maxHeight);

    /// 按交互状态组装面板：生成中禁用关闭，避免中途关掉面板
    Widget buildShell(bool interactive) {
      return SizedBox(
        width: double.infinity,
        height: adaptiveHeight ? null : panelHeight,
        child: Column(
          mainAxisSize: adaptiveHeight ? MainAxisSize.min : MainAxisSize.max,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildTitleBar(context, colorScheme, interactive),
            Flexible(
              child: adaptiveHeight
                  ? SingleChildScrollView(child: content)
                  : Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: content,
                    ),
            ),
          ],
        ),
      );
    }

    final ValueListenable<bool>? interactiveNotifier =
        dialogInteractiveNotifier;
    final Widget body = interactiveNotifier == null
        ? buildShell(true)
        : ValueListenableBuilder<bool>(
            valueListenable: interactiveNotifier,
            builder: (builderContext, value, _) => buildShell(value),
          );

    // 外壳（浮动面板）已处理四周留白与输入法让位，这里只需避开底部系统手势区
    return SafeArea(top: false, child: body);
  }

  /// 标题栏
  ///
  /// 无标题时仅保留关闭按钮，避免出现空白横条
  Widget _buildTitleBar(
    BuildContext context,
    ColorScheme colorScheme,
    bool interactive,
  ) {
    final bool hasTitleArea =
        title.isNotEmpty || titleIcon != null || subtitle != null;
    final VoidCallback? closeAction = showCloseButton && interactive
        ? () async {
            // 关闭前先收起输入法，避免弹窗消失时键盘先弹出再收起
            await dismissSoftKeyboard();
            if (context.mounted) Navigator.of(context).maybePop();
          }
        : null;

    if (!hasTitleArea) {
      if (!showCloseButton) return const SizedBox(height: 12);
      return Align(
        alignment: Alignment.centerRight,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(0, 8, 8, 0),
          child: DialogCloseButton(onPressed: closeAction),
        ),
      );
    }

    final Widget titleText = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: titleFontSize,
            fontWeight: FontWeight.w600,
            color: colorScheme.onSurface,
          ),
        ),
        if (subtitle != null && subtitle!.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            subtitle!,
            style: TextStyle(
              fontSize: titleFontSize - 4,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 8, 12),
      child: Row(
        children: [
          if (titleIcon != null) ...[
            Icon(titleIcon, size: 20, color: colorScheme.primary),
            const SizedBox(width: 8),
          ],
          Expanded(child: titleText),
          ?titleAction,
          if (showCloseButton)
            DialogCloseButton(onPressed: closeAction, large: subtitle != null),
        ],
      ),
    );
  }
}

/// 弹窗标题栏关闭按钮
///
/// 统一关闭按钮的图标尺寸、点击区域与水波纹样式，
/// 供统一弹窗和自绘标题栏的弹窗复用，保证各处外观一致
class DialogCloseButton extends StatelessWidget {
  /// 点击回调，为空时按钮呈禁用状态
  final VoidCallback? onPressed;

  /// 是否使用大号尺寸
  ///
  /// 标题栏带图标或副标题时纵向较高，使用大号关闭按钮与标题保持平衡
  final bool large;

  const DialogCloseButton({super.key, this.onPressed, this.large = false});

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;

    return IconButton(
      icon: Icon(
        Icons.close,
        size: large ? _largeCloseIconSize : _closeIconSize,
        // 禁用时降低图标不透明度，与可点击状态形成区分
        color: onPressed == null
            ? colorScheme.onSurfaceVariant.withValues(alpha: 0.3)
            : colorScheme.onSurfaceVariant,
      ),
      onPressed: onPressed,
      padding: large ? _largeClosePadding : _closePadding,
      constraints: const BoxConstraints(),
      hoverColor: colorScheme.onSurfaceVariant.withValues(alpha: 0.08),
      highlightColor: colorScheme.onSurfaceVariant.withValues(alpha: 0.12),
    );
  }
}

// ================= 输入对话框 =================

/// 显示输入对话框
///
/// [context] 上下文
/// [title] 标题
/// [hintText] 输入框提示文字
/// [confirmText] 确认按钮文字
/// [cancelText] 取消按钮文字
/// [initialValue] 初始值（用于编辑场景）
/// [maxLines] 输入框最大行数，大于 1 时为多行编辑
/// [allowEmpty] 是否允许提交空内容（如清空连线说明），默认不允许
/// [trimInput] 是否去除输入内容的首尾空白，默认去除；正文段落等需保留缩进时置否
/// [onConfirm] 确认回调，参数为输入的值，返回错误信息（null 表示成功）
Future<void> showInputDialog({
  required BuildContext context,
  required String title,
  String hintText = '请输入',
  String confirmText = '确定',
  String cancelText = '取消',
  String? initialValue,
  String? subtitle,
  int maxLines = 1,
  bool allowEmpty = false,
  bool trimInput = true,
  TextStyle? textStyle,
  required Future<String?> Function(String) onConfirm,
}) {
  return showDialogBase(
    context: context,
    title: title,
    width: 360,
    // 自适应高度：弹窗高度由内容自然高度决定，height 仅作为上限
    height: 260,
    adaptiveHeight: true,
    content: _InputDialogContent(
      hintText: hintText,
      confirmText: confirmText,
      cancelText: cancelText,
      initialValue: initialValue,
      subtitle: subtitle,
      maxLines: maxLines,
      textStyle: textStyle,
      allowEmpty: allowEmpty,
      trimInput: trimInput,
      onConfirm: onConfirm,
    ),
  );
}

/// 输入对话框内容
class _InputDialogContent extends StatefulWidget {
  final String hintText;
  final String confirmText;
  final String cancelText;
  final String? initialValue;
  final String? subtitle;
  final int maxLines;
  final bool allowEmpty;
  final bool trimInput;
  final TextStyle? textStyle;
  final Future<String?> Function(String) onConfirm;

  const _InputDialogContent({
    required this.hintText,
    required this.confirmText,
    required this.cancelText,
    this.initialValue,
    this.subtitle,
    this.maxLines = 1,
    this.allowEmpty = false,
    this.trimInput = true,
    this.textStyle,
    required this.onConfirm,
  });

  @override
  State<_InputDialogContent> createState() => _InputDialogContentState();
}

class _InputDialogContentState extends State<_InputDialogContent> {
  late final TextEditingController _controller;
  // 焦点节点
  final _focusNode = FocusNode();
  String? _errorMessage;
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _handleConfirm() async {
    final String raw = _controller.text;
    // 正文段落可保留首尾空白（如首行缩进），空值校验仍按去空白后的内容判断
    final String value = widget.trimInput ? raw.trim() : raw;

    if (value.trim().isEmpty && !widget.allowEmpty) {
      setState(() => _errorMessage = '请输入内容');
      return;
    }

    // 校验通过后先收起输入法：否则提交完成关闭弹窗时键盘会「弹出又收起」
    await dismissSoftKeyboard();
    if (!mounted) return;

    setState(() => _isLoading = true);

    final error = await widget.onConfirm(value);

    if (mounted) {
      if (error != null) {
        setState(() {
          _errorMessage = error;
          _isLoading = false;
        });
        // 提交失败需要继续修改，交还焦点便于直接编辑
        _focusNode.requestFocus();
      } else {
        Navigator.of(context).pop();
      }
    }
  }

  /// 取消并关闭弹窗
  ///
  /// 关闭前先收起输入法，避免键盘随焦点回落先弹出再收起
  Future<void> _handleCancel() async {
    await dismissSoftKeyboard();
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
      child: Column(
        children: [
          QwTextField(
              style: widget.textStyle ?? context.bodyLarge,
              controller: _controller,
              focusNode: _focusNode,
              autofocus: true,
              minLines: 1,
              maxLines: widget.maxLines,
              // 多行编辑时回车用于换行，单行时回车直接提交
              textInputAction: widget.maxLines > 1
                  ? TextInputAction.newline
                  : TextInputAction.done,
              decoration: InputDecoration(
                hintText: widget.hintText,
                errorText: _errorMessage,
              ),
              onChanged: (_) {
                if (_errorMessage != null) {
                  setState(() => _errorMessage = null);
                }
              },
              onSubmitted: (_) => _handleConfirm(),
            ),
          // 副标题提示
          if (widget.subtitle != null)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(6, 12, 0, 0),
                child: Text(
                  widget.subtitle!,
                  style: context.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant
                        .withValues(alpha: 0.6),
                  ),
                ),
              ),
            ),
          // 输入框与按钮之间的固定间距，避免依赖剩余空间导致不同设备下间距不一致
          const SizedBox(height: 20),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              FilledButton(
                onPressed: _isLoading ? null : _handleConfirm,
                child: _isLoading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(widget.confirmText, textAlign: TextAlign.center),
              ),
              const SizedBox(width: 12),
              TextButton(
                onPressed: _isLoading ? null : _handleCancel,
                child: Text(widget.cancelText),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ================= 确认对话框 =================

/// 确认对话框类型
enum ConfirmType {
  /// 删除类型（红色警告）
  delete,

  /// 警告类型（蓝色提示）
  warning,

  /// 信息类型（普通提示）
  info,
}

/// 显示确认对话框
///
/// [context] 上下文
/// [title] 标题
/// [description] 描述文字
/// [type] 类型（默认 info）
/// [confirmText] 确认按钮文字
/// [cancelText] 取消按钮文字（为空则只显示确认按钮）
/// [icon] 自定义图标
/// [onConfirm] 确认回调
/// [barrierDismissible] 是否允许点击弹窗外部关闭，默认允许
///
/// 返回用户的选择：点击确认按钮返回 true，取消或直接关闭返回 false
Future<bool> showConfirmDialog({
  required BuildContext context,
  required String title,
  required String description,
  ConfirmType type = ConfirmType.info,
  String confirmText = '确定',
  String? cancelText,
  IconData? icon,
  VoidCallback? onConfirm,
  bool barrierDismissible = true,
}) async {
  final confirmed = await showDialogBase<bool>(
    context: context,
    title: '',
    width: 420,
    height: 310,
    showCloseButton: false,
    adaptiveHeight: true,
    barrierDismissible: barrierDismissible,
    content: _ConfirmDialogContent(
      title: title,
      description: description,
      type: type,
      confirmText: confirmText,
      cancelText: cancelText,
      icon: icon,
      onConfirm: onConfirm,
    ),
  );
  return confirmed ?? false;
}

/// 确认对话框内容
class _ConfirmDialogContent extends StatelessWidget {
  final String title;
  final String description;
  final ConfirmType type;
  final String confirmText;
  final String? cancelText;
  final IconData? icon;
  final VoidCallback? onConfirm;

  const _ConfirmDialogContent({
    required this.title,
    required this.description,
    required this.type,
    required this.confirmText,
    this.cancelText,
    this.icon,
    this.onConfirm,
  });

  IconData _getIcon() {
    if (icon != null) return icon!;
    switch (type) {
      case ConfirmType.delete:
        return Icons.auto_delete_outlined;
      case ConfirmType.warning:
        return Icons.warning_amber_outlined;
      case ConfirmType.info:
        return Icons.info_outline;
    }
  }

  Color _getIconColor(ColorScheme colorScheme) {
    switch (type) {
      case ConfirmType.delete:
        return colorScheme.error;
      case ConfirmType.warning:
        return colorScheme.tertiary;
      case ConfirmType.info:
        return colorScheme.primary;
    }
  }

  Color _getIconBackgroundColor(ColorScheme colorScheme) {
    switch (type) {
      case ConfirmType.delete:
        return colorScheme.errorContainer.withValues(alpha: 0.5);
      case ConfirmType.warning:
        return colorScheme.tertiaryContainer.withValues(alpha: 0.5);
      case ConfirmType.info:
        return colorScheme.primaryContainer.withValues(alpha: 0.5);
    }
  }

  Color? _getConfirmButtonColor(ColorScheme colorScheme) {
    return type == ConfirmType.delete ? colorScheme.error : null;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 图标
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: _getIconBackgroundColor(colorScheme),
              shape: BoxShape.circle,
            ),
            child: Icon(
              _getIcon(),
              size: 24,
              color: _getIconColor(colorScheme),
            ),
          ),
          const SizedBox(height: 16),
          // 标题
          Text(
            title,
            style: context.titleLarge?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 16),
          // 描述
          Text(
            description,
            textAlign: TextAlign.center,
            style: context.bodyLarge?.copyWith(
              height: 1.5,
              color: colorScheme.onSurface.withValues(alpha: 0.85),
            ),
          ),
          const SizedBox(height: 20),
          // 按钮
          cancelText != null
              ? Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        onPressed: () {
                          Navigator.of(context).pop(true);
                          onConfirm?.call();
                        },
                        style: FilledButton.styleFrom(
                          backgroundColor: _getConfirmButtonColor(colorScheme),
                          padding: const EdgeInsets.symmetric(vertical: 10),
                        ),
                        child: Text(confirmText),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(context).pop(false),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                        ),
                        child: Text(cancelText!),
                      ),
                    ),
                  ],
                )
              : SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () {
                      Navigator.of(context).pop(true);
                      onConfirm?.call();
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: _getConfirmButtonColor(colorScheme),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                    child: Text(confirmText),
                  ),
                ),
        ],
      ),
    );
  }
}

// ================= 未保存确认对话框 =================

/// 未保存确认对话框结果
///
/// 用于在关闭标签页或关闭窗口前，让用户决定如何处理未保存的内容
enum UnsavedConfirmResult {
  /// 保存内容后继续关闭
  save,

  /// 不保存直接关闭（放弃修改）
  discard,

  /// 取消关闭操作
  cancel,
}

/// 显示未保存内容确认对话框
///
/// 当标签页或窗口存在未保存的修改时弹窗询问用户处理方式，
/// 提供三个按钮：保存、不保存、取消。
///
/// [context] 弹窗上下文
/// [title] 标题
/// [description] 描述文字
/// [saveText] 保存按钮文字
/// [discardText] 不保存按钮文字
/// [cancelText] 取消按钮文字
/// 返回用户选择的结果；若用户通过遮罩或 ESC 关闭则视为 [UnsavedConfirmResult.cancel]
Future<UnsavedConfirmResult> showUnsavedConfirmDialog({
  required BuildContext context,
  required String title,
  required String description,
  String saveText = '保存',
  String discardText = '不保存',
  String cancelText = '取消',
}) async {
  final result = await showDialogBase<UnsavedConfirmResult>(
    context: context,
    title: '',
    width: 420,
    height: 280,
    showCloseButton: false,
    adaptiveHeight: true,
    barrierDismissible: false,
    content: _UnsavedConfirmDialogContent(
      title: title,
      description: description,
      saveText: saveText,
      discardText: discardText,
      cancelText: cancelText,
    ),
  );
  return result ?? UnsavedConfirmResult.cancel;
}

/// 未保存确认对话框内容组件
class _UnsavedConfirmDialogContent extends StatelessWidget {
  final String title;
  final String description;
  final String saveText;
  final String discardText;
  final String cancelText;

  const _UnsavedConfirmDialogContent({
    required this.title,
    required this.description,
    required this.saveText,
    required this.discardText,
    required this.cancelText,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 图标（警告色，提示存在未保存内容）
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: colorScheme.tertiaryContainer.withValues(alpha: 0.5),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.warning_amber_outlined,
              size: 24,
              color: colorScheme.tertiary,
            ),
          ),
          const SizedBox(height: 16),
          // 标题
          Text(
            title,
            style: context.titleLarge?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 16),
          // 描述
          Text(
            description,
            textAlign: TextAlign.center,
            style: context.bodyLarge?.copyWith(
              height: 1.5,
              color: colorScheme.onSurface.withValues(alpha: 0.85),
            ),
          ),
          const SizedBox(height: 20),
          // 三按钮组：保存 / 不保存 / 取消
          Row(
            children: [
              // 保存按钮（主操作，填充色突出）
              Expanded(
                child: FilledButton(
                  onPressed: () =>
                      Navigator.of(context).pop(UnsavedConfirmResult.save),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                  ),
                  child: Text(saveText),
                ),
              ),
              const SizedBox(width: 8),
              // 不保存按钮（中性样式，提示会丢失修改）
              Expanded(
                child: OutlinedButton(
                  onPressed: () =>
                      Navigator.of(context).pop(UnsavedConfirmResult.discard),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: colorScheme.error,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                  ),
                  child: Text(discardText),
                ),
              ),
              const SizedBox(width: 8),
              // 取消按钮（弱化样式）
              Expanded(
                child: OutlinedButton(
                  onPressed: () =>
                      Navigator.of(context).pop(UnsavedConfirmResult.cancel),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                  ),
                  child: Text(cancelText),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ================= 选择列表对话框 =================

/// 选择项数据
class SelectItem {
  /// 显示文字
  final String label;

  /// 图标
  final IconData? icon;

  /// 是否禁用
  final bool disabled;

  /// 是否选中
  final bool selected;

  /// 关联的数据
  final String value;

  const SelectItem({
    required this.label,
    required this.value,
    this.icon,
    this.disabled = false,
    this.selected = false,
  });
}

/// 显示选择列表对话框
///
/// [context] 上下文
/// [title] 标题
/// [items] 选择项列表
/// [onSelected] 选择回调，参数为选中项的 value
/// [width] 弹窗宽度，默认 320
/// [height] 弹窗高度，默认 400
/// [borderRadius] 弹窗圆角，默认 12
/// [titleFontSize] 标题字体大小，默认 16
/// [itemPadding] 选项左右内边距，默认 16
/// [listPadding] 列表上下内边距，默认 12
Future<void> showSelectDialog({
  required BuildContext context,
  required String title,
  required List<SelectItem> items,
  required void Function(String) onSelected,
  double width = 320,
  double height = 400,
  double borderRadius = 12,
  double titleFontSize = 16,
  double itemPadding = 16,
  double listPadding = 12,
}) {
  return showDialogBase(
    context: context,
    title: title,
    width: width,
    height: height,
    borderRadius: borderRadius,
    titleFontSize: titleFontSize,
    content: _SelectDialogContent(
      items: items,
      onSelected: onSelected,
      itemPadding: itemPadding,
      listPadding: listPadding,
    ),
  );
}

/// 选择列表对话框内容
class _SelectDialogContent extends StatelessWidget {
  final List<SelectItem> items;
  final void Function(String) onSelected;
  final double itemPadding;
  final double listPadding;

  const _SelectDialogContent({
    required this.items,
    required this.onSelected,
    this.itemPadding = 16,
    this.listPadding = 12,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      children: [
        // 列表区域
        Expanded(
          child: ListView.builder(
            padding: EdgeInsets.symmetric(vertical: listPadding),
            itemCount: items.length,
            itemBuilder: (context, index) {
              final item = items[index];
              return Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: item.disabled
                      ? null
                      : () {
                          onSelected(item.value);
                          Navigator.of(context).pop();
                        },
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: itemPadding,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        if (item.icon != null) ...[
                          Icon(
                            item.icon,
                            size: 20,
                            color: item.disabled
                                ? colorScheme.onSurface.withValues(alpha: 0.3)
                                : colorScheme.onSurface.withValues(alpha: 0.7),
                          ),
                          const SizedBox(width: 12),
                        ],
                        Text(
                          item.label,
                          style: context.titleLarge?.copyWith(
                            fontSize: 15,
                            color: item.disabled
                                ? colorScheme.onSurface.withValues(alpha: 0.3)
                                : colorScheme.onSurface,
                          ),
                        ),
                        const Spacer(),
                        if (item.selected)
                          Icon(
                            Icons.check,
                            size: 20,
                            color: colorScheme.primary,
                          ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        // 底部取消按钮
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          child: SizedBox(
            width: double.infinity,
            child: TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
          ),
        ),
      ],
    );
  }
}

// ================= 加载中弹窗 =================

/// 显示加载中弹窗（转圈提示）
///
/// 在耗时操作执行期间显示居中的转圈动画和提示文字，
/// 用户无法通过点击遮罩关闭弹窗（barrierDismissible: false）
///
/// [context] 构建上下文
/// [message] 加载提示文字
/// 返回一个用于关闭弹窗的函数，调用者需在操作完成后手动调用以关闭弹窗
void Function() showLoadingDialog({
  required BuildContext context,
  required String message,
}) {
  // 记录 root 导航器与本次 loading 路由：调用方页面若在耗时操作期间被销毁，
  // 旧实现用调用方 context 做 pop 会失效，遮罩会永久留在 Overlay 上导致界面卡死。
  // 改为精确移除本次路由，既不受 context 生命周期影响，也不会误关其它弹窗。
  final NavigatorState navigator = Navigator.of(context, rootNavigator: true);
  ModalRoute<Object?>? loadingRoute;
  bool dismissed = false;

  showDialog<void>(
    context: context,
    // 全局无动画：加载弹窗直出直收
    animationStyle: AnimationStyle.noAnimation,
    barrierDismissible: false,
    builder: (dialogContext) {
      loadingRoute = ModalRoute.of(dialogContext);
      return PopScope(
        // 禁止通过 Esc 键、返回键、手势返回等任何方式关闭弹窗，
        // 只能由调用者通过返回的 dismissLoading 函数来关闭
        canPop: false,
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(12),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.2),
                  blurRadius: 16,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 转圈加载动画
                const SizedBox(
                  width: 32,
                  height: 32,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
                const SizedBox(height: 16),
                // 提示文字
                Text(message, style: Theme.of(context).textTheme.bodyMedium),
              ],
            ),
          ),
        ),
      );
    },
  ).whenComplete(() {
    dismissed = true;
  });

  // 返回关闭弹窗的函数，由调用者在操作完成后调用
  return () {
    if (dismissed) return;
    dismissed = true;
    final ModalRoute<Object?>? route = loadingRoute;
    if (route == null) {
      // 弹窗仍在下一帧构建时就被要求关闭：等构建完成后再精确移除
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ModalRoute<Object?>? pending = loadingRoute;
        if (pending != null && pending.isActive) {
          navigator.removeRoute(pending);
        }
      });
      return;
    }
    if (!route.isActive) return;
    navigator.removeRoute(route);
  };
}
