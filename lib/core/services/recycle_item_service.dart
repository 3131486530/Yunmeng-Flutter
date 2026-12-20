import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';
import 'package:yunmeng/core/constants/constants.dart';
import 'package:yunmeng/core/models/chapter.dart';
import 'package:yunmeng/core/models/volume.dart';
import 'package:yunmeng/core/models/setting_group.dart';
import 'package:yunmeng/core/models/setting_item.dart';
import 'package:yunmeng/core/models/recycle_item.dart';
import 'package:yunmeng/core/services/app_paths.dart';
import 'package:yunmeng/core/services/workspace/book_folder_service.dart';
import 'package:yunmeng/core/utils/relative_path_utils.dart';
import 'package:yunmeng/core/data/drift_store.dart';

/// 章节回收站服务
///
/// 单例模式，集中管理章节和设定项的回收站业务逻辑：
/// - 将章节/设定项移入回收站（工作台删除时调用）
/// - 从回收站恢复到原书籍
/// - 彻底删除回收项
/// - 批量操作和清空回收站
///
/// 同时被工作台窗口的 WorkspaceProvider 和主窗口的 RecycleBinController 使用，
class RecycleItemService {
  // ================= 单例模式 =================
  static final RecycleItemService instance = RecycleItemService._internal();
  RecycleItemService._internal();

    // ================= 移入回收站 =================

  /// 将章节移入回收站
  ///
  /// [chapter] 要移入回收站的章节
  /// [bookTitle] 所属书籍标题
  /// [volumeName] 所属分卷名称（空字符串表示未分卷）
  /// [chapterFilePath] 章节文件的完整路径
  /// 返回是否成功移入回收站
  Future<bool> moveChapterToRecycleBin({
    required ChapterModel chapter,
    required String bookTitle,
    required String volumeName,
    required String chapterFilePath,
  }) async {
    bool moved = false;
    String? recycleFileFullPath;
    try {
      // 生成回收站中的文件相对路径（items/{uuid}.txt）
      final recycleFileUuid = const Uuid().v4();
      final recycleFilePath =
          'items${Platform.pathSeparator}$recycleFileUuid.txt';

      // 将章节文件移动到回收站
      final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
      recycleFileFullPath =
          '$recycleBinPath${Platform.pathSeparator}$recycleFilePath';

      // 确保回收站 items 子目录存在
      final itemsDir = Directory(
        '$recycleBinPath${Platform.pathSeparator}items',
      );
      if (!itemsDir.existsSync()) {
        await itemsDir.create(recursive: true);
      }

      // 移动文件到回收站
      final sourceFile = File(chapterFilePath);
      if (!sourceFile.existsSync()) {
        // 正文文件已不存在：回收站里没有可恢复的内容，
        // 若仍写入回收项，会留下一条永远恢复失败的空壳记录，
        // 这里视为无需回收，直接允许调用方删除章节记录
        debugPrint('章节正文不存在，跳过回收项创建: $chapterFilePath');
        return true;
      }
      await sourceFile.rename(recycleFileFullPath);
      moved = true;

      // 创建回收项记录
      final recycleItem = RecycleItemModel.fromChapter(
        chapter: chapter,
        bookTitle: bookTitle,
        containerName: volumeName,
        recycleFilePath: recycleFilePath,
      );

      // 存入数据库
      await DriftStore.instance.saveRecycleItem(recycleItem);

      return true;
    } catch (e) {
      debugPrint('章节移入回收站失败: $e');
      // 记录没写成功时把文件搬回原位，避免回收站里出现看不到的孤儿文件
      if (moved && recycleFileFullPath != null) {
        try {
          final File recycled = File(recycleFileFullPath);
          if (await recycled.exists()) {
            await recycled.rename(chapterFilePath);
          }
        } catch (e2) {
          debugPrint('回收站回滚章节文件失败: $e2');
        }
      }
      return false;
    }
  }

  /// 撤销刚刚完成的「移入回收站」
  ///
  /// 删除流程是「先把正文搬进回收站、再删章节记录」，写库那一步失败时，
  /// 库里章节/设定项记录还在、正文却已经躺在回收站，用户打开只剩空白，
  /// 而且下一次保存会按原路径重新写出一份空正文。调用方据此补偿：把正文搬回
  /// 原路径，并删掉刚刚建出来的回收项记录。
  ///
  /// [itemUuid] 章节或设定项 UUID
  /// [itemType] 见 [RecycleItemType]
  /// [originalFilePath] 正文原本的完整路径
  /// 返回是否找到并撤销了回收项
  Future<bool> undoRecycle({
    required String itemUuid,
    required String itemType,
    required String originalFilePath,
  }) async {
    try {
      // 回收站条目规模有限，全量取回后在内存中按 UUID 与类型筛选，
      // 不依赖 itemUuid 建索引（该字段没有 @Index）
      final List<RecycleItemModel> candidates =
          (await DriftStore.instance.allRecycleItems())
              .where((r) => r.itemUuid == itemUuid && r.itemType == itemType)
              .toList();
      if (candidates.isEmpty) return false;
      candidates.sort((a, b) => b.deletedAt.compareTo(a.deletedAt));
      final RecycleItemModel record = candidates.first;

      final String recycleBinPath = await AppPaths.instance.getRecycleBinPath();
      final File recycled = File(
        '$recycleBinPath${Platform.pathSeparator}${record.recycleFilePath}',
      );
      if (!await recycled.exists()) {
        // 正文已不在回收站，删掉记录只会让正文更无处可寻，保留记录便于诊断
        debugPrint('撤销回收时正文不在回收站: ${record.recycleFilePath}');
        return false;
      }
      final File target = File(originalFilePath);
      // 原路径可能已被占用（删除后又新建了同名条目），占用时不覆盖，
      // 宁可留下一份可在回收站恢复的正文，也不要把别人的内容冲掉
      if (await target.exists()) {
        debugPrint('撤销回收时原路径已被占用，保留回收站正文: $originalFilePath');
        return false;
      }
      final Directory parent = target.parent;
      if (!await parent.exists()) {
        await parent.create(recursive: true);
      }
      await recycled.rename(originalFilePath);

      await DriftStore.instance.deleteRecycleItem(record.id);
      return true;
    } catch (e) {
      debugPrint('撤销回收项失败: $e');
      return false;
    }
  }

