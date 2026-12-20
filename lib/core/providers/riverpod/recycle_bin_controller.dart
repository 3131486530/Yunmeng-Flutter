import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/models/recycle_bin.dart';
import 'package:yunmeng/core/models/recycle_item.dart';
import 'package:yunmeng/core/models/book.dart';
import 'package:yunmeng/core/models/chapter.dart';
import 'package:yunmeng/core/models/volume.dart';
import 'package:yunmeng/core/models/setting_group.dart';
import 'package:yunmeng/core/models/setting_item.dart';
import 'package:yunmeng/core/services/app_paths.dart';
import 'package:yunmeng/core/data/drift_store.dart';
import 'package:yunmeng/core/services/backup_service.dart';
import 'package:yunmeng/core/services/cache_services/chapter_cursor_cache_service.dart';
import 'package:yunmeng/core/services/cache_services/misc_cache_service.dart';
import 'package:yunmeng/core/services/cache_services/outline_last_edit_cache_service.dart';
import 'package:yunmeng/core/services/cloud_sync/cloud_sync_service.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_models.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_state_store.dart';
import 'package:yunmeng/core/services/recycle_item_service.dart';
import 'package:yunmeng/core/services/workspace/book_folder_service.dart';

/// 回收站状态管理 Provider
///
/// 管理回收站中的书籍和章节/设定项数据
/// - 彻底删除书籍
/// - 批量彻底删除
/// - 清空回收站
///
/// 书籍的移入与恢复均由书架控制器负责（moveToRecycleBin / restoreFromRecycleBin），
/// 二者需同时写 bookModels、调整 orderIndex 并触发云同步，故不在此处重复实现。

/// 回收站不可变状态快照
///
/// 由 [RecycleBinController] 维护，所有字段不可变；列表按需在 getter 中排序，
/// 避免排序结果污染持久层返回的原始顺序。
@immutable
class RecycleBinState {
  const RecycleBinState({
    this.books = const <RecycleBinModel>[],
    this.items = const <RecycleItemModel>[],
    this.isInitialized = false,
    this.revision = 0,
  });

  /// 回收站中的书籍列表（原始顺序，未排序）
  final List<RecycleBinModel> books;

  /// 回收站中的章节/设定项列表（原始顺序，未排序）
  final List<RecycleItemModel> items;

  /// 是否已完成数据库初始化
  final bool isInitialized;

  /// 变更版本号：仅用于强制通知，不参与业务判断
  final int revision;

  /// 获取回收站中的所有书籍（按删除时间降序排列）
  List<RecycleBinModel> get recycledBooks {
    return books.toList()..sort((a, b) => b.deletedAt.compareTo(a.deletedAt));
  }

  /// 获取回收站中的书籍数量
  int get recycledBooksCount => books.length;

  /// 书籍回收站是否为空
  bool get isBooksEmpty => books.isEmpty;

  /// 获取回收站中的所有章节/设定项（按删除时间降序排列）
  List<RecycleItemModel> get recycledItems {
    return items.toList()..sort((a, b) => b.deletedAt.compareTo(a.deletedAt));
  }

  /// 获取回收站中的章节/设定项数量
  int get recycledItemsCount => items.length;

  /// 章节回收站是否为空
  bool get isItemsEmpty => items.isEmpty;

  /// 回收站是否整体为空（书籍和章节都为空）
  bool get isEmpty => isBooksEmpty && isItemsEmpty;

