import 'package:yunmeng/core/services/settings_service.dart';

/// 段落整理的断行规则
///
/// 规则来自排版设置中的「段落整理」三项（是否按标点断行、断行标点、
/// 是否忽略原有换行整篇重排），以及排版设置里的首行缩进与自动空行。
class ParagraphFormatOptions {
  const ParagraphFormatOptions({
    required this.breakEnabled,
    required this.breakMarks,
    required this.reflow,
    required this.useCharIndent,
    required this.blankLineBetween,
  });

  /// 是否在句末标点后换行
  final bool breakEnabled;

  /// 句末标点集合，每个字符视为一种标点
  final String breakMarks;

  /// 是否忽略原有换行、把整篇当作一段重新断句
  final bool reflow;

  /// 是否用两个全角空格实现首行缩进
  final bool useCharIndent;

  /// 段落之间是否插入空行
  final bool blankLineBetween;

  /// 读取当前设置中的整理规则
  factory ParagraphFormatOptions.fromSettings() {
    final settings = SettingsService.instance;
    return ParagraphFormatOptions(
      breakEnabled: settings.paragraphBreakEnabled,
      breakMarks: settings.paragraphBreakMarks,
      reflow: settings.paragraphReflowEnabled,
      // 首行缩进是否由字符实现；由排版实现时不写入缩进字符
      useCharIndent:
          settings.isFirstLineIndentEnabled &&
          settings.isFullWidthSpaceIndentEnabled,
      blankLineBetween: settings.autoLineBreak,
    );
  }
}

/// 段落整理的结果
///
/// [text] 为整理后的正文，[cursorOffset] 为整理前光标在新区文中的对应位置，
/// 用于把光标留在原来停留的地方，而不是被拉回文首。
class ParagraphFormatOutput {
  const ParagraphFormatOutput({required this.text, required this.cursorOffset});

  /// 整理后的正文
  final String text;

  /// 整理后光标所在的扁平偏移量
  final int cursorOffset;
}

/// 已整理好的一行：正文、各字符对应的原文偏移、行首锚点偏移
class _FormattedLine {
  _FormattedLine(this.text, this.sources, this.start);

  final String text;

  /// 与 [text] 等长，逐字符记录它在原文中的偏移
  final List<int> sources;

  /// 该行在原文中的起始偏移，用于映射换行与缩进字符
  final int start;
}

/// 段落格式化工具
///
/// 对已有正文按设置进行段落整理：按句末标点断句、统一首行缩进与段落间空行。
/// 键入过程中的实时缩进由编辑器的缩进策略负责，不在此处理。
class ParagraphFormatter {
  ParagraphFormatter._();

  /// 卡片上可选的断行标点（顺序即写入设置的顺序）
  ///
  /// 前一组是句末标点；后一组是成对符号的右半部分（右引号、右括号），
  /// 对话或引语以右引号收尾时，同样可以把这里当作断行位置。
  static const List<String> breakMarkOptions = <String>[
    '。',
    '！',
    '？',
    '…',
    '；',
    '”',
    '）',
    '】',
    '》',
    '」',
    '』',
  ];

  /// 紧跟句末标点、应留在同一行内的收尾符号
  static const String _breakClosers = '”’」』）】》';

  /// 对文本进行段落格式化
  ///
  /// [options] 为空时读取当前设置。若断行规则关闭，则只做首行缩进与空行整理。
  static String formatText(String text, {ParagraphFormatOptions? options}) {
    return format(text, options: options).text;
  }

  /// 对文本进行段落格式化，并把光标位置映射到新正文
  ///
  /// [cursorOffset] 为整理前光标在原文中的扁平偏移量，负数表示不需要映射
  /// （此时 [ParagraphFormatOutput.cursorOffset] 为文末位置）。
  static ParagraphFormatOutput format(
    String text, {
    ParagraphFormatOptions? options,
    int cursorOffset = -1,
  }) {
    final ParagraphFormatOptions opts =
        options ?? ParagraphFormatOptions.fromSettings();
    final List<_FormattedLine> lines = _breakIntoLines(text, opts);

    final StringBuffer buffer = StringBuffer();
    // 输出字符到原文偏移的映射，单调不减，用于还原光标
    final List<int> sourceOfChar = <int>[];

    void write(String chunk, int sourceOffset) {
      buffer.write(chunk);
      for (int i = 0; i < chunk.length; i++) {
        sourceOfChar.add(sourceOffset);
      }
    }

    for (int index = 0; index < lines.length; index++) {
      final _FormattedLine line = lines[index];
      if (index > 0) {
        write(opts.blankLineBetween ? '\n\n' : '\n', line.start);
      }
      if (opts.useCharIndent) {
        write('\u{3000}\u{3000}', line.start);
      }
      for (int i = 0; i < line.text.length; i++) {
        write(line.text[i], line.sources[i]);
      }
    }

    final String formatted = buffer.toString();
    if (cursorOffset < 0) {
      return ParagraphFormatOutput(
        text: formatted,
        cursorOffset: formatted.length,
      );
    }

    // 取原文偏移不超过光标位置的最后一个输出字符，保证光标停在原处
    final int target = cursorOffset.clamp(0, text.length);
    int caret = 0;
    for (int i = 0; i < sourceOfChar.length; i++) {
      if (sourceOfChar[i] > target) break;
      caret = i + 1;
    }
    return ParagraphFormatOutput(text: formatted, cursorOffset: caret);
  }

  /// 按断行规则把原文切成若干行，同时记录每行的原文偏移
  ///
  /// 行首空白（含全角空格）不进入正文；整篇重排时忽略原有换行，
  /// 连续的断行标点与紧跟的收尾符号留在同一行。
  static List<_FormattedLine> _breakIntoLines(
    String text,
    ParagraphFormatOptions opts,
  ) {
    final List<_FormattedLine> lines = <_FormattedLine>[];
    final StringBuffer current = StringBuffer();
    final List<int> currentSources = <int>[];
    int lineStart = 0;
    bool blank = true;

    void flush(int nextStart) {
      if (!blank) {
        lines.add(
          _FormattedLine(
            current.toString(),
            List<int>.unmodifiable(currentSources),
            lineStart,
          ),
        );
      }
      current.clear();
      currentSources.clear();
      blank = true;
      lineStart = nextStart;
    }

    final bool breaking = opts.breakEnabled && opts.breakMarks.isNotEmpty;
    int index = 0;
    while (index < text.length) {
      final String char = text[index];

      if (char == '\n') {
        index++;
        // 整篇重排时原有换行不作为分界，直接丢弃
        if (opts.reflow) continue;
        flush(index);
        continue;
      }

      // 行首空白（含全角空格）不写入正文
      if (blank && _isBlankSpace(char)) {
        index++;
        lineStart = index;
        continue;
      }

      current.write(char);
      currentSources.add(index);
      if (!_isBlankSpace(char)) blank = false;
      index++;

      if (!breaking || !opts.breakMarks.contains(char)) continue;

      // 吸收连续的断行标点（如「……」「？！」）
      while (index < text.length &&
          text[index] != '\n' &&
          opts.breakMarks.contains(text[index])) {
        current.write(text[index]);
        currentSources.add(index);
        index++;
      }
      // 吸收紧随其后的收尾符号，避免出现以引号开头的孤立行
      while (index < text.length && _breakClosers.contains(text[index])) {
        current.write(text[index]);
        currentSources.add(index);
        index++;
      }
      flush(index);
    }

    flush(index);
    return lines;
  }

  /// 是否为空白字符（含全角空格）
  static bool _isBlankSpace(String char) {
    return char == '\u{3000}' || char.trim().isEmpty;
  }
}
