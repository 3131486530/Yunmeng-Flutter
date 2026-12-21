part of re_editor;

const double _kDefaultTextSize = 13.0;
const double _kDefaultFontHeight = 1.4;
const double _kDefaultCaretWidth = 2;
const EdgeInsetsGeometry _kDefaultPadding = EdgeInsets.all(5);

class _CodeEditable extends StatefulWidget {

  final GlobalKey editorKey;
  final String? hint;
  final CodeIndicatorBuilder? indicatorBuilder;
  final CodeScrollbarBuilder? scrollbarBuilder;
  final double? verticalScrollbarWidth;
  final double? horizontalScrollbarHeight;
  final TextStyle textStyle;
  final Color? hintTextColor;
  final Color? backgroundColor;
  final Color selectionColor;
  final Color highlightColor;
  final List<TextSelection> findMatches;
  final int currentMatchIndex;
  final Color? findMatchColor;
  final Color? currentFindMatchColor;
  final Color cursorColor;
  final Color? cursorLineColor;
  final Color? chunkIndicatorColor;
  final CodeLineSeparatorStyle? lineSeparator;
  final double cursorWidth;
  final bool showCursorWhenReadOnly;
  final bool staticCursor;

  /// 呼吸式顺滑光标：光标以透明度渐变做淡入淡出动画，不做硬切换式闪烁
  final bool breathingCursor;

  /// emoji 光标内容：非空时用该文本替代竖条光标
  final String? emojiCursorText;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry margin;
  final Widget? leadingDivider;
  final Border? border;
  final BorderRadius? borderRadius;
  final Clip clipBehavior;
  final ValueChanged<CodeLineEditingValue>? onChanged;
  final FocusNode focusNode;
  final CodeLineEditingController controller;
  final _CodeInputController inputController;
  final _CodeFloatingCursorController floatingCursorController;
  final CodeHighlightTheme? codeTheme;
  final bool readOnly;
  final bool autofocus;
  final bool wordWrap;
  final int? maxLengthSingleLineRendering;
  final CodeFindController findController;
  final CodeScrollController scrollController;
  final CodeChunkController chunkController;
  final LayerLink startHandleLayerLink;
  final LayerLink endHandleLayerLink;
  final LayerLink toolbarLayerLink;
  final _SelectionOverlayController selectionOverlayController;
  final ScrollController? viewportScroller;
  final double viewportContentOffset;
  final double viewportMinHeight;

  /// 视觉首行缩进宽度（像素），为零时不缩进
  final double firstLineIndent;

  const _CodeEditable({
    required this.editorKey,
    this.hint,
    this.indicatorBuilder,
    this.scrollbarBuilder,
    this.verticalScrollbarWidth,
    this.horizontalScrollbarHeight,
    required this.textStyle,
    this.hintTextColor,
    this.backgroundColor,
    required this.selectionColor,
    required this.highlightColor,
    required this.findMatches,
    required this.currentMatchIndex,
    this.findMatchColor,
    this.currentFindMatchColor,
    required this.cursorColor,
    this.cursorLineColor,
    this.chunkIndicatorColor,
    this.lineSeparator,
    required this.cursorWidth,
    required this.showCursorWhenReadOnly,
    this.staticCursor = false,
    this.breathingCursor = false,
    this.emojiCursorText,
    required this.padding,
    required this.margin,
    required this.leadingDivider,
    this.border,
    this.borderRadius,
    this.clipBehavior = Clip.none,
    this.onChanged,
    required this.focusNode,
    required this.controller,
    required this.inputController,
    required this.floatingCursorController,
    required this.codeTheme,
    required this.readOnly,
    required this.autofocus,
    required this.wordWrap,
    this.maxLengthSingleLineRendering,
    required this.findController,
    required this.scrollController,
    required this.chunkController,
    required this.startHandleLayerLink,
    required this.endHandleLayerLink,
    required this.toolbarLayerLink,
    required this.selectionOverlayController,
    required this.viewportScroller,
    required this.viewportContentOffset,
    required this.viewportMinHeight,
    this.firstLineIndent = 0.0,
  });