  RecycleBinState copyWith({
    List<RecycleBinModel>? books,
    List<RecycleItemModel>? items,
    bool? isInitialized,
    int? revision,
  }) {
    return RecycleBinState(
      books: books ?? this.books,
      items: items ?? this.items,
      isInitialized: isInitialized ?? this.isInitialized,
      revision: revision ?? this.revision,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RecycleBinState &&
        listEquals(other.books, books) &&
        listEquals(other.items, items) &&
        other.isInitialized == isInitialized &&
        other.revision == revision;
  }

  @override
  int get hashCode => Object.hash(
    Object.hashAll(books),
    Object.hashAll(items),
    isInitialized,
    revision,
  );
}

/// 回收站状态提供者
final recycleBinProvider =
    NotifierProvider<RecycleBinController, RecycleBinState>(
      RecycleBinController.new,
    );

/// 回收站控制器
///
/// 迁移自原 RecycleBinProvider（ChangeNotifier）。状态迁移到 [RecycleBinState]，
/// 书籍的移入与恢复仍由 Bookshelf 侧负责（moveToRecycleBin / restoreFromRecycleBin），
/// 二者需同时写 bookModels、调整 orderIndex 并触发云同步，故不在此处重复实现。
class RecycleBinController extends Notifier<RecycleBinState> {
  @override
  RecycleBinState build() {
    // 保持原构造函数中"创建即异步初始化"的时机
    Future<void>.microtask(_initDatabase);
    return const RecycleBinState();
  }

  /// 状态变更计数自增，保证即使字段值未变化也能触发监听方重建
  void _bump() => state = state.copyWith(revision: state.revision + 1);

  void _setBooks(List<RecycleBinModel> books) =>
      state = state.copyWith(books: books);

  void _setItems(List<RecycleItemModel> items) =>
      state = state.copyWith(items: items);

  /// 获取回收站中的所有书籍（按删除时间降序排列）
  List<RecycleBinModel> get recycledBooks => state.recycledBooks;

  /// 获取回收站中的书籍数量
  int get recycledBooksCount => state.recycledBooksCount;

  /// 书籍回收站是否为空
  bool get isBooksEmpty => state.isBooksEmpty;

  /// 获取回收站中的所有章节/设定项（按删除时间降序排列）
  List<RecycleItemModel> get recycledItems => state.recycledItems;

  /// 获取回收站中的章节/设定项数量
  int get recycledItemsCount => state.recycledItemsCount;

  /// 章节回收站是否为空
  bool get isItemsEmpty => state.isItemsEmpty;

  /// 回收站是否整体为空（书籍和章节都为空）
  bool get isEmpty => state.isEmpty;

  /// 是否已完成初始化
  bool get isInitialized => state.isInitialized;

  /// 加载数据
  Future<void> _initDatabase() async {
    // 确保 AppPaths 已初始化
    if (!AppPaths.instance.isInitialized) {
      await AppPaths.instance.initialize();
    }
    // 从数据库中拉取所有回收站数据
    await _loadRecycledBooks();
    await _loadRecycledItems();

    state = state.copyWith(isInitialized: true);
    _bump();
  }

  /// 从 drift 查出所有回收站书籍
  Future<void> _loadRecycledBooks() async {
    _setBooks(await DriftStore.instance.allRecycleBins());
  }

  /// 从 drift 查出所有回收项（章节/设定项）
  Future<void> _loadRecycledItems() async {
    _setItems(await DriftStore.instance.allRecycleItems());
  }

  /// 刷新回收站数据（同时刷新书籍和章节回收站）
  Future<void> refresh() async {
    // 如果数据库还没初始化完成，等待初始化
    if (!state.isInitialized) {
      await _initDatabase();
      return;
    }
    await _loadRecycledBooks();
    await _loadRecycledItems();
    _bump();
  }

  /// 仅刷新章节回收站数据
  Future<void> refreshItems() async {
    if (!state.isInitialized) {
      await _initDatabase();
      return;
    }
    await _loadRecycledItems();
    _bump();
  }

  /// 彻底删除回收站中的书籍
  ///
  /// [recycledBook] 要彻底删除的回收站记录
  /// 返回是否删除成功，失败时内存列表保持不变，便于重试
  Future<bool> deletePermanently(RecycleBinModel recycledBook) async {
    final deleted = await _deleteBookPermanently(recycledBook);
    if (!deleted) return false;

    // 仅删除成功后才更新内存数据
    _setBooks(
      [...state.books]..removeWhere((b) => b.uuid == recycledBook.uuid),
    );
    _bump();
    return true;
  }

