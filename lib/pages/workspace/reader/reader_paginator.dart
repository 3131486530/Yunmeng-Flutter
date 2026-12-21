import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/utils/highlight_range_resolver.dart';
import 'package:yunmeng/core/utils/sentence_lead_style.dart';

/// 阅读模式正文分页器
///
/// 样式与章节编辑器保持同源：字体、字号、行高、字间距、字重、斜体、下划线、
/// 字体颜色、对话高亮与自定义关键词高亮全部沿用同一份排版设置，
/// 章节标题沿用布局设置中的标题字体、字号、颜色与对齐方式。
///
/// 分页按 [TextPainter] 实测高度切分（而非按字数估算），
/// 页末不会出现半行文字被裁掉；超长段落按行进一步切块，避免整段被挤出页面。
class ReaderPaginator {
  ReaderPaginator._();

  /// 空段落的占位文本（渲染时也用它，保证空行占据一行高度）
  static const String blankLine = ' ';

  /// 测量单段文本在给定宽度下的排版高度
  static double measureSpan(InlineSpan span, {required double maxWidth}) {
    final TextPainter painter = TextPainter(
      text: span,
      textDirection: TextDirection.ltr,
      // 正文排版固定不随系统字体缩放，与编辑器的 textScaler: noScaling 一致
      textScaler: TextScaler.noScaling,
      maxLines: null,
    )..layout(maxWidth: maxWidth);
    final double height = painter.height;
    painter.dispose();
    return height;
  }

  /// 按高亮范围切分段落文本，生成带样式的行内片段
  ///
  /// [startOffset] 为该段落在整章正文中的起始偏移，[ranges] 为整章解析后的高亮范围；
  /// 只取与当前段落相交的范围，边界处切分，未覆盖部分沿用基础样式。
  static List<InlineSpan> buildSpans({
    required String text,
    required int startOffset,
    required List<HighlightRange> ranges,
    required TextStyle baseStyle,
    String indentPrefix = '',
    bool leadAtStart = true,
  }) {
    final List<InlineSpan> spans = <InlineSpan>[];
    // 段首缩进：由编辑器排版绘制、不写入正文的两个全角空格，这里以同样方式加在段首
    if (indentPrefix.isNotEmpty) spans.add(TextSpan(text: indentPrefix));

    // 句子首字：按句读标点切分后加粗并把字号放大到 1.15 倍；开关关闭时为空
    final List<({int start, int end})> leads =
        SettingsService.instance.sentenceLeadEmphasisEnabled
            ? SentenceLeadStyle.leadRanges(text, atSentenceStart: leadAtStart)
            : const <({int start, int end})>[];

    if (ranges.isEmpty || text.isEmpty) {
      _appendSpans(
        spans: spans,
        text: text,
        from: 0,
        to: text.length,
        baseStyle: baseStyle,
        overlay: null,
        leads: leads,
      );
      return spans;
    }

    final int endOffset = startOffset + text.length;
    int cursor = startOffset;

    for (final HighlightRange range in ranges) {
      if (range.end <= startOffset) continue;
      if (range.start >= endOffset) break;

      final int start = math.max(range.start, startOffset);
      final int end = math.min(range.end, endOffset);
      if (start > cursor) {
        _appendSpans(
          spans: spans,
          text: text,
          from: cursor - startOffset,
          to: start - startOffset,
          baseStyle: baseStyle,
          overlay: null,
          leads: leads,
        );
      }
      if (end > start) {
        _appendSpans(
          spans: spans,
          text: text,
          from: start - startOffset,
          to: end - startOffset,
          baseStyle: baseStyle,
          overlay: _rangeStyle(range),
          leads: leads,
        );
      }
      cursor = end;
    }

    if (cursor < endOffset) {
      _appendSpans(
        spans: spans,
        text: text,
        from: cursor - startOffset,
        to: endOffset - startOffset,
        baseStyle: baseStyle,
        overlay: null,
        leads: leads,
      );
    }
    return spans;
  }

