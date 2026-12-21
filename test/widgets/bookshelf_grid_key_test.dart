// 书架 - 网格卡片 key 契约守卫
//
// 背景：书卡外层为了隔离重绘包了 RepaintBoundary，而拖拽排序插件
// （flutter_reorderable_grid_view）在初始化时会对每个**直接子级**执行
// `child.key! as ValueKey`，并且这一步不在 assert 保护内。
// 因此一旦把 ValueKey 挂到内层卡片、外层 RepaintBoundary 不带 key，
// debug 下断言报错、release 下抛空指针，整个网格区域会被替换成
// 灰色错误块，表现为「书架不显示任何内容」。
//
// 这里用源码结构断言守住这条契约，避免以后调整卡片包装时再次把 key 放错层。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  const gridSource = 'lib/pages/home/bookshelf/widgets/all_books_grid.dart';

  String readGridSource() {
    final file = File(gridSource);
    expect(
      file.existsSync(),
      isTrue,
      reason: '找不到书架网格源码：$gridSource（测试需在项目根目录运行）',
    );
    return file.readAsStringSync();
  }

  test('书卡外层 RepaintBoundary 自带 ValueKey，满足拖拽插件契约', () {
    final source = readGridSource();

    // 定位书卡生成区块
    final mapIndex = source.indexOf('filteredBooks.map(');
    expect(mapIndex, isNot(-1), reason: '未找到书卡生成逻辑');
    final endIndex = source.indexOf('}).toList()', mapIndex);
    expect(endIndex, isNot(-1), reason: '未找到书卡生成逻辑的结束位置');
    final block = source.substring(mapIndex, endIndex);

    // 外层必须是带 key 的 RepaintBoundary
    final boundaryIndex = block.indexOf('RepaintBoundary(');
    expect(boundaryIndex, isNot(-1), reason: '书卡外层缺少 RepaintBoundary');

    final boundaryHead = block.substring(
      boundaryIndex,
      block.indexOf('child:', boundaryIndex),
    );
    expect(
      boundaryHead.contains('key: ValueKey(book.uuid)'),
      isTrue,
      reason: 'RepaintBoundary 外层必须挂 key: ValueKey(book.uuid)，'
          '否则拖拽插件取 child.key! 会在 release 下抛空指针，书架整块空白',
    );

    // 内层卡片不再重复挂同值 key，避免读者误以为 key 属于卡片
    final cardIndex = block.indexOf('HoverBookItem(', boundaryIndex);
    expect(cardIndex, isNot(-1), reason: '未找到书卡组件 HoverBookItem');
    final cardHead = block.substring(
      cardIndex,
      block.indexOf('book: book', cardIndex),
    );
    expect(
      cardHead.contains('key: ValueKey(book.uuid)'),
      isFalse,
      reason: 'key 应挂在 RepaintBoundary 外层，不要重复挂在内层卡片上',
    );
  });
}