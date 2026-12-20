/// 列表拖拽排序的索引换算
///
/// `ReorderableListView` 的 `newIndex` 语义是「插入到该位置之前」，取值范围为
/// 0..itemCount（等于 itemCount 表示移到末尾）；而列表自身的 `removeAt` + `insert`
/// 需要的是元素在「移除之后」的列表中应插入的位置。
///
/// 章节列表与分卷列表原本各自手写了一遍这段换算，抽成纯函数后可以单独用单测
/// 锁住边界：越界不改动、放回原位不改动、向后拖动少一格。
int? resolveReorderInsertIndex({
  required int oldIndex,
  required int newIndex,
  required int itemCount,
}) {
  if (oldIndex < 0 || oldIndex >= itemCount) return null;
  if (newIndex < 0 || newIndex > itemCount) return null;

  // 向后拖动时，被拖动的元素会先从原位置移除，后面的元素整体前移一格，
  // 因此目标位置要往前挪一格；向前拖动时目标位置就是插入位置
  final int insertIndex = oldIndex < newIndex ? newIndex - 1 : newIndex;

  // 拖回原位：不产生任何顺序变化
  if (insertIndex == oldIndex) return null;

  return insertIndex;
}
