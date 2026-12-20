import 'dart:async';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_reorderable_grid_view/widgets/widgets.dart';
import 'package:yunmeng/core/data/drift_store.dart';
import 'package:yunmeng/core/models/book.dart';
import 'package:yunmeng/core/models/group.dart';
import 'package:yunmeng/core/models/recycle_bin.dart';
import 'package:yunmeng/core/services/app_paths.dart';
import 'package:yunmeng/core/services/book_import_service.dart';
import 'package:yunmeng/core/services/cloud_sync/cloud_sync_service.dart';
import 'package:yunmeng/core/services/data_integrity_service.dart';
import 'package:yunmeng/core/services/workspace/book_folder_service.dart';
import 'package:uuid/uuid.dart';
import 'package:path/path.dart' as p;
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 数据完整性校验提示的推进状态
/// 书架状态快照（不可变）
///
/// 迁移前内部维护可变列表并直接暴露引用；迁移后对外只发布本快照，
/// 由 [BookshelfController] 在每次数据变更后重新构造。
@immutable
class BookshelfState {
  const BookshelfState({
    required this.revision,
    required this.books,
    required this.groups,
    required this.isInitialized,
    required this.isReorderingBooks,
    required this.integrityCheckResult,
    required this.shouldShowIntegrityDialog,
  });

  /// 变更序号：每次数据变化递增，作为 == 判定的唯一依据
  final int revision;

  /// 按拖拽顺序（orderIndex 升序）排列的书籍
  final List<BookModel> books;

  /// 按 orderIndex 升序排列的分组
  final List<GroupModel> groups;

  final bool isInitialized;
  final bool isReorderingBooks;
  final IntegrityCheckResult? integrityCheckResult;

  /// 是否仍需向用户提示校验结果
  final bool shouldShowIntegrityDialog;

  /// 按 uuid 查找分组
  GroupModel? getGroupByUuid(String uuid) {
    for (final group in groups) {
      if (group.uuid == uuid) return group;
    }
    return null;
  }

  /// 按修改时间取最新的一本书
  BookModel? get recentBook {
    if (books.isEmpty) return null;
    return books.reduce(
      (currentBook, nextBook) =>
          currentBook.updatedAt.isAfter(nextBook.updatedAt)
              ? currentBook
              : nextBook,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is BookshelfState && other.revision == revision);

  @override
  int get hashCode => revision.hashCode;
}
enum _IntegrityPromptState {
  /// 存在问题时可以弹出提示
  ready,

  /// 提示已弹出，避免重复弹出
  showing,

  /// 用户选择稍后处理，重新进入界面时再次提示
  deferred,

  /// 用户已完成处理，本次启动不再提示
  resolved,
}

/// 书架状态管理控制器
/// 
/// 管理书架中的书籍数据，负责以下处理：
/// - 加载数据库中的书籍和分组
/// - 提供书籍和分组的读取、修改、删除操作
/// - 批量操作（恢复、删除）
/// - 书籍的拖拽排序
/// 书架状态控制器
///
/// 迁移自原书架 ChangeNotifier 实现：内部仍维护私有可变列表
/// （书籍/分组在各方法中原位增删改），每次变更后通过 [_bump] 发布新的
/// [BookshelfState] 快照，靠 [BookshelfState.revision] 递增使 == 判定失效，
/// 保证订阅方必定重建。
class BookshelfController extends Notifier<BookshelfState> {
  /// 变更序号
  int _revision = 0;
  List<BookModel> _allBooks = []; // 私有数据：书籍列表
  List<GroupModel> _allGroups = []; // 私有数据：分组列表
  bool _isInitialized = false;
  bool get isInitialized => _isInitialized;

  /// 是否正在拖拽排序书籍
  bool _isReorderingBooks = false;
  bool get isReorderingBooks => _isReorderingBooks;

  /// 拖拽排序期间是否有被推迟的书架刷新
  bool _refreshDeferredForReorder = false;

  /// 本次拖拽是否已进入排序回调
  bool _reorderCallbackHandled = false;
    
  /// 数据完整性校验结果（启动时检测）
  IntegrityCheckResult? _integrityCheckResult;
  IntegrityCheckResult? get integrityCheckResult => _integrityCheckResult;

  /// 完整性校验提示的推进状态
  _IntegrityPromptState _integrityPromptState = _IntegrityPromptState.ready;

  /// 是否仍需向用户提示校验结果
  ///
  /// 用户选择稍后处理时会暂停提示，待重新进入界面并重新检测后再提示
  bool get shouldShowIntegrityDialog =>
      _integrityPromptState == _IntegrityPromptState.ready &&
      (_integrityCheckResult?.hasIssues ?? false);


  @override
  BookshelfState build() {
    // 创建时机与旧构造保持一致：provider 建立即异步初始化数据库
    unawaited(Future.microtask(_initDatabase));
    return const BookshelfState(
      revision: 0,
      books: <BookModel>[],
      groups: <GroupModel>[],
      isInitialized: false,
      isReorderingBooks: false,
      integrityCheckResult: null,
      shouldShowIntegrityDialog: false,
    );
  }

