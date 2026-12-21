part of re_editor;

class _CodeHighlighter extends ValueNotifier<List<_HighlightResult>> {

  final BuildContext _context;
  final _CodeParagraphProvider _provider;
  final _CodeHighlightEngine _engine;

  CodeLineEditingController _controller;
  CodeHighlightTheme? _theme;

  /// The line texts the current [value] was built from.
  ///
  /// Snapshotting the strings (not the [CodeLines] object) matters: the
  /// controller may hand back the very same [CodeLines] instance after editing
  /// it in place, and comparing against a live reference would then report a
  /// match for a document that has already changed. Only ever set together with
  /// [value], so a dropped result can not leave a stale prefix behind.
  List<String>? _appliedLines;

  /// Bumped on every request so that a result arriving late can be dropped.
  int _generation = 0;

  _CodeHighlighter({
    required BuildContext context,
    required CodeLineEditingController controller,
    CodeHighlightTheme? theme,
  }) : _context = context,
    _provider = _CodeParagraphProvider(),
    _controller = controller,
    _theme = theme,
    _engine = _CodeHighlightEngine(theme),
    super(const []) {
    _controller.addListener(_onCodesChanged);
    _processHighlight();
  }

  set controller(CodeLineEditingController value) {
    if (_controller == value) {
      return;
    }
    _controller.removeListener(_onCodesChanged);
    _controller = value;
    _controller.addListener(_onCodesChanged);
    _invalidate();
    _processHighlight();
  }

  set theme(CodeHighlightTheme? value) {
    if (_theme == value) {
      return;
    }
    _theme = value;
    _engine.theme = value;
    _invalidate();
    _processHighlight();
  }

  IParagraph build({
    required int index,
    required TextStyle style,
    required double maxWidth,
    int? maxLengthSingleLineRendering,
    double firstLineIndent = 0,
  }) {
    _provider.updateBaseStyle(style);
    _provider.updateMaxLengthSingleLineRendering(maxLengthSingleLineRendering);
    _provider.updateFirstLineIndent(firstLineIndent);
    return _provider.build(_controller.buildTextSpan(
      context: _context,
      index: index,
      textSpan: _buildSpan(index, style),
      style: style
    ), maxWidth);
  }

  void clearCache() {
    _provider.clearCache();
  }

  @override
  void dispose() {
    _controller.removeListener(_onCodesChanged);
    _engine.dispose();
    super.dispose();
  }

  TextSpan _buildSpan(int index, TextStyle style) {
    final String text = _controller.codeLines[index].text;
    if (index >= value.length) {
      return TextSpan(
        text: text,
        style: style
      );
    }
    final _HighlightResult result = value[index];
    if (result.nodes.isEmpty) {
      return TextSpan(
        text: text,
        style: style
      );
    }
    if (result.source == text) {
      return _buildSpanFromNodes(result.nodes, style);
    }
    // Diff the changes and reuse node to avoid style blink.
    final List<_HighlightNode> startNodes = [];
    int start = 0;
    int end = text.length;
    for (int i = 0; i < result.nodes.length && start < end; i++) {
      final String value = result.nodes[i].value;
      if (text.startsWith(value, start)) {
        startNodes.add(result.nodes[i]);
        start += value.length;
      } else {
        break;
      }
    }
    final List<_HighlightNode> endNodes = [];
    for (int i = result.nodes.length - 1; i >= 0 && start < end; i--) {
      final String value = result.nodes[i].value;
      if (text.substring(start, end).endsWith(value)) {
        endNodes.insert(0, result.nodes[i]);
        end -= value.length;
      } else {
        break;
      }
    }
    final _HighlightNode? midNode;
    if (startNodes.isEmpty) {
      midNode = _HighlightNode(text.substring(start, end), result.nodes[0].className);
    } else if (startNodes.length < result.nodes.length) {
      midNode = _HighlightNode(text.substring(start, end), result.nodes[startNodes.length].className);
    } else if (end > start){
      midNode = _HighlightNode(text.substring(start, end), result.nodes.last.className);
    } else {
      midNode = null;
    }
    return _buildSpanFromNodes([
      ...startNodes,
      if (midNode != null)
        midNode,
      ...endNodes
    ], style);
  }

  TextSpan _buildSpanFromNodes(List<_HighlightNode> nodes, TextStyle baseStyle) {
    return TextSpan(
      children: nodes.map((e) => TextSpan(
          text: e.value,
          style: _findStyle(e.className)
        )).toList(),
      style: baseStyle
    );
  }

  TextStyle? _findStyle(String? className) {
    if (className == null) {
      return null;
    }
    while(true) {
      final TextStyle? style = _theme?.theme[className];
      if (style != null) {
        return style;
      }
      final int pieceIndex = className!.indexOf('-');
      if (pieceIndex < 0) {
        break;
      }
      className = className.substring(pieceIndex + 1);
      if (className.isEmpty) {
        break;
      }
    }
    return null;
  }

