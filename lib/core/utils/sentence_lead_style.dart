import 'package:material_ui/material_ui.dart';

/// 句子首字加粗放大：句读切分与首字样式
///
/// 句子按句读标点切分：段落起点以及「。，、；：？！…」等标点之后，
/// 第一个非空白、非标点的字符即视为下一句的首字。
/// 首字渲染为「加粗 + 字号放大到 1.10 倍」。
///
/// 正文编辑器（re_editor 行样式）与阅读模式（分页 span）共用本工具，
/// 保证两处切分规则完全一致。
/// 分句首字表增量重算所需的上一次结果与本次改动的差分位置
///
/// 换行会把「等待下一句首字」的状态重新置起，因此每行都能独立扫描：
/// 只要知道上一版的表与本次改动的差分位置，就能只重扫受影响的那几行。
class SentenceLeadHint {
  const SentenceLeadHint({
    required this.previousText,
    required this.previousLineStarts,
    required this.previousLeadStarts,
    required this.previousLength,
    required this.prefixLength,
    required this.insertLength,
    required this.suffixLength,
  });

  /// 上一版正文（行首表与句首表正是由它算出的）
  ///
  /// 增量重算要判断被删掉的那一段里有没有回车：CRLF 被切在改动边界上时
  /// 行首会算多或算少，必须退回整章重扫。
  final String previousText;

  /// 上一版正文的行首表
  final List<int> previousLineStarts;

  /// 上一版正文的句首表（按偏移升序）
  final List<int> previousLeadStarts;

  /// 上一版正文的码元长度
  final int previousLength;

  /// 公共前缀长度
  final int prefixLength;

  /// 插入段的码元长度
  final int insertLength;

