import 'package:material_ui/material_ui.dart';

import 'sentence_lead_style.dart';

/// 大纲节点文本的句子首字加粗放大富文本
///
/// 白板卡片渲染与卡片测高共用本工具，保证「测量用的 span」与「渲染用的 span」
/// 完全一致；否则首字放大后的行宽变化会让实测高度与实际渲染高度不符，
/// 表现为卡片底部的文字被裁掉。
///
/// 切分规则复用 [SentenceLeadStyle.leadRanges]，与正文编辑器、阅读模式一致：
/// 段落起点与句读标点之后的第一个可见字符即句首。
class SentenceLeadSpan {
  const SentenceLeadSpan._();

  /// 构建节点文本的富文本
  ///
  /// [enabled] 为 false 时返回单一 span，行为与原直接使用 [TextStyle] 的 [Text] 一致。
  static InlineSpan build(
    String text, {
    required TextStyle baseStyle,
    required bool enabled,
  }) {
    if (!enabled || text.isEmpty) {
      return TextSpan(text: text, style: baseStyle);
    }
    final List<({int start, int end})> leads = SentenceLeadStyle.leadRanges(
      text,
      atSentenceStart: true,
    );
    if (leads.isEmpty) {
      return TextSpan(text: text, style: baseStyle);
    }

    final TextStyle leadStyle = SentenceLeadStyle.emphasize(baseStyle);
    final List<TextSpan> children = <TextSpan>[];
    int cursor = 0;
    for (final ({int start, int end}) range in leads) {
      if (range.start > cursor) {
        children.add(TextSpan(text: text.substring(cursor, range.start)));
      }
      children.add(
        TextSpan(text: text.substring(range.start, range.end), style: leadStyle),
      );
      cursor = range.end;
    }
    if (cursor < text.length) {
      children.add(TextSpan(text: text.substring(cursor)));
    }
    return TextSpan(style: baseStyle, children: children);
  }
}