  /// 将设定项移入回收站
  ///
  /// [item] 要移入回收站的设定项
  /// [bookTitle] 所属书籍标题
  /// [groupName] 所属分组名称（空字符串表示未分组）
  /// [itemFilePath] 设定项文件的完整路径
  /// 返回是否成功移入回收站
  Future<bool> moveSettingItemToRecycleBin({
    required SettingItemModel item,
    required String bookTitle,
    required String groupName,
    required String itemFilePath,
  }) async {
    bool moved = false;
    String? rollbackFileFullPath;
    String? rollbackRecycleBinPath;
    String? rollbackRecycleFilePath;
    try {
      // 生成回收站中的文件相对路径（items/{uuid}.txt）
      final recycleFileUuid = const Uuid().v4();
      final recycleFilePath =
          'items${Platform.pathSeparator}$recycleFileUuid.txt';

      // 将设定项文件移动到回收站
      final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
      final recycleFileFullPath =
          '$recycleBinPath${Platform.pathSeparator}$recycleFilePath';

      // 确保回收站 items 子目录存在
      final itemsDir = Directory(
        '$recycleBinPath${Platform.pathSeparator}items',
      );
      if (!itemsDir.existsSync()) {
        await itemsDir.create(recursive: true);
      }

      // 移动文件到回收站
      final sourceFile = File(itemFilePath);
      if (!sourceFile.existsSync()) {
        // 正文文件已不存在：既不搬伴生文件，也不建回收项，
        // 否则会留下一条指向空文件的记录，恢复时必然失败
        debugPrint('设定项正文不存在，跳过回收项创建: $itemFilePath');
        return true;
      }
      await sourceFile.rename(recycleFileFullPath);
      moved = true;
      rollbackFileFullPath = recycleFileFullPath;

      // 伴生文件随正文一同移入回收站，恢复时才能与正文重新配对
      rollbackRecycleBinPath = recycleBinPath;
      rollbackRecycleFilePath = recycleFilePath;
      await _moveSettingCompanionFilesToRecycleBin(
        itemFilePath: itemFilePath,
        recycleBinPath: recycleBinPath,
        recycleFilePath: recycleFilePath,
      );

      // 创建回收项记录
      final recycleItem = RecycleItemModel.fromSettingItem(
        item: item,
        bookTitle: bookTitle,
        containerName: groupName,
        recycleFilePath: recycleFilePath,
      );

      // 存入数据库
      await DriftStore.instance.saveRecycleItem(recycleItem);

      return true;
    } catch (e) {
      debugPrint('设定项移入回收站失败: $e');
      // 记录没写成功时把正文与伴生文件搬回原位，避免留下回收站里看不到的孤儿数据
      if (moved && rollbackFileFullPath != null) {
        try {
          final File recycled = File(rollbackFileFullPath);
          if (await recycled.exists()) {
            await recycled.rename(itemFilePath);
          }
        } catch (e2) {
          debugPrint('回收站回滚设定项文件失败: $e2');
        }
      }
      if (rollbackRecycleBinPath != null && rollbackRecycleFilePath != null) {
        try {
          await _restoreSettingCompanionFiles(
            recycleBinPath: rollbackRecycleBinPath,
            recycleFilePath: rollbackRecycleFilePath,
            targetFilePath: itemFilePath,
          );
        } catch (e3) {
          debugPrint('回收站回滚设定项伴生文件失败: $e3');
        }
      }
      return false;
    }
  }

  /// 批量将章节移入回收站
  ///
  /// [chapters] 要移入回收站的章节列表
  /// [bookTitle] 所属书籍标题
  /// [bookFolderPath] 书籍文件夹根路径（用于定位 chapters 子目录）
  /// [volumeNameOf] 根据 volumeUuid 返回分卷名的函数
  /// 返回成功移入回收站的数量
  Future<int> moveChaptersToRecycleBinBatch({
    required List<ChapterModel> chapters,
    required String bookTitle,
    required String bookFolderPath,
    required String Function(String volumeUuid) volumeNameOf,
  }) async {
    if (chapters.isEmpty) return 0;

    // 记录已搬入回收站的正文位置，失败时逐项搬回
    final movedFiles =
        <({String sourceFilePath, String recycleFileFullPath})>[];
    try {
      final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
      // 确保 items 子目录存在（一次性创建）
      final itemsDir = Directory(
        '$recycleBinPath${Platform.pathSeparator}items',
      );
      if (!itemsDir.existsSync()) {
        await itemsDir.create(recursive: true);
      }

      final recycleItems = <RecycleItemModel>[];

      for (final chapter in chapters) {
        // 生成回收站中的文件相对路径（items/{uuid}.txt）
        final recycleFileUuid = const Uuid().v4();
        final recycleFilePath =
            'items${Platform.pathSeparator}$recycleFileUuid.txt';
        final recycleFileFullPath =
            '$recycleBinPath${Platform.pathSeparator}$recycleFilePath';

        // 移动章节文件到回收站
        final sourceFilePath =
            '$bookFolderPath${Platform.pathSeparator}chapters'
            '${Platform.pathSeparator}${relativePathToPlatform(chapter.filePath)}';
        final sourceFile = File(sourceFilePath);
        if (!sourceFile.existsSync()) {
          // 正文缺失时不再生成回收项，避免留下恢复必然失败的空壳记录；
          // 该章节仍按「已处理」计入返回数量，否则调用方会把整批删除当成失败
          debugPrint('章节正文不存在，跳过回收项创建: $sourceFilePath');
          continue;
        }
        await sourceFile.rename(recycleFileFullPath);
        movedFiles.add((
          sourceFilePath: sourceFilePath,
          recycleFileFullPath: recycleFileFullPath,
        ));

        // 创建回收项记录
        recycleItems.add(
          RecycleItemModel.fromChapter(
            chapter: chapter,
            bookTitle: bookTitle,
            containerName: volumeNameOf(chapter.volumeUuid),
            recycleFilePath: recycleFilePath,
          ),
        );
      }

      // 单事务批量写入所有回收项记录（正文全缺失时无可写入内容）
      if (recycleItems.isNotEmpty) {
        await DriftStore.instance.saveRecycleItems(recycleItems);
      }

      // 正文缺失的章节不产生回收项，但删除本身已完成，按处理总数返回，
      // 避免调用方用「返回数 < 总数」误判为整批失败而取消删除
      return chapters.length;
    } catch (e) {
      debugPrint('批量章节移入回收站失败: $e');
      // 批量写入失败时逐项搬回，避免整批正文变成回收站里看不到的孤儿文件
      for (final moved in movedFiles.reversed) {
        try {
          final File recycled = File(moved.recycleFileFullPath);
          if (await recycled.exists()) {
            await recycled.rename(moved.sourceFilePath);
          }
        } catch (e2) {
          debugPrint('回收站回滚章节文件失败: ${moved.sourceFilePath}，$e2');
        }
      }
      return 0;
    }
  }

