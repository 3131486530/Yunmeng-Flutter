/// 大纲转白板的布局投影
///
/// 只做单向投影：大纲树是唯一数据源，白板视图按层级把节点摊到画布坐标上，
/// 不写回任何结构，也不生成独立的图谱文件，因此不引入新的存储与同步成本。
/// 关闭的节点（[OutlineNode.isExpanded] 为 false）其子树不参与投影，
/// 这样白板视图和大纲当前的折叠状态保持一致。
///
/// 节点尺寸按真实文本测量：宽度按最长一行的字数估算并限制在
/// [_minWidth]~[_maxWidth] 之间，高度用 [TextPainter] 按该宽度换行实测，
/// 因此节点文字在白板上完整显示，不做行数截断，也不会出现相邻层重叠。
library;

import 'package:flutter/painting.dart';
import 'package:yunmeng/core/models/graph/graph_document.dart';
import 'package:yunmeng/core/models/outline_models.dart';
import 'package:yunmeng/core/utils/sentence_lead_span.dart';
import 'package:yunmeng/core/utils/sentence_lead_style.dart';

/// 把大纲树投影成一份只读的白板文档
class OutlineBoardLayout {
  const OutlineBoardLayout._();

  /// 同级节点之间的横向间距
  static const double _siblingGap = 28;

  /// 相邻层级之间的最小竖向间距
  static const double _levelGap = 48;

  /// 画布四周留白
  static const double _padding = 48;

  /// 节点最小宽度
  static const double _minWidth = 120;

  /// 节点最大宽度（超出后改为换行增高）
  static const double _maxWidth = 240;

  /// 节点左右内边距，需与白板卡片保持一致
  static const double _hPad = 10;

  /// 节点上下内边距，需与白板卡片保持一致
  static const double _vPad = 6;

  /// 正文字号，需与白板卡片保持一致
  static const double _bodyFontSize = 14;

  /// 一级标题字号，需与白板卡片保持一致
  static const double _headingFontSize = 14;

  /// 行高系数，需与白板卡片保持一致
  static const double _lineHeight = 1.43;

  /// 节点最小高度
  static const double _minHeight = 36;

  /// 一级标题节点最小高度
  static const double _headingMinHeight = 36;

  /// 按层级自上而下排布，父节点在子节点上方居中
  ///
  /// [roots] 为大纲根节点列表；返回的文档只用于渲染，不落盘。
  static GraphDocument build({
    required String bookTitle,
    required List<OutlineNode> roots,
  }) {
    final DateTime now = DateTime.now();
    final GraphDocument doc = GraphDocument(
      id: 'outline_board',
      title: bookTitle,
      kind: GraphKind.whiteboard,
      createdAt: now,
      updatedAt: now,
    );
    if (roots.isEmpty) return doc;

    // 1. 自底向上量出每棵子树的横向占位
    final Map<String, double> widths = <String, double>{};
    _measureWidths(roots, widths);

    // 2. 逐层量出该层最高节点，用于层与层之间避让
    final List<double> depthHeights = <double>[];
    _measureDepthHeights(roots, widths, depthHeights, 0);

    final List<double> depthOffsets = <double>[];
    double cursorY = _padding;
    for (final double height in depthHeights) {
      depthOffsets.add(cursorY);
      cursorY += height + _levelGap;
    }

    // 3. 自顶向下摆放节点与连线
    final Map<String, double> heights = <String, double>{};
    double cursorX = _padding;
    for (int i = 0; i < roots.length; i++) {
      if (i > 0) cursorX += _siblingGap;
      cursorX = _place(
        node: roots[i],
        left: cursorX,
        depth: 0,
        parentGraphId: null,
        widths: widths,
        heights: heights,
        depthOffsets: depthOffsets,
        doc: doc,
      );
    }
    return doc;
  }

  /// 图谱节点标识加专用前缀，避免与真实图谱节点标识冲突
  static String graphIdOf(OutlineNode node) => 'on_${node.id}';

  /// 把图谱节点标识还原成大纲节点标识
  static String outlineIdOf(String graphId) =>
      graphId.startsWith('on_') ? graphId.substring(3) : graphId;

