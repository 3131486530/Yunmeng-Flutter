import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/bookshelf_controller.dart';
import 'package:yunmeng/core/services/writing_stats_service.dart';

import 'widgets/book_rank_card.dart';

/// 统计页按区间取数的请求参数
///
/// 只放可比较的标量：窗口用字符串标识而不是 DateTime，
/// 否则每次 build 生成的 DateTime 都不同，family 会被反复重建。
class StatsRangeRequest {
  const StatsRangeRequest({required this.bookUuid, required this.window});

  /// 书籍 uuid，空字符串表示汇总全部书籍
  final String bookUuid;

  /// 窗口标识：last7 / last30 / week / month / year
  final String window;

  @override
  bool operator ==(Object other) =>
      other is StatsRangeRequest &&
      other.bookUuid == bookUuid &&
      other.window == window;

  @override
  int get hashCode => Object.hash(bookUuid, window);
}

/// 按窗口返回每日统计（无记录的天由服务层补齐空记录）
final statsRangeProvider =
    FutureProvider.family<List<DailyStat>, StatsRangeRequest>((ref, request) async {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final DateTime start;
  switch (request.window) {
    case 'last7':
      start = today.subtract(const Duration(days: 6));
      break;
    case 'last30':
      start = today.subtract(const Duration(days: 29));
      break;
    case 'week':
      start = today.subtract(Duration(days: today.weekday - 1));
      break;
    case 'month':
      start = DateTime(today.year, today.month, 1);
      break;
    default:
      start = DateTime(today.year, 1, 1);
  }
  return WritingStatsService.instance.getDailyStatsForRange(
    request.bookUuid,
    start,
    today,
  );
});

/// 各书累计码字字数，用于作品字数排行与分布
///
/// 服务层没有跨书籍的排行接口，按书架里的书逐本取总览再排序，
/// 书架通常是几十本的量级，逐本查询的成本可以接受。
final bookWordRankProvider = FutureProvider<List<BookWordEntry>>((ref) async {
  final bookshelf = ref.watch(bookshelfProvider);
  final entries = <BookWordEntry>[];
  for (final book in bookshelf.books) {
    final overview = await WritingStatsService.instance.getOverviewStats(book.uuid);
    entries.add(
      BookWordEntry(title: book.title, words: overview.totalWordsAdded),
    );
  }
  return entries;
});