  /// 批量将设定项移入回收站
  ///
  /// 相比循环调用 [moveSettingItemToRecycleBin]，本方法只开启一次数据库事务，
  /// 一次性写入所有回收项记录，显著减少事务开销
  ///
  /// [items] 要移入回收站的设定项列表
  /// [bookTitle] 所属书籍标题
  /// [bookFolderPath] 书籍文件夹根路径（用于定位 settings 子目录）
  /// [groupNameOf] 根据 groupUuid 返回分组名的函数
  /// 返回成功移入回收站的数量
  Future<int> moveSettingItemsToRecycleBinBatch({
    required List<SettingItemModel> items,
    required String bookTitle,
    required String bookFolderPath,
    required String Function(String groupUuid) groupNameOf,
  }) async {
    if (items.isEmpty) return 0;

    // 记录已搬入回收站的正文与伴生文件位置，失败时逐项搬回
    final movedItems =
        <
          ({
            String sourceFilePath,
            String recycleFileFullPath,
            String recycleFilePath,
          })
        >[];
    String? rollbackRecycleBinPath;
    try {
      final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
      // 确保 items 子目录存在（一次性创建）
      final itemsDir = Directory(
        '$recycleBinPath${Platform.pathSeparator}items',
      );
      if (!itemsDir.existsSync()) {
        await itemsDir.create(recursive: true);
      }

      final recycleItems = <RecycleItemModel>[];

      for (final item in items) {
        // 生成回收站中的文件相对路径（items/{uuid}.txt）
        final recycleFileUuid = const Uuid().v4();
        final recycleFilePath =
            'items${Platform.pathSeparator}$recycleFileUuid.txt';
        final recycleFileFullPath =
            '$recycleBinPath${Platform.pathSeparator}$recycleFilePath';

        // 移动设定项文件到回收站
        final sourceFilePath =
            '$bookFolderPath${Platform.pathSeparator}settings'
            '${Platform.pathSeparator}${relativePathToPlatform(item.filePath)}';
        final sourceFile = File(sourceFilePath);
        if (!sourceFile.existsSync()) {
          // 正文缺失时既不搬伴生文件也不建回收项，
          // 否则会留下指向空文件的回收项，恢复必然失败
          debugPrint('设定项正文不存在，跳过回收项创建: $sourceFilePath');
          continue;
        }
        await sourceFile.rename(recycleFileFullPath);

        // 伴生文件随正文一同移入回收站，恢复时才能与正文重新配对
        rollbackRecycleBinPath = recycleBinPath;
        movedItems.add((
          sourceFilePath: sourceFilePath,
          recycleFileFullPath: recycleFileFullPath,
          recycleFilePath: recycleFilePath,
        ));
        await _moveSettingCompanionFilesToRecycleBin(
          itemFilePath: sourceFilePath,
          recycleBinPath: recycleBinPath,
          recycleFilePath: recycleFilePath,
        );

        // 创建回收项记录
        recycleItems.add(
          RecycleItemModel.fromSettingItem(
            item: item,
            bookTitle: bookTitle,
            containerName: groupNameOf(item.groupUuid),
            recycleFilePath: recycleFilePath,
          ),
        );
      }

      // 单事务批量写入所有回收项记录（正文全缺失时无可写入内容）
      if (recycleItems.isNotEmpty) {
        await DriftStore.instance.saveRecycleItems(recycleItems);
      }

      // 正文缺失的设定项不产生回收项，但删除本身已完成，按处理总数返回，
      // 避免调用方用「返回数 < 总数」误判为整批失败而取消删除
      return items.length;
    } catch (e) {
      debugPrint('批量设定项移入回收站失败: $e');
      // 批量写入失败时逐项搬回正文与伴生文件，避免整批设定项变成孤儿数据
      for (final moved in movedItems.reversed) {
        try {
          final File recycled = File(moved.recycleFileFullPath);
          if (await recycled.exists()) {
            await recycled.rename(moved.sourceFilePath);
          }
        } catch (e2) {
          debugPrint('回收站回滚设定项文件失败: ${moved.sourceFilePath}，$e2');
        }
        final String? binPath = rollbackRecycleBinPath;
        if (binPath == null) continue;
        try {
          await _restoreSettingCompanionFiles(
            recycleBinPath: binPath,
            recycleFilePath: moved.recycleFilePath,
            targetFilePath: moved.sourceFilePath,
          );
        } catch (e3) {
          debugPrint('回收站回滚设定项伴生文件失败: ${moved.sourceFilePath}，$e3');
        }
      }
      return 0;
    }
  }

  // ================= 读取数据 =================

  /// 加载所有回收项（按删除时间降序）
  Future<List<RecycleItemModel>> loadAllItems() async {
    final items = await DriftStore.instance.allRecycleItems();
    items.sort((a, b) => b.deletedAt.compareTo(a.deletedAt));
    return items;
  }

  // ================= 恢复操作 =================

  /// 打开回收项对应的回收站文件
  ///
  /// 返回回收站根路径与文件句柄；文件不存在时返回 null。
  Future<({String recycleBinPath, File recycleFile})?> _openRecycleItemFile(
    RecycleItemModel item,
  ) async {
    final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
    final recycleFileFullPath =
        '$recycleBinPath${Platform.pathSeparator}${item.recycleFilePath}';
    final recycleFile = File(recycleFileFullPath);
    if (!recycleFile.existsSync()) {
      debugPrint('回收站文件不存在: $recycleFileFullPath');
      return null;
    }
    return (recycleBinPath: recycleBinPath, recycleFile: recycleFile);
  }

  /// 解析章节恢复的目标分卷与排序索引
  ///
  /// 原分卷已被删除时恢复到“未分卷”下，避免出现指向不存在分卷的幽灵记录。
  ({
    String targetVolumeUuid,
    String volumeName,
    int newOrderIndex,
    int newVolumeOrderIndex,
  })
  _resolveChapterRestorePlacement({
    required RecycleItemModel item,
    required List<ChapterModel> existingChapters,
    required List<VolumeModel> existingVolumes,
  }) {
    String targetVolumeUuid = '';
    String volumeName = '';
    if (item.containerUuid.isNotEmpty) {
      final volume = existingVolumes
          .where((v) => v.uuid == item.containerUuid)
          .firstOrNull;
      if (volume != null) {
        targetVolumeUuid = volume.uuid;
        volumeName = volume.name;
      }
    }
    final sameContainerChapters = existingChapters
        .where((c) => c.volumeUuid == targetVolumeUuid)
        .toList();
    return (
      targetVolumeUuid: targetVolumeUuid,
      volumeName: volumeName,
      newOrderIndex: existingChapters.length,
      newVolumeOrderIndex: sameContainerChapters.length,
    );
  }

  /// 恢复章节到指定书籍
  ///
  /// [item] 回收项记录
  /// [bookFolderPath] 目标书籍文件夹路径
  /// [existingChapters] 书籍现有的章节列表（用于计算排序索引和检测重名）
  /// [existingVolumes] 书籍现有的分卷列表（用于检测原分卷是否存在并查找分卷名）
  /// 返回恢复后的 ChapterModel，失败返回 null
  ///
  /// 若原分卷已被删除，章节会被恢复到"未分卷"下
  Future<ChapterModel?> restoreChapter({
    required RecycleItemModel item,
    required String bookFolderPath,
    required List<ChapterModel> existingChapters,
    required List<VolumeModel> existingVolumes,
  }) async {
    // 目标书籍目录不存在时不能继续：正文会被写到书库根目录下形成错位文件
    if (bookFolderPath.isEmpty || !Directory(bookFolderPath).existsSync()) {
      debugPrint('书籍文件夹不存在，取消恢复章节: $bookFolderPath');
      return null;
    }

    // 记录正文已搬离回收站的目标路径，写库失败时据此搬回原处
    String? movedToTargetPath;
    try {
      // 打开回收站中的回收文件
      final source = await _openRecycleItemFile(item);
      if (source == null) return null;
      final recycleFile = source.recycleFile;

      // 处理 UUID 冲突与重名后缀
      final naming = _resolveChapterRestoreNaming(
        item: item,
        existingChapters: existingChapters,
      );
      final String restoredUuid = naming.restoredUuid;
      final String finalTitle = naming.finalTitle;

      // 解析目标分卷与排序索引
      final placement = _resolveChapterRestorePlacement(
        item: item,
        existingChapters: existingChapters,
        existingVolumes: existingVolumes,
      );
      final String targetVolumeUuid = placement.targetVolumeUuid;
      final String volumeName = placement.volumeName;
      final int newOrderIndex = placement.newOrderIndex;
      final int newVolumeOrderIndex = placement.newVolumeOrderIndex;

      // 生成文件路径并确保目标目录存在
      final target = await _prepareChapterRestoreTarget(
        bookFolderPath: bookFolderPath,
        finalTitle: finalTitle,
        volumeName: volumeName,
      );
      final String newRelativePath = target.newRelativePath;
      final String targetFilePath = target.targetFilePath;
      await recycleFile.rename(targetFilePath);
      movedToTargetPath = targetFilePath;

      // 创建恢复后的 ChapterModel
      final restoredChapter =
          item.toChapterModel(
              uuid: restoredUuid,
              filePath: newRelativePath,
              orderIndex: newOrderIndex,
              volumeOrderIndex: newVolumeOrderIndex,
            )
            ..title = finalTitle
            ..volumeUuid = targetVolumeUuid;

      // 写入数据库：先存章节记录，再删回收项记录
      //
      // 章节写入与回收项删除是两次独立写库，顺序不能反：
      // 先删回收项时如果章节写库失败，正文已经从回收站搬出来，却没有任何记录指向它，
      // 变成书籍目录里的孤儿文件；先写章节则最坏只是回收项残留，正文不会丢。
      await DriftStore.instance.saveChapter(restoredChapter);
      await DriftStore.instance.deleteRecycleItem(item.id);

      return restoredChapter;
    } catch (e) {
      // 正文已搬出回收站但记录未落盘时，把文件搬回原位置，
      // 否则回收项会指向已失效的路径，正文变成书籍目录下的孤儿文件
      if (movedToTargetPath != null) {
        try {
          final movedFile = File(movedToTargetPath);
          if (await movedFile.exists()) {
            final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
            await movedFile.rename(
              '$recycleBinPath${Platform.pathSeparator}${item.recycleFilePath}',
            );
          }
        } catch (moveBackError) {
          debugPrint('恢复章节失败后搬回回收站失败: $moveBackError');
        }
      }
      debugPrint('恢复章节失败: $e');
      return null;
    }
  }