  /// 按句首区间切分后追加行内片段
  ///
  /// [overlay] 为该段的高亮叠加样式，为空时片段不带样式、沿用外层文本样式，
  /// 与原有实现保持一致；命中句首的字符统一改用「加粗 + 1.15 倍字号」样式。
  static void _appendSpans({
    required List<InlineSpan> spans,
    required String text,
    required int from,
    required int to,
    required TextStyle baseStyle,
    required TextStyle? overlay,
    required List<({int start, int end})> leads,
  }) {
    if (from >= to) return;
    int cursor = from;
    for (final ({int start, int end}) lead in leads) {
      if (lead.start < cursor) continue;
      if (lead.start >= to) break;
      if (lead.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, lead.start), style: overlay));
      }
      final int end = lead.end < to ? lead.end : to;
      // 先叠加高亮样式，再由首字样式统一加粗放大，避免高亮字重把首字改细
      final TextStyle leadStyle =
          SentenceLeadStyle.emphasize(overlay == null ? baseStyle : baseStyle.merge(overlay));
      spans.add(TextSpan(text: text.substring(lead.start, end), style: leadStyle));
      cursor = end;
    }
    if (cursor < to) {
      spans.add(TextSpan(text: text.substring(cursor, to), style: overlay));
    }
  }

  /// 高亮范围对应的叠加样式
  ///
  /// [HighlightRange.background] 为 true 时作为文字底色，否则覆盖文字颜色；
  /// 字重与装饰线（敏感词标红使用删除线）按范围配置叠加到基础样式上。
  static TextStyle _rangeStyle(HighlightRange range) {
    return TextStyle(
      color: range.background ? null : range.color,
      backgroundColor: range.background ? range.color : null,
      fontWeight: range.fontWeight,
      decoration: range.decoration,
      decorationColor: range.decorationColor,
    );
  }

  /// 把整章正文切分为若干页
  ///
  /// [content] 为原始正文（段落以换行分隔），[pageHeight] 为可容纳正文的高度；
  /// 每页顶部都会渲染章节标题，故每页可用高度都已扣掉标题高度。
  static List<ReaderPageSlice> paginate({
    required String chapterTitle,
    required String content,
    required List<HighlightRange> ranges,
    required TextStyle bodyStyle,
    required TextStyle titleStyle,
    required double titleTopMargin,
    required bool showTitle,
    required double maxWidth,
    required double pageHeight,
    required bool showSeparator,
    required double separatorHeight,
    String firstLineIndent = '',
    required void Function(List<int> starts) onParagraphsResolved,
  }) {
    final List<String> paragraphs = content.split('\n');
    final List<int> starts = _resolveParagraphStarts(
      paragraphs,
      onParagraphsResolved,
    );
    final int lastParagraph = _lastVisibleParagraphIndex(paragraphs);

    final _PageBuilder builder = _createPageBuilder(
      chapterTitle: chapterTitle,
      titleStyle: titleStyle,
      titleTopMargin: titleTopMargin,
      showTitle: showTitle,
      maxWidth: maxWidth,
      pageHeight: pageHeight,
    );

    for (int i = 0; i <= lastParagraph; i++) {
      final String raw = paragraphs[i];
      final String text = raw.isEmpty ? blankLine : raw;
      final String prefix = raw.isEmpty ? '' : firstLineIndent;
      final double separator = showSeparator ? separatorHeight : 0;
      final double height =
          _measureParagraphHeight(
            text: text,
            startOffset: starts[i],
            ranges: ranges,
            bodyStyle: bodyStyle,
            maxWidth: maxWidth,
            indentPrefix: prefix,
          ) +
          separator;

      // 分页以段落为最小单位：整段放得下就整段落到当前页
      final ReaderBlock block = ReaderBlock(
        paragraphIndex: i,
        start: 0,
        end: raw.length,
        height: height,
      );
      if (builder.tryAppend(block)) continue;

      // 整段放不下（含翻页后仍放不下）：按行切块
      _splitOversizedParagraph(
        builder: builder,
        paragraphIndex: i,
        raw: raw,
        text: text,
        startOffset: starts[i],
        ranges: ranges,
        bodyStyle: bodyStyle,
        maxWidth: maxWidth,
        prefix: prefix,
        separator: separator,
      );
    }

    if (builder.blocks.isNotEmpty || builder.pages.isEmpty) builder.flush();
    return builder.pages;
  }

  /// 创建分页构建器，并预扣每页都会重复渲染的章节标题高度
  ///
  /// 可用高度向下取整到整像素：文本行的实际绘制高度会按设备像素对齐，
  /// 若预算带小数，逐行累加后就会比真实渲染少几个像素，末行被挤出页面。
  static _PageBuilder _createPageBuilder({
    required String chapterTitle,
    required TextStyle titleStyle,
    required double titleTopMargin,
    required bool showTitle,
    required double maxWidth,
    required double pageHeight,
  }) {
    final bool titleShown = showTitle && chapterTitle.trim().isNotEmpty;
    final double titleHeight = titleShown
        ? titleTopMargin +
            measureSpan(
              TextSpan(text: chapterTitle, style: titleStyle),
              maxWidth: maxWidth,
            )
        : 0;
    return _PageBuilder(
      titleShown: titleShown,
      titleHeight: titleHeight,
      pageLimit: pageHeight.floorToDouble(),
    );
  }

  /// 计算每个段落在整章正文中的起始偏移，并回调给调用方
  static List<int> _resolveParagraphStarts(
    List<String> paragraphs,
    void Function(List<int> starts) onParagraphsResolved,
  ) {
    final List<int> starts = List<int>.filled(paragraphs.length, 0);
    int offset = 0;
    for (int i = 0; i < paragraphs.length; i++) {
      starts[i] = offset;
      offset += paragraphs[i].length + 1;
    }
    onParagraphsResolved(starts);
    return starts;
  }

  /// 正文末尾的空段落不参与分页。
  ///
  /// 空段落按一整行高度排版，当正文刚好占满一页时，末尾的空行就会被推到
  /// 下一页，形成"只有章节标题、没有正文"的空白页；而尾部空行本身在视觉上
  /// 不可见，参与分页没有任何意义。这里只跳过尾部连续的空段落，中间的空行
  /// （段落间距）照常占位。
  static int _lastVisibleParagraphIndex(List<String> paragraphs) {
    int lastParagraph = paragraphs.length - 1;
    while (lastParagraph > 0 && paragraphs[lastParagraph].trim().isEmpty) {
      lastParagraph--;
    }
    return lastParagraph;
  }

  /// 实测单段文本的排版高度（含段首缩进与高亮样式）
  ///
  /// [leadAtStart] 表示 [text] 的首字符是否处于新句开头：整段测量为 true，
  /// 超长段落按行切块时需按切块前的字符判断，保证测量与渲染的句首样式一致。
  static double _measureParagraphHeight({
    required String text,
    required int startOffset,
    required List<HighlightRange> ranges,
    required TextStyle bodyStyle,
    required double maxWidth,
    required String indentPrefix,
    bool leadAtStart = true,
  }) {
    return measureSpan(
      TextSpan(
        style: bodyStyle,
        children: buildSpans(
          text: text,
          startOffset: startOffset,
          ranges: ranges,
          baseStyle: bodyStyle,
          indentPrefix: indentPrefix,
          leadAtStart: leadAtStart,
        ),
      ),
      maxWidth: maxWidth,
    );
  }

  /// 超长段落（单段比一整页还高）按行切块写入分页器
  static void _splitOversizedParagraph({
    required _PageBuilder builder,
    required int paragraphIndex,
    required String raw,
    required String text,
    required int startOffset,
    required List<HighlightRange> ranges,
    required TextStyle bodyStyle,
    required double maxWidth,
    required String prefix,
    required double separator,
  }) {
    // 兜底：单段本身比一整页还高（极端超长段落），只能按行拆开，
    // 否则这段内容永远无法显示。此处仍遵守"只切在行首、切块必实测"。
    final _LineLayout layout = _layoutLines(
      text: text,
      startOffset: startOffset,
      ranges: ranges,
      bodyStyle: bodyStyle,
      maxWidth: maxWidth,
      firstLineIndent: prefix,
    );
    final int lineCount = layout.heights.length;
    double measureChunk(int from, int to) => _measureParagraphHeight(
      text: text.substring(from, to),
      startOffset: startOffset + from,
      ranges: ranges,
      bodyStyle: bodyStyle,
      maxWidth: maxWidth,
      indentPrefix: from == 0 ? prefix : '',
      // 切块起点紧跟在句读标点之后时，块首字符依然算句首
      leadAtStart: from == 0 || SentenceLeadStyle.isBreakCodeUnit(text.codeUnitAt(from - 1)),
    );

    int lineIndex = 0;
    while (lineIndex < lineCount) {
      // 先按整段行高做一次乐观估算，得到候选行数上限（估算偏高时由实测回退纠正）
      int candidate = _estimateLineCandidate(
        heights: layout.heights,
        from: lineIndex,
        remaining: builder.remaining,
        separator: separator,
      );
      if (candidate == lineIndex) {
        // 一行都放不下：当前页已有内容就翻页重试
        if (builder.blocks.isNotEmpty) {
          builder.flush();
          continue;
        }
        candidate = lineIndex + 1;
      }

      // 从候选行数开始逐行回退，实测直到装得下
      final ({int chosen, double height}) choice = _chooseLineChunk(
        candidate: candidate,
        lineIndex: lineIndex,
        lineCount: lineCount,
        rawLength: raw.length,
        lineStarts: layout.starts,
        used: builder.used,
        pageLimit: builder.pageLimit,
        separator: separator,
        measureChunk: measureChunk,
      );

      final int chosen = choice.chosen;
      final bool reachesEnd = chosen >= lineCount;
      builder.addBlock(
        ReaderBlock(
          paragraphIndex: paragraphIndex,
          start: layout.starts[lineIndex],
          end: reachesEnd ? raw.length : layout.starts[chosen],
          height: choice.height,
        ),
      );
      lineIndex = chosen;
      if (lineIndex < lineCount) {
        builder.flush();
      }
    }
  }

  /// 按整段行高乐观估算当前页还能放下的行数上限
  static int _estimateLineCandidate({
    required List<double> heights,
    required int from,
    required double remaining,
    required double separator,
  }) {
    final int lineCount = heights.length;
    int candidate = from;
    double estimate = 0;
    while (candidate < lineCount) {
      final bool last = candidate + 1 >= lineCount;
      final double add = heights[candidate] + (last ? separator : 0);
      if (estimate + add > remaining) break;
      estimate += add;
      candidate++;
    }
    return candidate;
  }

  /// 从候选行数逐行回退，实测出真正装得下的切块位置
  static ({int chosen, double height}) _chooseLineChunk({
    required int candidate,
    required int lineIndex,
    required int lineCount,
    required int rawLength,
    required List<int> lineStarts,
    required double used,
    required double pageLimit,
    required double separator,
    required double Function(int from, int to) measureChunk,
  }) {
    bool placed = false;
    int chosen = candidate;
    double chosenHeight = 0;
    for (int end = candidate; end > lineIndex; end--) {
      final bool last = end >= lineCount;
      final int chunkEnd = last ? rawLength : lineStarts[end];
      final double height =
          measureChunk(lineStarts[lineIndex], chunkEnd) +
          (last ? separator : 0);
      if (used + height <= pageLimit) {
        chosen = end;
        chosenHeight = height;
        placed = true;
        break;
      }
    }
    if (placed) return (chosen: chosen, height: chosenHeight);

    // 空页也放不下：强制放一行，避免死循环
    final bool last = lineIndex + 1 >= lineCount;
    final int chunkEnd = last ? rawLength : lineStarts[lineIndex + 1];
    return (
      chosen: lineIndex + 1,
      height:
          measureChunk(lineStarts[lineIndex], chunkEnd) + (last ? separator : 0),
    );
  }

  /// 实测段落每一行的排版高度与行首字符偏移
  ///
  /// [LineMetrics] 不含字符偏移，行首偏移由行垂直中心处的字符位置经
  /// [TextPainter.getLineBoundary] 收缩到视觉行范围后，再扣掉首行缩进前缀长度得到。
  static _LineLayout _layoutLines({
    required String text,
    required int startOffset,
    required List<HighlightRange> ranges,
    required TextStyle bodyStyle,
    required double maxWidth,
    required String firstLineIndent,
  }) {
    final TextPainter painter = TextPainter(
      text: TextSpan(
        style: bodyStyle,
        children: buildSpans(
          text: text,
          startOffset: startOffset,
          ranges: ranges,
          baseStyle: bodyStyle,
          indentPrefix: firstLineIndent,
        ),
      ),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
      maxLines: null,
    )..layout(maxWidth: maxWidth);

    final List<LineMetrics> lines = painter.computeLineMetrics();
    final int prefixLength = firstLineIndent.length;
    final List<double> heights = <double>[];
    final List<int> starts = <int>[];
    double topEdge = 0;
    for (int i = 0; i < lines.length; i++) {
      final LineMetrics line = lines[i];
      heights.add(line.height);
      if (i == 0) {
        starts.add(0);
      } else {
        final double centerY = topEdge + line.height / 2;
        final TextPosition pos = painter.getPositionForOffset(Offset(0, centerY));
        final TextRange range = painter.getLineBoundary(pos);
        final int rawStart = range.start < 0 ? pos.offset : range.start;
        starts.add((rawStart - prefixLength).clamp(0, text.length));
      }
      topEdge += line.height;
    }
    // 行首偏移必须单调不减，异常时回退到上一行
    for (int i = 1; i < starts.length; i++) {
      if (starts[i] < starts[i - 1]) starts[i] = starts[i - 1];
    }
    painter.dispose();
    return _LineLayout(heights: heights, starts: starts, textLength: text.length);
  }
}