  /// 执行单本书籍的磁盘与数据库彻底删除（不更新内存列表）
  ///
  /// 先删回收站文件夹，再删数据库记录：任一步失败立即返回 false，
  /// 使记录仍留在回收站中，避免出现界面显示已删除但数据残留或反之。
  Future<bool> _deleteBookPermanently(RecycleBinModel recycledBook) async {
    // 获取回收站路径并删除文件夹
    try {
      final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
      final recycleFolderPath =
          '$recycleBinPath${Platform.pathSeparator}${recycledBook.recycleFolderName}';

      final recycleDir = Directory(recycleFolderPath);
      if (recycleDir.existsSync()) {
        await recycleDir.delete(recursive: true);
      }
    } catch (e) {
      debugPrint('彻底删除失败（删除回收站文件）: $e');
      return false;
    }

    // 从数据库中删除记录和章节
    //
    // 回收站记录与章节/分卷是两次独立写库，按「先删记录再删章节」执行：
    // 最坏情况是条目已消失、章节记录残留成无主章节，它们没有任何入口可见，
    // 由完整性校验（removeOrphanChapters）事后清理；
    // 反过来先删章节会让条目残留成一本点开没有正文的空书。
    try {
      // 删除回收站记录
      await DriftStore.instance.deleteRecycleBin(recycledBook.id);
      // 删除该书籍的所有章节
      await DriftStore.instance.deleteChaptersByBook(recycledBook.bookUuid);
      // 删除该书籍的所有分卷
      await DriftStore.instance.deleteVolumesByBook(recycledBook.bookUuid);
    } catch (e) {
      debugPrint('彻底删除失败（删除数据库记录）: $e');
      return false;
    }

    // 缓存与备份记录清理失败不影响书籍本身的删除结果
    try {
      await _clearBookCache(recycledBook.bookUuid);
    } catch (e) {
      debugPrint('清理书籍缓存失败: $e');
    }
    try {
      await BackupService.instance.deleteBookBackups(recycledBook.bookUuid);
    } catch (e) {
      debugPrint('删除书籍备份记录失败: $e');
    }

    return true;
  }

  /// 批量彻底删除
  ///
  /// [recycledBooks] 要删除的回收站记录列表
  /// 返回真正删除成功的数量，失败项保留在回收站中以便重试
  Future<int> deletePermanentlyBatch(
    List<RecycleBinModel> recycledBooks,
  ) async {
    if (recycledBooks.isEmpty) return 0;

    final deletedUuids = <String>[];
    for (final book in recycledBooks) {
      // 单本失败不中断整批，仅保留该本记录
      if (await _deleteBookPermanently(book)) {
        deletedUuids.add(book.uuid);
      }
    }

    if (deletedUuids.isEmpty) return 0;

    // 更新内存数据
    _setBooks(
      [...state.books]..removeWhere((b) => deletedUuids.contains(b.uuid)),
    );
    _bump();
    return deletedUuids.length;
  }

  /// 清空回收站
  ///
  /// 返回真正删除成功的书籍数量，删除失败的书籍保留在回收站中以便重试
  Future<int> emptyRecycleBin() async {
    if (state.books.isEmpty) return 0;

    final booksToDelete = List<RecycleBinModel>.from(state.books);
    final deletedUuids = <String>[];
    for (final book in booksToDelete) {
      // 单本失败不中断后续清理，仅保留该本记录
      if (await _deleteBookPermanently(book)) {
        deletedUuids.add(book.uuid);
      }
    }

    if (deletedUuids.isEmpty) return 0;

    // 仅移除真正删除成功的记录
    _setBooks(
      [...state.books]..removeWhere((b) => deletedUuids.contains(b.uuid)),
    );
    _bump();
    return deletedUuids.length;
  }

  /// 根据 UUID 获取回收站记录
  RecycleBinModel? getRecycledBookByUuid(String uuid) {
    try {
      return state.books.firstWhere((book) => book.uuid == uuid);
    } catch (_) {
      return null;
    }
  }

