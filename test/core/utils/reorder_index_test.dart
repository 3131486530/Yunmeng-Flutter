import 'package:flutter_test/flutter_test.dart';
import 'package:yunmeng/core/utils/reorder_index.dart';

void main() {
  group('resolveReorderInsertIndex', () {
    test('向前拖动时目标位置就是插入位置', () {
      // 0..4 中把第 3 项拖到第 1 项之前
      expect(
        resolveReorderInsertIndex(oldIndex: 3, newIndex: 1, itemCount: 5),
        1,
      );
    });

    test('向后拖动时目标位置要往前挪一格', () {
      // 把第 1 项拖到第 4 项之前：移除后后面的元素前移一格，插入位置为 3
      expect(
        resolveReorderInsertIndex(oldIndex: 1, newIndex: 4, itemCount: 5),
        3,
      );
    });

    test('拖到列表末尾得到最后一位', () {
      expect(
        resolveReorderInsertIndex(oldIndex: 0, newIndex: 5, itemCount: 5),
        4,
      );
    });

    test('拖到列表开头得到 0', () {
      expect(
        resolveReorderInsertIndex(oldIndex: 4, newIndex: 0, itemCount: 5),
        0,
      );
    });

    test('拖回原位不产生顺序变化', () {
      // 放在自己前面
      expect(
        resolveReorderInsertIndex(oldIndex: 2, newIndex: 2, itemCount: 5),
        isNull,
      );
      // 放在自己后面一位，换算后仍是原位
      expect(
        resolveReorderInsertIndex(oldIndex: 2, newIndex: 3, itemCount: 5),
        isNull,
      );
    });

    test('原索引越界返回 null', () {
      expect(
        resolveReorderInsertIndex(oldIndex: -1, newIndex: 0, itemCount: 5),
        isNull,
      );
      expect(
        resolveReorderInsertIndex(oldIndex: 5, newIndex: 0, itemCount: 5),
        isNull,
      );
    });

    test('目标位置越界返回 null', () {
      expect(
        resolveReorderInsertIndex(oldIndex: 0, newIndex: -1, itemCount: 5),
        isNull,
      );
      expect(
        resolveReorderInsertIndex(oldIndex: 0, newIndex: 6, itemCount: 5),
        isNull,
      );
    });

    test('空列表上的任何拖动都被拒绝', () {
      expect(
        resolveReorderInsertIndex(oldIndex: 0, newIndex: 0, itemCount: 0),
        isNull,
      );
    });

    test('单元素列表上的拖动都被拒绝', () {
      expect(
        resolveReorderInsertIndex(oldIndex: 0, newIndex: 0, itemCount: 1),
        isNull,
      );
      expect(
        resolveReorderInsertIndex(oldIndex: 0, newIndex: 1, itemCount: 1),
        isNull,
      );
    });
  });
}