  /// 解析设定项恢复的目标分组与排序索引
  ///
  /// 原分组已被删除时恢复到“未分组”下，避免出现指向不存在分组的幽灵记录。
  ({
    String targetGroupUuid,
    String groupName,
    int newOrderIndex,
    int newGroupOrderIndex,
  })
  _resolveSettingRestorePlacement({
    required RecycleItemModel item,
    required List<SettingItemModel> existingItems,
    required List<SettingGroupModel> existingGroups,
  }) {
    String targetGroupUuid = '';
    String groupName = '';
    if (item.containerUuid.isNotEmpty) {
      final group = existingGroups
          .where((g) => g.uuid == item.containerUuid)
          .firstOrNull;
      if (group != null) {
        targetGroupUuid = group.uuid;
        groupName = group.name;
      }
    }
    final sameContainerItems = existingItems
        .where((i) => i.groupUuid == targetGroupUuid)
        .toList();
    return (
      targetGroupUuid: targetGroupUuid,
      groupName: groupName,
      newOrderIndex: existingItems.length,
      newGroupOrderIndex: sameContainerItems.length,
    );
  }

  /// 将回收站文件与伴生文件移动到设定项目标路径
  Future<void> _moveSettingItemFiles({
    required File recycleFile,
    required String recycleBinPath,
    required RecycleItemModel item,
    required String targetFilePath,
    List<({String from, String to})>? movedLog,
  }) async {
    final String recycleFileFullPath = recycleFile.path;
    await recycleFile.rename(targetFilePath);
    movedLog?.add((from: recycleFileFullPath, to: targetFilePath));
    // 伴生文件按恢复后的正文路径重新落位
    await _restoreSettingCompanionFiles(
      recycleBinPath: recycleBinPath,
      recycleFilePath: item.recycleFilePath,
      targetFilePath: targetFilePath,
      movedLog: movedLog,
    );
  }

  /// 构建恢复后的设定项并写入数据库（删除回收项记录 + 存入设定项记录）
  Future<SettingItemModel> _persistRestoredSettingItem({
    required RecycleItemModel item,
    required String restoredUuid,
    required String finalTitle,
    required String newRelativePath,
    required int newOrderIndex,
    required int newGroupOrderIndex,
    required String targetGroupUuid,
  }) async {
    final restoredItem =
        item.toSettingItemModel(
            uuid: restoredUuid,
            filePath: newRelativePath,
            orderIndex: newOrderIndex,
            groupOrderIndex: newGroupOrderIndex,
          )
          ..title = finalTitle
          ..groupUuid = targetGroupUuid;
    // 先写设定项、再删回收项：两次独立写库，顺序不能反。
    // 反序（先删回收项）最坏会让记录没写成而回收项已消失、正文成孤儿文件；
    // 正序最坏只残留一条回收项，用户可在回收站再次清理，按 uuid 覆盖不会重复。
    await DriftStore.instance.saveSettingItem(restoredItem);
    await DriftStore.instance.deleteRecycleItem(item.id);
    return restoredItem;
  }

  /// 恢复设定项到指定书籍
  ///
  /// [item] 回收项记录
  /// [bookFolderPath] 目标书籍文件夹路径
  /// [existingItems] 书籍现有的设定项列表（用于计算排序索引和检测重名）
  /// [existingGroups] 书籍现有的分组列表（用于检测原分组是否存在并查找分组名）
  /// 返回恢复后的 SettingItemModel，失败返回 null
  ///
  /// 若原分组已被删除，设定项会被恢复到"未分组"下
  Future<SettingItemModel?> restoreSettingItem({
    required RecycleItemModel item,
    required String bookFolderPath,
    required List<SettingItemModel> existingItems,
    required List<SettingGroupModel> existingGroups,
  }) async {
    // 目标书籍目录不存在时不能继续：正文会被写到书库根目录下形成错位文件
    if (bookFolderPath.isEmpty || !Directory(bookFolderPath).existsSync()) {
      debugPrint('书籍文件夹不存在，取消恢复设定项: $bookFolderPath');
      return null;
    }

    // 记录已从回收站搬出的文件，写库失败时按逆序搬回
    final movedFiles = <({String from, String to})>[];
    try {
      // 打开回收站中的回收文件
      final source = await _openRecycleItemFile(item);
      if (source == null) return null;
      final recycleBinPath = source.recycleBinPath;
      final recycleFile = source.recycleFile;

      // 处理 UUID 冲突与重名后缀
      final naming = _resolveSettingRestoreNaming(
        item: item,
        existingItems: existingItems,
      );
      final String restoredUuid = naming.restoredUuid;
      final String finalTitle = naming.finalTitle;

      // 解析目标分组与排序索引
      final placement = _resolveSettingRestorePlacement(
        item: item,
        existingItems: existingItems,
        existingGroups: existingGroups,
      );
      final String targetGroupUuid = placement.targetGroupUuid;
      final String groupName = placement.groupName;
      final int newOrderIndex = placement.newOrderIndex;
      final int newGroupOrderIndex = placement.newGroupOrderIndex;

      // 生成文件路径并确保目标目录存在
      final target = await _prepareSettingRestoreTarget(
        bookFolderPath: bookFolderPath,
        finalTitle: finalTitle,
        groupName: groupName,
      );
      final String newRelativePath = target.newRelativePath;
      final String targetFilePath = target.targetFilePath;
      // 移动正文与伴生文件到目标路径
      await _moveSettingItemFiles(
        recycleFile: recycleFile,
        recycleBinPath: recycleBinPath,
        item: item,
        targetFilePath: targetFilePath,
        movedLog: movedFiles,
      );

      try {
        // 构建恢复后的设定项并写入数据库
        return await _persistRestoredSettingItem(
          item: item,
          restoredUuid: restoredUuid,
          finalTitle: finalTitle,
          newRelativePath: newRelativePath,
          newOrderIndex: newOrderIndex,
          newGroupOrderIndex: newGroupOrderIndex,
          targetGroupUuid: targetGroupUuid,
        );
      } catch (persistError) {
        // 记录未落盘却保留已移动文件，会同时产生孤儿正文与失效回收项
        await _rollbackMovedFiles(movedFiles);
        rethrow;
      }
    } catch (e) {
      // 正文或伴生文件已搬出回收站、但后续步骤失败时同样要搬回原处。
      // 内层写库失败分支已经回滚过一次，这里重复调用是安全的：
      // 目标文件已被搬走时回滚会因源文件不存在直接跳过
      await _rollbackMovedFiles(movedFiles);
      debugPrint('恢复设定项失败: $e');
      return null;
    }
  }

