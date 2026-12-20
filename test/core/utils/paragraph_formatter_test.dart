import 'package:flutter_test/flutter_test.dart';
import 'package:yunmeng/core/utils/paragraph_formatter.dart';

/// 断行、缩进、空行全关的基础选项
const ParagraphFormatOptions _plain = ParagraphFormatOptions(
  breakEnabled: false,
  breakMarks: '',
  reflow: false,
  useCharIndent: false,
  blankLineBetween: false,
);

void main() {
  group('ParagraphFormatter.formatText 基础整理', () {
    test('规则全关时只按原有换行分段', () {
      expect(
        ParagraphFormatter.formatText('第一段\n第二段', options: _plain),
        '第一段\n第二段',
      );
    });

    test('空行不在结果中保留成多余空段', () {
      expect(
        ParagraphFormatter.formatText('第一段\n\n第二段', options: _plain),
        '第一段\n第二段',
      );
    });

    test('开启段落间空行后段间插一个空行', () {
      const ParagraphFormatOptions options = ParagraphFormatOptions(
        breakEnabled: false,
        breakMarks: '',
        reflow: false,
        useCharIndent: false,
        blankLineBetween: true,
      );
      expect(
        ParagraphFormatter.formatText('第一段\n第二段', options: options),
        '第一段\n\n第二段',
      );
    });

    test('开启字符缩进后每段首加两个全角空格', () {
      const ParagraphFormatOptions options = ParagraphFormatOptions(
        breakEnabled: false,
        breakMarks: '',
        reflow: false,
        useCharIndent: true,
        blankLineBetween: false,
      );
      expect(
        ParagraphFormatter.formatText('第一段\n第二段', options: options),
        '\u{3000}\u{3000}第一段\n\u{3000}\u{3000}第二段',
      );
    });

    test('原有缩进空白被去掉后按设置重新缩进', () {
      const ParagraphFormatOptions options = ParagraphFormatOptions(
        breakEnabled: false,
        breakMarks: '',
        reflow: false,
        useCharIndent: true,
        blankLineBetween: false,
      );
      expect(
        ParagraphFormatter.formatText('\u{3000}\u{3000}第一段', options: options),
        '\u{3000}\u{3000}第一段',
      );
    });

    test('空文本整理后仍为空', () {
      expect(ParagraphFormatter.formatText('', options: _plain), '');
    });
  });

  group('ParagraphFormatter.formatText 按标点断行', () {
    const ParagraphFormatOptions options = ParagraphFormatOptions(
      breakEnabled: true,
      breakMarks: '。',
      reflow: false,
      useCharIndent: false,
      blankLineBetween: false,
    );

    test('句末标点后另起一行且标点留在上一行', () {
      expect(
        ParagraphFormatter.formatText('他说。她说。', options: options),
        '他说。\n她说。',
      );
    });

    test('整篇重排时原有换行不影响断句结果', () {
      const ParagraphFormatOptions reflowOptions = ParagraphFormatOptions(
        breakEnabled: true,
        breakMarks: '。',
        reflow: true,
        useCharIndent: false,
        blankLineBetween: false,
      );
      expect(
        ParagraphFormatter.formatText('他说。\n她说。', options: reflowOptions),
        '他说。\n她说。',
      );
    });

    test('断行标点为空时退化为只按换行分段', () {
      const ParagraphFormatOptions emptyMarks = ParagraphFormatOptions(
        breakEnabled: true,
        breakMarks: '',
        reflow: false,
        useCharIndent: false,
        blankLineBetween: false,
      );
      expect(
        ParagraphFormatter.formatText('他说。她说。', options: emptyMarks),
        '他说。她说。',
      );
    });
  });

  group('ParagraphFormatter.format 光标映射', () {
    test('光标停在原来的位置', () {
      final ParagraphFormatOutput output = ParagraphFormatter.format(
        '第一段\n第二段',
        options: _plain,
        cursorOffset: 3,
      );
      expect(output.text, '第一段\n第二段');
      expect(output.cursorOffset, 3);
    });

    test('不传光标时落在文末', () {
      final ParagraphFormatOutput output = ParagraphFormatter.format(
        '第一段\n第二段',
        options: _plain,
      );
      expect(output.cursorOffset, output.text.length);
    });

    test('光标超过原文长度时收敛到文末', () {
      final ParagraphFormatOutput output = ParagraphFormatter.format(
        '第一段\n第二段',
        options: _plain,
        cursorOffset: 100,
      );
      expect(output.cursorOffset, output.text.length);
    });

    test('文首光标映射到文首', () {
      final ParagraphFormatOutput output = ParagraphFormatter.format(
        '第一段\n第二段',
        options: _plain,
        cursorOffset: 0,
      );
      expect(output.cursorOffset, 1);
    });
  });
}