  /// 节点在画布上显示的文本：保留完整内容，仅空文本给占位名
  static String _displayText(OutlineNode node) {
    final String text = node.text.trim();
    return text.isEmpty ? '未命名主题' : text;
  }

  /// 节点字号
  static double _fontSizeOf(OutlineNode node) =>
      textStyleOf(isHeading: node.headingLevel == 1).fontSize ??
      _bodyFontSize;

  /// 白板节点统一的文本样式
  ///
  /// 显式关闭字间距与字距微调（`inherit: false`），使渲染侧与测量侧
  /// 用完全相同的字体度量；否则主题里的 letterSpacing 会让文本多折一行，
  /// 而卡片高度是按测量值算的，最终表现为最后一行被裁掉。
  static TextStyle textStyleOf({required bool isHeading}) {
    // 标题优先用独立的标题样式，未设置时退回正文样式
    final TextStyle? style =
        isHeading ? (_customHeadingStyle ?? _customStyle) : _customStyle;
    final double fontSize =
        style?.fontSize ?? (isHeading ? _headingFontSize : _bodyFontSize);
    return TextStyle(
      inherit: false,
      fontFamily: style?.fontFamily,
      fontSize: fontSize,
      color: style?.color,
      fontWeight: isHeading ? FontWeight.w600 : FontWeight.w400,
      height: _lineHeight,
      letterSpacing: 0,
      wordSpacing: 0,
    );
  }

  /// 白板设置解析出的文字样式，投影测量与卡片渲染共用
  static TextStyle? _customStyle;

  /// 是否对正文节点启用句子首字加粗放大；标题节点不参与，保持标题统一
  static bool _sentenceLeadEnabled = true;

  /// 注入句子首字开关；开关只改变文本富文本构成，字号度量随之变化，需重建投影
  static void applySentenceLeadEnabled(bool enabled) {
    _sentenceLeadEnabled = enabled;
  }

  /// 节点文本的富文本：正文按句子首字加粗放大，标题保持单一 span
  ///
  /// 测量与渲染必须共用本方法，样式才可能逐字对齐。
  static InlineSpan spanOf(
    String text, {
    required bool isHeading,
    TextStyle? baseStyle,
  }) {
    return SentenceLeadSpan.build(
      text,
      baseStyle: baseStyle ?? textStyleOf(isHeading: isHeading),
      enabled: !isHeading && _sentenceLeadEnabled,
    );
  }

  /// 白板设置解析出的标题文字样式（字体、字号、颜色）
  static TextStyle? _customHeadingStyle;

  /// 注入白板设置（字体、字号、字体颜色）；传 null 恢复默认度量
  ///
  /// 字号参与节点宽高测量，因此更换设置后需重新 [build] 投影文档。
  static void applyTextStyle(TextStyle? style) {
    _customStyle = style;
  }

  /// 注入白板标题设置（字体、字号、标题颜色）；传 null 表示标题跟随正文
  ///
  /// 标题字号同样参与节点宽高测量，设置变化后需重新 [build] 投影文档。
  static void applyHeadingTextStyle(TextStyle? style) {
    _customHeadingStyle = style;
  }

  /// 按最长一行的字数估算节点宽度，超出上限后交给换行增高
  static double _ownWidth(OutlineNode node) {
    int longest = 0;
    for (final String line in _displayText(node).split('\n')) {
      final int length = line.runes.length;
      if (length > longest) longest = length;
    }
    // 首字放大后单字横向占位变大，按比例补足估算余量，避免首字被压到下一行
    final double leadExtra = _sentenceLeadEnabled && node.headingLevel != 1
        ? _fontSizeOf(node) * (SentenceLeadStyle.scale - 1) * 2
        : 0;
    final double width = longest * _fontSizeOf(node) + _hPad * 2 + leadExtra;
    if (width < _minWidth) return _minWidth;
    if (width > _maxWidth) return _maxWidth;
    return width;
  }