  void _onCodesChanged() {
    if (_controller.preValue?.codeLines == _controller.codeLines) {
      return;
    }
    _processHighlight();
  }

  void _invalidate() {
    _appliedLines = null;
    _generation++;
  }

  void _processHighlight() {
    final CodeLines codes = _controller.codeLines;
    final List<String>? applied = _appliedLines;
    final List<_HighlightResult> appliedValue = value;
    if (codes.isEmpty) {
      // An empty document has nothing to colour and nothing to ask the engine.
      value = const <_HighlightResult>[];
      _appliedLines = _snapshot(codes);
      return;
    }
    int start = 0;
    if (applied != null && appliedValue.length == applied.length) {
      start = _highlightSharedPrefixLines(applied, codes);
      if (start == codes.length && codes.length == applied.length) {
        // Nothing changed, so there is nothing to recompute.
        _appliedLines = _snapshot(codes);
        return;
      }
      if (start >= codes.length) {
        // Rows were only removed from the tail: the reusable head already
        // covers every remaining line, so the engine has nothing left to do.
        value = appliedValue.take(start).toList();
        _appliedLines = _snapshot(codes);
        return;
      }
    }
    // Reusing the head above [start] is sound: the syntax state a line starts
    // with only depends on the lines above it, and those are identical to the
    // ones the reused nodes were built from. Everything from [start] down still
    // has to be recomputed, because a comment or a string opened above the edit
    // can restyle every following line.
    //
    // When the theme offers more than one language the engine auto detects over
    // the whole document; a suffix could detect a different language than the
    // full document and make the colours jump, so that case keeps a full pass.
    if (start > 0 && _engine.autoDetect) {
      start = 0;
    }
    final CodeLines target = start == 0 ? codes : _highlightSuffixCodes(codes, start);
    final bool canHighlight = _engine.canHighlight(codes);
    final int generation = ++_generation;
    _engine.run(target, canHighlight: canHighlight, callback: (result) {
      if (generation != _generation) {
        return;
      }
      if (start > 0 && start <= appliedValue.length) {
        if (start + result.length == codes.length) {
          value = <_HighlightResult>[
            ...appliedValue.take(start),
            ...result
          ];
          _appliedLines = _snapshot(codes);
          return;
        }
        // The engine returned a different line count than it was asked for, so
        // the reused head can no longer be trusted. Redo the whole document.
        _appliedLines = null;
        _processHighlight();
        return;
      }
      value = result;
      _appliedLines = _snapshot(codes);
    });
  }

  List<String> _snapshot(CodeLines codes) {
    final List<String> lines = <String>[];
    for (int i = 0; i < codes.length; i++) {
      lines.add(codes[i].text);
    }
    return lines;
  }


}

class _CodeHighlightEngine {

  late final _IsolateTasker<_HighlightPayload, List<_HighlightResult>> _tasker;

  Highlight? _highlight;
  CodeHighlightTheme? _theme;

  _CodeHighlightEngine(final CodeHighlightTheme? theme) {
    this.theme = theme;
    _tasker = _IsolateTasker<_HighlightPayload, List<_HighlightResult>>('CodeHighlightEngine', _run);
  }

  set theme(CodeHighlightTheme? value) {
    if (_theme == value) {
      return;
    }
    _theme = value;
    final Map<String, CodeHighlightThemeMode>? modes = _theme?.languages;
    if (modes == null || modes.isEmpty) {
      _highlight = null;
    } else {
      final Highlight highlight = Highlight();
      highlight.registerLanguages(modes.map((key, value) => MapEntry(key, value.mode)));
      for (final HLPlugin plugin in _theme!.plugins) {
        highlight.addPlugin(plugin);
      }
      _highlight = highlight;
    }
  }

  void dispose() {
    _tasker.close();
  }

  /// Whether the language is detected per document instead of being fixed.
  bool get autoDetect => (_theme?.languages.length ?? 0) > 1;

  /// Whether [codes] is small enough to be highlighted at all.
  ///
  /// Kept on the caller side so that the decision is always made over the whole
  /// document, even when only a suffix is sent over to the isolate.
  bool canHighlight(CodeLines codes) {
    final Map<String, CodeHighlightThemeMode>? modes = _theme?.languages;
    if (modes == null || modes.isEmpty) {
      return false;
    }
    final int maxSize = modes.values.map((e) => e.maxSize).reduce(min);
    final int maxLineLength = modes.values.map((e) => e.maxLineLength).reduce(min);
    int total = 0;
    for (int i = 0; i < codes.length; i++) {
      final int length = codes[i].length;
      if (length > maxLineLength || total > maxSize) {
        return false;
      }
      total += length;
    }
    return true;
  }