  /// 发布新状态快照（替代原 notifyListeners）
  void _bump() {
    _revision++;
    state = BookshelfState(
      revision: _revision,
      books: books,
      groups: groups,
      isInitialized: _isInitialized,
      isReorderingBooks: _isReorderingBooks,
      integrityCheckResult: _integrityCheckResult,
      shouldShowIntegrityDialog: shouldShowIntegrityDialog,
    );
  }

  /// 标记校验提示已弹出
  void beginIntegrityPrompt() {
    _integrityPromptState = _IntegrityPromptState.showing;
  }

  /// 结束本轮校验提示
  ///
  /// [resolved] 为 true 表示用户已完成清理或恢复，本次启动不再提示；
  /// 为 false 表示用户选择稍后处理，重新进入界面时会重新检测并再次提示
  void completeIntegrityPrompt({required bool resolved}) {
    _integrityPromptState = resolved
        ? _IntegrityPromptState.resolved
        : _IntegrityPromptState.deferred;
  }

  /// 重新进入界面时刷新校验结果
  ///
  /// 仅在上次选择稍后处理时重新检测，使再次提示反映期间同步等操作后的最新状态
  Future<void> refreshIntegrityPrompt() async {
    if (_integrityPromptState != _IntegrityPromptState.deferred) return;

    _integrityCheckResult =
        await DataIntegrityService.instance.checkIntegrity();
    _integrityPromptState = _IntegrityPromptState.ready;
    _bump();
  }

  /// 安全移动文件夹
  /// 
  /// 部分文件系统上 rename 可能因权限问题失败，故使用复制+删除的方式
  Future<void> _moveDirectorySafely(String sourcePath, String targetPath) async {
    final sourceDir = Directory(sourcePath);
    final targetDir = Directory(targetPath);
    
    if (!sourceDir.existsSync()) return;
    
    // 先尝试直接重命名（更快）
    try {
      await sourceDir.rename(targetPath);
      return;
    } catch (e) {
      // 如果失败，使用复制+删除的方式
    }
    
    // 创建目标目录
    await targetDir.create(recursive: true);

    try {
      // 递归复制所有文件和子目录
      await for (final entity in sourceDir.list(recursive: true)) {
        final relativePath = p.relative(entity.path, from: sourcePath);
        final newEntityPath = p.join(targetPath, relativePath);

        if (entity is File) {
          // 递归列出的顺序不保证父目录先出现，跨分区或权限受限走到复制分支时
          // 目录可能还没建出来，直接 copy 会抛 FileSystemException，
          // 整次移动失败后只能回滚，作品目录始终搬不过去
          await File(newEntityPath).parent.create(recursive: true);
          await File(entity.path).copy(newEntityPath);
        } else if (entity is Directory) {
          await Directory(newEntityPath).create(recursive: true);
        }
      }

      // 删除源目录
      await sourceDir.delete(recursive: true);
    } catch (e) {
      // 复制中途失败会留下半成品目标目录，先清理，避免下次恢复因目录已存在
      // 而追加 “(n)” 后缀，最终产生多个空壳书籍目录
      try {
        if (targetDir.existsSync()) {
          await targetDir.delete(recursive: true);
        }
      } catch (cleanupError) {
        debugPrint('清理未完成的目录移动目标失败: $cleanupError');
      }
      rethrow;
    }
  }

  /// 供右侧网格使用的 Getter：按用户的拖拽顺序 (orderIndex) 排列
  List<BookModel> get books {
    // 每次获取时，确保返回的是按 orderIndex 升序排列的列表
    // (toList() 是为了防止外部直接修改原数组)
    return _allBooks.toList()
      ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
  }

  /// 获取所有分组（按 orderIndex 排序）
  List<GroupModel> get groups {
    return _allGroups.toList()
      ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
  }

  /// 供左侧大封面使用的 Getter：按修改时间 (updatedAt) 找出最新的一本
  BookModel? get recentBook {
    if (_allBooks.isEmpty) return null;

    // 使用 reduce 找出 updatedAt 最大的那本书 (距离现在最近的时间)
    return _allBooks.reduce((currentBook, nextBook) {
      return currentBook.updatedAt.isAfter(nextBook.updatedAt)
          ? currentBook
          : nextBook;
    });
  }

  /// 加载数据
  Future<void> _initDatabase() async {
    final stopwatch = Stopwatch()..start();

    // 确保 AppPaths 已初始化
    if (!AppPaths.instance.isInitialized) {
      await AppPaths.instance.initialize();
    }
    // 从数据库中拉取所有数据：书籍与分组互不依赖，并行查询少等一次往返
    await Future.wait([_loadBooks(), _loadGroups()]);

    _isInitialized = true;
    _bump();
    debugPrint('书架首屏数据就绪: ${stopwatch.elapsedMilliseconds}ms');

    // 完整性校验要逐本核对磁盘文件，放在首屏之后后台执行：
    // 串在加载链路里会让卡片刚出现就被磁盘遍历抢占主线程，表现为进入应用后卡顿
    unawaited(_runDeferredIntegrityCheck());
  }

