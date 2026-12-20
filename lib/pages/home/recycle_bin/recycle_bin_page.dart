import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:yunmeng/core/models/book.dart';
import 'package:yunmeng/core/models/chapter.dart';
import 'package:yunmeng/core/models/setting_group.dart';
import 'package:yunmeng/core/models/setting_item.dart';
import 'package:yunmeng/core/models/volume.dart';
import 'package:yunmeng/core/providers/riverpod/bookshelf_controller.dart';
import 'package:yunmeng/core/providers/riverpod/home_state_controller.dart';
import 'package:yunmeng/core/providers/riverpod/recycle_bin_controller.dart';
import 'package:yunmeng/core/services/workspace/book_folder_service.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';
import 'widgets/widgets.dart';

/// 回收站页面
///
/// 提供书籍回收站和章节回收站两个视图，通过顶部 Tab 切换
class RecycleBinPage extends ConsumerStatefulWidget {
  const RecycleBinPage({super.key});

  @override
  ConsumerState<RecycleBinPage> createState() => _RecycleBinPageState();
}

class _RecycleBinPageState extends ConsumerState<RecycleBinPage> {
  /// 当前选中的回收站视图（0=书籍回收站，1=章节回收站）
  int _currentTab = 0;

  /// 书籍回收站中选中的记录 UUID 集合
  final Set<String> _selectedBookUuids = {};

  /// 章节回收站中选中的记录 UUID 集合
  final Set<String> _selectedItemUuids = {};

  /// 记录上一次的页面索引，用于判断是否切换到了回收站
  int _lastSelectedIndex = -1;