  @override
  State<StatefulWidget> createState() => _CodeEditableState();

}

class _CodeEditableState extends State<_CodeEditable> with AutomaticKeepAliveClientMixin<_CodeEditable>, SingleTickerProviderStateMixin {

  late bool _didAutoFocus;
  late final _CodeCursorBlinkController _cursorController;

  late AnimationController _floatingCursorAnimationController;

  late _CodeHighlighter _highlighter;
  late CodeIndicatorValueNotifier _codeIndicatorValueNotifier;

  @override
  bool get wantKeepAlive => widget.focusNode.hasFocus;

  @override
  void initState() {
    super.initState();
    _didAutoFocus = false;

    widget.controller.addListener(_onCodeInputChanged);
    widget.inputController.addListener(_onCodeUserInputChanged);

    _highlighter = _CodeHighlighter(
      context: context,
      controller: widget.controller,
      theme: widget.codeTheme,
    );

    _codeIndicatorValueNotifier = CodeIndicatorValueNotifier(null);

    _cursorController = _CodeCursorBlinkController();
    _floatingCursorAnimationController = AnimationController(vsync: this);

    widget.floatingCursorController
      ..blinkController = _cursorController
      ..animationController = _floatingCursorAnimationController;

    widget.focusNode.addListener(_onFocusChanged);
    widget.findController.addListener(_onCodeFindChanged);
  }