  /// 首屏渲染完成后再做完整性校验
  ///
  /// 启动同步会从云端补齐本地缺失的文件，校验需等其结束再进行，
  /// 否则会读到同步前的过期状态，导致缺失项已被恢复却仍被提示
  Future<void> _runDeferredIntegrityCheck() async {
    final stopwatch = Stopwatch()..start();

    // 先留出首帧渲染与封面解码的时间窗，避免与首屏抢主 isolate
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    await CloudSyncService.instance.awaitStartupSync();

    _integrityCheckResult = await DataIntegrityService.instance.checkIntegrity();
    debugPrint('数据完整性校验耗时: ${stopwatch.elapsedMilliseconds}ms');

    // 没有问题时不触发整屏重建，避免用户浏览书架时被二次重排打断
    if (_integrityCheckResult?.hasIssues ?? false) {
      _bump();
    }
  }

  /// 从 drift 查出所有书籍
  Future<void> _loadBooks() async {
    // .where().findAll() 瞬间查出所有数据
    // 显式复制成可增长列表：后续新建/删除/恢复都要在原列表上增删，
    // 若底层返回固定长度列表会抛 Unsupported operation
    _allBooks = List<BookModel>.of(await DriftStore.instance.allBooks());
  }

  /// 从 drift 查出所有分组
  Future<void> _loadGroups() async {
    _allGroups = List<GroupModel>.of(await DriftStore.instance.allGroups());
  }

  /// 刷新书架数据
  /// 
  /// 重新从数据库加载所有书籍和分组数据
  Future<void> refresh() async {
    // 拖拽排序期间不重载书架：拖拽中的列表被替换会让卡片位置错乱，
    // 本次刷新推迟到排序结果落盘后补做
    if (_isReorderingBooks) {
      _refreshDeferredForReorder = true;
      return;
    }
    _refreshDeferredForReorder = false;

    // 记录刷新前的修改时间，用于识别封面可能已变化的书籍
    final previousUpdatedAt = {
      for (final book in _allBooks) book.uuid: book.updatedAt,
    };

    await _loadBooks();
    await _loadGroups();

    // 拖拽排序在刷新过程中开始：保持界面不变，等排序结束后再补做刷新
    if (_isReorderingBooks) {
      _refreshDeferredForReorder = true;
      return;
    }

    _evictChangedCoverCaches(previousUpdatedAt);
    _bump();
  }

  /// 清除封面已变化的书籍封面缓存
  ///
  /// 仅处理修改时间发生变化的书籍，避免每次刷新都重新解码全部封面造成书架闪烁
  void _evictChangedCoverCaches(Map<String, DateTime> previousUpdatedAt) {
    for (final book in _allBooks) {
      final previous = previousUpdatedAt[book.uuid];
      if (previous != null && previous == book.updatedAt) continue;

      final coverPath = BookFolderService().coverFilePath(book);
      if (coverPath.isEmpty) continue;

      final coverFile = File(coverPath);
      if (coverFile.existsSync()) {
        FileImage(coverFile).evict();
      }
    }
  }

  /// 根据分组 UUID 获取分组
  GroupModel? getGroupByUuid(String uuid) {
    try {
      return _allGroups.firstWhere((group) => group.uuid == uuid);
    } catch (_) {
      return null;
    }
  }

  /// 标记书籍拖拽排序开始
  ///
  /// 拖拽期间暂缓书架重载，避免列表在拖拽过程中被替换
  void beginBookReorder() {
    _isReorderingBooks = true;
    _reorderCallbackHandled = false;
  }

  /// 标记书籍拖拽排序结束
  ///
  /// 排序回调紧随拖拽结束执行，被推迟的刷新由 [reorderBooks] 在排序落盘后补做；
  /// 拖拽取消或位置未变时不会进入排序回调，这里在下一事件循环补做刷新，
  /// 避免推迟的刷新一直不执行
  void endBookReorder() {
    _isReorderingBooks = false;
    if (!_refreshDeferredForReorder) return;

    Future.microtask(() {
      if (_reorderCallbackHandled) return;
      _refreshDeferredForReorder = false;
      refresh();
    });
  }