  /// 清理指定书籍的所有缓存数据
  Future<void> _clearBookCache(String bookUuid) async {
    await MiscCacheService.instance.removeBook(bookUuid);
    await ChapterCursorCacheService.instance.removeBook(bookUuid);
    await OutlineLastEditCacheService.instance.removeBook(bookUuid);
  }

  // ================= 章节回收站操作 =================

  /// 根据 UUID 获取回收项
  RecycleItemModel? getRecycledItemByUuid(String uuid) {
    try {
      return state.items.firstWhere((item) => item.uuid == uuid);
    } catch (_) {
      return null;
    }
  }

  /// 查询指定书籍的所有章节（用于恢复时计算排序索引和检测重名）
  Future<List<ChapterModel>> getBookChapters(String bookUuid) async {
    return await DriftStore.instance.chaptersByBook(bookUuid);
  }

  /// 查询指定书籍的所有分卷（用于恢复时查找分卷名称）
  Future<List<VolumeModel>> getBookVolumes(String bookUuid) async {
    final volumes = await DriftStore.instance.volumesByBook(bookUuid);
    volumes.sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
    return volumes;
  }

  /// 查询指定书籍的所有设定项（用于恢复时计算排序索引和检测重名）
  Future<List<SettingItemModel>> getBookSettingItems(String bookUuid) async {
    return await DriftStore.instance.settingItemsByBook(bookUuid);
  }

  /// 查询指定书籍的所有设定分组（用于恢复时查找分组名称）
  Future<List<SettingGroupModel>> getBookSettingGroups(String bookUuid) async {
    final groups = await DriftStore.instance.settingGroupsByBook(bookUuid);
    groups.sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
    return groups;
  }

  /// 恢复章节到原书籍
  ///
  /// [item] 回收项记录
  /// [book] 目标书籍
  /// [existingChapters] 书籍现有章节列表
  /// [volumes] 书籍现有分卷列表（用于检测原分卷是否存在）
  /// 返回恢复后的 ChapterModel，失败返回 null
  Future<ChapterModel?> restoreChapterFromRecycle({
    required RecycleItemModel item,
    required BookModel book,
    required List<ChapterModel> existingChapters,
    required List<VolumeModel> volumes,
  }) async {
    // 计算书籍文件夹路径
    final worksPath = await AppPaths.instance.getBooksPath();
    final bookFolderPath = '$worksPath${Platform.pathSeparator}${book.title}';

    final restoredChapter = await RecycleItemService.instance.restoreChapter(
      item: item,
      bookFolderPath: bookFolderPath,
      existingChapters: existingChapters,
      existingVolumes: volumes,
    );

    if (restoredChapter != null) {
      // 更新内存数据
      _setItems([...state.items]..removeWhere((i) => i.uuid == item.uuid));
      _bump();
      // 章节已重新落盘，交由云同步服务安排一次同步
      CloudSyncService.instance.notifyLocalChange();
    }

    return restoredChapter;
  }

  /// 恢复设定项到原书籍
  ///
  /// [item] 回收项记录
  /// [book] 目标书籍
  /// [existingItems] 书籍现有设定项列表
  /// [groups] 书籍现有分组列表（用于检测原分组是否存在）
  /// 返回恢复后的 SettingItemModel，失败返回 null
  Future<SettingItemModel?> restoreSettingItemFromRecycle({
    required RecycleItemModel item,
    required BookModel book,
    required List<SettingItemModel> existingItems,
    required List<SettingGroupModel> groups,
  }) async {
    // 计算书籍文件夹路径
    final worksPath = await AppPaths.instance.getBooksPath();
    final bookFolderPath = '$worksPath${Platform.pathSeparator}${book.title}';

    final restoredItem = await RecycleItemService.instance.restoreSettingItem(
      item: item,
      bookFolderPath: bookFolderPath,
      existingItems: existingItems,
      existingGroups: groups,
    );

    if (restoredItem != null) {
      // 更新内存数据
      _setItems([...state.items]..removeWhere((i) => i.uuid == item.uuid));
      _bump();
      // 设定项已重新落盘，交由云同步服务安排一次同步
      CloudSyncService.instance.notifyLocalChange();
    }

    return restoredItem;
  }

