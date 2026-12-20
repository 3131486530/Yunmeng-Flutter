import 'package:flutter/widgets.dart';
import 'package:yunmeng/core/utils/sentence_lead_style.dart';
import 'package:yunmeng/core/utils/text_style_range.dart';

/// 富文本编辑控制器
///
/// 在 [TextEditingController] 基础上增加样式区间支持，
/// 重写 [buildTextSpan] 根据 [styleRanges] 生成带样式的 [TextSpan]。
///
/// 样式区间维护由外部（编辑器）完成，本类只负责渲染。
class RichTextEditingController extends TextEditingController {
  // 透明画笔：copyWith(background: ...) 会顺带清空 backgroundColor
  static final Paint _transparentBackground = Paint()
    ..color = const Color(0x00000000);

  /// 样式区间列表
  ///
  /// 由外部维护并设置，应为不重叠、按 start 排序的规范形式。
  List<TextStyleRange> _styleRanges = const [];

  /// 样式应用器
  ///
  /// 接收基础样式（来自 TextField 的 style）和区间标记位，
  /// 返回叠加样式后的最终 [TextStyle]。
  /// 由外部设置，因为需要访问主题色等上下文信息。
  TextStyle Function(TextStyle baseStyle, TextStyleFlags flags) styleResolver;

  RichTextEditingController({
    required this.styleResolver,
    super.text,
  });

  /// 获取样式区间列表
  List<TextStyleRange> get styleRanges => _styleRanges;

  /// 设置样式区间列表并触发重建
  set styleRanges(List<TextStyleRange> ranges) {
    _styleRanges = ranges;
    notifyListeners();
  }

  /// 主动触发一次重建
  ///
  /// [notifyListeners] 对外受保护，编辑器改写 [sentenceLeadEnabled]、[dimmed]
  /// 等渲染属性后需要立刻重绘，统一由本方法代发通知。
  void refresh() => notifyListeners();

  /// 查找匹配范围列表（相对于本节点控制器文本的偏移量）
  ///
  /// 由外部（大纲编辑器）设置，用于在节点文本上叠加查找匹配高亮。
  /// 该属性通常在父组件的 build 阶段赋值，父组件重建会带动内部 TextField 重建，
  /// 从而调用 [buildTextSpan] 读取最新值，因此赋值时无需通知监听者。
  List<TextSelection> findMatches = const [];

  /// 当前选中匹配在 [findMatches] 中的索引（-1 表示无选中）
  int currentMatchIndex = -1;

  /// 是否对句子首字加粗放大
  ///
  /// 由外部（大纲编辑器）在构建节点时按「首字加粗放大」设置赋值，
  /// 与正文编辑器、白板共用同一套句首切分规则。
  bool sentenceLeadEnabled = false;

  /// 是否整体淡化文字颜色（专注模式下光标不在的节点）
  ///
  /// 由外部（大纲编辑器）在节点重建时赋值；只把文字颜色压到较低的不透明度，
  /// 不改动字号、字重与行高，避免淡化切换时出现排版跳动。
  bool dimmed = false;

  /// 淡化后文字颜色保留的不透明度系数，与章节编辑器专注模式一致
  ///
  /// 公开供大纲标题等非节点文本复用，保证同一专注模式下整屏淡化程度一致。
  static const double dimmedOpacity = 0.22;

  /// 按专注模式淡化样式中的文字颜色
  ///
  /// 未开启淡化、或样式未指定文字颜色时原样返回，交由编辑器默认色渲染。
  TextStyle _dim(TextStyle style) {
    if (!dimmed) return style;
    final Color? color = style.color;
    if (color == null) return style;
    return style.copyWith(
      color: color.withValues(alpha: color.a * dimmedOpacity),
    );
  }