/// 段落按行拆解后的行高与行首偏移
class _LineLayout {
  const _LineLayout({
    required this.heights,
    required this.starts,
    required this.textLength,
  });

  final List<double> heights;
  final List<int> starts;
  final int textLength;
}

/// 页内文本块
///
/// [start] / [end] 为块在所属段落内的字符区间（UTF-16），
/// 普通段落整段一个块，超长段落按行拆成多个块。
@immutable
class ReaderBlock {
  const ReaderBlock({
    required this.paragraphIndex,
    required this.start,
    required this.end,
    required this.height,
  });

  /// 所属段落在正文中的序号
  final int paragraphIndex;

  /// 块在段落内的起始偏移
  final int start;

  /// 块在段落内的结束偏移（不含）
  final int end;

  /// 块的排版高度（含行分隔线）
  final double height;
}

/// 一页的内容切片
@immutable
class ReaderPageSlice {
  const ReaderPageSlice({
    required this.blocks,
    required this.hasTitle,
  });

  /// 页内文本块
  final List<ReaderBlock> blocks;

  /// 是否在本页顶部渲染章节标题
  final bool hasTitle;

  /// 本页首个文本块所属段落序号（为空表示无正文）
  int get firstParagraphIndex => blocks.isEmpty ? -1 : blocks.first.paragraphIndex;
}

