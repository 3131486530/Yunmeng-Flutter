part of re_editor;

/// `flutter test` 专用探针：把段落缓存的内部状态与 key 计算暴露给 fork 内单测。
///
/// 内核里的 `_CodeParagraphProvider`、`_CachedParagraph` 都是库私有成员，
/// 库外测试完全拿不到，只能验证公开行为，无法覆盖「同一行连续两次 build
/// 是否复用同一段落实例」这类缓存契约。本类只做转发，不含任何逻辑分支，
/// 生产代码不引用它（tree shaking 会整类丢弃）。
@visibleForTesting
class DebugCodeParagraphCache {
  DebugCodeParagraphCache() : _provider = _CodeParagraphProvider();

  final _CodeParagraphProvider _provider;

  /// 缓存条目上限，超过即整表清空。
  static int get capacity => _CodeParagraphProvider._maxCachedParagraphs;

  /// 当前缓存中的条目数。
  int get size => _provider._cachedParagraphs.length;

  /// 计算 span 在真实缓存里使用的 key（文本 + 行内样式指纹）。
  int keyOf(TextSpan span) => Object.hash(
    span.toPlainText(),
    _CodeParagraphProvider._spanFingerprint(span),
  );

  /// 与渲染路径一致：排版前必须先注入基础样式，否则 build 直接抛断言。
  void updateBaseStyle(TextStyle style) => _provider.updateBaseStyle(style);

  /// 设置视觉首行缩进宽度（像素）。
  void updateFirstLineIndent(double value) =>
      _provider.updateFirstLineIndent(value);

  /// 设置单行渲染的最大字符数。
  void updateMaxLengthSingleLineRendering(int? value) =>
      _provider.updateMaxLengthSingleLineRendering(value);

  /// 与渲染路径一致地排版一行。
  IParagraph build(TextSpan span, double maxWidth) =>
      _provider.build(span, maxWidth);

  /// 当前缓存里该 span 对应的段落，用于确认「命中的是哪一条」。
  IParagraph? cachedFor(TextSpan span) =>
      _provider._cachedParagraphs[keyOf(span)]?.paragraph;

  /// 手动清空缓存。
  void clearCache() => _provider.clearCache();
}

/// `flutter test` 专用探针：暴露高亮增量解析的纯计算部分。
///
/// 增量解析本身要跑 isolate，测试里无法稳定复现时序；能守的是它的核心
/// 不变量——「前多少行可以原样沿用」。这里只转发，不含逻辑。
@visibleForTesting
class DebugHighlightIncrement {
  /// 上一次结果里可以原样沿用的前导行数。
  static int sharedPrefixLines(List<String> applied, List<String> current) =>
      _highlightSharedPrefixLines(
        applied,
        CodeLines.of(current.map(CodeLine.new)),
      );

  /// 需要重算的尾部行文本。
  static List<String> suffixLines(List<String> current, int start) {
    final CodeLines codes = _highlightSuffixCodes(
      CodeLines.of(current.map(CodeLine.new)),
      start,
    );
    return <String>[for (int i = 0; i < codes.length; i++) codes[i].text];
  }
}

/// `flutter test` 专用探针：直接跑高亮引擎的单次渲染。
///
/// 只用来验证引擎契约——「返回多少条结果就等于有多少行」。上层复用前缀结果
/// 时只能靠行数判断能不能拼接，这条契约一旦破了，长文会退化成每键全量。
@visibleForTesting
class DebugHighlightEngine {
  /// 渲染 [codes]，返回结果条数（每条对应一行）。
  static int renderedLineCount({
    required Highlight highlight,
    required CodeLines codes,
    required List<String> languages,
    bool canHighlight = true,
  }) {
    final List<_HighlightResult> results = _CodeHighlightEngine._run(
      _HighlightPayload(
        highlight: highlight,
        codes: codes,
        languages: languages,
        canHighlight: canHighlight,
      ),
    );
    return results.length;
  }
}