  /// 诊断书籍恢复失败的可见原因
  ///
  /// 返回提示文案；返回 null 表示回收站中的书籍文件夹仍在，失败属于搬运或写入异常，
  /// 稍后重试可能成功。书籍文件夹一旦丢失，恢复必定失败且无法靠重试解决。
  Future<String?> describeBookRestoreBlocker({
    required RecycleBinModel recycledBook,
  }) async {
    final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
    final folder = Directory(
      '$recycleBinPath${Platform.pathSeparator}${recycledBook.recycleFolderName}',
    );
    if (!folder.existsSync()) {
      return '回收站中「${recycledBook.title}」的书籍文件已丢失，无法恢复；可彻底删除该记录';
    }
    return null;
  }

  /// 诊断单个回收项恢复失败的可见原因
  ///
  /// 返回提示文案；返回 null 表示正文与书籍目录都在，失败属于写入异常，
  /// 稍后重试才可能成功。用于把「永远失败」与「临时失败」区分开，
  /// 避免对正文已丢失的条目反复提示用户重试。
  Future<String?> describeRestoreBlocker({
    required RecycleItemModel item,
    required BookModel book,
  }) async {
    final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
    final recycleFile = File(
      '$recycleBinPath${Platform.pathSeparator}${item.recycleFilePath}',
    );
    if (!recycleFile.existsSync()) {
      return '「${item.title}」的正文文件已丢失，无法恢复；可彻底删除该条目';
    }

    final bookFolderPath = BookFolderService().bookFolderPath(book);
    if (!Directory(bookFolderPath).existsSync()) {
      return '书籍「${book.title}」的文件夹已丢失，请先恢复书籍文件后再试';
    }
    return null;
  }

  /// 诊断书籍彻底删除失败的可见原因
  ///
  /// 彻底删除分两步：先删回收站文件夹、再删数据库记录。失败后回读文件夹状态
  /// 即可判定卡在哪一步——文件夹已消失说明卡在记录写入，文件夹仍在说明文件
  /// 本身没删掉（被占用或无访问权限）。返回 null 表示无法判定，
  /// 由界面回落成通用重试提示。
  Future<String?> describeBookDeleteBlocker({
    required RecycleBinModel recycledBook,
  }) async {
    try {
      final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
      final folder = Directory(
        '$recycleBinPath${Platform.pathSeparator}${recycledBook.recycleFolderName}',
      );
      if (!folder.existsSync()) {
        return '「${recycledBook.title}」的书籍文件已清除，但回收站记录未能删除，请稍后重试';
      }
      return '「${recycledBook.title}」的书籍文件被占用或无访问权限，无法删除；请关闭正在使用该书籍的页面后重试';
    } catch (e) {
      debugPrint('诊断书籍彻底删除失败原因出错: $e');
      return null;
    }
  }

  /// 诊断单个回收项彻底删除失败的可见原因
  ///
  /// 与书籍同理：正文文件已从回收站消失说明卡在记录写入，文件仍在说明
  /// 删除动作本身失败。返回 null 表示无法判定。
  Future<String?> describeItemDeleteBlocker({
    required RecycleItemModel item,
  }) async {
    try {
      final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
      final recycleFile = File(
        '$recycleBinPath${Platform.pathSeparator}${item.recycleFilePath}',
      );
      if (!recycleFile.existsSync()) {
        return '「${item.title}」的正文已从回收站清除，但记录未能删除，请稍后重试';
      }
      return '「${item.title}」的回收站文件被占用或无访问权限，无法删除；请关闭正在使用该条目的页面后重试';
    } catch (e) {
      debugPrint('诊断回收项彻底删除失败原因出错: $e');
      return null;
    }
  }