  /// 计算章节恢复的目标相对路径与绝对路径，并确保目标目录存在
  Future<({String newRelativePath, String targetFilePath})>
  _prepareChapterRestoreTarget({
    required String bookFolderPath,
    required String finalTitle,
    required String volumeName,
  }) async {
    final String rawTitle = _sanitizeFileName(finalTitle);
    final String sanitizedTitle = rawTitle.isEmpty ? '未命名章节' : rawTitle;
    final String sanitizedVolume = _sanitizeFileName(volumeName);

    final String targetDirPath = volumeName.isNotEmpty
        ? '$bookFolderPath${Platform.pathSeparator}chapters${Platform.pathSeparator}$sanitizedVolume'
        : '$bookFolderPath${Platform.pathSeparator}chapters';
    final targetDir = Directory(targetDirPath);
    if (!targetDir.existsSync()) {
      await targetDir.create(recursive: true);
    }

    // 目标目录里已有同名文件时追加后缀：rename 在目标存在时会直接覆盖，
    // 可能把残留正文（例如章节记录已丢失的孤儿文件）静默替换掉
    final String uniqueFileName = _resolveUniqueFileNameSync(
      targetDirPath,
      '$sanitizedTitle.txt',
    );
    final String newRelativePath = volumeName.isNotEmpty
        ? joinRelativePath([sanitizedVolume, uniqueFileName])
        : uniqueFileName;

    final targetFilePath =
        '$bookFolderPath${Platform.pathSeparator}chapters'
        '${Platform.pathSeparator}${relativePathToPlatform(newRelativePath)}';
    return (newRelativePath: newRelativePath, targetFilePath: targetFilePath);
  }

  /// 解析章节恢复时使用的 UUID 与唯一标题（处理 UUID 冲突与重名后缀）
  ({String restoredUuid, String finalTitle}) _resolveChapterRestoreNaming({
    required RecycleItemModel item,
    required List<ChapterModel> existingChapters,
  }) {
    final bool uuidOccupied = existingChapters.any(
      (c) => c.uuid == item.itemUuid,
    );
    final String restoredUuid = uuidOccupied
        ? const Uuid().v4()
        : item.itemUuid;

    String finalTitle = item.title;
    int suffix = 1;
    while (existingChapters.any((c) => c.title == finalTitle)) {
      finalTitle = '${item.title} ($suffix)';
      suffix++;
    }
    return (restoredUuid: restoredUuid, finalTitle: finalTitle);
  }

  /// 恢复单个章节：移动回收文件、计算重名/顺序并生成章节模型
  ///
  /// 文件缺失或恢复异常时返回 null，由调用方统计失败数量。
  Future<ChapterModel?> _tryRestoreChapter({
    required String recycleBinPath,
    required RecycleItemModel item,
    required String bookFolderPath,
    required List<ChapterModel> existingChapters,
    required List<VolumeModel> existingVolumes,
    List<({String from, String to})>? movedLog,
  }) async {
    // 书籍目录缺失时恢复会把正文写到书库根目录，必须跳过
    if (bookFolderPath.isEmpty || !Directory(bookFolderPath).existsSync()) {
      debugPrint('书籍文件夹不存在，跳过章节恢复: $bookFolderPath');
      return null;
    }
    try {
      // 从回收站读取文件
      final recycleFileFullPath =
          '$recycleBinPath${Platform.pathSeparator}${item.recycleFilePath}';
      final recycleFile = File(recycleFileFullPath);
      if (!recycleFile.existsSync()) {
        return null;
      }

      // 原 UUID 已被同书章节占用时说明它已通过其他途径重新存在，
      // 恢复副本改用新 UUID，避免写入时与现有章节冲突
      final bool uuidOccupied = existingChapters.any(
        (c) => c.uuid == item.itemUuid,
      );
      final String restoredUuid = uuidOccupied
          ? const Uuid().v4()
          : item.itemUuid;

      // 检测重名，必要时添加后缀
      String finalTitle = item.title;
      int suffix = 1;
      while (existingChapters.any((c) => c.title == finalTitle)) {
        finalTitle = '${item.title} ($suffix)';
        suffix++;
      }

      // 检测原分卷是否还存在
      String targetVolumeUuid = '';
      String volumeName = '';
      if (item.containerUuid.isNotEmpty) {
        final volume = existingVolumes
            .where((v) => v.uuid == item.containerUuid)
            .firstOrNull;
        if (volume != null) {
          targetVolumeUuid = volume.uuid;
          volumeName = volume.name;
        }
      }

      // 计算排序索引
      final sameContainerChapters = existingChapters
          .where((c) => c.volumeUuid == targetVolumeUuid)
          .toList();
      final newVolumeOrderIndex = sameContainerChapters.length;
      final newOrderIndex = existingChapters.length;

      // 生成文件路径并确保目标目录存在
      final target = await _prepareChapterRestoreTarget(
        bookFolderPath: bookFolderPath,
        finalTitle: finalTitle,
        volumeName: volumeName,
      );
      final String newRelativePath = target.newRelativePath;
      final String targetFilePath = target.targetFilePath;
      final String sourcePath = recycleFile.path;
      await recycleFile.rename(targetFilePath);
      // 移动后立即校验，避免把"文件没落位"当成恢复成功写进数据库
      if (!File(targetFilePath).existsSync()) {
        throw StateError('章节正文移动后目标文件不存在: $targetFilePath');
      }
      movedLog?.add((from: sourcePath, to: targetFilePath));

      // 创建恢复后的 ChapterModel
      final restoredChapter =
          item.toChapterModel(
              uuid: restoredUuid,
              filePath: newRelativePath,
              orderIndex: newOrderIndex,
              volumeOrderIndex: newVolumeOrderIndex,
            )
            ..title = finalTitle
            ..volumeUuid = targetVolumeUuid;

      return restoredChapter;
    } catch (e) {
      debugPrint('批量恢复章节失败: $e');
      return null;
    }
  }