  @override
  void didUpdateWidget(covariant _CodeEditable oldWidget) {
    if (oldWidget.controller != widget.controller) {
      _highlighter.controller = widget.controller;
      oldWidget.controller.removeListener(_onCodeInputChanged);
      widget.controller.addListener(_onCodeInputChanged);
    }
    if (oldWidget.inputController != widget.inputController) {
      oldWidget.inputController.removeListener(_onCodeUserInputChanged);
      widget.inputController.addListener(_onCodeUserInputChanged);
    }
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_onFocusChanged);
      widget.focusNode.addListener(_onFocusChanged);
    }
    if (oldWidget.findController != widget.findController) {
      oldWidget.findController.removeListener(_onCodeFindChanged);
      widget.findController.addListener(_onCodeFindChanged);
    }
    if (oldWidget.codeTheme != widget.codeTheme) {
      _highlighter.theme = widget.codeTheme;
    }
    if (oldWidget.staticCursor != widget.staticCursor ||
        oldWidget.breathingCursor != widget.breathingCursor) {
      _updateCursorState();
    }
    super.didUpdateWidget(oldWidget);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didAutoFocus && widget.autofocus) {
      _didAutoFocus = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          FocusScope.of(context).autofocus(widget.focusNode);
        }
      });
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onCodeInputChanged);
    widget.inputController.removeListener(_onCodeUserInputChanged);
    _highlighter.dispose();
    _codeIndicatorValueNotifier.dispose();
    _cursorController.dispose();
    _floatingCursorAnimationController.dispose();
    widget.focusNode.removeListener(_onFocusChanged);
    widget.findController.removeListener(_onCodeFindChanged);
    super.dispose();
  }

  /// 自适应高度模式下的占位视口偏移
  ///
  /// 该模式下编辑器不承载滚动，纵向偏移恒为零，使内容按自身坐标绘制。
  late final ViewportOffset _fixedViewport = ViewportOffset.fixed(0);

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final Widget child;
    if (widget.viewportScroller == null) {
      child = _CodeScrollable(
        axisDirection: AxisDirection.down,
        controller: widget.scrollController.verticalScroller,
        viewportBuilder: _buildViewport,
        scrollbarBuilder: widget.scrollbarBuilder
      );
    } else {
      // 自适应高度模式：滚动由外部滚动容器承载，编辑器直接按内容高度排版
      child = _buildViewport(context, _fixedViewport);
    }
    return CodeEditorTapRegion(
      onTapOutside: (_) {
        widget.focusNode.unfocus();
      },
      child: NotificationListener(
        onNotification: (notification) {
          if (notification is ScrollStartNotification) {
            widget.selectionOverlayController.hideToolbar();
          }
          return false;
        },
        child: child
      )
    );
  }

  /// 构建编辑器视口内容：行号、边距、文本字段与提示文字
  Widget _buildViewport(BuildContext context, ViewportOffset vertical) {
    Widget codeField;
    if (widget.wordWrap) {
      codeField = _buildCodeField(vertical, null);
    } else {
      codeField = _CodeScrollable(
        axisDirection: AxisDirection.right,
        controller: widget.scrollController.horizontalScroller,
        viewportBuilder: (context, ViewportOffset horizontal) {
          return _buildCodeField(vertical, horizontal);
        },
        scrollbarBuilder: widget.scrollbarBuilder
      );
    }
    if (widget.controller.value.isInitial) {
      final String? hint = widget.hint;
      if (hint != null && hint.isNotEmpty) {
        codeField = Stack(
          children: [
            codeField,
            IgnorePointer(
              ignoring: true,
              child: Padding(
                padding: widget.padding,
                child: Text(
                  hint,
                  style: widget.textStyle.copyWith(
                    color: widget.hintTextColor
                  ),
                ),
              )
            )
          ],
        );
      }
    }
    final Widget? indicator = widget.indicatorBuilder?.call(
      context,
      widget.controller,
      widget.chunkController,
      _codeIndicatorValueNotifier
    );
    return Container(
      decoration: BoxDecoration(
        border: widget.border,
        color: widget.backgroundColor,
        borderRadius: widget.borderRadius,
      ),
      clipBehavior: widget.clipBehavior,
      margin: widget.margin,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (indicator != null)
            indicator,
          if (widget.leadingDivider != null)
            widget.leadingDivider!,
          Expanded(
            child: RepaintBoundary(
              child: CompositedTransformTarget(
                link: widget.toolbarLayerLink,
                child: codeField
              ),
            ),
          )
        ],
      ),
    );
  }

  Widget _buildCodeField(ViewportOffset vertical, ViewportOffset? horizontal) {
    return _CodeField(
      key: widget.editorKey,
      verticalViewport: vertical,
      horizontalViewport: horizontal,
      verticalScrollbarWidth: widget.verticalScrollbarWidth ?? _kScrollbarThickness,
      horizontalScrollbarHeight: widget.horizontalScrollbarHeight ?? _kScrollbarThickness,
      selection: widget.controller.selection,
      highlightSelections: widget.findController.allMatchSelections,
      codes: widget.controller.codeLines,
      textStyle: widget.textStyle,
      hasFocus: widget.focusNode.hasFocus,
      highlighter: _highlighter,
      showCursorNotifier: _cursorController,
      cursorOpacityNotifier: _cursorController.opacity,
      floatingCursorNotifier: widget.floatingCursorController,
      onRenderParagraphsChanged: (paragraphs) {
        _codeIndicatorValueNotifier.value = CodeIndicatorValue(
          paragraphs: paragraphs,
          focusedIndex: widget.controller.selection.extentIndex
        );
      },
      selectionColor: widget.selectionColor,
      highlightColor: widget.highlightColor,
      findMatches: widget.findMatches,
      currentMatchIndex: widget.currentMatchIndex,
      findMatchColor: widget.findMatchColor,
      currentFindMatchColor: widget.currentFindMatchColor,
      cursorColor: widget.cursorColor,
      cursorLineColor: widget.cursorLineColor,
      chunkIndicatorColor: widget.chunkIndicatorColor,
      lineSeparator: widget.lineSeparator,
      cursorWidth: widget.cursorWidth,
      emojiCursorText: widget.emojiCursorText,
      padding: widget.padding,
      readOnly: widget.readOnly,
      // Enable long text rendering when the find is on.
      maxLengthSingleLineRendering: widget.findController.value != null ? null : widget.maxLengthSingleLineRendering,
      startHandleLayerLink: widget.startHandleLayerLink,
      endHandleLayerLink: widget.endHandleLayerLink,
      externalScrollController: widget.viewportScroller,
      externalContentOffset: widget.viewportContentOffset,
      externalMinHeight: widget.viewportMinHeight,
      firstLineIndent: widget.firstLineIndent,
    );
  }

  void _onFocusChanged() {
    if (!mounted) {
      return;
    }
    _updateCursorState();
    _updateAutoCompleteState(false);
    updateKeepAlive();
    if (!widget.focusNode.hasFocus) {
      if (kIsAndroid || kIsIOS) {
        widget.controller.cancelSelection();
      }
      widget.selectionOverlayController.hideHandle();
      widget.selectionOverlayController.hideToolbar();
    }
  }

  void _onCodeInputChanged() {
    if (!mounted) {
      return;
    }
    widget.onChanged?.call(widget.controller.value);
    if (widget.controller.codeLines != widget.controller.preValue?.codeLines &&
      widget.controller.preValue != null) {
      widget.selectionOverlayController.hideHandle();
      widget.selectionOverlayController.hideToolbar();
    } else {
      _updateAutoCompleteState(false);
    }
    _updateCursorState();
    setState(() {
    });
  }

  void _onCodeUserInputChanged() {
    if (!mounted) {
      return;
    }
    // Delay 50ms to update the auto-complate prompt words.
    Future.delayed(const Duration(milliseconds: 50), () {
      _updateAutoCompleteState(true);
    });
  }

  void _onCodeFindChanged() {
    if (!mounted) {
      return;
    }
    final CodeFindValue? value = widget.findController.value;
    if (value == null) {
      widget.focusNode.requestFocus();
      return;
    }
    if (widget.focusNode.hasFocus) {
      return;
    }
    final CodeLineSelection? currentMatch = widget.findController.currentMatchSelection;
    if (currentMatch == null) {
      return;
    }
    widget.controller.selection = currentMatch;
    if (currentMatch.isSameLine) {
      widget.controller.makePositionCenterIfInvisible(CodeLinePosition(
        index: currentMatch.start.index,
        offset: (currentMatch.startOffset + currentMatch.endOffset) >> 1
      ));
    } else {
      widget.controller.makePositionCenterIfInvisible(currentMatch.start);
    }
  }

  void _updateCursorState() {
    _cursorController.staticCursor = widget.staticCursor;
    _cursorController.breathingCursor = widget.breathingCursor;
    if (widget.focusNode.hasFocus && (!widget.readOnly || widget.showCursorWhenReadOnly)) {
      _cursorController.startBlink();
    } else {
      _cursorController.stopBlink();
    }
  }

  void _updateAutoCompleteState(bool isCodeLineChanged) {
    if (!mounted) {
      return;
    }
    final _CodeAutocompleteState? autocompleteState;
    try {
      autocompleteState = context.findAncestorStateOfType<_CodeAutocompleteState>();
    } catch (e) {
      // Ignore the error when the widget is disposed.
      return;
    }
    if (autocompleteState == null) {
      return;
    }
    if (!isCodeLineChanged) {
      autocompleteState.dismiss();
      return;
    }
    if (widget.controller.isComposing || !widget.controller.selection.isCollapsed) {
      autocompleteState.dismiss();
      return;
    }
    final _CodeFieldRender? render = widget.editorKey.render;
    if (render == null) {
      autocompleteState.dismiss();
      return;
    }
    final Offset? position = render.calculateTextPositionScreenOffset(widget.controller.selection.extent, true);
    if (position == null) {
      autocompleteState.dismiss();
      return;
    }
    autocompleteState.show(
      layerLink: widget.startHandleLayerLink,
      position: position,
      lineHeight: render.lineHeight,
      value: widget.controller.value,
      onAutocomplete: (value) {
        autocompleteState?.dismiss();
        final CodeLineSelection selection = widget.controller.selection;
        widget.controller.replaceSelection(value.word, selection.copyWith(
          baseOffset: selection.baseOffset - value.input.length,
        ));
        widget.controller.selection = selection.copyWith(
          baseOffset: selection.baseOffset + value.selection.baseOffset,
          extentOffset: selection.extentOffset + value.selection.extentOffset,
        );
      }
    );
  }

}

