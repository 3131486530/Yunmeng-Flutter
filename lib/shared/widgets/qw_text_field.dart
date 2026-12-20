import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/settings_controller.dart';
import 'package:flutter/services.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/utils/color_utils.dart';
import 'package:yunmeng/core/utils/find_match_highlighter.dart';
import 'package:yunmeng/core/utils/persistent_selection.dart';
import 'package:yunmeng/shared/widgets/context_menu.dart';
import 'package:yunmeng/shared/widgets/qw_text_field_painter.dart';

Widget _qwDefaultContextMenuBuilder(
  BuildContext context,
  EditableTextState state,
) {
  if (SystemContextMenu.isSupportedByField(state)) {
    return SystemContextMenu.editableText(editableTextState: state);
  }
  return AdaptiveTextSelectionToolbar.editableText(editableTextState: state);
}

/// 带统一选区与字底色绘制的 TextField 封装
///
/// 内置选区色置透明，改由 [QwTextFieldPainter] 绘制，参数与 TextField 一一对应。
class QwTextField extends StatefulWidget {
  const QwTextField({
    super.key,
    this.groupId = EditableText,
    this.controller,
    this.focusNode,
    this.undoController,
    this.decoration = const InputDecoration(),
    this.keyboardType,
    this.textInputAction,
    this.textCapitalization = TextCapitalization.none,
    this.style,
    this.strutStyle,
    this.textAlign = TextAlign.start,
    this.textAlignVertical,
    this.textDirection,
    this.readOnly = false,
    this.showCursor,
    this.autofocus = false,
    this.statesController,
    this.obscuringCharacter = '•',
    this.obscureText = false,
    this.autocorrect,
    this.smartDashesType,
    this.smartQuotesType,
    this.enableSuggestions = true,
    this.maxLines = 1,
    this.minLines,
    this.expands = false,
    this.maxLength,
    this.maxLengthEnforcement,
    this.onChanged,
    this.onEditingComplete,
    this.onSubmitted,
    this.onAppPrivateCommand,
    this.inputFormatters,
    this.enabled,
    this.ignorePointers,
    this.cursorWidth = 2.0,
    this.cursorHeight,
    this.cursorRadius,
    this.cursorOpacityAnimates,
    this.cursorColor,
    this.cursorErrorColor,
    this.selectionColor,
    this.selectionHeightStyle,
    this.selectionWidthStyle,
    this.keyboardAppearance,
    this.scrollPadding = const EdgeInsets.all(20.0),
    this.dragStartBehavior = DragStartBehavior.start,
    this.enableInteractiveSelection,
    this.selectAllOnFocus,
    this.selectionControls,
    this.onTap,
    this.onTapAlwaysCalled = false,
    this.onTapOutside,
    this.onTapUpOutside,
    this.mouseCursor,
    this.buildCounter,
    this.scrollController,
    this.scrollPhysics,
    this.autofillHints = const <String>[],
    this.contentInsertionConfiguration,
    this.clipBehavior = Clip.hardEdge,
    this.restorationId,
    this.stylusHandwritingEnabled =
        EditableText.defaultStylusHandwritingEnabled,
    this.enableIMEPersonalizedLearning = true,
    this.contextMenuBuilder = _qwDefaultContextMenuBuilder,
    this.canRequestFocus = true,
    this.spellCheckConfiguration,
    this.magnifierConfiguration,
    this.hintLocales,
  });