  /// 批量恢复章节
  ///
  /// [items] 要恢复的回收项列表
  /// [bookFolderPathOf] 根据 bookUuid 返回书籍文件夹根路径
  /// [existingChaptersOf] 根据 bookUuid 返回该书现有章节列表
  /// [existingVolumesOf] 根据 bookUuid 返回该书现有分卷列表
  /// 返回 (成功数量, 失败数量, 成功恢复的回收项 UUID 列表)
  ///
  /// [restoredUuids] 供调用方精确移除已恢复的回收项，避免部分失败时
  /// 把失败项也从界面列表中移除，出现"显示已恢复、重启后又回来"的错乱
  Future<({int success, int fail, List<String> restoredUuids})>
  restoreChaptersBatch({
    required List<RecycleItemModel> items,
    required String Function(String bookUuid) bookFolderPathOf,
    required List<ChapterModel> Function(String bookUuid) existingChaptersOf,
    required List<VolumeModel> Function(String bookUuid) existingVolumesOf,
  }) async {
    if (items.isEmpty) {
      return (success: 0, fail: 0, restoredUuids: const <String>[]);
    }

    final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
    final restoredChapters = <ChapterModel>[];
    final itemIdsToDelete = <int>[];
    final restoredUuids = <String>[];
    // 所有已从回收站搬出的文件，事务失败时按逆序搬回
    final movedFiles = <({String from, String to})>[];
    int successCount = 0;
    int failCount = 0;

    // 按书籍分组，便于动态维护每本书的章节列表（重名检测需要）
    final itemsByBook = <String, List<RecycleItemModel>>{};
    for (final item in items) {
      itemsByBook.putIfAbsent(item.bookUuid, () => []).add(item);
    }

    for (final entry in itemsByBook.entries) {
      final bookUuid = entry.key;
      final bookItems = entry.value;
      final bookFolderPath = bookFolderPathOf(bookUuid);
      // 复制一份现有章节列表，后续恢复的章节会追加进去用于重名检测
      final existingChapters = List<ChapterModel>.from(
        existingChaptersOf(bookUuid),
      );
      final existingVolumes = existingVolumesOf(bookUuid);

      for (final item in bookItems) {
        final restored = await _tryRestoreChapter(
          recycleBinPath: recycleBinPath,
          item: item,
          bookFolderPath: bookFolderPath,
          existingChapters: existingChapters,
          existingVolumes: existingVolumes,
          movedLog: movedFiles,
        );
        if (restored == null) {
          failCount++;
          continue;
        }
        restoredChapters.add(restored);
        itemIdsToDelete.add(item.id);
        restoredUuids.add(item.uuid);
        existingChapters.add(restored);
        successCount++;
      }
    }

    // 分两步写入：先存恢复的章节记录，再删回收项记录
    //
    // 章节写入与回收项删除是两次独立写库，顺序不能反：
    // 先删回收项再写章节时，写库失败会让正文已搬出回收站的章节没有任何记录指向，
    // 成为书籍目录里的孤儿文件；先写章节则最坏只是回收项残留。
    if (restoredChapters.isNotEmpty) {
      try {
        await DriftStore.instance.saveChapters(restoredChapters);
      } catch (e) {
        // 章节记录没写成，数据库仍是回收站状态，文件必须搬回，
        // 否则用户看到章节仍在回收站、点开却读不到正文
        await _rollbackMovedFiles(movedFiles);
        debugPrint('批量恢复章节写入失败，已回滚文件移动: $e');
        return (
          success: 0,
          fail: items.length,
          restoredUuids: const <String>[],
        );
      }
    }

    if (itemIdsToDelete.isNotEmpty) {
      try {
        await DriftStore.instance.deleteRecycleItems(itemIdsToDelete);
      } catch (e) {
        // 章节记录与正文都已就位，只是回收项没删掉：不回滚文件，
        // 否则已恢复的章节会指向被搬走的空路径；残留条目再删一次即可
        debugPrint('批量恢复章节后清理回收项失败: $e');
      }
    }

    return (success: successCount, fail: failCount, restoredUuids: restoredUuids);
  }

  /// 解析设定项恢复时使用的 UUID 与唯一标题（处理 UUID 冲突与重名后缀）
  ({String restoredUuid, String finalTitle}) _resolveSettingRestoreNaming({
    required RecycleItemModel item,
    required List<SettingItemModel> existingItems,
  }) {
    final bool uuidOccupied = existingItems.any((i) => i.uuid == item.itemUuid);
    final String restoredUuid = uuidOccupied
        ? const Uuid().v4()
        : item.itemUuid;

    String finalTitle = item.title;
    int suffix = 1;
    while (existingItems.any((i) => i.title == finalTitle)) {
      finalTitle = '${item.title} ($suffix)';
      suffix++;
    }
    return (restoredUuid: restoredUuid, finalTitle: finalTitle);
  }

  /// 恢复单个设定项：移动回收文件与伴生文件并生成设定项模型
  ///
  /// 文件缺失或恢复异常时返回 null，由调用方统计失败数量。
  Future<SettingItemModel?> _tryRestoreSettingItem({
    required String recycleBinPath,
    required RecycleItemModel item,
    required String bookFolderPath,
    required List<SettingItemModel> existingItems,
    required List<SettingGroupModel> existingGroups,
    List<({String from, String to})>? movedLog,
  }) async {
    // 目标书籍目录不存在时不能继续：会把正文写到书库根目录下，形成错位文件
    if (bookFolderPath.isEmpty || !Directory(bookFolderPath).existsSync()) {
      debugPrint('书籍文件夹不存在，跳过设定项恢复: $bookFolderPath');
      return null;
    }

    try {
      // 从回收站读取文件
      final recycleFileFullPath =
          '$recycleBinPath${Platform.pathSeparator}${item.recycleFilePath}';
      final recycleFile = File(recycleFileFullPath);
      if (!recycleFile.existsSync()) {
        return null;
      }

      // 原 UUID 已被同书设定项占用时说明它已通过其他途径重新存在，
      // 恢复副本改用新 UUID，避免写入时与现有设定项冲突
      final bool uuidOccupied = existingItems.any(
        (i) => i.uuid == item.itemUuid,
      );
      final String restoredUuid = uuidOccupied
          ? const Uuid().v4()
          : item.itemUuid;

      // 检测重名，必要时添加后缀
      String finalTitle = item.title;
      int suffix = 1;
      while (existingItems.any((i) => i.title == finalTitle)) {
        finalTitle = '${item.title} ($suffix)';
        suffix++;
      }

      // 检测原分组是否还存在
      String targetGroupUuid = '';
      String groupName = '';
      if (item.containerUuid.isNotEmpty) {
        final group = existingGroups
            .where((g) => g.uuid == item.containerUuid)
            .firstOrNull;
        if (group != null) {
          targetGroupUuid = group.uuid;
          groupName = group.name;
        }
      }

      // 计算排序索引
      final sameContainerItems = existingItems
          .where((i) => i.groupUuid == targetGroupUuid)
          .toList();
      final newGroupOrderIndex = sameContainerItems.length;
      final newOrderIndex = existingItems.length;

      // 生成文件路径并确保目标目录存在
      final target = await _prepareSettingRestoreTarget(
        bookFolderPath: bookFolderPath,
        finalTitle: finalTitle,
        groupName: groupName,
      );
      final String newRelativePath = target.newRelativePath;
      final String targetFilePath = target.targetFilePath;

      // 移动正文与伴生文件，并记录移动明细用于失败回滚
      final itemMoves = <({String from, String to})>[];
      try {
        await _moveSettingItemFiles(
          recycleFile: recycleFile,
          recycleBinPath: recycleBinPath,
          item: item,
          targetFilePath: targetFilePath,
          movedLog: itemMoves,
        );
      } catch (e) {
        await _rollbackMovedFiles(itemMoves);
        debugPrint('批量恢复设定项文件移动失败: $e');
        return null;
      }

      // 创建恢复后的 SettingItemModel
      final restoredItem =
          item.toSettingItemModel(
              uuid: restoredUuid,
              filePath: newRelativePath,
              orderIndex: newOrderIndex,
              groupOrderIndex: newGroupOrderIndex,
            )
            ..title = finalTitle
            ..groupUuid = targetGroupUuid;

      // 文件已全部落位，交由调用方在事务提交失败时统一回滚
      movedLog?.addAll(itemMoves);
      return restoredItem;
    } catch (e) {
      debugPrint('批量恢复设定项失败: $e');
      return null;
    }
  }

  /// 计算设定项恢复的目标相对路径与绝对路径，并确保目标目录存在
  Future<({String newRelativePath, String targetFilePath})>
  _prepareSettingRestoreTarget({
    required String bookFolderPath,
    required String finalTitle,
    required String groupName,
  }) async {
    final String rawTitle = _sanitizeFileName(finalTitle);
    final String sanitizedTitle = rawTitle.isEmpty ? '未命名设定' : rawTitle;
    final String sanitizedGroup = _sanitizeFileName(groupName);

    final String targetDirPath = groupName.isNotEmpty
        ? '$bookFolderPath${Platform.pathSeparator}settings${Platform.pathSeparator}$sanitizedGroup'
        : '$bookFolderPath${Platform.pathSeparator}settings';
    final targetDir = Directory(targetDirPath);
    if (!targetDir.existsSync()) {
      await targetDir.create(recursive: true);
    }

    // 目标目录已有同名文件时追加后缀，避免 rename 覆盖已有正文
    final String uniqueFileName = _resolveUniqueFileNameSync(
      targetDirPath,
      '$sanitizedTitle${GlobalConstants.settingFileExtension}',
    );
    final String newRelativePath = groupName.isNotEmpty
        ? joinRelativePath([sanitizedGroup, uniqueFileName])
        : uniqueFileName;

    final targetFilePath =
        '$bookFolderPath${Platform.pathSeparator}settings'
        '${Platform.pathSeparator}${relativePathToPlatform(newRelativePath)}';
    return (newRelativePath: newRelativePath, targetFilePath: targetFilePath);
  }