class _CodeCursorBlinkController extends ValueNotifier<bool> {

  Timer? _timer;

  /// 光标当前不透明度，1.0 表示完全显示，仅供呼吸式光标使用
  final ValueNotifier<double> opacity = ValueNotifier<double>(1.0);

  /// 呼吸式顺滑光标动画的逐帧驱动器，跟随屏幕刷新率推进
  Ticker? _breathTicker;

  /// 呼吸动画的时间基准
  final Stopwatch _breathWatch = Stopwatch();

  /// 一次完整呼吸（亮 → 暗 → 亮）的时长
  static const Duration _breathPeriod = Duration(milliseconds: 1600);

  /// 呼吸动画最暗时的不透明度，不归零，避免光标彻底消失带来的跳动感
  static const double _breathMinOpacity = 0.10;

  /// 亮度曲线幂次：大于 1 时高亮段停留更久、变暗段更短，观感更接近自然呼吸
  static const double _breathCurvePower = 1.45;

  /// 静态光标模式：为 true 时不启动闪烁定时器，光标保持常亮
  bool staticCursor = false;

  /// 呼吸式顺滑光标模式：为 true 时用透明度渐变代替明暗硬切换
  bool breathingCursor = false;

  _CodeCursorBlinkController() : super(false);

  void startBlink() {
    if (_timer != null) {
      _timer!.cancel();
    }
    _timer = null;
    _stopBreath();
    // 系统自带的闪烁光标已禁用：聚焦后只做常亮或呼吸式渐变，不再明暗硬切换。
    // 静态光标与呼吸式光标互为开关，两个开关都关闭时同样保持常亮。
    if (breathingCursor) {
      // 呼吸式光标：不改变可见性，只让不透明度平滑起伏
      _startBreath();
    }
    if (kIsAndroid || kIsIOS) {
      // Wait selection position to update
      Future.delayed(const Duration(milliseconds: 100), () {
        value = true;
      });
    } else {
      value = true;
    }
  }