  final Object groupId;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final UndoHistoryController? undoController;
  final InputDecoration decoration;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final TextCapitalization textCapitalization;
  final TextStyle? style;
  final StrutStyle? strutStyle;
  final TextAlign textAlign;
  final TextAlignVertical? textAlignVertical;
  final TextDirection? textDirection;
  final bool readOnly;
  final bool? showCursor;
  final bool autofocus;
  final WidgetStatesController? statesController;
  final String obscuringCharacter;
  final bool obscureText;
  final bool? autocorrect;
  final SmartDashesType? smartDashesType;
  final SmartQuotesType? smartQuotesType;
  final bool enableSuggestions;
  final int? maxLines;
  final int? minLines;
  final bool expands;
  final int? maxLength;
  final MaxLengthEnforcement? maxLengthEnforcement;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onEditingComplete;
  final ValueChanged<String>? onSubmitted;
  final AppPrivateCommandCallback? onAppPrivateCommand;
  final List<TextInputFormatter>? inputFormatters;
  final bool? enabled;
  final bool? ignorePointers;
  final double cursorWidth;
  final double? cursorHeight;
  final Radius? cursorRadius;
  final bool? cursorOpacityAnimates;
  final Color? cursorColor;
  final Color? cursorErrorColor;
  final Color? selectionColor;
  final ui.BoxHeightStyle? selectionHeightStyle;
  final ui.BoxWidthStyle? selectionWidthStyle;
  final Brightness? keyboardAppearance;
  final EdgeInsets scrollPadding;
  final DragStartBehavior dragStartBehavior;
  final bool? enableInteractiveSelection;
  final bool? selectAllOnFocus;
  final TextSelectionControls? selectionControls;
  final GestureTapCallback? onTap;
  final bool onTapAlwaysCalled;
  final TapRegionCallback? onTapOutside;
  final TapRegionUpCallback? onTapUpOutside;
  final MouseCursor? mouseCursor;
  final InputCounterWidgetBuilder? buildCounter;
  final ScrollController? scrollController;
  final ScrollPhysics? scrollPhysics;
  final Iterable<String>? autofillHints;
  final ContentInsertionConfiguration? contentInsertionConfiguration;
  final Clip clipBehavior;
  final String? restorationId;
  final bool stylusHandwritingEnabled;
  final bool enableIMEPersonalizedLearning;
  final EditableTextContextMenuBuilder? contextMenuBuilder;
  final bool canRequestFocus;
  final SpellCheckConfiguration? spellCheckConfiguration;
  final TextMagnifierConfiguration? magnifierConfiguration;
  final List<Locale>? hintLocales;

  @override
  State<QwTextField> createState() => _QwTextFieldState();
}