  /// 批量恢复设定项
  ///
  /// [items] 要恢复的回收项列表
  /// [bookFolderPathOf] 根据 bookUuid 返回书籍文件夹根路径
  /// [existingItemsOf] 根据 bookUuid 返回该书现有设定项列表
  /// [existingGroupsOf] 根据 bookUuid 返回该书现有分组列表
  /// 返回 (成功数量, 失败数量, 成功恢复的回收项 UUID 列表)
  ///
  /// [restoredUuids] 供调用方精确移除已恢复的回收项，避免部分失败时
  /// 把失败项也从界面列表中移除，出现"显示已恢复、重启后又回来"的错乱
  Future<({int success, int fail, List<String> restoredUuids})>
  restoreSettingItemsBatch({
    required List<RecycleItemModel> items,
    required String Function(String bookUuid) bookFolderPathOf,
    required List<SettingItemModel> Function(String bookUuid) existingItemsOf,
    required List<SettingGroupModel> Function(String bookUuid) existingGroupsOf,
  }) async {
    if (items.isEmpty) {
      return (success: 0, fail: 0, restoredUuids: const <String>[]);
    }

    final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
    final restoredItems = <SettingItemModel>[];
    final itemIdsToDelete = <int>[];
    final restoredUuids = <String>[];
    // 所有已从回收站搬出的文件（含伴生文件），事务失败时按逆序搬回
    final movedFiles = <({String from, String to})>[];
    int successCount = 0;
    int failCount = 0;

    // 按书籍分组，便于动态维护每本书的设定项列表（重名检测需要）
    final itemsByBook = <String, List<RecycleItemModel>>{};
    for (final item in items) {
      itemsByBook.putIfAbsent(item.bookUuid, () => []).add(item);
    }

    for (final entry in itemsByBook.entries) {
      final bookUuid = entry.key;
      final bookItems = entry.value;
      final bookFolderPath = bookFolderPathOf(bookUuid);
      // 复制一份现有设定项列表，后续恢复的设定项会追加进去用于重名检测
      final existingItems = List<SettingItemModel>.from(
        existingItemsOf(bookUuid),
      );
      final existingGroups = existingGroupsOf(bookUuid);

      for (final item in bookItems) {
        final restored = await _tryRestoreSettingItem(
          recycleBinPath: recycleBinPath,
          item: item,
          bookFolderPath: bookFolderPath,
          existingItems: existingItems,
          existingGroups: existingGroups,
          movedLog: movedFiles,
        );
        if (restored == null) {
          failCount++;
          continue;
        }
        restoredItems.add(restored);
        itemIdsToDelete.add(item.id);
        restoredUuids.add(item.uuid);
        existingItems.add(restored);
        successCount++;
      }
    }

    // 先写设定项，再删回收项：两次独立写库，先保证正文落库再删回收记录。
    if (restoredItems.isNotEmpty || itemIdsToDelete.isNotEmpty) {
      try {
        if (restoredItems.isNotEmpty) {
          await DriftStore.instance.saveSettingItems(restoredItems);
        }
      } catch (e) {
        // 设定项没写成，数据库仍是回收站状态，文件必须搬回保持两边一致
        await _rollbackMovedFiles(movedFiles);
        debugPrint('批量恢复设定项写入失败，已回滚文件移动: $e');
        return (
          success: 0,
          fail: items.length,
          restoredUuids: const <String>[],
        );
      }
      try {
        if (itemIdsToDelete.isNotEmpty) {
          await DriftStore.instance.deleteRecycleItems(itemIdsToDelete);
        }
      } catch (e) {
        // 设定项已恢复可见；回收项残留只是一条可再次清理的记录，
        // 不回滚文件（回滚会让正文与记录都指向空），再次恢复会按 uuid 覆盖
        debugPrint('批量恢复设定项后清理回收项失败，回收项将残留: $e');
      }
    }

    return (success: successCount, fail: failCount, restoredUuids: restoredUuids);
  }

  // ================= 彻底删除 =================

  /// 彻底删除单个回收项
  ///
  /// [item] 要彻底删除的回收项
  /// 返回是否彻底删除成功（回收文件与数据库记录都已清理）
  Future<bool> deleteItemPermanently(RecycleItemModel item) async {
    try {
      // 删除回收站中的文件
      final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
      final recycleFileFullPath =
          '$recycleBinPath${Platform.pathSeparator}${item.recycleFilePath}';
      final file = File(recycleFileFullPath);
      if (file.existsSync()) {
        await file.delete();
      }

      // 设定项的伴生文件随正文一同彻底删除
      if (item.isSetting) {
        await _deleteSettingCompanionFiles(
          recycleBinPath,
          item.recycleFilePath,
        );
      }

      // 删除数据库记录
      await DriftStore.instance.deleteRecycleItem(item.id);
      return true;
    } catch (e) {
      debugPrint('彻底删除回收项失败: $e');
      return false;
    }
  }

  /// 批量彻底删除回收项
  ///
  /// [items] 要彻底删除的回收项列表
  /// 返回成功删除的回收项 UUID 列表
  ///
  /// 单个回收项的文件删除失败不影响其余项，失败项保留数据库记录，
  /// 调用方据返回值只移除真正删除成功的条目，避免界面与磁盘状态不一致
  Future<List<String>> deleteItemsPermanentlyBatch(
    List<RecycleItemModel> items,
  ) async {
    if (items.isEmpty) return const <String>[];

    final String recycleBinPath;
    try {
      recycleBinPath = await AppPaths.instance.getRecycleBinPath();
    } catch (e) {
      debugPrint('批量彻底删除回收项失败: $e');
      return const <String>[];
    }

    final deletedUuids = <String>[];
    final idsToDelete = <int>[];

    for (final item in items) {
      try {
        final recycleFileFullPath =
            '$recycleBinPath${Platform.pathSeparator}${item.recycleFilePath}';
        final file = File(recycleFileFullPath);
        if (file.existsSync()) {
          await file.delete();
        }

        // 设定项的伴生文件随正文一同彻底删除
        if (item.isSetting) {
          await _deleteSettingCompanionFiles(
            recycleBinPath,
            item.recycleFilePath,
          );
        }
        idsToDelete.add(item.id);
        deletedUuids.add(item.uuid);
      } catch (e) {
        debugPrint('彻底删除回收项失败: ${item.uuid}，$e');
      }
    }

    if (idsToDelete.isEmpty) return const <String>[];

    // 批量删除数据库记录
    try {
      await DriftStore.instance.deleteRecycleItems(idsToDelete);
    } catch (e) {
      debugPrint('批量彻底删除回收项记录失败: $e');
      return const <String>[];
    }

    return deletedUuids;
  }

  // ================= 清空回收站 =================