  void stopBlink() {
    _stopBreath();
    // 闪烁定时器已移除，任何光标模式（静态 / 呼吸 / 兜底常亮）失焦时都必须隐藏光标
    _timer?.cancel();
    _timer = null;
    value = false;
  }

  /// 启动呼吸动画：按时间轴逐帧推进，跟随刷新率，避免定时器抖动带来的忽快忽慢
  void _startBreath() {
    _stopBreath();
    opacity.value = 1.0;
    _breathWatch
      ..reset()
      ..start();
    final Ticker ticker = _breathTicker ??= Ticker(_onBreathFrame);
    if (!ticker.isActive) {
      ticker.start();
    }
  }

  void _onBreathFrame(Duration _) {
    final int periodUs = _breathPeriod.inMicroseconds;
    if (periodUs <= 0) {
      return;
    }
    final double progress =
        (_breathWatch.elapsedMicroseconds % periodUs) / periodUs;
    // 余弦曲线两端变化平缓，再用幂次拉长高亮段、压缩变暗段，
    // 观感更接近自然的呼吸，而不是匀速的明暗切换
    final double wave = pow(
      0.5 + 0.5 * cos(2 * pi * progress),
      _breathCurvePower,
    ).toDouble();
    final double next = _breathMinOpacity + (1 - _breathMinOpacity) * wave;
    if ((next - opacity.value).abs() < 0.002) {
      return;
    }
    opacity.value = next;
  }

  void _stopBreath() {
    final Ticker? ticker = _breathTicker;
    if (ticker != null && ticker.isActive) {
      ticker.stop();
    }
    _breathWatch
      ..stop()
      ..reset();
    if (opacity.value != 1.0) {
      opacity.value = 1.0;
    }
  }

  @override
  void dispose() {
    stopBlink();
    _stopBreath();
    _breathTicker?.dispose();
    _breathTicker = null;
    opacity.dispose();
    super.dispose();
  }

}
