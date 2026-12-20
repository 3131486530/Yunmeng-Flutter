import 'package:material_ui/material_ui.dart';

/// 句子首字加粗放大：句读切分与首字样式
///
/// 句子按句读标点切分：段落起点以及「。，、；：？！…」等标点之后，
/// 第一个非空白、非标点的字符即视为下一句的首字。
/// 首字渲染为「加粗 + 字号放大到 1.10 倍」。
///
/// 正文编辑器（re_editor 行样式）与阅读模式（分页 span）共用本工具，
/// 保证两处切分规则完全一致。
class SentenceLeadStyle {
  const SentenceLeadStyle._();

  /// 首字字号相对正文字号的倍数（放大 0.10 → 1.10 倍）
  static const double scale = 1.10;

  /// 句读标点：命中后其后的第一个正文用字即为下一句首字
  ///
  /// 中英文标点混排都纳入，右引号、右括号、省略号等收尾符号同样视为句读停顿。
  static const Set<int> _breakCodeUnits = <int>{
    0x2E, // .
    0x2C, // ,
    0x3B, // ;
    0x3A, // :
    0x3F, // ?
    0x21, // !
    0x3002, // 。
    0xFF0C, // ，
    0x3001, // 、
    0xFF1B, // ；
    0xFF1A, // ：
    0xFF1F, // ？
    0xFF01, // ！
    0x2026, // …
    0x2014, // —
    0xFF5E, // ～
    0x3010, // 【
    0x3011, // 】
    0x300C, // 「
    0x300D, // 」
    0x300E, // 『
    0x300F, // 』
    0x300A, // 《
    0x300B, // 》
    0x3008, // 〈
    0x3009, // 〉
    0xFF08, // （
    0xFF09, // ）
    0x0028, // (
    0x0029, // )
    0x201C, // “
    0x201D, // ”
    0x2018, // ‘
    0x2019, // ’
    0x0022, // "
    0x0027, // '
    0x3014, // 〔
    0x3015, // 〕
    0x000A, // \n
    0x000D, // \r
  };

  /// 是否为句读停顿字符（标点或换行）
  static bool isBreakCodeUnit(int codeUnit) => _breakCodeUnits.contains(codeUnit);

  /// 是否为 ASCII 数字
  static bool _isDigitCodeUnit(int codeUnit) => codeUnit >= 0x30 && codeUnit <= 0x39;

  /// 判断 [text] 中第 [index] 个字符是否构成句读停顿
  ///
  /// ASCII 句点与逗号夹在数字中间时属于小数或千分位（如 3.14、1,000），
  /// 不视为句子停顿，避免把小数部分误判成句首。
  static bool _isBreakAt(String text, int index) {
    final int unit = text.codeUnitAt(index);
    if (!_breakCodeUnits.contains(unit)) return false;
    if (unit == 0x2E || unit == 0x2C) {
      final bool prevDigit = index > 0 && _isDigitCodeUnit(text.codeUnitAt(index - 1));
      final bool nextDigit =
          index + 1 < text.length && _isDigitCodeUnit(text.codeUnitAt(index + 1));
      if (prevDigit && nextDigit) return false;
    }
    return true;
  }

  /// 是否为空白字符（含全角空格与制表符）
  ///
  /// 空白不属于正文用字：段首缩进用的全角空格既不参与切分，也不改变
  /// 「等待下一句首字」的状态，从而保证缩进后的第一个字仍是首字。
  static bool isBlankCodeUnit(int codeUnit) =>
      codeUnit == 0x20 ||
      codeUnit == 0x09 ||
      codeUnit == 0x0A ||
      codeUnit == 0x0D ||
      codeUnit == 0x3000 ||
      codeUnit == 0x00A0;

  /// 单个字符在 [text] 中占用的长度（代理对按 2 个 code unit 计）
  static int charEnd(String text, int start) {
    final int length = text.length;
    if (start + 1 >= length) return start + 1;
    final int unit = text.codeUnitAt(start);
    // 高代理 + 低代理组成一个完整字符，避免把表情等字符切成半个
    if (unit >= 0xD800 && unit <= 0xDBFF) {
      final int next = text.codeUnitAt(start + 1);
      if (next >= 0xDC00 && next <= 0xDFFF) return start + 2;
    }
    return start + 1;
  }

  /// 计算 [text] 中每个句首字符的区间（相对 [text] 起始的偏移）
  ///
  /// [atSentenceStart] 表示 [text] 的首字符是否已经处于新句开头：
  /// 段落起点、或紧邻的上一个字符是句读标点时传 true；
  /// 传入的是段落中间的切片时传 false，避免把句中字符误判为句首。
  static List<({int start, int end})> leadRanges(
    String text, {
    required bool atSentenceStart,
  }) {
    final List<({int start, int end})> result = <({int start, int end})>[];
    if (text.isEmpty) return result;

    bool expectingLead = atSentenceStart;
    final int length = text.length;
    int i = 0;
    while (i < length) {
      final int unit = text.codeUnitAt(i);
      if (isBlankCodeUnit(unit)) {
        i++;
        continue;
      }
      if (_isBreakAt(text, i)) {
        expectingLead = true;
        i++;
        continue;
      }
      final int end = charEnd(text, i);
      if (expectingLead) {
        result.add((start: i, end: end));
        expectingLead = false;
      }
      i = end;
    }
    return result;
  }

  /// 扫描整篇正文，返回每行的起始偏移与全部句首字符的起始偏移
  ///
  /// 编辑器按行渲染，逐行调用时需要知道「本行首字符是否句首」，
  /// 因此预先算好行起始与句首集合，渲染时按行内偏移查表即可。
  static ({List<int> lineStarts, Set<int> leadStarts}) scanDocument(String text) {
    final List<int> lineStarts = <int>[0];
    final Set<int> leadStarts = <int>{};

    bool expectingLead = true;
    final int length = text.length;
    int i = 0;
    while (i < length) {
      final int unit = text.codeUnitAt(i);
      // CRLF 按一个换行处理：行起点只在 \n 处登记，避免多算一行导致行号错位
      if (unit == 0x0D && i + 1 < length && text.codeUnitAt(i + 1) == 0x0A) {
        i++;
        continue;
      }
      if (unit == 0x0A || unit == 0x0D) {
        // 换行既是上一句的结束，也是下一行的起点
        expectingLead = true;
        lineStarts.add(i + 1);
        i++;
        continue;
      }
      if (isBlankCodeUnit(unit)) {
        i++;
        continue;
      }
      if (_isBreakAt(text, i)) {
        expectingLead = true;
        i++;
        continue;
      }
      final int end = charEnd(text, i);
      if (expectingLead) {
        leadStarts.add(i);
        expectingLead = false;
      }
      i = end;
    }
    return (lineStarts: lineStarts, leadStarts: leadStarts);
  }

  /// 首字样式：在基础样式上加粗并把字号放大到 1.10 倍
  ///
  /// 基础样式没有字号时只加粗，交由外层继承字号，避免产生 0 号字。
  static TextStyle emphasize(TextStyle baseStyle) {
    final double? size = baseStyle.fontSize;
    return baseStyle.copyWith(
      fontWeight: FontWeight.bold,
      fontSize: size == null ? null : size * scale,
    );
  }
}