/// 分页过程中的可变状态：已生成的页、当前页的文本块与已用高度
class _PageBuilder {
  _PageBuilder({
    required this.titleShown,
    required this.titleHeight,
    required this.pageLimit,
  }) : used = titleHeight;

  final bool titleShown;
  final double titleHeight;
  final double pageLimit;
  final List<ReaderPageSlice> pages = <ReaderPageSlice>[];
  List<ReaderBlock> blocks = <ReaderBlock>[];
  double used;

  /// 当前页剩余可用高度
  double get remaining => pageLimit - used;

  /// 当前页追加一块
  void addBlock(ReaderBlock block) {
    blocks.add(block);
    used += block.height;
  }

  /// 尝试整块放到当前页：放不下先翻页再试，仍放不下返回 false
  bool tryAppend(ReaderBlock block) {
    if (block.height <= remaining) {
      addBlock(block);
      return true;
    }
    if (blocks.isNotEmpty) {
      flush();
      if (block.height <= remaining) {
        addBlock(block);
        return true;
      }
    }
    return false;
  }

  /// 结束当前页，开启新的一页
  void flush() {
    pages.add(ReaderPageSlice(blocks: blocks, hasTitle: titleShown));
    blocks = <ReaderBlock>[];
    used = titleHeight;
  }
}
