import 'package:flutter_test/flutter_test.dart';
import 'package:yunmeng/core/utils/chapter_number_utils.dart';

void main() {
  group('parseChapterNumber', () {
    test('解析阿拉伯数字序号', () {
      final info = ChapterNumberUtils.parseChapterNumber('第1章 起风了');
      expect(info, isNotNull);
      expect(info!.number, 1);
      expect(info.format, ChapterNumberFormat.arabic);
      expect(info.padding, 1);
    });

    test('保留阿拉伯数字的补零位数', () {
      expect(
        ChapterNumberUtils.parseChapterNumber('第007章')!.padding,
        3,
      );
      expect(
        ChapterNumberUtils.parseChapterNumber('第007章')!.number,
        7,
      );
    });

    test('解析中文位置制序号', () {
      final twelve = ChapterNumberUtils.parseChapterNumber('第十二章');
      expect(twelve!.number, 12);
      expect(twelve.format, ChapterNumberFormat.chinesePositional);

      final hundredNinetyFive =
          ChapterNumberUtils.parseChapterNumber('第一百九十五章');
      expect(hundredNinetyFive!.number, 195);
      expect(
        hundredNinetyFive.format,
        ChapterNumberFormat.chinesePositional,
      );
    });

    test('解析中文逐位制序号', () {
      final info = ChapterNumberUtils.parseChapterNumber('第一九五章');
      expect(info!.number, 195);
      expect(info.format, ChapterNumberFormat.chineseDigitByDigit);
    });

    test('没有第…章结构时返回 null', () {
      expect(ChapterNumberUtils.parseChapterNumber('序章'), isNull);
      expect(ChapterNumberUtils.parseChapterNumber('番外 一'), isNull);
      expect(ChapterNumberUtils.parseChapterNumber(''), isNull);
    });
  });

  group('generateNextChapterNumber', () {
    test('阿拉伯数字递增不补零', () {
      expect(
        ChapterNumberUtils.generateNextChapterNumber(
          const ChapterNumberInfo(
            number: 7,
            format: ChapterNumberFormat.arabic,
            padding: 3,
          ),
        ),
        '第8章 ',
      );
    });

    test('中文位置制递增', () {
      expect(
        ChapterNumberUtils.generateNextChapterNumber(
          const ChapterNumberInfo(
            number: 12,
            format: ChapterNumberFormat.chinesePositional,
          ),
        ),
        '第十三章 ',
      );
    });

    test('中文逐位制递增', () {
      expect(
        ChapterNumberUtils.generateNextChapterNumber(
          const ChapterNumberInfo(
            number: 195,
            format: ChapterNumberFormat.chineseDigitByDigit,
          ),
        ),
        '第一九六章 ',
      );
    });

    test('默认序号从 1 开始', () {
      expect(ChapterNumberUtils.generateDefaultChapterNumber(1), '第1章 ');
    });
  });

  group('renumberTitleTo', () {
    test('保留标题其余文字并沿用原格式', () {
      expect(
        ChapterNumberUtils.renumberTitleTo('第十二章 相遇', 13),
        '第十三章 相遇',
      );
    });

    test('补号后不保留补零', () {
      expect(
        ChapterNumberUtils.renumberTitleTo('第007章 相遇', 8),
        '第8章 相遇',
      );
    });

    test('无法解析序号时返回 null', () {
      expect(ChapterNumberUtils.renumberTitleTo('序章', 1), isNull);
    });
  });
}
