import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';
import 'package:re_highlight/re_highlight.dart';

/// fork 内单测：覆盖段落坐标换算、选区换算、段落缓存命中三层契约。
///
/// 这些行为都是编辑器高亮热路径的直接依赖：
/// - 段落缓存一旦不命中，长章节每帧都会全量重排；
/// - 段落坐标换算错了，光标定位与选区高亮会整行偏移；
/// - 选区换算错了，行号 + 行内偏移会被映射到错误的全文位置。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const TextStyle style = TextStyle(fontSize: 14, color: Color(0xFF000000));

  DebugCodeParagraphCache newCache() =>
      DebugCodeParagraphCache()..updateBaseStyle(style);

  group('段落缓存命中', () {
    test('同内容同样式的新建 span 复用同一段落实例', () {
      final cache = newCache();
      final TextSpan first = TextSpan(text: '第一章 归途', style: style);
      final TextSpan second = TextSpan(text: '第一章 归途', style: style);

      // 每帧渲染都会新建 TextSpan，若 key 用对象身份就永远命中不了。
      expect(cache.keyOf(first), cache.keyOf(second));

      final IParagraph a = cache.build(first, 400);
      final IParagraph b = cache.build(second, 400);

      expect(identical(a, b), isTrue, reason: '内容与样式完全相同的行必须复用已排好的段落');
      expect(cache.size, 1);
      expect(identical(cache.cachedFor(second), a), isTrue);
    });

    test('文本改动一个字符后不再命中', () {
      final cache = newCache();
      final IParagraph before = cache.build(
        TextSpan(text: '第一章 归途', style: style),
        400,
      );
      final IParagraph after = cache.build(
        TextSpan(text: '第一章 归途。', style: style),
        400,
      );

      expect(identical(before, after), isFalse);
      expect(cache.size, 2);
    });

    test('文本相同但高亮样式不同时不命中', () {
      final cache = newCache();
      const TextStyle red = TextStyle(fontSize: 14, color: Color(0xFFFF0000));

      final IParagraph plain = cache.build(
        TextSpan(text: 'abc', style: style),
        400,
      );
      // 文本一样、只是后一个字符被着色，属于必须重建的场景：
      // 若指纹漏掉样式，颜色会停在旧位置。
      final IParagraph colored = cache.build(
        TextSpan(
          children: <InlineSpan>[
            TextSpan(text: 'ab', style: style),
            TextSpan(text: 'c', style: red),
          ],
        ),
        400,
      );

      expect(
        cache.keyOf(TextSpan(text: 'abc', style: style)),
        isNot(
          cache.keyOf(
            TextSpan(
              children: <InlineSpan>[
                TextSpan(text: 'ab', style: style),
                TextSpan(text: 'c', style: red),
              ],
            ),
          ),
        ),
      );
      expect(identical(plain, colored), isFalse);
    });

    test('排版宽度变化时清空旧缓存', () {
      final cache = newCache();
      final TextSpan span = TextSpan(text: '宽度切换', style: style);

      final IParagraph wide = cache.build(span, 400);
      expect(cache.size, 1);

      // 宽度变了，旧段落是按旧约束排的，必须作废。
      expect(cache.size, 1);
      final IParagraph narrow = cache.build(span, 300);
      expect(identical(wide, narrow), isFalse);
      expect(cache.size, 1);
    });

    test('首行缩进变化时清空缓存', () {
      final cache = newCache();
      final TextSpan span = TextSpan(text: '视觉缩进' * 8, style: style);

      final IParagraph before = cache.build(span, 400);
      expect(cache.size, 1);

      cache.updateFirstLineIndent(28);
      expect(cache.size, 0, reason: '缩进宽度变了，旧段落排版结果作废');

      final IParagraph after = cache.build(span, 400);
      expect(identical(before, after), isFalse);
      expect(after.length, span.toPlainText().length);
    });

    test('缓存超出上限被清空后仍能正常命中', () {
      final cache = newCache();
      const TextSpan stable = TextSpan(text: '稳定行', style: style);

      for (int i = 0; i < DebugCodeParagraphCache.capacity + 5; i++) {
        cache.build(TextSpan(text: '行$i', style: style), 400);
      }
      expect(cache.size, lessThanOrEqualTo(DebugCodeParagraphCache.capacity));

      // 清空只影响旧条目，不能影响后续复用。
      final IParagraph a = cache.build(stable, 400);
      final IParagraph b = cache.build(stable, 400);
      expect(identical(a, b), isTrue);
      expect(a.length, 3);
    });
  });

  group('段落坐标换算', () {
    test('单行段落的长度与行数', () {
      final IParagraph paragraph = newCache().build(
        TextSpan(text: 'abcdef', style: style),
        400,
      );

      expect(paragraph.length, 6);
      expect(paragraph.lineCount, 1);

      final Offset? head = paragraph.getOffset(const TextPosition(offset: 0));
      expect(head, isNotNull);
      expect(head!.dy, 0);
      expect(head.dx, 0);
    });

    test('显式换行按行拆开且行边界不跨换行符', () {
      final IParagraph paragraph = newCache().build(
        TextSpan(text: 'a\nbb\nccc', style: style),
        400,
      );

      expect(paragraph.length, 8);
      expect(paragraph.lineCount, 3);

      // 索引：0='a' 1='\n' 2='b' 3='b' 4='\n' 5..7='ccc'
      final TextRange boundary = paragraph.getLineBoundary(
        const TextPosition(offset: 3),
      );
      expect(boundary.start, 2);
      expect(boundary.end, 4);
    });

    test('字符偏移与像素偏移可往返', () {
      final IParagraph paragraph = newCache().build(
        TextSpan(text: 'abcdef', style: style),
        400,
      );

      final Offset? offset = paragraph.getOffset(const TextPosition(offset: 3));
      expect(offset, isNotNull);

      final TextPosition back = paragraph.getPosition(offset!);
      expect(back.offset, inInclusiveRange(2, 4));
    });

    test('视觉首行缩进把首行坐标整体右移且可往返', () {
      final String text = 'a' * 200;
      const double indent = 100;
      final IParagraph plain = newCache().build(
        TextSpan(text: text, style: style),
        300,
      );

      final IParagraph indented = (newCache()..updateFirstLineIndent(indent))
          .build(TextSpan(text: text, style: style), 300);

      expect(indented.length, 200);
      // 缩进只吃首行可用宽度，不该让整段的行数变少。
      expect(indented.lineCount, greaterThanOrEqualTo(plain.lineCount));

      final Offset? plainStart = plain.getOffset(const TextPosition(offset: 0));
      final Offset? indentedStart = indented.getOffset(
        const TextPosition(offset: 0),
      );
      expect(plainStart, isNotNull);
      expect(indentedStart, isNotNull);
      // 首行起点整体右移一个缩进量，绘制与命中判定共用这个基准。
      expect(indentedStart!.dx - plainStart!.dx, closeTo(indent, 0.5));
      expect(indentedStart.dy, closeTo(plainStart.dy, 0.5));

      // 命中判定要先把缩进扣回去，否则点在缩进留白上会被算到行外。
      expect(indented.getPosition(indentedStart).offset, 0);
    });
  });

  group('选区换算', () {
    test('文本按行拆分，行号加行内偏移可原样读回', () {
      final CodeLineEditingController controller =
          CodeLineEditingController.fromText('第一章\n第二章\n第三章');

      expect(controller.codeLines.length, 3);
      expect(controller.codeLines[0].text, '第一章');
      expect(controller.codeLines[2].text, '第三章');

      controller.selection = const CodeLineSelection.collapsed(
        index: 1,
        offset: 2,
      );
      expect(controller.selection.baseIndex, 1);
      expect(controller.selection.baseOffset, 2);
      expect(controller.selection.extentIndex, 1);
      expect(controller.selection.extentOffset, 2);
    });

    test('全选覆盖首行首到末行尾', () {
      final CodeLineEditingController controller =
          CodeLineEditingController.fromText('aaa\nbb\nc');

      controller.selectAll();

      expect(controller.selection.baseIndex, 0);
      expect(controller.selection.baseOffset, 0);
      expect(controller.selection.extentIndex, 2);
      expect(controller.selection.extentOffset, 1);
      expect(controller.isAllSelected, isTrue);
    });

    test('左右移动跨行时行号与行内偏移同步换算', () {
      final CodeLineEditingController controller =
          CodeLineEditingController.fromText('aaaa\nbbbb');

      // 行首继续左移必须落到上一行末尾，而不是停在上一行行首。
      controller.selection = const CodeLineSelection.collapsed(
        index: 1,
        offset: 0,
      );
      controller.moveCursor(AxisDirection.left);
      expect(controller.selection.baseIndex, 0);
      expect(controller.selection.baseOffset, 4);

      // 行尾继续右移必须落到下一行行首。
      controller.moveCursor(AxisDirection.right);
      expect(controller.selection.baseIndex, 1);
      expect(controller.selection.baseOffset, 0);
    });

    test('跨行选区可拆成起止位置', () {
      const CodeLineSelection selection = CodeLineSelection(
        baseIndex: 0,
        baseOffset: 1,
        extentIndex: 1,
        extentOffset: 3,
      );

      expect(selection.isSameLine, isFalse);
      expect(selection.isCollapsed, isFalse);
      expect(selection.start.index, 0);
      expect(selection.start.offset, 1);
      expect(selection.end.index, 1);
      expect(selection.end.offset, 3);
    });

    test('页首页尾把光标送到全文两端', () {
      final CodeLineEditingController controller =
          CodeLineEditingController.fromText('aaaa\nbbbb');

      controller.moveCursorToPageEnd();
      expect(controller.selection.baseIndex, 1);
      expect(controller.selection.baseOffset, 4);

      controller.moveCursorToPageStart();
      expect(controller.selection.baseIndex, 0);
      expect(controller.selection.baseOffset, 0);
    });

    test('空文档下光标停在唯一空行的起点', () {
      final CodeLineEditingController controller =
          CodeLineEditingController.fromText('');

      expect(controller.codeLines.length, 1);
      expect(controller.codeLines[0].text, '');

      controller.selection = const CodeLineSelection.collapsed(
        index: 0,
        offset: 0,
      );
      controller.moveCursorToLineEnd();
      expect(controller.selection.baseIndex, 0);
      expect(controller.selection.baseOffset, 0);
    });
  });

  group('emoji 与 ZWJ 边界', () {
    // 家族 emoji：4 个码点用 ZWJ 连接，共 11 个 UTF-16 单元，屏幕上只占一个字。
    const String family =
        '\u{1F468}\u200D\u{1F469}\u200D\u{1F467}\u200D\u{1F466}';

    test('单个 emoji 的 UTF-16 长度与字素长度不同', () {
      final CodeLine line = CodeLine('\u{1F600}');
      expect(line.length, 2);
      expect(line.characterLength, 1);
    });

    test('ZWJ 家族序列整体算一个字素', () {
      final CodeLine line = CodeLine(family);
      expect(line.length, 11);
      expect(line.characterLength, 1);
      expect(line.takeCharacter(1), family);
      expect(line.takeLastCharacter(1), family);
      expect(line.skipCharacter(1), isEmpty);
      expect(line.skipLastCharacter(1), isEmpty);
    });

    test('混排行按字素切分，不切出半个代理对', () {
      final CodeLine line = CodeLine('a\u{1F600}b');
      expect(line.length, 4);
      expect(line.characterLength, 3);
      expect(line.takeCharacter(2), 'a\u{1F600}');
      expect(line.skipCharacter(2), 'b');
      expect(line.skipLastCharacter(2), 'a');
      expect(line.takeCharacterAt(1), '\u{1F600}');
      expect(line.takeCharacterAtLastIndex(1), '\u{1F600}');
    });

    test('行尾只有一个字素时能整行删干净', () {
      // 行尾退格的判据是 characterLength == 1，不是 length == 1：
      // 一行只有一个 emoji 时 length 是 2，按 length 判会只删掉半个代理对，留下乱码。
      final CodeLine line = CodeLine('\u{1F600}');
      expect(line.characterLength, 1);
      expect(line.length, 2);
      expect(line.takeLastCharacter(1), '\u{1F600}');
      expect(line.skipLastCharacter(1), isEmpty);
    });

    test('ZWJ 序列在排版层不被拆成多行', () {
      final IParagraph paragraph = newCache().build(
        TextSpan(text: family, style: style),
        400,
      );
      expect(paragraph.length, 11, reason: '段落长度与行内偏移同一坐标系，按 UTF-16 单元计');
      expect(paragraph.lineCount, 1);

      final Offset? start = paragraph.getOffset(const TextPosition(offset: 0));
      expect(start, isNotNull);
      expect(start!.dx, 0);
      // 家族序列在排版层是一个字素簇，簇内部偏移没有独立的 caret box，
      // 取位置会返回 null（含末尾 offset = 11）。上层必须把光标回退到簇起点，
      // 否则表现为"光标消失"。这里只锁"要么落在首行同高、要么取不到"，
      // 不把簇内定位能力写死，将来内核支持簇内定位无需改这条。
      final Offset? end = paragraph.getOffset(const TextPosition(offset: 11));
      if (end != null) {
        expect(end.dy, closeTo(start.dy, 0.5), reason: '末尾位置必须与起点同一行');
        expect(end.dx, greaterThanOrEqualTo(start.dx));
      }
    });
  });

  group('合成字素簇内的光标坐标兜底', () {
    // 一家四口：11 个 UTF-16 单元、1 个字素簇，簇内部偏移取不到 caret box
    const String zwjFamily =
        '\u{1F468}\u200D\u{1F469}\u200D\u{1F467}\u200D\u{1F466}';

    IParagraph buildFamily(String text) => newCache().build(
      TextSpan(text: text, style: style),
      400,
    );

    test('簇内部偏移不再返回 null', () {
      final IParagraph paragraph = buildFamily(zwjFamily);
      expect(paragraph.length, 11);
      for (final int offset in <int>[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]) {
        final Offset? value = paragraph.getOffset(TextPosition(offset: offset));
        expect(
          value,
          isNotNull,
          reason: 'offset $offset 落在合成簇内部，兜底后必须给出可用坐标',
        );
      }
    });

    test('簇内部坐标与簇起点落在同一行', () {
      final IParagraph paragraph = buildFamily(zwjFamily);
      final Offset start = paragraph.getOffset(const TextPosition(offset: 0))!;
      expect(start.dx, 0);
      for (final int offset in <int>[2, 5, 8, 10]) {
        final Offset value = paragraph.getOffset(TextPosition(offset: offset))!;
        expect(
          value.dy,
          closeTo(start.dy, 0.5),
          reason: '簇内部 offset $offset 的纵坐标必须留在本行',
        );
        expect(value.dx, greaterThanOrEqualTo(start.dx));
      }
    });

    test('簇尾偏移与首行同高且不越界', () {
      final IParagraph paragraph = buildFamily(zwjFamily);
      final Offset start = paragraph.getOffset(const TextPosition(offset: 0))!;
      final Offset? tail = paragraph.getOffset(const TextPosition(offset: 11));
      expect(tail, isNotNull);
      expect(tail!.dy, closeTo(start.dy, 0.5));
      expect(tail.dx, greaterThanOrEqualTo(start.dx));
    });

    test('混排文本里的簇内部偏移同样可兜底', () {
      final String text = '光标${zwjFamily}之后还有正文';
      final IParagraph paragraph = buildFamily(text);
      final int clusterStart = text.indexOf(zwjFamily);
      expect(clusterStart, 2);
      for (final int delta in <int>[1, 3, 5, 7, 9, 11]) {
        final Offset? value =
            paragraph.getOffset(TextPosition(offset: clusterStart + delta));
        expect(value, isNotNull, reason: '混排文本 offset ${clusterStart + delta} 必须可用');
      }
      final Offset before =
          paragraph.getOffset(TextPosition(offset: clusterStart))!;
      final Offset inside =
          paragraph.getOffset(TextPosition(offset: clusterStart + 5))!;
      expect(inside.dy, closeTo(before.dy, 0.5));
    });
  });

  group('高亮增量解析', () {
    test('末尾追加时只重算最后一行', () {
      const List<String> before = <String>['第一章', '第二章', '第三章'];
      const List<String> after = <String>['第一章', '第二章', '第三章。'];
      expect(DebugHighlightIncrement.sharedPrefixLines(before, after), 2);
      expect(
        DebugHighlightIncrement.suffixLines(after, 2),
        <String>['第三章。'],
        reason: '前缀可以原样沿用，尾部必须重算',
      );
    });

    test('中间插入行时插入点之后全部重算', () {
      const List<String> before = <String>['a', 'b', 'c'];
      const List<String> after = <String>['a', 'x', 'b', 'c'];
      expect(DebugHighlightIncrement.sharedPrefixLines(before, after), 1);
      expect(
        DebugHighlightIncrement.suffixLines(after, 1),
        <String>['x', 'b', 'c'],
        reason: '插入行上方可能开着块注释或字符串，后缀不能只看行数对齐',
      );
    });

    test('删除末行时前缀只保留仍然存在的行', () {
      const List<String> before = <String>['a', 'b', 'c'];
      const List<String> after = <String>['a', 'b'];
      expect(DebugHighlightIncrement.sharedPrefixLines(before, after), 2);
      expect(DebugHighlightIncrement.suffixLines(after, 2), isEmpty);
    });

    test('首行改动退化为全量重算', () {
      const List<String> before = <String>['a', 'b', 'c'];
      const List<String> after = <String>['x', 'b', 'c'];
      expect(DebugHighlightIncrement.sharedPrefixLines(before, after), 0);
      expect(
        DebugHighlightIncrement.suffixLines(after, 0),
        <String>['x', 'b', 'c'],
      );
    });

    test('内容一致时整篇都能沿用', () {
      const List<String> lines = <String>['a', 'b', 'c'];
      expect(DebugHighlightIncrement.sharedPrefixLines(lines, lines), 3);
      expect(DebugHighlightIncrement.suffixLines(lines, 3), isEmpty);
    });
  });

  group('高亮引擎行数契约', () {
    // 只走 canHighlight: false 的纯文本分支：它不需要任何语言规则，但和正常
    // 路径共用同一套 renderer，因此足以验证「结果条数 == 行数」这条契约。
    final Highlight highlight = Highlight();

    int count(List<String> lines) => DebugHighlightEngine.renderedLineCount(
      highlight: highlight,
      codes: CodeLines.of(lines.map(CodeLine.new)),
      languages: const <String>['plain'],
      canHighlight: false,
    );

    test('多行文档结果条数等于行数', () {
      expect(count(<String>['void main() {}', 'final x = 1;']), 2);
    });

    test('末尾空行也占一条结果', () {
      expect(
        count(<String>['void main() {}', '']),
        2,
        reason: '补齐缺行，否则以空行结尾的文档每键都会回退全量',
      );
    });

    test('中间空行不丢行', () {
      expect(count(<String>['a', '', 'b']), 3);
    });

    test('空文档不返回任何结果', () {
      expect(count(<String>[]), 0);
    });
  });
}