class _QwTextFieldState extends State<QwTextField>
    with SingleTickerProviderStateMixin {
  final GlobalKey _anchorKey = GlobalKey();
  final QwCaretPainter _caretPainter = QwCaretPainter();
  late final QwTextFieldPainter _painter;

  /// 呼吸式光标动画控制器：0 → 1 往返循环，映射为不透明度起伏
  late final AnimationController _breathController;

  /// 当前生效的光标模式
  QwCaretMode _caretMode = QwCaretMode.system;

  /// 正在监听的焦点节点，用于在聚焦/失焦时启停光标动画
  FocusNode? _watchedFocusNode;

  /// 是否已排入帧末贴挂任务，避免 build 反复注册回调
  bool _painterAttachScheduled = false;

  /// 设置变更订阅
  ///
  /// 本类混入 SingleTickerProviderStateMixin，无法改为 ConsumerState，
  /// 因此就近订阅 Riverpod 容器，把设置变化转发到本地重建
  ProviderSubscription<int>? _settingsSubscription;

  /// 呼吸动画一次完整起伏（亮 → 暗 → 亮）的时长
  ///
  /// 与正文编辑器（re_editor 的 _CodeCursorBlinkController）呼吸周期一致，
  /// 两端光标节奏相同才不会出现大纲忽快忽慢的观感。
  static const int _breathPeriodMs = 1600;

  /// 动画控制器单程时长
  ///
  /// [AnimationController.repeat] 开启 reverse 时 duration 只覆盖 0 → 1 的单程，
  /// 往返一次才是完整的 [_breathPeriodMs]；若把整周期当作单程时长，
  /// 一次起伏会变成 3000ms，大纲光标因此比正文慢一倍。
  static const Duration _breathHalfPeriod =
      Duration(milliseconds: _breathPeriodMs ~/ 2);

  /// 呼吸动画最暗时的不透明度
  static const double _breathMinOpacity = 0.10;

  /// 亮度曲线幂次：大于 1 时高亮段停留更久、变暗段更短，观感更接近自然呼吸
  static const double _breathCurvePower = 1.45;

  Color _focusedColor(BuildContext context) =>
      widget.selectionColor ??
      computeFocusedSelectionColor(Theme.of(context).colorScheme);

  Color _unfocusedColor(BuildContext context) =>
      computePersistentSelectionColor(
        context,
        Theme.of(context).colorScheme.primary,
      );

  @override
  void initState() {
    super.initState();
    _breathController = AnimationController(
      vsync: this,
      duration: _breathHalfPeriod,
    )..addListener(_onBreathTick);
    _painter = QwTextFieldPainter(
      controller: widget.controller,
      focusedColor: Colors.transparent,
      unfocusedColor: Colors.transparent,
      matchColor: Colors.transparent,
      currentMatchColor: Colors.transparent,
      showUnfocusedSelection: ContextMenu.showingListenable.value,
    );
    ContextMenu.showingListenable.addListener(_syncUnfocusedSelection);
    _bindFocusNode();
    _schedulePainterAttach();
  }

  /// 取当前 ProviderScope 的容器，供无 Riverpod 宿主的测试场景安全降级
  ProviderContainer? _resolveContainer() {
    try {
      return ProviderScope.containerOf(context, listen: false);
    } catch (_) {
      return null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPainterColors();
    // 光标模式与光标颜色属于设置项，变化后需重建以同步内置光标
    _settingsSubscription ??= _resolveContainer()?.listen<int>(
      settingsProvider.select((state) => state.revision),
      (previous, next) => _onSettingsChanged(),
    );
  }

  @override
  void didUpdateWidget(covariant QwTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncPainterColors();
    _bindFocusNode();
    _schedulePainterAttach();
  }

  void _syncPainterColors() {
    _painter.update(
      controller: widget.controller,
      focusedColor: _focusedColor(context),
      unfocusedColor: _unfocusedColor(context),
      matchColor: FindMatchHighlighter.getMatchColor(context),
      currentMatchColor: FindMatchHighlighter.getCurrentMatchColor(context),
      showUnfocusedSelection: ContextMenu.showingListenable.value,
    );
  }

  /// 菜单开合时刷新失焦选区的绘制状态
  ///
  /// 失焦选区只在菜单显示期间可见，菜单关闭后立即消失。
  void _syncUnfocusedSelection() {
    _painter.update(
      showUnfocusedSelection: ContextMenu.showingListenable.value,
    );
  }

  /// 框外点击：先取消选区，再沿用默认失焦行为
  ///
  /// 右键保留选区，供上下文菜单复制/剪切；移动端触摸由平台管理焦点，不处理。
  void _handleTapOutside(PointerDownEvent event) {
    final bool ignoreTouch =
        event.kind == PointerDeviceKind.touch && true;
    if (!ignoreTouch && (event.buttons & kSecondaryButton) == 0) {
      _collapseSelection();
    }
    final TapRegionCallback? onTapOutside = widget.onTapOutside;
    if (onTapOutside != null) {
      onTapOutside(event);
    } else if (!ignoreTouch) {
      FocusManager.instance.primaryFocus?.unfocus();
    }
  }

  /// 将非折叠选区折叠为光标，取消选区高亮
  void _collapseSelection() {
    final TextEditingController? controller = widget.controller;
    if (controller == null) return;
    final TextSelection selection = controller.selection;
    if (!selection.isValid || selection.isCollapsed) return;
    controller.selection = TextSelection.collapsed(
      offset: selection.baseOffset.clamp(0, controller.text.length),
    );
  }

  /// 解析当前应使用的光标模式
  ///
  /// 系统自带的闪烁光标已不再使用：光标一律由自绘 painter 绘制。
  /// 静态与呼吸式光标互为开关（关闭其一即自动开启另一个），
  /// 即使两个开关都关闭也只回退到常亮，绝不回落到原生闪烁。
  QwCaretMode _resolveCaretMode() {
    // 显式关闭光标的输入框（如只读预览）交给原生逻辑，由其保持不绘制
    if (widget.showCursor == false) return QwCaretMode.system;
    // 未聚焦的输入框本就不绘制光标，无需为其运行动画：
    // 大纲编辑器中每个可见节点都是一个输入框，若各自播放呼吸动画，
    // 每帧都会各自触发一次整块文本重绘，长文档滚动与输入时会持续掉帧。
    final FocusNode? focusNode = widget.focusNode;
    if (focusNode != null && !focusNode.hasFocus) return QwCaretMode.steady;
    final SettingsService settings = SettingsService.instance;
    if (settings.breathingCursorEnabled) return QwCaretMode.breathing;
    if (settings.staticCursorEnabled) return QwCaretMode.steady;
    // 兜底：两者都关时保持常亮，不回落到系统闪烁光标
    return QwCaretMode.steady;
  }

  /// 监听焦点变化，聚焦状态切换时重新决定光标动画开关
  void _bindFocusNode() {
    final FocusNode? focusNode = widget.focusNode;
    if (identical(focusNode, _watchedFocusNode)) return;
    _watchedFocusNode?.removeListener(_onFocusNodeChanged);
    _watchedFocusNode = focusNode;
    _watchedFocusNode?.addListener(_onFocusNodeChanged);
  }

  void _onFocusNodeChanged() {
    if (!mounted) return;
    // 先按最新焦点强制同步光标可见性：焦点虽然已经转移，但 RenderEditable
    // 未必在同一帧重绘，旧光标会残留在原输入框上（大纲标题处最明显）
    _syncCaretVisibility();
    _applyCaretMode(_resolveCaretMode());
  }

  /// 按当前焦点同步自绘光标的可见性
  ///
  /// 只有显式隐藏才能保证「失焦即无光标」，不依赖上游是否重绘：
  /// 光标 painter 挂在 RenderEditable 的 foreground 层，若该帧没有重绘，
  /// 上一帧画下的光标像素会一直留在画面上。
  void _syncCaretVisibility() {
    final FocusNode? focusNode = widget.focusNode;
    _caretPainter.setHidden(focusNode != null && !focusNode.hasFocus);
  }

  /// 应用光标模式：呼吸式启动动画，其余模式停止动画
  void _applyCaretMode(QwCaretMode mode) {
    // 每次应用模式都对齐一次可见性：新贴挂的 RenderEditable 可能沿用旧的隐藏状态
    _syncCaretVisibility();
    if (mode != _caretMode) {
      _caretMode = mode;
      if (mode == QwCaretMode.breathing) {
        if (!_breathController.isAnimating) {
          _breathController.repeat(reverse: true);
        }
      } else {
        _breathController
          ..stop()
          ..value = 0;
      }
      // 切换模式需要重建输入框，让内置光标颜色与自定义光标同步
      if (mounted) setState(() {});
    }
    _caretPainter.updateCaret(
      mode: mode,
      opacity: mode == QwCaretMode.breathing ? null : 1.0,
      caretColor: _caretColor(context),
    );
  }

  /// 自定义光标颜色，与内置光标默认取色保持一致
  ///
  /// 优先取组件入参，其次取设置中的自定义光标颜色，最后回退主题主色
  Color _caretColor(BuildContext context) =>
      widget.cursorColor ??
      ColorUtils.getCursorColorForTheme(context, Theme.of(context).colorScheme.primary);

  /// 设置中自定义的光标颜色（未自定义时返回 null，由主题决定）
  Color? _customCursorColor(BuildContext context) {
    final String? hex = ColorUtils.getCursorColorHexForTheme(context);
    if (hex == null || hex.isEmpty) return null;
    return ColorUtils.tryParseHex(hex);
  }

  void _onBreathTick() {
    // 余弦映射：value 0 → 最亮、1 → 最暗，往返即完整一个余弦周期，
    // 与正文编辑器 opacity = min + (1 - min) * (0.5 + 0.5 * cos(2πp)) 同曲线
    final double wave = math.pow(
      0.5 + 0.5 * math.cos(math.pi * _breathController.value),
      _breathCurvePower,
    ).toDouble();
    _caretPainter.updateCaret(
      opacity: _breathMinOpacity + (1 - _breathMinOpacity) * wave,
    );
  }

  void _onSettingsChanged() {
    if (!mounted) return;
    _applyCaretMode(_resolveCaretMode());
    // 自定义光标颜色可能已改变，重建输入框让内置光标同步取到新颜色
    setState(() {});
  }

  @override
  void dispose() {
    ContextMenu.showingListenable.removeListener(_syncUnfocusedSelection);
    _settingsSubscription?.close();
    _settingsSubscription = null;
    _watchedFocusNode?.removeListener(_onFocusNodeChanged);
    _watchedFocusNode = null;
    _painterAttachScheduled = false;
    _breathController
      ..removeListener(_onBreathTick)
      ..dispose();
    _painter.dispose();
    _caretPainter.dispose();
    super.dispose();
  }

  /// 把自定义光标与高亮 painter 贴到 RenderEditable 上
  ///
  /// build 每帧都可能被调用，若直接在其中注册帧末回调，
  /// 节点多时每帧都会堆积无意义的贴挂任务，故做一次性去重。
  void _schedulePainterAttach() {
    if (_painterAttachScheduled) return;
    _painterAttachScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _painterAttachScheduled = false;
      if (!mounted) return;
      final renderEditable = findPersistentRenderEditable(_anchorKey);
      if (renderEditable == null) return;
      if (!identical(renderEditable.painter, _painter)) {
        renderEditable.painter = _painter;
      }
      _caretPainter.attach(renderEditable);
      if (!identical(renderEditable.foregroundPainter, _caretPainter)) {
        renderEditable.foregroundPainter = _caretPainter;
      }
      _applyCaretMode(_resolveCaretMode());
    });
  }

  @override
  Widget build(BuildContext context) {
    _schedulePainterAttach();

    return KeyedSubtree(
      key: _anchorKey,
      child: DefaultSelectionStyle.merge(
        selectionColor: Colors.transparent,
        child: TextField(
          groupId: widget.groupId,
          controller: widget.controller,
          focusNode: widget.focusNode,
          undoController: widget.undoController,
          decoration: widget.decoration,
          keyboardType: widget.keyboardType,
          textInputAction: widget.textInputAction,
          textCapitalization: widget.textCapitalization,
          style: widget.style,
          strutStyle: widget.strutStyle,
          textAlign: widget.textAlign,
          textAlignVertical: widget.textAlignVertical,
          textDirection: widget.textDirection,
          readOnly: widget.readOnly,
          showCursor: widget.showCursor,
          autofocus: widget.autofocus,
          statesController: widget.statesController,
          obscuringCharacter: widget.obscuringCharacter,
          obscureText: widget.obscureText,
          autocorrect: widget.autocorrect,
          smartDashesType: widget.smartDashesType,
          smartQuotesType: widget.smartQuotesType,
          enableSuggestions: widget.enableSuggestions,
          maxLines: widget.maxLines,
          minLines: widget.minLines,
          expands: widget.expands,
          maxLength: widget.maxLength,
          maxLengthEnforcement: widget.maxLengthEnforcement,
          onChanged: widget.onChanged,
          onEditingComplete: widget.onEditingComplete,
          onSubmitted: widget.onSubmitted,
          onAppPrivateCommand: widget.onAppPrivateCommand,
          inputFormatters: widget.inputFormatters,
          enabled: widget.enabled,
          ignorePointers: widget.ignorePointers,
          cursorWidth: widget.cursorWidth,
          cursorHeight: widget.cursorHeight,
          cursorRadius: widget.cursorRadius,
          cursorOpacityAnimates: widget.cursorOpacityAnimates,
          // 系统光标模式下使用自定义光标色，其余模式由自绘光标接管
          cursorColor: _caretMode == QwCaretMode.system
              ? (widget.cursorColor ?? _customCursorColor(context))
              : Colors.transparent,
          cursorErrorColor: widget.cursorErrorColor,
          selectionHeightStyle: widget.selectionHeightStyle,
          selectionWidthStyle: widget.selectionWidthStyle,
          keyboardAppearance: widget.keyboardAppearance,
          scrollPadding: widget.scrollPadding,
          dragStartBehavior: widget.dragStartBehavior,
          enableInteractiveSelection: widget.enableInteractiveSelection,
          selectAllOnFocus: widget.selectAllOnFocus,
          selectionControls: widget.selectionControls,
          onTap: widget.onTap,
          onTapAlwaysCalled: widget.onTapAlwaysCalled,
          onTapOutside: _handleTapOutside,
          onTapUpOutside: widget.onTapUpOutside,
          mouseCursor: widget.mouseCursor,
          buildCounter: widget.buildCounter,
          scrollController: widget.scrollController,
          scrollPhysics: widget.scrollPhysics,
          autofillHints: widget.autofillHints,
          contentInsertionConfiguration: widget.contentInsertionConfiguration,
          clipBehavior: widget.clipBehavior,
          restorationId: widget.restorationId,
          stylusHandwritingEnabled: widget.stylusHandwritingEnabled,
          enableIMEPersonalizedLearning: widget.enableIMEPersonalizedLearning,
          contextMenuBuilder: widget.contextMenuBuilder,
          canRequestFocus: widget.canRequestFocus,
          spellCheckConfiguration: widget.spellCheckConfiguration,
          magnifierConfiguration: widget.magnifierConfiguration,
          hintLocales: widget.hintLocales,
        ),
      ),
    );
  }
}