  /// 公共后缀长度
  final int suffixLength;
}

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
  /// 因此预先算好行起始与句首表，渲染时按行内偏移查表即可。
  ///
  /// 换行会把「等待下一句首字」的状态重新置起，所以每行都能独立扫描：
  /// 逐行扫与整章一遍扫过来结果完全一致，这也是增量重算成立的前提。
  static ({List<int> lineStarts, List<int> leadStarts}) scanDocument(String text) {
    final List<int> lineStarts = _scanLineStarts(text);
    final List<int> leadStarts = <int>[];
    for (int i = 0; i < lineStarts.length; i++) {
      _scanLineLeads(text, lineStarts[i], leadStarts);
    }
    return (lineStarts: lineStarts, leadStarts: leadStarts);
  }

  /// 按改动段增量重算行首表与句首表
  ///
  /// 结果与整章重扫逐项一致；差分字段与正文长度对不上，或改动窗口附近出现
  /// 回车（CRLF 可能被切在边界上，行首会算多或算少）时退回整章重扫，
  /// 宁可多扫一遍也不给出错位的句首。
  static ({List<int> lineStarts, List<int> leadStarts}) scanDocumentHinted(
    String text,
    SentenceLeadHint hint,
  ) {
    final List<int> previousLines = hint.previousLineStarts;
    final List<int> previousLeads = hint.previousLeadStarts;
    final int previousLength = hint.previousLength;
    final int prefix = hint.prefixLength;
    final int insertLength = hint.insertLength;
    final int suffix = hint.suffixLength;
    if (previousLines.isEmpty ||
        prefix < 0 ||
        suffix < 0 ||
        insertLength < 0 ||
        prefix + suffix > previousLength ||
        prefix + insertLength + suffix != text.length) {
      return scanDocument(text);
    }
    final int oldSuffixStart = previousLength - suffix;
    // 改动窗口任一侧贴着回车就退回整章重扫：CRLF 被切在边界上时，
    // 回车究竟算不算一个换行在两版之间会变化
    if (_hasCarriageReturn(text, prefix - 1, prefix + insertLength + 1) ||
        _hasCarriageReturn(hint.previousText, prefix - 1, oldSuffixStart + 1)) {
      return scanDocument(text);
    }
    final int delta = text.length - previousLength;
    // 改动点之前的行首原样保留，插入段里的换行全是新行首
    final int keep = _countStartsAtOrBefore(previousLines, prefix);
    final List<int> starts = List<int>.of(previousLines.take(keep));
    final int limit = prefix + insertLength;
    int cursor = prefix;
    while (cursor < limit) {
      final int index = text.indexOf('\n', cursor);
      if (index < 0 || index >= limit) break;
      starts.add(index + 1);
      cursor = index + 1;
    }
    // 后缀段整体平移；产生旧行首的换行若落在被删掉的那一段里，这个行首跟着消失
    for (int i = keep; i < previousLines.length; i++) {
      final int old = previousLines[i];
      if (old <= oldSuffixStart) continue;
      final int moved = old + delta;
      if (starts.isNotEmpty && moved <= starts.last) continue;
      starts.add(moved);
    }
    // 句首只需重扫改动段覆盖的那几行：之前原样保留、之后整体平移
    final int headEnd = previousLines[keep - 1];
    final int oldLastLine = _countStartsAtOrBefore(previousLines, oldSuffixStart) - 1;
    final int tailStartOld = oldLastLine + 1 < previousLines.length
        ? previousLines[oldLastLine + 1]
        : previousLength;
    final List<int> leads = <int>[];
    for (int i = 0; i < previousLeads.length; i++) {
      final int old = previousLeads[i];
      if (old < headEnd) leads.add(old);
    }
    final int newFirstLine = _countStartsAtOrBefore(starts, prefix) - 1;
    final int newLastLine = _countStartsAtOrBefore(starts, oldSuffixStart + delta) - 1;
    for (int i = newFirstLine; i <= newLastLine; i++) {
      _scanLineLeads(text, starts[i], leads);
    }
    for (int i = 0; i < previousLeads.length; i++) {
      final int old = previousLeads[i];
      if (old >= tailStartOld) leads.add(old + delta);
    }
    return (lineStarts: starts, leadStarts: leads);
  }

  /// 扫描全文行首表（CRLF 只算一次换行，单独的 \r 也另起一行）
  static List<int> _scanLineStarts(String text) {
    final List<int> starts = <int>[0];
    final int length = text.length;
    int i = 0;
    while (i < length) {
      final int unit = text.codeUnitAt(i);
      if (unit == 0x0D && i + 1 < length && text.codeUnitAt(i + 1) == 0x0A) {
        i++;
        continue;
      }
      if (unit == 0x0A || unit == 0x0D) starts.add(i + 1);
      i++;
    }
    return starts;
  }

  /// 行起点对应的行内容末尾（换行符之前）
  static int _lineContentEnd(String text, int lineStart) {
    final int length = text.length;
    int i = lineStart;
    while (i < length) {
      final int unit = text.codeUnitAt(i);
      if (unit == 0x0A || unit == 0x0D) return i;
      i++;
    }
    return length;
  }

  /// 扫描单行内容里的句首字符（行首状态恒为新句开头）
  static void _scanLineLeads(String text, int lineStart, List<int> out) {
    final int end = _lineContentEnd(text, lineStart);
    bool expectingLead = true;
    int i = lineStart;
    while (i < end) {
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
      final int next = charEnd(text, i);
      if (expectingLead) {
        out.add(i);
        expectingLead = false;
      }
      i = next;
    }
  }

  /// 行首表里最后一个不超过 [offset] 的行首个数（二分）
  static int _countStartsAtOrBefore(List<int> starts, int offset) {
    int low = 0;
    int high = starts.length;
    while (low < high) {
      final int mid = (low + high) >> 1;
      if (starts[mid] <= offset) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  /// 从 from 到 to 之间是否有回车符（两端越界自动收敛到正文范围）
  static bool _hasCarriageReturn(String text, int from, int to) {
    final int start = from < 0 ? 0 : from;
    final int end = to > text.length ? text.length : to;
    for (int i = start; i < end; i++) {
      if (text.codeUnitAt(i) == 0x0D) return true;
    }
    return false;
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