  /// 批量恢复章节
  ///
  /// [items] 要恢复的回收项列表
  /// [books] bookUuid -> BookModel 映射
  /// [existingChaptersByBook] bookUuid -> 该书现有章节列表
  /// [existingVolumesByBook] bookUuid -> 该书现有分卷列表
  /// 返回 (成功数量, 失败数量, 成功恢复的回收项 UUID)
  Future<({int success, int fail, List<String> restoredUuids})>
  restoreChaptersFromRecycleBatch({
    required List<RecycleItemModel> items,
    required Map<String, BookModel> books,
    required Map<String, List<ChapterModel>> existingChaptersByBook,
    required Map<String, List<VolumeModel>> existingVolumesByBook,
  }) async {
    final folderService = BookFolderService();

    final result = await RecycleItemService.instance.restoreChaptersBatch(
      items: items,
      // 书籍记录缺失时返回空串，由 service 判为失败：
      // 若按空标题拼接会得到书库根目录（该目录真实存在），正文将被写到根目录
      bookFolderPathOf: (bookUuid) {
        final book = books[bookUuid];
        return book == null ? '' : folderService.bookFolderPath(book);
      },
      existingChaptersOf: (bookUuid) => existingChaptersByBook[bookUuid] ?? [],
      existingVolumesOf: (bookUuid) => existingVolumesByBook[bookUuid] ?? [],
    );

    if (result.restoredUuids.isNotEmpty) {
      // 只移除真正恢复成功的回收项：部分失败时失败项仍需留在列表里，
      // 否则界面显示已恢复、重启后又从数据库读回来
      final restoredUuids = result.restoredUuids.toSet();
      _setItems(
        [...state.items]..removeWhere((i) => restoredUuids.contains(i.uuid)),
      );
      _bump();
      // 恢复的章节已重新落盘，交由云同步服务安排一次同步
      CloudSyncService.instance.notifyLocalChange();
    }

    return result;
  }

  /// 批量恢复设定项
  ///
  /// [items] 要恢复的回收项列表
  /// [books] bookUuid -> BookModel 映射
  /// [existingItemsByBook] bookUuid -> 该书现有设定项列表
  /// [existingGroupsByBook] bookUuid -> 该书现有分组列表
  /// 返回 (成功数量, 失败数量, 成功恢复的回收项 UUID)
  Future<({int success, int fail, List<String> restoredUuids})>
  restoreSettingItemsFromRecycleBatch({
    required List<RecycleItemModel> items,
    required Map<String, BookModel> books,
    required Map<String, List<SettingItemModel>> existingItemsByBook,
    required Map<String, List<SettingGroupModel>> existingGroupsByBook,
  }) async {
    final folderService = BookFolderService();

    final result = await RecycleItemService.instance.restoreSettingItemsBatch(
      items: items,
      // 同上：书籍记录缺失返回空串，避免正文落到书库根目录
      bookFolderPathOf: (bookUuid) {
        final book = books[bookUuid];
        return book == null ? '' : folderService.bookFolderPath(book);
      },
      existingItemsOf: (bookUuid) => existingItemsByBook[bookUuid] ?? [],
      existingGroupsOf: (bookUuid) => existingGroupsByBook[bookUuid] ?? [],
    );

    if (result.restoredUuids.isNotEmpty) {
      // 只移除真正恢复成功的回收项：部分失败时失败项仍需留在列表里，
      // 否则界面显示已恢复、重启后又从数据库读回来
      final restoredUuids = result.restoredUuids.toSet();
      _setItems(
        [...state.items]..removeWhere((i) => restoredUuids.contains(i.uuid)),
      );
      _bump();
      // 恢复的设定项已重新落盘，交由云同步服务安排一次同步
      CloudSyncService.instance.notifyLocalChange();
    }

    return result;
  }

  /// 彻底删除单个回收项
  ///
  /// [item] 要彻底删除的回收项
  /// 返回是否删除成功，失败时调用方需提示用户
  Future<bool> deleteItemPermanently(RecycleItemModel item) async {
    final bool deleted = await RecycleItemService.instance
        .deleteItemPermanently(item);
    // 删除失败时保留内存中的回收项，避免界面消失、重启后又出现
    if (!deleted) return false;
    // 记录真正删除后再登记远端清理，避免本地删除失败仍清掉云端文件
    await _enqueueRemoteDeletes([item]);
    _setItems([...state.items]..removeWhere((i) => i.uuid == item.uuid));
    _bump();
    return true;
  }