  @override
  void initState() {
    super.initState();
    // 页面初始化时刷新数据
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshData();
    });
  }

  /// 切换 Tab
  void _switchTab(int index) {
    if (_currentTab == index) return;
    setState(() {
      _currentTab = index;
      // 切换 Tab 时清空当前选中状态，避免跨视图混淆
      _selectedBookUuids.clear();
      _selectedItemUuids.clear();
    });
  }

  /// 刷新回收站数据
  Future<void> _refreshData() async {
    if (!mounted) return;
    await ref.read(recycleBinProvider.notifier).refresh();
  }

  /// 获取当前 Tab 的选中数量
  int get _currentSelectedCount =>
      _currentTab == 0 ? _selectedBookUuids.length : _selectedItemUuids.length;

  /// 获取当前 Tab 是否有选中项
  bool get _hasSelection => _currentSelectedCount > 0;

  // ================= 选中状态管理 =================

  /// 全选当前视图的所有项
  void _selectAll() {
    final provider = ref.read(recycleBinProvider.notifier);
    setState(() {
      if (_currentTab == 0) {
        _selectedBookUuids.clear();
        _selectedBookUuids.addAll(provider.recycledBooks.map((b) => b.uuid));
      } else {
        _selectedItemUuids.clear();
        _selectedItemUuids.addAll(provider.recycledItems.map((i) => i.uuid));
      }
    });
  }

  /// 取消全选
  void _deselectAll() {
    // 批量操作 await 返回后页面可能已销毁，这里兜底避免 setState 抛异常
    if (!mounted) return;
    setState(() {
      if (_currentTab == 0) {
        _selectedBookUuids.clear();
      } else {
        _selectedItemUuids.clear();
      }
    });
  }

  /// 按回收站当前实况清理选中状态（只移除已不在列表中的项）
  ///
  /// 批量删除可能部分失败，失败项仍留在列表里等待重试。这里不清空整个选中集合，
  /// 只裁掉已真正删除的 UUID，否则失败项会失去选中状态，用户得重新逐条勾选。
  void _pruneSelection() {
    // 批量操作 await 返回后页面可能已销毁，这里兜底避免 setState 抛异常
    if (!mounted) return;
    final provider = ref.read(recycleBinProvider.notifier);
    setState(() {
      if (_currentTab == 0) {
        final existingUuids = provider.recycledBooks.map((b) => b.uuid).toSet();
        _selectedBookUuids.retainWhere(existingUuids.contains);
      } else {
        final existingUuids = provider.recycledItems.map((i) => i.uuid).toSet();
        _selectedItemUuids.retainWhere(existingUuids.contains);
      }
    });
  }

  /// 切换单个选中状态
  void _toggleSelection(String uuid) {
    setState(() {
      final selectedSet = _currentTab == 0 ? _selectedBookUuids : _selectedItemUuids;
      if (selectedSet.contains(uuid)) {
        selectedSet.remove(uuid);
      } else {
        selectedSet.add(uuid);
      }
    });
  }

  // ================= 批量操作 =================

  /// 批量恢复
  Future<void> _restoreSelected() async {
    if (!_hasSelection) return;

    if (_currentTab == 0) {
      await _restoreSelectedBooks();
    } else {
      await _restoreSelectedItems();
    }
  }

  /// 批量恢复书籍
  Future<void> _restoreSelectedBooks() async {
    final recycleBinController = ref.read(recycleBinProvider.notifier);
    final bookshelfController = ref.read(bookshelfProvider.notifier);
    final selectedBooks = recycleBinController.recycledBooks
        .where((b) => _selectedBookUuids.contains(b.uuid))
        .toList();

    showConfirmDialog(
      context: context,
      title: '恢复书籍',
      description: '确定要恢复选中的 ${selectedBooks.length} 本书籍吗？',
      type: ConfirmType.info,
      confirmText: '恢复',
      cancelText: '取消',
      icon: Icons.restore,
      onConfirm: () async {
        // 恢复多本书要逐个搬目录，耗时明显，必须有遮罩避免重复点击
        final dismissLoading = showLoadingDialog(
          context: context,
          message: '正在恢复 ${selectedBooks.length} 本作品，请稍候...',
        );
        int successCount = 0;
        try {
          for (final book in selectedBooks) {
            final success = await bookshelfController.restoreFromRecycleBin(book);
            if (success) {
              successCount++;
            }
          }
          await recycleBinController.refresh();
        } finally {
          dismissLoading();
        }
        // 只裁掉已恢复成功的项：恢复失败的项还在列表里，选中状态要保留才能直接重试
        _pruneSelection();
        if (!mounted) return;
        final failCount = selectedBooks.length - successCount;
        if (successCount == 0) {
          // 全失败时不能只说「已恢复 0 本作品」，要说明失败并给出可操作方向
          SnackBarService.show(
            context,
            '恢复失败，$failCount 本作品未能恢复；若提示文件已丢失，可彻底删除对应记录',
          );
        } else if (failCount > 0) {
          SnackBarService.show(context, '已恢复 $successCount 本作品，$failCount 本恢复失败');
        } else {
          SnackBarService.show(context, '已恢复 $successCount 本作品');
        }
      },
    );
  }

  /// 批量恢复章节/设定项
  Future<void> _restoreSelectedItems() async {
    final recycleBinController = ref.read(recycleBinProvider.notifier);
    final bookshelfController = ref.read(bookshelfProvider.notifier);
    final selectedItems = recycleBinController.recycledItems
        .where((i) => _selectedItemUuids.contains(i.uuid))
        .toList();

    // 收集所有涉及的书籍 UUID，一次性查询
    final bookUuids = selectedItems.map((i) => i.bookUuid).toSet();
    final existingBooks = <String, BookModel>{};
    for (final bookUuid in bookUuids) {
      final book = bookshelfController.books.where((b) => b.uuid == bookUuid).firstOrNull;
      if (book != null) {
        existingBooks[bookUuid] = book;
      }
    }

    // 书籍记录还在但文件夹已被删除时恢复必定失败，提前从可恢复集合中剔除，
    // 否则用户会白等一轮批量恢复再收到「N 个失败」
    final folderService = BookFolderService();
    final missingFolderBookUuids = existingBooks.values
        .where((b) => !Directory(folderService.bookFolderPath(b)).existsSync())
        .map((b) => b.uuid)
        .toSet();
    final restorableCount = selectedItems
        .where((i) =>
            existingBooks.containsKey(i.bookUuid) &&
            !missingFolderBookUuids.contains(i.bookUuid))
        .length;
    final unRestorableCount = selectedItems.length - restorableCount;

    String description = '确定要恢复选中的 ${selectedItems.length} 个项目吗？';
    if (unRestorableCount > 0) {
      description += '\n其中 $unRestorableCount 个项目所属书籍已被删除或书籍文件夹缺失，无法恢复。';
    }

    showConfirmDialog(
      context: context,
      title: '恢复项目',
      description: description,
      type: ConfirmType.info,
      confirmText: '恢复',
      cancelText: '取消',
      icon: Icons.restore,
      onConfirm: () async {
        final dismissLoading = showLoadingDialog(
          context: context,
          message: '正在恢复 ${selectedItems.length} 个项目，请稍候...',
        );
        try {
          // 过滤出可恢复的项：原书籍存在且书籍文件夹真实存在
          final restorableItems = selectedItems
              .where((i) =>
                  existingBooks.containsKey(i.bookUuid) &&
                  !missingFolderBookUuids.contains(i.bookUuid))
              .toList();
          final unRestorableCount = selectedItems.length - restorableItems.length;

          // 按类型分组
          final chapterItems = restorableItems.where((i) => i.isChapter).toList();
          final settingItems = restorableItems.where((i) => i.isSetting).toList();

          // 按书籍收集现有数据（每个 bookUuid 只查询一次）
          final existingChaptersByBook = <String, List<ChapterModel>>{};
          final existingVolumesByBook = <String, List<VolumeModel>>{};
          for (final item in chapterItems) {
            if (!existingChaptersByBook.containsKey(item.bookUuid)) {
              existingChaptersByBook[item.bookUuid] =
                  await recycleBinController.getBookChapters(item.bookUuid);
              existingVolumesByBook[item.bookUuid] =
                  await recycleBinController.getBookVolumes(item.bookUuid);
            }
          }

          final existingItemsByBook = <String, List<SettingItemModel>>{};
          final existingGroupsByBook = <String, List<SettingGroupModel>>{};
          for (final item in settingItems) {
            if (!existingItemsByBook.containsKey(item.bookUuid)) {
              existingItemsByBook[item.bookUuid] =
                  await recycleBinController.getBookSettingItems(item.bookUuid);
              existingGroupsByBook[item.bookUuid] =
                  await recycleBinController.getBookSettingGroups(item.bookUuid);
            }
          }

          int successCount = 0;
          int failCount = unRestorableCount;

          // 批量恢复章节
          if (chapterItems.isNotEmpty) {
            final result = await recycleBinController.restoreChaptersFromRecycleBatch(
              items: chapterItems,
              books: existingBooks,
              existingChaptersByBook: existingChaptersByBook,
              existingVolumesByBook: existingVolumesByBook,
            );
            successCount += result.success;
            failCount += result.fail;
          }

          // 批量恢复设定项
          if (settingItems.isNotEmpty) {
            final result = await recycleBinController.restoreSettingItemsFromRecycleBatch(
              items: settingItems,
              books: existingBooks,
              existingItemsByBook: existingItemsByBook,
              existingGroupsByBook: existingGroupsByBook,
            );
            successCount += result.success;
            failCount += result.fail;
          }

          await recycleBinController.refreshItems();
          // 只裁掉已恢复成功的项：失败的项仍在列表里，保留选中便于重试
          _pruneSelection();
          if (mounted) {
            String message = '已恢复 $successCount 个项目';
            if (failCount > 0) {
              message += '，$failCount 个失败';
            }
            SnackBarService.show(context, message);
          }
        } finally {
          dismissLoading();
        }
      },
    );
  }

  /// 批量彻底删除
  Future<void> _deleteSelectedPermanently() async {
    if (!_hasSelection) return;

    if (_currentTab == 0) {
      await _deleteSelectedBooksPermanently();
    } else {
      await _deleteSelectedItemsPermanently();
    }
  }

  /// 批量彻底删除书籍
  Future<void> _deleteSelectedBooksPermanently() async {
    final recycleBinController = ref.read(recycleBinProvider.notifier);
    final selectedBooks = recycleBinController.recycledBooks
        .where((b) => _selectedBookUuids.contains(b.uuid))
        .toList();

    showConfirmDialog(
      context: context,
      title: '彻底删除',
      description: '确定要彻底删除选中的 ${selectedBooks.length} 本书籍吗？\n此操作无法撤销，文件将被永久删除。',
      type: ConfirmType.delete,
      confirmText: '删除',
      cancelText: '取消',
      onConfirm: () async {
        final dismissLoading = showLoadingDialog(context: context, message: '正在删除，请稍候...');
        int deletedCount = 0;
        try {
          deletedCount = await recycleBinController.deletePermanentlyBatch(selectedBooks);
        } finally {
          dismissLoading();
        }
        // 只裁掉真正删除成功的项：失败项仍需保持选中，用户可直接重试
        _pruneSelection();
        if (!mounted) return;
        if (deletedCount == 0) {
          // 全部失败时按磁盘实况说明原因，避免用户对「被占用」的文件反复重试
          String? blocker;
          if (selectedBooks.isNotEmpty) {
            blocker = await recycleBinController.describeBookDeleteBlocker(
              recycledBook: selectedBooks.first,
            );
            if (!mounted) return;
          }
          SnackBarService.show(context, blocker ?? '彻底删除失败，请稍后重试');
        } else if (deletedCount < selectedBooks.length) {
          final failCount = selectedBooks.length - deletedCount;
          SnackBarService.show(
            context,
            '已彻底删除 $deletedCount 本作品，$failCount 本删除失败，失败项仍保留在列表中可重试',
          );
        } else {
          SnackBarService.show(context, '已彻底删除 $deletedCount 本作品');
        }
      },
    );
  }

  /// 批量彻底删除章节/设定项
  Future<void> _deleteSelectedItemsPermanently() async {
    final recycleBinController = ref.read(recycleBinProvider.notifier);
    final selectedItems = recycleBinController.recycledItems
        .where((i) => _selectedItemUuids.contains(i.uuid))
        .toList();

    showConfirmDialog(
      context: context,
      title: '彻底删除',
      description: '确定要彻底删除选中的 ${selectedItems.length} 个项目吗？\n此操作无法撤销，文件将被永久删除。',
      type: ConfirmType.delete,
      confirmText: '删除',
      cancelText: '取消',
      onConfirm: () async {
        final dismissLoading = showLoadingDialog(
          context: context,
          message: '正在彻底删除 ${selectedItems.length} 个项目，请稍候...',
        );
        int deletedCount = 0;
        try {
          deletedCount = await recycleBinController.deleteItemsPermanentlyBatch(
            selectedItems,
          );
        } finally {
          dismissLoading();
        }
        // 只裁掉真正删除成功的项：失败项仍需保持选中，用户可直接重试
        _pruneSelection();
        if (!mounted) return;
        if (deletedCount == 0) {
          // 全部失败时按磁盘实况说明原因，避免用户对「被占用」的文件反复重试
          String? blocker;
          if (selectedItems.isNotEmpty) {
            blocker = await recycleBinController.describeItemDeleteBlocker(
              item: selectedItems.first,
            );
            if (!mounted) return;
          }
          SnackBarService.show(context, blocker ?? '彻底删除失败，请稍后重试');
        } else if (deletedCount < selectedItems.length) {
          final failCount = selectedItems.length - deletedCount;
          SnackBarService.show(
            context,
            '已彻底删除 $deletedCount 个项目，$failCount 个删除失败，失败项仍保留在列表中可重试',
          );
        } else {
          SnackBarService.show(context, '已彻底删除 $deletedCount 个项目');
        }
      },
    );
  }

  /// 清空回收站
  Future<void> _emptyRecycleBin() async {
    final recycleBinController = ref.read(recycleBinProvider.notifier);

    if (_currentTab == 0) {
      if (recycleBinController.isBooksEmpty) {
        SnackBarService.show(context, '书籍回收站是空的');
        return;
      }
      await _emptyBooksRecycleBin(recycleBinController);
    } else {
      if (recycleBinController.isItemsEmpty) {
        SnackBarService.show(context, '章节回收站是空的');
        return;
      }
      await _emptyItemsRecycleBin(recycleBinController);
    }
  }

  /// 清空书籍回收站
  Future<void> _emptyBooksRecycleBin(RecycleBinController provider) async {
    final count = provider.recycledBooksCount;
    showConfirmDialog(
      context: context,
      title: '清空书籍回收站',
      description: '确定要清空书籍回收站吗？\n此操作将永久删除所有书籍，无法撤销。',
      type: ConfirmType.delete,
      confirmText: '清空',
      cancelText: '取消',
      onConfirm: () async {
        final dismissLoading = showLoadingDialog(context: context, message: '正在清空回收站，请稍候...');
        int deletedCount = 0;
        try {
          deletedCount = await provider.emptyRecycleBin();
        } finally {
          dismissLoading();
        }
        // 清空可能部分失败，失败项仍在列表里，只清掉已删除项的选中
        _pruneSelection();
        if (!mounted) return;
        if (deletedCount == 0) {
          // 一本都没删掉时说明是共性阻塞（文件被占用/无权限），按实况给出原因
          String? blocker;
          if (provider.recycledBooks.isNotEmpty) {
            blocker = await provider.describeBookDeleteBlocker(
              recycledBook: provider.recycledBooks.first,
            );
            if (!mounted) return;
          }
          SnackBarService.show(context, blocker ?? '清空失败，请稍后重试');
        } else if (deletedCount < count) {
          final failCount = count - deletedCount;
          SnackBarService.show(
            context,
            '已清空部分书籍，删除 $deletedCount 本，$failCount 本删除失败',
          );
        } else {
          SnackBarService.show(context, '已清空书籍回收站，共删除 $deletedCount 本作品');
        }
      },
    );
  }

  /// 清空章节回收站
  Future<void> _emptyItemsRecycleBin(RecycleBinController provider) async {
    final count = provider.recycledItemsCount;
    showConfirmDialog(
      context: context,
      title: '清空章节回收站',
      description: '确定要清空章节回收站吗？\n此操作将永久删除所有章节和设定项，无法撤销。',
      type: ConfirmType.delete,
      confirmText: '清空',
      cancelText: '取消',
      onConfirm: () async {
        final dismissLoading = showLoadingDialog(context: context, message: '正在清空回收站，请稍候...');
        final bool cleared;
        try {
          cleared = await provider.emptyItemsRecycleBin();
        } finally {
          dismissLoading();
        }
        // 清空可能部分失败，失败项仍在列表里，只清掉已删除项的选中
        _pruneSelection();
        if (!mounted) return;
        if (cleared) {
          SnackBarService.show(context, '已清空章节回收站，共删除 $count 个项目');
        } else {
          // 清空可能只删掉一部分：给出真实删除数量，避免用户以为一项都没删
          final remaining = provider.recycledItemsCount;
          final removed = count - remaining;
          if (removed > 0) {
            SnackBarService.show(
              context,
              '已删除 $removed 个项目，剩余 $remaining 个未能删除，请重试',
            );
          } else {
            // 一个都没删掉时说明是共性阻塞，按磁盘实况给出原因
            String? blocker;
            if (provider.recycledItems.isNotEmpty) {
              blocker = await provider.describeItemDeleteBlocker(
                item: provider.recycledItems.first,
              );
              if (!mounted) return;
            }
            SnackBarService.show(context, blocker ?? '清空失败，请稍后重试');
          }
        }
      },
    );
  }

  // ================= 单项操作 =================

  /// 恢复单个书籍
  Future<void> _restoreSingleBook(String uuid) async {
    final recycleBinController = ref.read(recycleBinProvider.notifier);
    final bookshelfController = ref.read(bookshelfProvider.notifier);
    final book = recycleBinController.getRecycledBookByUuid(uuid);
    if (book == null) return;

    showConfirmDialog(
      context: context,
      title: '恢复书籍',
      description: '确定要恢复「${book.title}」吗？\n书籍将恢复到书架最前面。',
      type: ConfirmType.info,
      confirmText: '恢复',
      cancelText: '取消',
      icon: Icons.restore,
      onConfirm: () async {
        final success = await bookshelfController.restoreFromRecycleBin(book);
        if (!success) {
          // 回收站文件夹缺失或写入失败时保持回收项不变，明确告知便于用户重试
          if (!mounted) return;
          // 回收站书籍文件夹丢失属于不可恢复，不能笼统提示「稍后重试」
          final blocker = await recycleBinController.describeBookRestoreBlocker(
            recycledBook: book,
          );
          if (!mounted) return;
          SnackBarService.show(
            context,
            blocker ?? '「${book.title}」恢复失败，请稍后重试',
          );
          return;
        }
        await recycleBinController.refresh();
        // 等待期间用户可能已离开回收站页面，销毁后再 setState 会抛异常
        if (!mounted) return;
        // 从选中集合中移除已恢复的项目，同步全选复选框和选中计数
        setState(() {
          _selectedBookUuids.remove(uuid);
        });
        SnackBarService.show(context, '「${book.title}」已恢复');
      },
    );
  }

  /// 彻底删除单个书籍
  Future<void> _deleteSingleBookPermanently(String uuid) async {
    final recycleBinController = ref.read(recycleBinProvider.notifier);
    final book = recycleBinController.getRecycledBookByUuid(uuid);
    if (book == null) return;

    showConfirmDialog(
      context: context,
      title: '彻底删除',
      description: '确定要彻底删除「${book.title}」吗？\n此操作无法撤销，文件将被永久删除。',
      type: ConfirmType.delete,
      confirmText: '删除',
      cancelText: '取消',
      onConfirm: () async {
        final success = await recycleBinController.deletePermanently(book);
        // 等待期间页面可能已销毁，销毁后再 setState 会抛异常
        if (!mounted) return;
        if (!success) {
          // 失败要么卡在文件删除、要么卡在记录写入，按磁盘实况区分：
          // 笼统的「稍后重试」会让文件被占用的用户反复白试
          final blocker = await recycleBinController.describeBookDeleteBlocker(
            recycledBook: book,
          );
          if (!mounted) return;
          SnackBarService.show(
            context,
            blocker ?? '「${book.title}」删除失败，请稍后重试',
          );
          return;
        }
        // 从选中集合中移除已删除的项目，同步全选复选框和选中计数
        setState(() {
          _selectedBookUuids.remove(uuid);
        });
        SnackBarService.show(context, '「${book.title}」已彻底删除');
      },
    );
  }

  /// 恢复单个章节/设定项
  Future<void> _restoreSingleItem(String uuid) async {
    final recycleBinController = ref.read(recycleBinProvider.notifier);
    final bookshelfController = ref.read(bookshelfProvider.notifier);
    final item = recycleBinController.getRecycledItemByUuid(uuid);
    if (item == null) return;

    // 检查原书籍是否存在
    final book = bookshelfController.books.where((b) => b.uuid == item.bookUuid).firstOrNull;
    if (book == null) {
      SnackBarService.show(context, '原书籍「${item.bookTitle}」已被删除，无法恢复');
      return;
    }

    final typeText = item.isChapter ? '章节' : '设定';
    showConfirmDialog(
      context: context,
      title: '恢复$typeText',
      description: '确定要恢复$typeText「${item.title}」吗？\n将恢复到「${item.bookTitle}」末尾。',
      type: ConfirmType.info,
      confirmText: '恢复',
      cancelText: '取消',
      icon: Icons.restore,
      onConfirm: () async {
        bool success = false;
        if (item.isChapter) {
          final chapters = await recycleBinController.getBookChapters(item.bookUuid);
          final volumes = await recycleBinController.getBookVolumes(item.bookUuid);
          final restored = await recycleBinController.restoreChapterFromRecycle(
            item: item,
            book: book,
            existingChapters: chapters,
            volumes: volumes,
          );
          success = restored != null;
        } else {
          final items = await recycleBinController.getBookSettingItems(item.bookUuid);
          final groups = await recycleBinController.getBookSettingGroups(item.bookUuid);
          final restored = await recycleBinController.restoreSettingItemFromRecycle(
            item: item,
            book: book,
            existingItems: items,
            groups: groups,
          );
          success = restored != null;
        }
        if (!success) {
          // 正文缺失或写入失败时回收项保持不变。
          // 正文已丢失属于不可恢复，必须直说，否则提示「稍后重试」会误导用户反复操作
          if (!mounted) return;
          final blocker = await recycleBinController.describeRestoreBlocker(
            item: item,
            book: book,
          );
          if (!mounted) return;
          SnackBarService.show(
            context,
            blocker ?? '「${item.title}」恢复失败，请稍后重试',
          );
          return;
        }
        // 等待期间用户可能已离开回收站页面，销毁后再 setState 会抛异常
        if (!mounted) return;
        // 从选中集合中移除已恢复的项目，同步全选复选框和选中计数
        setState(() {
          _selectedItemUuids.remove(uuid);
        });
        SnackBarService.show(context, '「${item.title}」已恢复');
      },
    );
  }

  /// 彻底删除单个章节/设定项
  Future<void> _deleteSingleItemPermanently(String uuid) async {
    final recycleBinController = ref.read(recycleBinProvider.notifier);
    final item = recycleBinController.getRecycledItemByUuid(uuid);
    if (item == null) return;

    final typeText = item.isChapter ? '章节' : '设定';
    showConfirmDialog(
      context: context,
      title: '彻底删除',
      description: '确定要彻底删除$typeText「${item.title}」吗？\n此操作无法撤销，文件将被永久删除。',
      type: ConfirmType.delete,
      confirmText: '删除',
      cancelText: '取消',
      onConfirm: () async {
        final bool deleted = await recycleBinController.deleteItemPermanently(
          item,
        );
        // 等待期间页面可能已销毁，销毁后再 setState 会抛异常
        if (!mounted) return;
        if (!deleted) {
          // 正文已从回收站清掉但记录没删掉，与文件删不掉是两种不同处境，
          // 提示必须区分，否则用户无法判断该重试还是该结束进程
          final blocker = await recycleBinController.describeItemDeleteBlocker(
            item: item,
          );
          if (!mounted) return;
          SnackBarService.show(
            context,
            blocker ?? '「${item.title}」删除失败，请稍后重试',
          );
          return;
        }
        // 从选中集合中移除已删除的项目，同步全选复选框和选中计数
        setState(() {
          _selectedItemUuids.remove(uuid);
        });
        SnackBarService.show(context, '「${item.title}」已彻底删除');
      },
    );
  }

  // ================= 构建界面 =================

  @override
  Widget build(BuildContext context) {
    // 监听页面切换，当切换到回收站时刷新数据
    final selectedIndex = ref.watch(homeStateProvider).selectedIndex;
    // 回收站页面的索引是 2
    if (selectedIndex == 2 && _lastSelectedIndex != 2) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _refreshData();
      });
    }
    _lastSelectedIndex = selectedIndex;

    return Consumer(
      builder: (context, ref, child) {
        // 状态来自 Riverpod，初始化完成后自动重建
        final state = ref.watch(recycleBinProvider);
        // 如果还在初始化，显示加载中
        if (!state.isInitialized) {
          return const Center(
            child: CircularProgressIndicator(),
          );
        }

        return Column(
          children: [
            // 页面标题：仅移动端展示，同时提供返回入口
            _buildMobileHeader(context),
            // 顶部：Tab 切换栏
            _buildTabBar(context),
            // 工具栏（仅在对应视图有数据时显示）
            if ((_currentTab == 0 && !state.isBooksEmpty) ||
                (_currentTab == 1 && !state.isItemsEmpty))
              RecycleBinToolbar(
                selectedCount: _currentSelectedCount,
                totalCount: _currentTab == 0
                    ? state.recycledBooksCount
                    : state.recycledItemsCount,
                hasSelection: _hasSelection,
                onSelectAll: _selectAll,
                onDeselectAll: _deselectAll,
                onRestore: _restoreSelected,
                onDelete: _deleteSelectedPermanently,
                onEmpty: _emptyRecycleBin,
                // 移动端的 Tab 切换栏已标明当前视图，清空按钮无需再区分书籍与章节
                emptyLabel: '清空回收站',
              ),
            // 内容区域
            Expanded(
              child: _currentTab == 0
                  ? BookRecycleView(
                      recycledBooks: state.recycledBooks,
                      selectedUuids: _selectedBookUuids,
                      onToggleSelection: _toggleSelection,
                      onRestore: _restoreSingleBook,
                      onDelete: _deleteSingleBookPermanently,
                    )
                  : ItemRecycleView(
                      recycledItems: state.recycledItems,
                      existingBookUuids: ref
                          .watch(bookshelfProvider)
                          .books
                          .map((b) => b.uuid)
                          .toSet(),
                      selectedUuids: _selectedItemUuids,
                      onToggleSelection: _toggleSelection,
                      onRestore: _restoreSingleItem,
                      onDelete: _deleteSingleItemPermanently,
                    ),
            ),
            // 移动端：批量操作栏位于列表下方，仅在存在选中项时展示
            if (_hasSelection)
              RecycleBinActionBar(
                onRestore: _restoreSelected,
                onDelete: _deleteSelectedPermanently,
              ),
          ],
        );
      },
    );
  }

  /// 构建移动端页面标题区域
  ///
  /// 大标题下方展示当前视图的说明文字，并提供返回进入回收站前的「工具」页面的入口
  Widget _buildMobileHeader(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      child: MobilePageHeader(
        title: Text(
          '回收站',
          style: context.headlineMedium?.copyWith(
            fontWeight: FontWeight.bold,
            letterSpacing: 0.2,
          ),
        ),
        subtitle: Text(
          '删除的作品、章节和设定项会在这里保留，可随时恢复',
          style: context.bodyMedium?.copyWith(
            color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
          ),
        ),
        onBack: () =>
            ref.read(homeStateProvider.notifier).setPage(HomePageEnum.settings),
      ),
    );
  }

  /// 构建顶部 Tab 切换栏
  Widget _buildTabBar(BuildContext context) {
    final provider = ref.read(recycleBinProvider.notifier);
    final labels = [
      '书籍回收站 (${provider.recycledBooksCount})',
      '章节回收站 (${provider.recycledItemsCount})',
    ];

    // 移动端：Tab 切换栏占满整行，说明文字已移至页面标题下方
    {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
        child: SegmentedControl(
          labels: labels,
          selectedIndex: _currentTab,
          onChanged: _switchTab,
          height: 36,
        ),
      );
    }

  }
}