  /// 处理 UI 拖拽并持久化到数据库
  /// 
  /// [reorderedListFunction] 拖拽排序函数
  /// [groupId] 当前分组 ID，用于分组内排序。空字符串表示书架（未分组），null 表示全部作品
  Future<void> reorderBooks(
    ReorderedListFunction reorderedListFunction, {
    String? groupId,
  }) async {
    // 标记本次拖拽已由排序回调接管刷新
    _reorderCallbackHandled = true;

    // 根据分组获取当前书籍列表
    List<BookModel> currentOrderedBooks;
    if (groupId == null) {
      // 全部作品
      currentOrderedBooks = books;
    } else if (groupId.isEmpty) {
      // 书架（未分组）
      currentOrderedBooks = _allBooks
          .where((book) => book.groupId.isEmpty)
          .toList()
        ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
    } else {
      // 指定分组
      currentOrderedBooks = _allBooks
          .where((book) => book.groupId == groupId)
          .toList()
        ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
    }

    // 得到用户拖拽改变后的新数组
    List<BookModel> newOrderedBooks =
        reorderedListFunction(currentOrderedBooks) as List<BookModel>;

    // 当前分组内书籍占用的全局序号，用于在保持全局位置的前提下调整组内顺序，
    // 避免分组内排序与「全部作品」共用序号时产生重复
    final orderSlots = [for (final book in currentOrderedBooks) book.orderIndex]
      ..sort();

    // 排序变更时间，用于让云同步识别本次顺序调整
    final now = DateTime.now();

    // 事务失败时数据库会整体回滚，但下面改动的是列表里的同一批对象，
    // 内存里的序号不会跟着回滚：不记原始值的话，写盘失败后书架会停在
    // 拖动后的顺序、与磁盘内容不一致，重启后又变回旧顺序
    final originals =
        <int, ({int orderIndex, DateTime? orderUpdatedAt})>{};

    // 批量更新数据库
    // writeTxn 保证写入要么全部成功，要么全部回滚
    try {
      await DriftStore.instance.runTxn(() async {
        for (int i = 0; i < newOrderedBooks.length; i++) {
          final book = newOrderedBooks[i];
          final targetOrderIndex = orderSlots[i];

          // 只有当新的序号和原来的序号不同时，才去改数据库，节省性能
          if (book.orderIndex != targetOrderIndex) {
            originals.putIfAbsent(
              book.id,
              () => (
                orderIndex: book.orderIndex,
                orderUpdatedAt: book.orderUpdatedAt,
              ),
            );
            book.orderIndex = targetOrderIndex; // 直接修改对象的属性
            // 更新排序变更时间，使排序结果能被同步识别，避免被远端的旧序号覆盖；
            // 不修改 updatedAt，避免拖动排序影响「最近编辑」的判定
            book.orderUpdatedAt = now;
            await DriftStore.instance.saveBook(book); // 按 id 覆盖写入这一行
          }
        }
      });
    } catch (error) {
      for (final book in newOrderedBooks) {
        final original = originals[book.id];
        if (original == null) continue;
        book.orderIndex = original.orderIndex;
        book.orderUpdatedAt = original.orderUpdatedAt;
      }
      debugPrint('保存书籍排序失败，已还原内存顺序: $error');
      _bump();
      rethrow;
    }

    // 通知 UI 重绘
    _bump();

    // 排序结果已落盘，交由云同步服务安排一次同步
    CloudSyncService.instance.notifyLocalChange();

    // 补做拖拽期间被推迟的书架刷新
    if (_refreshDeferredForReorder) {
      _refreshDeferredForReorder = false;
      await refresh();
    }
  }

  /// 新建一本书
  ///
  /// [groupId] 归属分组 UUID，空字符串表示"书架（未分组）"；
  /// 在哪个分组里创建就归属哪个分组，而不是一律落到未分组
  ///
  /// 返回值：
  /// - 0: 创建成功
  /// - 1: 书名已存在，创建失败
  Future<int> addBook({
    required String bookTitle,
    String coverFileName = '',
    String synopsis = '',
    String groupId = '',
  }) async {
    // 重名检测：书名不能重复
    final isDuplicate = _allBooks.any((book) => book.title == bookTitle);
    if (isDuplicate) {
      return 1;
    }

    final now = DateTime.now();
    final newUuid = const Uuid().v4(); // 生成 UUID

    // 先把所有现有书的 orderIndex +1，腾出第一个位置，并记录本次顺序调整
    // 记录原始序号，写库失败时用来回滚，避免内存里书架顺序被改乱
    final originalOrderIndexes = <String, int>{
      for (final book in _allBooks) book.uuid: book.orderIndex,
    };
    final originalOrderUpdatedAts = <String, DateTime?>{
      for (final book in _allBooks) book.uuid: book.orderUpdatedAt,
    };
    for (var book in _allBooks) {
      book.orderIndex++;
      book.orderUpdatedAt = now;
    }

    // 创建 BookModel 实例
    final newBook = BookModel()
      ..uuid = newUuid
      ..title = bookTitle
      ..coverFileName = coverFileName
      ..synopsis = synopsis
      ..wordCount = 0
      ..latestChapter = '暂无章节'
      ..createdAt = now
      ..updatedAt = now
      ..groupId = groupId // 归属创建时所在的分组
      ..orderIndex = 0; // 新书放在网格的最前面

    // 存入 drift 数据库（新书 + 更新后的旧书序号）
    try {
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveBook(newBook);
        if (_allBooks.isNotEmpty) {
          await DriftStore.instance.saveBooks(_allBooks);
        }
      });
    } catch (e) {
      // 写库失败：把内存里改过的序号与排序时间还原，否则书架顺序留在
      // 已整体 +1 的状态，后面任何一次成功写库都会把这个错误顺序固化下来
      for (final book in _allBooks) {
        final int? originalIndex = originalOrderIndexes[book.uuid];
        if (originalIndex != null) book.orderIndex = originalIndex;
        book.orderUpdatedAt = originalOrderUpdatedAts[book.uuid];
      }
      debugPrint('新建书籍写入数据库失败: $e');
      rethrow;
    }

    // 更新内存数据并通知 UI 重绘
    _allBooks.insert(0, newBook);
    _bump();

    // 新书已落盘，交由云同步服务安排一次同步
    CloudSyncService.instance.notifyLocalChange();