  /// 追加普通文本片段
  ///
  /// 开启句子首字强调时，把片段按句首区间再切分，首字使用放大加粗样式。
  void _appendPlainText(
    List<TextSpan> children,
    String text,
    int from,
    int to,
    TextStyle baseStyle, {
    List<({int start, int end})>? leads,
  }) {
    if (from >= to) return;
    if (leads == null || leads.isEmpty) {
      children.add(TextSpan(text: text.substring(from, to), style: _dim(baseStyle)));
      return;
    }
    int cursor = from;
    for (final ({int start, int end}) lead in leads) {
      if (lead.end <= cursor) continue;
      if (lead.start >= to) break;
      final int start = lead.start < cursor ? cursor : lead.start;
      if (start > cursor) {
        children.add(TextSpan(
          text: text.substring(cursor, start),
          style: _dim(baseStyle),
        ));
      }
      final int end = lead.end > to ? to : lead.end;
      children.add(TextSpan(
        text: text.substring(start, end),
        style: _dim(SentenceLeadStyle.emphasize(baseStyle)),
      ));
      cursor = end;
    }
    if (cursor < to) {
      children.add(TextSpan(text: text.substring(cursor, to), style: _dim(baseStyle)));
    }
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final text = this.text;
    final baseStyle = (style ?? const TextStyle()).copyWith(
      background: _transparentBackground,
    );
    final hasFindMatches = findMatches.isNotEmpty;
    final bool leadOn = sentenceLeadEnabled && text.isNotEmpty;

    // 无样式区间且无查找匹配时，使用默认构建；开启句首强调时需自行分段
    if (_styleRanges.isEmpty && !hasFindMatches && !leadOn) {
      return super.buildTextSpan(
        context: context,
        style: _dim(baseStyle),
        withComposing: withComposing,
      );
    }

    if (text.isEmpty) {
      return TextSpan(text: '', style: baseStyle);
    }

    // 句首区间只与文本内容有关，单次构建内复用
    final List<({int start, int end})>? leads =
        leadOn ? SentenceLeadStyle.leadRanges(text, atSentenceStart: true) : null;

    // 按 start 排序，确保分段顺序正确
    final sortedRanges = List<TextStyleRange>.from(_styleRanges)
      ..sort((a, b) => a.start.compareTo(b.start));

    final children = <TextSpan>[];
    var currentPos = 0;

    for (final range in sortedRanges) {
      // 跳过无效区间
      if (range.start >= range.end || range.flags.isEmpty) continue;

      // 裁剪到文本长度范围内
      final start = range.start.clamp(0, text.length);
      final end = range.end.clamp(0, text.length);
      if (start >= end) continue;

      // 添加无样式的前导段
      if (currentPos < start) {
        _appendPlainText(children, text, currentPos, start, baseStyle, leads: leads);
      }

      // 添加带样式的段
      children.add(TextSpan(
        text: text.substring(start, end),
        // 字底色改由 QwTextFieldPainter 在选区之前绘制
        style: _dim(styleResolver(baseStyle, range.flags)).copyWith(
          background: _transparentBackground,
        ),
      ));
      currentPos = end;
    }

    // 添加尾部无样式段
    if (currentPos < text.length) {
      _appendPlainText(children, text, currentPos, text.length, baseStyle, leads: leads);
    }

    // 无有效分段且无查找匹配时，回退到默认构建
    if (children.isEmpty && !hasFindMatches) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }

    // children 为空时（仅有查找匹配），将整段文本作为单一普通段
    if (children.isEmpty) {
      _appendPlainText(children, text, 0, text.length, baseStyle, leads: leads);
    }

    // 查找匹配底色改由 QwTextFieldPainter 绘制
    return TextSpan(style: baseStyle, children: children);
  }
}

/// 默认样式解析器：将样式标记位叠加到基础样式
///
/// 处理加粗、斜体、下划线、删除线四种标记：
/// - 加粗/斜体：直接设置 fontWeight/fontStyle
/// - 下划线/删除线：合并到 decoration
/// - 删除线状态下叠加半透明灰色到原文字颜色，保留原色基调
/// - 字体颜色/字底颜色：直接覆盖基础样式的 color/backgroundColor
/// - 关联文本：使用 [linkColor] 着色、字号缩小两号、字重略微加粗
TextStyle defaultStyleResolver(
  TextStyle baseStyle,
  TextStyleFlags flags, {
  Color? linkColor,
}) {
  var style = baseStyle;
  if (flags.bold) {
    style = style.copyWith(fontWeight: FontWeight.bold);
  }
  if (flags.italic) {
    style = style.copyWith(fontStyle: FontStyle.italic);
  }
  // 文字颜色：优先使用区间标记的字体颜色，其次基础样式颜色
  // 删除线状态下叠加灰色，保留原色基调
  var color = flags.foregroundColor ?? baseStyle.color ?? const Color(0xFF000000);
  if (flags.strikethrough) {
    color = Color.alphaBlend(
      const Color.fromARGB(128, 128, 128, 128),
      color,
    );
  }
  // 装饰：下划线 + 删除线合并
  final decorations = <TextDecoration>[];
  if (flags.underline) decorations.add(TextDecoration.underline);
  if (flags.strikethrough) decorations.add(TextDecoration.lineThrough);
  var resolved = style.copyWith(
    color: color,
    backgroundColor: flags.backgroundColor ?? baseStyle.backgroundColor,
    decoration: TextDecoration.combine(decorations),
    decorationColor: color,
  );

  // 关联文本：主题色着色、字号缩小两号、略粗于常规但弱于加粗
  if (flags.linkId != null) {
    final double? baseFontSize = baseStyle.fontSize;
    final double? linkFontSize = baseFontSize == null
        ? null
        : (baseFontSize - 2 < 8 ? 8.0 : baseFontSize - 2);
    resolved = resolved.copyWith(
      color: linkColor ?? resolved.color,
      fontSize: linkFontSize,
      fontWeight: resolved.fontWeight == FontWeight.bold ? FontWeight.bold : FontWeight.w600,
    );
  }

  return resolved;
}