  /// 批量彻底删除回收项
  ///
  /// [items] 要彻底删除的回收项列表
  /// 返回实际删除成功的数量，小于入参长度时说明部分项删除失败
  Future<int> deleteItemsPermanentlyBatch(List<RecycleItemModel> items) async {
    final List<String> deletedUuids = await RecycleItemService.instance
        .deleteItemsPermanentlyBatch(items);
    if (deletedUuids.isEmpty) return 0;

    final deletedSet = deletedUuids.toSet();
    final deletedItems = items.where((i) => deletedSet.contains(i.uuid));
    await _enqueueRemoteDeletes(deletedItems);
    _setItems(
      [...state.items]..removeWhere((i) => deletedSet.contains(i.uuid)),
    );
    _bump();
    return deletedUuids.length;
  }

  /// 清空章节回收站
  ///
  /// 返回是否清空成功，失败时调用方需提示用户
  Future<bool> emptyItemsRecycleBin() async {
    if (state.items.isEmpty) return true;
    // 先复制一份待清理的回收项，数据库记录清空后仍可据此登记远端删除
    final itemsToClear = List<RecycleItemModel>.of(state.items);
    final bool cleared = await RecycleItemService.instance.emptyItems();

    // 清空可能部分成功：这时既不能整体清掉列表（失败项还在数据库里），
    // 也不能整块跳过（已删项会一直留在界面上，点开都是空文件）。
    // 统一按数据库实况回读一次，再据差集判定真正删掉的条目
    bool refreshed = true;
    try {
      await refreshItems();
    } catch (e) {
      debugPrint('清空回收站后刷新回收站列表失败: $e');
      refreshed = false;
    }

    final List<RecycleItemModel> removedItems;
    if (refreshed) {
      final remainingUuids = state.items.map((i) => i.uuid).toSet();
      removedItems = itemsToClear
          .where((i) => !remainingUuids.contains(i.uuid))
          .toList();
    } else {
      removedItems = cleared ? itemsToClear : const <RecycleItemModel>[];
    }

    // 只登记真正删掉的条目，避免本地删除失败却把云端文件一起清掉
    if (removedItems.isNotEmpty) {
      await _enqueueRemoteDeletes(removedItems);
    }

    return cleared;
  }

  /// 登记彻底删除的回收项对应的远端文件
  ///
  /// 回收记录删除后已无法再推导其云端文件，需在删除记录前交给同步服务清理，
  /// 并立即安排一次同步，避免云端残留无引用文件
  Future<void> _enqueueRemoteDeletes(Iterable<RecycleItemModel> items) async {
    if (items.isEmpty) return;

    final store = SyncStateStore.instance;
    // 直接放弃会让这批云端文件永远无人清理：回收记录已删、再也推导不出来。
    // 初始化本身幂等，这里补一次，只在真的初始化不出来时才放弃
    if (!store.isInitialized) {
      try {
        await store.initialize();
      } catch (e) {
        debugPrint('登记待清理远端文件前初始化同步状态失败: $e');
      }
    }
    if (!store.isInitialized) {
      debugPrint('同步状态未初始化，跳过登记待清理远端文件');
      return;
    }

    store.enqueueRemoteDeletes([
      for (final item in items)
        ...recycleItemRemoteKeysOf(
          isChapter: item.isChapter,
          bookUuid: item.bookUuid,
          itemUuid: item.itemUuid,
        ),
    ]);
    // 登记只存在内存里时进程退出即丢失，落盘失败至少要留下可排查的痕迹
    final saved = await store.save();
    if (!saved) {
      debugPrint('待清理远端文件登记落盘失败，重启后可能无法清理云端副本');
    }
    CloudSyncService.instance.notifyLocalChange();
  }
}