    return 0;
  }

  /// 导入书籍
  /// 
  /// [importResult] 导入服务返回的结果
  /// 返回导入成功的书籍模型
  Future<BookModel?> importBook(ImportResult importResult) async {
    if (!importResult.success || importResult.chapters.isEmpty) {
      return null;
    }
    
    debugPrint('开始导入书籍: ${importResult.bookTitle}, 章节数: ${importResult.chapters.length}');
    
    final now = DateTime.now();
    final bookUuid = const Uuid().v4();
    
    // 先把所有现有书的 orderIndex +1，腾出第一个位置，并记录原始序号用于失败回滚
    final originalOrderIndexes = <String, int>{};
    final originalOrderUpdatedAts = <String, DateTime?>{};
    for (var book in _allBooks) {
      originalOrderIndexes[book.uuid] = book.orderIndex;
      originalOrderUpdatedAts[book.uuid] = book.orderUpdatedAt;
      book.orderIndex++;
      book.orderUpdatedAt = now;
    }
    
    // 创建 BookModel 实例
    final newBook = BookModel()
      ..uuid = bookUuid
      ..title = importResult.bookTitle
      ..coverFileName = ''
      ..synopsis = ''
      ..wordCount = importResult.totalWordCount
      ..latestChapter = importResult.chapters.last.title
      ..createdAt = now
      ..updatedAt = now
      ..orderIndex = 0;
    
    // 为所有章节设置 bookUuid
    for (final chapter in importResult.chapters) {
      chapter.bookUuid = bookUuid;
    }
    
    // 为所有分卷设置 bookUuid
    for (final volume in importResult.volumes) {
      volume.bookUuid = bookUuid;
    }
    
    debugPrint('开始写入数据库...');
    final stopwatch = Stopwatch()..start();
    
    // 存入数据库（只存元数据，不存内容）
    try {
      // 书籍元数据与分卷章节分两批写入：先写书与书架顺序、再写分卷章节，
      // 先写书与书架顺序、再写分卷章节，避免章节先落库却没有对应书籍
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveBook(newBook);
        debugPrint('书籍信息已存入，耗时: ${stopwatch.elapsedMilliseconds}ms');
        if (_allBooks.isNotEmpty) {
          await DriftStore.instance.saveBooks(_allBooks);
        }
      });
      await DriftStore.instance.runTxn(() async {
        if (importResult.volumes.isNotEmpty) {
          await DriftStore.instance.saveVolumes(importResult.volumes);
        }
        await DriftStore.instance.saveChapters(importResult.chapters);
        debugPrint('章节元数据已存入，耗时: ${stopwatch.elapsedMilliseconds}ms');
      });
    } catch (e) {
      // 写库失败：把内存里的序号改回去再上抛，调用方据此提示并清理已落盘目录
      for (var book in _allBooks) {
        final original = originalOrderIndexes[book.uuid];
        if (original != null) book.orderIndex = original;
        book.orderUpdatedAt = originalOrderUpdatedAts[book.uuid];
      }
      debugPrint('导入书籍写入数据库失败: $e');
      rethrow;
    }
    
    debugPrint('数据库写入完成，总耗时: ${stopwatch.elapsedMilliseconds}ms');
    
    // 更新内存数据
    _allBooks.insert(0, newBook);
    _bump();

    // 导入的书籍已落盘，交由云同步服务安排一次同步
    CloudSyncService.instance.notifyLocalChange();

    return newBook;
  }

  /// 删除一本书（移入回收站）
  /// 
  /// 不再直接删除，而是将书籍移动到回收站
  Future<void> deleteBook(BookModel book) async {
    // 获取书籍文件夹路径
    final worksPath = await AppPaths.instance.getBooksPath();
    final bookFolderPath = '$worksPath${Platform.pathSeparator}${book.title}';
    
    // 生成回收站文件夹名称（使用 UUID）
    final recycleFolderName = const Uuid().v4();
    
    // 获取回收站路径
    final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
    final recycleFolderPath = '$recycleBinPath${Platform.pathSeparator}$recycleFolderName';
    
    // 移动文件夹到回收站（使用安全移动方法）
    final bookDirectory = Directory(bookFolderPath);
    bool folderMoved = false;
    if (bookDirectory.existsSync()) {
      await _moveDirectorySafely(bookFolderPath, recycleFolderPath);
      folderMoved = Directory(recycleFolderPath).existsSync();
    }
    
    // 创建回收站记录
    final recycleBinItem = RecycleBinModel.fromBookModel(book, recycleFolderName);
    
    try {
      // 回收项与书籍记录都在 drift，但两次写入不在同一事务：先写回收项再删书，
      // 中途失败时书架仍能看到这本书，不会出现书消失、回收站也没有
      await DriftStore.instance.saveRecycleBin(recycleBinItem);
      await DriftStore.instance.deleteBook(book.id);
    } catch (e) {
      // 记录没写进去却把文件夹留在回收站，会变成既不在书架也不在回收站的孤儿目录
      if (folderMoved) {
        try {
          await _moveDirectorySafely(recycleFolderPath, bookFolderPath);
        } catch (moveBackError) {
          debugPrint('删除书籍失败后搬回文件夹失败: $moveBackError');
        }
      }
      debugPrint('删除书籍失败: $e');
      rethrow;
    }

    // 更新内存数据并通知 UI 重绘
    _allBooks.removeWhere((b) => b.uuid == book.uuid);
    
    // 先按 orderIndex 排序，确保顺序正确后再重新整理序号
    _allBooks.sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
    
    // 因为删了一本书，后面书的 orderIndex 断层了，重新整理一下序号
    // 序号发生变化的书同步记录排序变更时间，保证新顺序能覆盖云端的旧序号
    final reorderTime = DateTime.now();
    for (int i = 0; i < _allBooks.length; i++) {
      final book = _allBooks[i];
      if (book.orderIndex == i) continue;
      book.orderIndex = i;
      book.orderUpdatedAt = reorderTime;
    }
    // 把整理好的新序号存进数据库
    await DriftStore.instance.runTxn(() async {
      await DriftStore.instance.saveBooks(_allBooks);
    });

    _bump();

    // 删除结果已落盘，交由云同步服务安排一次同步
    CloudSyncService.instance.notifyLocalChange();
  }

  /// 批量删除书籍（移入回收站）
  /// 
  /// [books] 要删除的书籍列表
  /// 相比循环调用 deleteBook，这个方法只执行一次数据库事务，避免唯一索引冲突
  Future<void> deleteBooks(List<BookModel> books) async {
    if (books.isEmpty) return;

    // 收集所有要删除的书籍 ID 和 UUID
    final idsToDelete = books.map((b) => b.id).toList();
    final uuidsToDelete = books.map((b) => b.uuid).toSet();

    // 获取路径
    final worksPath = await AppPaths.instance.getBooksPath();
    final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
    
    // 创建回收站记录列表
    final recycleBinItems = <RecycleBinModel>[];
    
    // 移动所有文件夹到回收站，并记录移动明细用于事务失败回滚
    final movedFolders = <({String from, String to})>[];
    for (final book in books) {
      final bookFolderPath = '$worksPath${Platform.pathSeparator}${book.title}';
      final bookDirectory = Directory(bookFolderPath);
      
      // 生成回收站文件夹名称（使用 UUID）
      final recycleFolderName = const Uuid().v4();
      final recycleFolderPath = '$recycleBinPath${Platform.pathSeparator}$recycleFolderName';
      
      if (bookDirectory.existsSync()) {
        // 移动文件夹（使用安全移动方法）
        await _moveDirectorySafely(bookFolderPath, recycleFolderPath);
        if (Directory(recycleFolderPath).existsSync()) {
          movedFolders.add((from: bookFolderPath, to: recycleFolderPath));
        }
      }
      
      // 文件夹缺失时同样保留回收站记录：书籍记录一旦删除，
      // 没有回收项就无法在界面上看到这本书，章节记录也会彻底失联
      recycleBinItems.add(RecycleBinModel.fromBookModel(book, recycleFolderName));
    }

    try {
      // 回收项与书籍记录都在 drift，但批量写入不在同一事务：先落回收项再删书，
      // 中途失败时书架仍能看到这批书，不会出现书消失且回收站也没有
      await DriftStore.instance.saveRecycleBins(recycleBinItems);
      await DriftStore.instance.deleteBooks(idsToDelete);
    } catch (e) {
      // 事务失败时书籍记录仍在，文件夹必须搬回原位，
      // 否则这批书会变成书架里有记录、磁盘上没有正文的“空壳书”
      for (final moved in movedFolders.reversed) {
        try {
          await _moveDirectorySafely(moved.to, moved.from);
        } catch (moveBackError) {
          debugPrint('批量删除书籍失败后搬回文件夹失败: ${moved.from}，$moveBackError');
        }
      }
      debugPrint('批量删除书籍失败: $e');
      rethrow;
    }

    // 更新内存数据
    _allBooks.removeWhere((b) => uuidsToDelete.contains(b.uuid));

    // 先按 orderIndex 排序，确保顺序正确后再重新整理序号
    _allBooks.sort((a, b) => a.orderIndex.compareTo(b.orderIndex));

    // 重新整理序号，并记录排序变更时间，保证新顺序能覆盖云端的旧序号
    final reorderTime = DateTime.now();
    for (int i = 0; i < _allBooks.length; i++) {
      final book = _allBooks[i];
      if (book.orderIndex == i) continue;
      book.orderIndex = i;
      book.orderUpdatedAt = reorderTime;
    }

    // 一次性更新所有剩余书籍的序号
    await DriftStore.instance.runTxn(() async {
      await DriftStore.instance.saveBooks(_allBooks);
    });

    _bump();

    // 删除结果已落盘，交由云同步服务安排一次同步
    CloudSyncService.instance.notifyLocalChange();
  }

  /// 从回收站恢复书籍
  /// 
  /// [recycledBook] 回收站记录
  /// [newTitle] 新书名（如果有重名冲突）
  /// 返回恢复是否成功
  Future<bool> restoreFromRecycleBin(RecycleBinModel recycledBook, {String? newTitle}) async {
    // 记录本次恢复已移动的目标目录与改动前的序号，失败时按原状回滚
    String? movedToFolderPath;
    String recycleFolderPath = '';
    final Map<String, int> orderIndexBackup = <String, int>{};
    try {
      // 获取路径
      final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
      final worksPath = await AppPaths.instance.getBooksPath();
      
      // 回收站中的文件夹路径
      recycleFolderPath = '$recycleBinPath${Platform.pathSeparator}${recycledBook.recycleFolderName}';
      
      // 恢复后的文件夹名称（使用新标题或原标题）
      final restoredFolderName = newTitle ?? recycledBook.title;
      String finalFolderName = restoredFolderName;
      String finalFolderPath = '$worksPath${Platform.pathSeparator}$finalFolderName';
      
      // 检查目标路径是否已存在，如果存在则添加后缀
      int suffix = 1;
      while (Directory(finalFolderPath).existsSync()) {
        finalFolderName = '$restoredFolderName ($suffix)';
        finalFolderPath = '$worksPath${Platform.pathSeparator}$finalFolderName';
        suffix++;
      }
      
      // 回收站里的书籍文件夹必须真实存在，否则恢复出来的书没有任何正文，
      // 且回收项记录一旦删除就再也无法重试
      final recycleDir = Directory(recycleFolderPath);
      if (!recycleDir.existsSync()) {
        debugPrint('回收站书籍文件夹不存在，已取消恢复: $recycleFolderPath');
        return false;
      }

      // 移动文件夹（使用安全移动方法）
      try {
        await _moveDirectorySafely(recycleFolderPath, finalFolderPath);
      } catch (e) {
        debugPrint('恢复书籍文件夹失败，已取消恢复: $e');
        return false;
      }
      if (!Directory(finalFolderPath).existsSync()) {
        debugPrint('恢复后书籍文件夹缺失，已取消恢复: $finalFolderPath');
        return false;
      }
      movedToFolderPath = finalFolderPath;

      // 创建恢复后的 BookModel
      final restoredBook = recycledBook.toBookModel(
        newTitle: finalFolderName,
        newOrderIndex: 0, // 恢复到最前面
      );
      
      // 把现有所有书的 orderIndex +1，腾出第一个位置，并记录本次顺序调整
      final reorderTime = DateTime.now();
      for (var book in _allBooks) {
        orderIndexBackup[book.uuid] = book.orderIndex;
        book.orderIndex++;
        book.orderUpdatedAt = reorderTime;
      }
      
      // 先把书恢复回书架再清回收项，
      // 中途失败最坏是回收站多留一条记录，不会出现书没回书架又丢了回收项
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveBook(restoredBook);
        if (_allBooks.isNotEmpty) {
          await DriftStore.instance.saveBooks(_allBooks);
        }
      });
      await DriftStore.instance.deleteRecycleBin(recycledBook.id);
      
      // 更新内存数据
      _allBooks.insert(0, restoredBook);
      _bump();

      // 恢复结果已落盘，交由云同步服务安排一次同步
      CloudSyncService.instance.notifyLocalChange();

      return true;
    } catch (e) {
      // 文件夹已搬出回收站但记录未落盘时，把文件夹搬回原处，
      // 否则回收站留下没有正文的记录、书籍目录留下没有记录的孤儿文件夹
      if (movedToFolderPath != null) {
        try {
          await _moveDirectorySafely(movedToFolderPath, recycleFolderPath);
        } catch (moveBackError) {
          debugPrint('恢复失败后搬回回收站失败: $moveBackError');
        }
      }
      // 还原内存中已被改动的书籍序号，避免与数据库不一致
      for (final book in _allBooks) {
        final int? oldOrderIndex = orderIndexBackup[book.uuid];
        if (oldOrderIndex != null) {
          book.orderIndex = oldOrderIndex;
        }
      }
      debugPrint('恢复书籍失败: $e');
      return false;
    }
  }

  // ================= 分组管理方法 =================

  /// 新建分组
  /// 
  /// 返回值：
  /// - 0: 创建成功
  /// - 1: 分组名已存在
  Future<int> addGroup({required String name}) async {
    // 重名检测
    final isDuplicate = _allGroups.any((group) => group.name == name);
    if (isDuplicate) {
      return 1;
    }

    final newUuid = const Uuid().v4();
    final now = DateTime.now();
    final newGroup = GroupModel()
      ..uuid = newUuid
      ..name = name
      ..orderIndex = _allGroups.length
      ..createdAt = now
      ..updatedAt = now;

    await DriftStore.instance.runTxn(() async {
      await DriftStore.instance.saveGroup(newGroup);
    });

    _allGroups.add(newGroup);
    _bump();

    // 分组已落盘，交由云同步服务安排一次同步
    CloudSyncService.instance.notifyLocalChange();
    return 0;
  }

  /// 重命名分组
  /// 
  /// 返回值：
  /// - 0: 成功
  /// - 1: 分组名已存在
  /// - 2: 分组不存在
  Future<int> renameGroup({required String groupUuid, required String newName}) async {
    // 重名检测（排除自己）
    final isDuplicate = _allGroups.any(
      (group) => group.name == newName && group.uuid != groupUuid,
    );
    if (isDuplicate) {
      return 1;
    }

    final group = getGroupByUuid(groupUuid);
    if (group == null) {
      return 2;
    }

    group.name = newName;
    group.updatedAt = DateTime.now();
    await DriftStore.instance.runTxn(() async {
      await DriftStore.instance.saveGroup(group);
    });

    _bump();

    // 分组变更已落盘，交由云同步服务安排一次同步
    CloudSyncService.instance.notifyLocalChange();
    return 0;
  }

  /// 删除分组
  /// 
  /// [groupUuid] 要删除的分组 UUID
  /// [moveBooksToUngrouped] 是否将分组内的书籍移到"未分组"
  Future<void> deleteGroup(String groupUuid, {bool moveBooksToUngrouped = true}) async {
    final group = getGroupByUuid(groupUuid);
    if (group == null) return;

    // 删除分组
    await DriftStore.instance.deleteGroup(group.id);

    _allGroups.removeWhere((g) => g.uuid == groupUuid);

    // 处理分组内的书籍
    if (moveBooksToUngrouped) {
      // 将书籍移到"未分组"，并更新修改时间以便同步时识别该变更
      final now = DateTime.now();
      for (final book in _allBooks.where((b) => b.groupId == groupUuid)) {
        book.groupId = '';
        book.updatedAt = now;
      }
      await DriftStore.instance.runTxn(() async {
        for (final book in _allBooks.where((b) => b.groupId == '')) {
          await DriftStore.instance.saveBook(book);
        }
      });
    }

    // 重新整理分组序号
    final reorderTime = DateTime.now();
    for (int i = 0; i < _allGroups.length; i++) {
      _allGroups[i].orderIndex = i;
      _allGroups[i].updatedAt = reorderTime;
    }
    await DriftStore.instance.runTxn(() async {
      await DriftStore.instance.saveGroups(_allGroups);
    });

    _bump();

    // 分组变更已落盘，交由云同步服务安排一次同步
    CloudSyncService.instance.notifyLocalChange();
  }

  /// 将书籍移动到指定分组
  /// 
  /// [bookUuids] 要移动的书籍 UUID 列表
  /// [groupUuid] 目标分组 UUID，空字符串表示"未分组"
  Future<void> moveBooksToGroup(List<String> bookUuids, String groupUuid) async {
    // 更新修改时间，使分组变更能被同步识别
    // 用 firstOrNull 收集实际存在的书籍：UUID 可能已因删除或云端同步而失效
    final now = DateTime.now();
    final movedBooks = <BookModel>[];
    for (final uuid in bookUuids) {
      final book = _allBooks.where((b) => b.uuid == uuid).firstOrNull;
      if (book == null) continue;
      book.groupId = groupUuid;
      book.updatedAt = now;
      movedBooks.add(book);
    }
    if (movedBooks.isEmpty) return;

    await DriftStore.instance.runTxn(() async {
      await DriftStore.instance.saveBooks(movedBooks);
    });

    _bump();

    // 分组变更已落盘，交由云同步服务安排一次同步
    CloudSyncService.instance.notifyLocalChange();
  }

  /// 更新书籍信息
  /// 
  /// [bookUuid] 书籍 UUID
  /// [title] 新书名
  /// [synopsis] 新简介
  /// [coverFileName] 新封面文件名
  Future<void> updateBookInfo({
    required String bookUuid,
    required String title,
    required String synopsis,
    required String coverFileName,
  }) async {
    // 书籍可能已被删除或回收，此时无需再更新
    final book = _allBooks.where((b) => b.uuid == bookUuid).firstOrNull;
    if (book == null) return;
    final bookFolderService = BookFolderService();

    // 清除旧封面缓存（书名变化时封面文件随之移动到新的作品目录）
    final oldCoverPath = bookFolderService.coverFilePath(book);
    if (oldCoverPath.isNotEmpty) {
      final oldCoverFile = File(oldCoverPath);
      if (oldCoverFile.existsSync()) {
        FileImage(oldCoverFile).evict();
      }
    }

    book.title = title;
    book.synopsis = synopsis;
    book.coverFileName = coverFileName;
    book.updatedAt = DateTime.now();

    // 清除新封面缓存（更换了封面文件时）
    final newCoverPath = bookFolderService.coverFilePath(book);
    if (newCoverPath.isNotEmpty && newCoverPath != oldCoverPath) {
      final newCoverFile = File(newCoverPath);
      if (newCoverFile.existsSync()) {
        FileImage(newCoverFile).evict();
      }
    }

    await DriftStore.instance.runTxn(() async {
      await DriftStore.instance.saveBook(book);
    });

    _bump();

    // 书籍信息已落盘，交由云同步服务安排一次同步
    CloudSyncService.instance.notifyLocalChange();
  }

  /// 重排分组顺序
  Future<void> reorderGroups(List<GroupModel> newOrderedGroups) async {
    final now = DateTime.now();
    for (int i = 0; i < newOrderedGroups.length; i++) {
      newOrderedGroups[i].orderIndex = i;
      newOrderedGroups[i].updatedAt = now;
    }

    await DriftStore.instance.runTxn(() async {
      await DriftStore.instance.saveGroups(newOrderedGroups);
    });

    _allGroups = newOrderedGroups;
    _bump();

    // 排序结果已落盘，交由云同步服务安排一次同步
    CloudSyncService.instance.notifyLocalChange();
  }
}

/// 书架全局 Provider（由根部 ProviderScope 提供）
final NotifierProvider<BookshelfController, BookshelfState> bookshelfProvider =
    NotifierProvider<BookshelfController, BookshelfState>(
      BookshelfController.new,
    );