  /// 按节点宽度换行实测节点高度，保证文本完整显示
  static double _ownHeight(OutlineNode node, double width) {
    final TextPainter painter = TextPainter(
      text: spanOf(
        _displayText(node),
        isHeading: node.headingLevel == 1,
      ),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
      maxLines: null,
    )..layout(maxWidth: width - _hPad * 2);
    final double minHeight = node.headingLevel == 1
        ? _headingMinHeight
        : _minHeight;
    // 多留 2 像素吸收字体度量误差，避免最后一行被裁掉
    final double height = painter.height + _vPad * 2 + 2;
    painter.dispose();
    return height < minHeight ? minHeight : height;
  }

  /// 递归量出子树横向占位：子树比自身宽时以子树为准
  static double _measureWidths(
    List<OutlineNode> nodes,
    Map<String, double> widths,
  ) {
    double total = 0;
    for (int i = 0; i < nodes.length; i++) {
      final OutlineNode node = nodes[i];
      final double own = _ownWidth(node);
      final bool hasChildren = node.isExpanded && node.children.isNotEmpty;
      final double childrenWidth = hasChildren
          ? _measureWidths(node.children, widths)
          : 0;
      final double width = childrenWidth > own ? childrenWidth : own;
      widths[node.id] = width;
      if (i > 0) total += _siblingGap;
      total += width;
    }
    return total;
  }

  /// 逐层记录最高节点高度
  static void _measureDepthHeights(
    List<OutlineNode> nodes,
    Map<String, double> widths,
    List<double> depthHeights,
    int depth,
  ) {
    for (final OutlineNode node in nodes) {
      final double height = _ownHeight(node, _ownWidth(node));
      while (depthHeights.length <= depth) {
        depthHeights.add(0);
      }
      if (height > depthHeights[depth]) depthHeights[depth] = height;
      if (node.isExpanded && node.children.isNotEmpty) {
        _measureDepthHeights(node.children, widths, depthHeights, depth + 1);
      }
    }
  }

  /// 摆放单个节点及其子树，返回该子树右边界
  static double _place({
    required OutlineNode node,
    required double left,
    required int depth,
    required String? parentGraphId,
    required Map<String, double> widths,
    required Map<String, double> heights,
    required List<double> depthOffsets,
    required GraphDocument doc,
  }) {
    final double width = widths[node.id] ?? _ownWidth(node);
    final double ownWidth = _ownWidth(node);
    final double ownHeight = heights[node.id] ??= _ownHeight(node, ownWidth);
    final String graphId = graphIdOf(node);
    final double x = left + (width - ownWidth) / 2;
    final double y = depth < depthOffsets.length
        ? depthOffsets[depth]
        : _padding + depth * (_minHeight + _levelGap);

    doc.nodes.add(
      GraphNode(
        id: graphId,
        text: _displayText(node),
        x: x,
        y: y,
        width: ownWidth,
        height: ownHeight,
        parentId: parentGraphId ?? '',
        // 一级标题在白板上加粗放大，卡片据此选择字号与字重
        shape: node.headingLevel == 1 ? 'h1' : '',
        // 备注随投影带入，只读白板据此决定是否显示查看入口
        detail: node.note,
      ),
    );
    if (parentGraphId != null) {
      doc.edges.add(
        GraphEdge(
          id: 'oe_${parentGraphId}_$graphId',
          fromId: parentGraphId,
          toId: graphId,
        ),
      );
    }

    if (!node.isExpanded || node.children.isEmpty) {
      return left + width;
    }
    final double childrenWidth = _childrenWidth(node.children, widths);
    double cursor = left + (width - childrenWidth) / 2;
    if (cursor < left) cursor = left;
    for (int i = 0; i < node.children.length; i++) {
      if (i > 0) cursor += _siblingGap;
      cursor = _place(
        node: node.children[i],
        left: cursor,
        depth: depth + 1,
        parentGraphId: graphId,
        widths: widths,
        heights: heights,
        depthOffsets: depthOffsets,
        doc: doc,
      );
    }
    return left + width;
  }

  /// 子节点总宽度
  static double _childrenWidth(
    List<OutlineNode> children,
    Map<String, double> widths,
  ) {
    double total = 0;
    for (int i = 0; i < children.length; i++) {
      if (i > 0) total += _siblingGap;
      total += widths[children[i].id] ?? _ownWidth(children[i]);
    }
    return total;
  }
}