  void run(
    CodeLines codes, {
    required bool canHighlight,
    required IsolateCallback<List<_HighlightResult>> callback,
  }) {
    final Highlight? highlight = _highlight;
    if (highlight == null) {
      callback(const []);
      return;
    }
    final Map<String, CodeHighlightThemeMode>? modes = _theme?.languages;
    // An empty language map means there is nothing to highlight, which is not
    // a reason to fail. Without this the payload carried empty lists of sizes,
    // `_run` reduced them, and `Bad state: No element` was thrown inside the
    // isolate: highlighting died silently and left an unhandled exception in
    // the console.
    if (modes == null || modes.isEmpty) {
      callback(const []);
      return;
    }
    _tasker.run(_HighlightPayload(
      highlight: highlight,
      codes: codes,
      languages: modes.keys.toList(),
      canHighlight: canHighlight,
    ), callback);
  }

  @pragma('vm:entry-point')
  static List<_HighlightResult> _run(_HighlightPayload payload) {
    if (payload.codes.isEmpty) {
      // The renderer starts with one empty line; for an empty document that
      // placeholder is not a line of anything.
      return const <_HighlightResult>[];
    }
    final String code = payload.codes.asString(TextLineBreak.lf, false);
    final HighlightResult result;
    if (!payload.canHighlight) {
      result = payload.highlight.justTextHighlightResult(code);
    } else if (payload.languages.length == 1) {
      result = payload.highlight.highlight(code: code, language: payload.languages.first);
    } else {
      result = payload.highlight.highlightAuto(code, payload.languages);
    }
    final _HighlightLineRenderer renderer = _HighlightLineRenderer();
    result.render(renderer);
    final List<_HighlightResult> lineResults = renderer.lineResults;
    // The renderer only emits a line when text or a line break reaches it, so a
    // trailing empty line can be missing. Padding keeps the invariant the caller
    // relies on: as many results as there are lines. Without it every document
    // ending in an empty line would fail the length check and fall back to a
    // full pass on every keystroke.
    for (int i = lineResults.length; i < payload.codes.length; i++) {
      lineResults.add(_HighlightResult([]));
    }
    return lineResults;
  }

}

class _HighlightPayload {

  final Highlight highlight;
  final CodeLines codes;
  final List<String> languages;
  final bool canHighlight;

  const _HighlightPayload({
    required this.highlight,
    required this.codes,
    required this.languages,
    required this.canHighlight,
  });

}

class _HighlightResult {
  final List<_HighlightNode> nodes;

  _HighlightResult(this.nodes);

  String get source => nodes.map((e) => e.value).join();
}

class _HighlightNode {

  final String? className;
  final String value;

  const _HighlightNode(this.value, [this.className]);
}

class _HighlightLineRenderer implements HighlightRenderer {

  final List<_HighlightResult> lineResults;
  final List<String?> classNames;
  _HighlightLineRenderer(): lineResults = [
    _HighlightResult([])
  ], classNames = [];

  @override
  void addText(String text) {
    final String? className = classNames.isEmpty ? null : classNames.last;
    final List<String> lines = text.split(TextLineBreak.lf.value);
    lineResults.last.nodes.add(_HighlightNode(lines.first, className));
    if (lines.length > 1) {
      for (int i = 1; i < lines.length; i++) {
        lineResults.add(_HighlightResult([_HighlightNode(lines[i], className)]));
      }
    }
  }

  @override
  void openNode(DataNode node) {
    final String? className = classNames.isEmpty ? null : classNames.last;
    String? newClassName;
    if (className == null || node.scope == null) {
      newClassName = node.scope;
    } else {
      newClassName = '$className-${node.scope!}';
    }
    newClassName = newClassName?.split('.')[0];
    classNames.add(newClassName);
  }


  @override
  void closeNode(DataNode node) {
    if (classNames.isNotEmpty) {
      classNames.removeLast();
    }
  }

}

/// How many leading lines [current] still share with the texts the current
/// highlight results were built from.
///
/// Everything above the returned index can be kept as is; everything from it
/// down has to be recomputed.
int _highlightSharedPrefixLines(List<String> previous, CodeLines current) {
  final int max = min(previous.length, current.length);
  int index = 0;
  while (index < max && previous[index] == current[index].text) {
    index++;
  }
  return index;
}

/// The lines from [start] to the end, as the payload that gets recomputed.
CodeLines _highlightSuffixCodes(CodeLines codes, int start) {
  final List<CodeLine> lines = <CodeLine>[];
  for (int i = start; i < codes.length; i++) {
    lines.add(codes[i]);
  }
  return CodeLines.of(lines);
}