  /// 清空所有回收项
  ///
  /// 返回是否清空成功；失败时数据库记录仍在，调用方不应清空界面列表
  ///
  /// 逐个删除而不是整目录递归删除：`Directory.delete(recursive: true)`
  /// 中途失败会留下「部分正文已删、数据库记录全在」的空壳回收站，
  /// 用户既恢复不了也删不掉，也无从判断哪些内容真的丢了。
  /// 逐项删除时正文删不掉就保留对应记录，用户可以重试。
  Future<bool> emptyItems() async {
    try {
      final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
      final itemsDir = Directory(
        '$recycleBinPath${Platform.pathSeparator}items',
      );

      final List<RecycleItemModel> items = await loadAllItems();
      if (items.isEmpty) {
        // 没有记录却仍有文件，说明是历史遗留的孤儿文件，整目录清理即可
        if (itemsDir.existsSync()) {
          await itemsDir.delete(recursive: true);
        }
        return true;
      }

      final List<String> deletedUuids =
          await deleteItemsPermanentlyBatch(items);

      // 正文与记录都清干净后才回收空目录，有残留文件就保留目录
      try {
        if (itemsDir.existsSync() && await itemsDir.list().isEmpty) {
          await itemsDir.delete(recursive: true);
        }
      } catch (e) {
        debugPrint('回收站空目录清理失败: $e');
      }

      if (deletedUuids.length == items.length) return true;

      debugPrint(
        '清空回收项未完成，成功 ${deletedUuids.length}/${items.length} 项',
      );
      return false;
    } catch (e) {
      debugPrint('清空回收项失败: $e');
      return false;
    }
  }

  // ================= 辅助方法 =================

  /// 回收站中正文文件的扩展名
  static const String _recycleFileExtension = '.txt';

  /// 由回收站正文路径派生伴生文件的回收站相对路径
  ///
  /// 正文保存为 items/{uuid}.txt，伴生文件与其同目录，
  /// 文件名沿用相同的 uuid 并保留各自的伴生后缀，避免同名覆盖
  String _recycleCompanionPath(String recycleFilePath, String suffix) {
    final String base = recycleFilePath.endsWith(_recycleFileExtension)
        ? recycleFilePath.substring(
            0,
            recycleFilePath.length - _recycleFileExtension.length,
          )
        : recycleFilePath;
    return '$base$suffix';
  }

  /// 将设定项的伴生文件移入回收站
  ///
  /// 伴生文件与正文同目录同名，正文移入回收站后若继续留在原处，
  /// 恢复时会与正文脱节，因此需要一同移动
  Future<void> _moveSettingCompanionFilesToRecycleBin({
    required String itemFilePath,
    required String recycleBinPath,
    required String recycleFilePath,
  }) async {
    for (final String suffix
        in BookFolderService.settingCompanionFileSuffixes) {
      final String? sourcePath = BookFolderService.companionFilePath(
        itemFilePath,
        suffix,
      );
      if (sourcePath == null) continue;

      final File sourceFile = File(sourcePath);
      if (!sourceFile.existsSync()) continue;

      final String targetPath =
          '$recycleBinPath${Platform.pathSeparator}${_recycleCompanionPath(recycleFilePath, suffix)}';
      // 单个伴生文件移动失败不影响正文已完成的回收
      try {
        await sourceFile.rename(targetPath);
      } catch (e) {
        debugPrint('设定项伴生文件移入回收站失败: $sourcePath，$e');
      }
    }
  }

  /// 将设定项的伴生文件从回收站恢复到正文所在位置
  ///
  /// 恢复后的正文路径可能与删除前不同（分组变化或重名后缀），
  /// 伴生文件需按新路径重新派生，才能继续与正文同名
  Future<void> _restoreSettingCompanionFiles({
    required String recycleBinPath,
    required String recycleFilePath,
    required String targetFilePath,
    List<({String from, String to})>? movedLog,
  }) async {
    for (final String suffix
        in BookFolderService.settingCompanionFileSuffixes) {
      final File sourceFile = File(
        '$recycleBinPath${Platform.pathSeparator}${_recycleCompanionPath(recycleFilePath, suffix)}',
      );
      if (!sourceFile.existsSync()) continue;

      final String? targetPath = BookFolderService.companionFilePath(
        targetFilePath,
        suffix,
      );
      if (targetPath == null) continue;

      final File targetFile = File(targetPath);
      // 目标位置已有同名伴生文件时不能先删了事：删掉之后若改名失败，
      // 原有内容就再也找不回来了。先把目标改名成备份，搬移成功后再清掉备份，
      // 搬移失败则把备份改回原位，两个版本都不会凭空消失
      // 单个伴生文件恢复失败不影响正文已完成的恢复
      File? backupFile;
      try {
        if (targetFile.existsSync()) {
          backupFile = File(
            '$targetPath${DateTime.now().microsecondsSinceEpoch}.restore.bak',
          );
          await targetFile.rename(backupFile.path);
        }
        final String sourcePath = sourceFile.path;
        await sourceFile.rename(targetPath);
        movedLog?.add((from: sourcePath, to: targetPath));
        if (backupFile != null && backupFile.existsSync()) {
          try {
            await backupFile.delete();
          } catch (e) {
            debugPrint('清理设定项伴生文件备份失败: ${backupFile.path}，$e');
          }
        }
      } catch (e) {
        if (backupFile != null && backupFile.existsSync()) {
          try {
            await backupFile.rename(targetPath);
          } catch (rollbackError) {
            debugPrint(
              '设定项伴生文件备份回滚失败: ${backupFile.path}，$rollbackError',
            );
          }
        }
        debugPrint('设定项伴生文件恢复失败: $targetPath，$e');
      }
    }
  }

  /// 彻底删除设定项在回收站中的伴生文件
  Future<void> _deleteSettingCompanionFiles(
    String recycleBinPath,
    String recycleFilePath,
  ) async {
    for (final String suffix
        in BookFolderService.settingCompanionFileSuffixes) {
      final File file = File(
        '$recycleBinPath${Platform.pathSeparator}${_recycleCompanionPath(recycleFilePath, suffix)}',
      );
      // 单个伴生文件删除失败不影响回收项的其余清理
      try {
        if (file.existsSync()) {
          await file.delete();
        }
      } catch (e) {
        debugPrint('设定项伴生文件彻底删除失败: ${file.path}，$e');
      }
    }
  }

  /// 在同一目录下解析不冲突的文件名
  ///
  /// 目标目录里已有同名文件时追加 “(n)” 后缀，避免 rename 静默覆盖已有正文
  String _resolveUniqueFileNameSync(String dirPath, String baseName) {
    final int dotIndex = baseName.lastIndexOf('.');
    final String stem = dotIndex > 0 ? baseName.substring(0, dotIndex) : baseName;
    final String extension = dotIndex > 0 ? baseName.substring(dotIndex) : '';

    String candidate = baseName;
    int suffix = 1;
    while (File('$dirPath${Platform.pathSeparator}$candidate').existsSync()) {
      candidate = '$stem ($suffix)$extension';
      suffix++;
    }
    return candidate;
  }

  /// 事务失败时按逆序把已移动的文件搬回原路径（尽力而为）
  ///
  /// 恢复流程都是“先移文件、后写记录”，记录未落盘却保留已移动的文件，
  /// 会同时产生孤儿正文和指向失效路径的回收项
  Future<void> _rollbackMovedFiles(List<({String from, String to})> moves) async {
    for (final move in moves.reversed) {
      try {
        final movedFile = File(move.to);
        if (await movedFile.exists()) {
          await movedFile.rename(move.from);
        }
      } catch (e) {
        debugPrint('回滚已移动文件失败: ${move.to} -> ${move.from}，$e');
      }
    }
  }

  /// 文件名安全化处理
  ///
  /// 移除文件名中不允许的字符，避免文件创建失败
  String _sanitizeFileName(String fileName) {
    // 替换 Windows 文件系统不允许的字符
    return fileName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
  }
}
