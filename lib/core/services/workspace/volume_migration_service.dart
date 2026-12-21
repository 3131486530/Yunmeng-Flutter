// 分卷数据迁移服务
//
// 将文件系统中的分卷目录迁移为数据库记录，
// 仅在数据库中无分卷记录时执行（首次迁移）。
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';
import 'package:yunmeng/core/models/book.dart';
import 'package:yunmeng/core/models/chapter.dart';
import 'package:yunmeng/core/models/volume.dart';
import 'package:yunmeng/core/utils/relative_path_utils.dart';
import 'book_folder_service.dart';
import 'package:yunmeng/core/data/drift_store.dart';

/// 分卷数据迁移服务
class VolumeMigrationService {
  VolumeMigrationService(this._folder);


  final BookFolderService _folder;

  /// 从文件系统迁移分卷数据到数据库
  ///
  /// 仅在 [volumes] 为空时执行（首次迁移）。
  /// 返回是否执行了迁移；执行后调用方需重新加载分卷与章节数据。
  Future<bool> runIfNeeded({
    required BookModel book,
    required List<VolumeModel> volumes,
    required List<ChapterModel> chapters,
  }) async {
    // 如果数据库中已有分卷记录，跳过迁移
    if (volumes.isNotEmpty) return false;

    // 扫描文件系统中的分卷目录
    final chaptersDir = Directory('${_folder.bookFolderPath(book)}${Platform.pathSeparator}chapters');
    if (!chaptersDir.existsSync()) return false;

    final dirNames = <String>[];
    for (final entity in chaptersDir.listSync()) {
      if (entity is Directory) {
        dirNames.add(entity.uri.pathSegments.where((s) => s.isNotEmpty).last);
      }
    }

    if (dirNames.isEmpty) return false;

    // 分卷顺序不能直接沿用目录枚举顺序：文件系统返回的目录项顺序与创建顺序
    // 无关且各设备不同，直接当作 orderIndex 会让首次迁移后的分卷顺序随机。
    // 这里以章节列表（已按 orderIndex 排序）中首次出现的先后为准，
    // 目录内没有章节记录的分卷排在最后，并按名称排序保证结果稳定。
    final List<String> orderedDirNames = _orderVolumeNames(dirNames, chapters);

    // 为每个分卷目录创建数据库记录
    final newVolumes = <VolumeModel>[];
    final volumeNameToUuid = <String, String>{};
    for (int i = 0; i < orderedDirNames.length; i++) {
      final volumeName = orderedDirNames[i];
      final volumeUuid = const Uuid().v4();

      final volume = VolumeModel()
        ..uuid = volumeUuid
        ..bookUuid = book.uuid
        ..name = volumeName
        ..orderIndex = i
        ..createdAt = DateTime.now()
        ..updatedAt = DateTime.now();

      newVolumes.add(volume);
      volumeNameToUuid[volumeName] = volumeUuid;
    }

    // 根据章节的 filePath 判断其所属分卷，设置 volumeUuid
    // filePath 格式："分卷名/章节名.txt" 或 "章节名.txt"
    for (final chapter in chapters) {
      final String? dirName = _volumeDirNameOf(chapter.filePath);
      if (dirName == null) continue;
      if (volumeNameToUuid.containsKey(dirName)) {
        chapter.volumeUuid = volumeNameToUuid[dirName]!;
      }
    }

    // 批量写入数据库（分卷与章节都在 drift，用 drift 事务保证一次成功）
    await DriftStore.instance.runTxn(() async {
      for (final volume in newVolumes) {
        await DriftStore.instance.saveVolume(volume);
      }
      for (final chapter in chapters) {
        if (chapter.volumeUuid.isNotEmpty) {
          await DriftStore.instance.saveChapter(chapter);
        }
      }
    });

    debugPrint('已从文件系统迁移 ${newVolumes.length} 个分卷到数据库');
    return true;
  }

  /// 计算分卷的展示顺序
  ///
  /// 先按章节列表中首次出现的先后排列，剩余（目录内没有章节记录的分卷）
  /// 按名称排序后追加，保证同一份目录结构每次迁移得到相同顺序。
  static List<String> _orderVolumeNames(
    List<String> dirNames,
    List<ChapterModel> chapters,
  ) {
    final Set<String> existing = dirNames.toSet();
    final List<String> ordered = <String>[];
    for (final ChapterModel chapter in chapters) {
      final String? dirName = _volumeDirNameOf(chapter.filePath);
      if (dirName == null || !existing.contains(dirName)) continue;
      if (!ordered.contains(dirName)) ordered.add(dirName);
    }
    final List<String> rest =
        dirNames.where((name) => !ordered.contains(name)).toList()..sort();
    return <String>[...ordered, ...rest];
  }

  /// 取出章节文件路径中的分卷目录名
  ///
  /// filePath 形如「分卷名/章节名.md」；以分隔符开头时首个片段为空字符串，
  /// 需要跳过空片段，否则章节会漏掉分卷归属。
  static String? _volumeDirNameOf(String filePath) {
    if (!filePath.contains(kRelativePathSeparator)) return null;
    for (final String part in filePath.split(kRelativePathSeparator)) {
      if (part.isNotEmpty) return part;
    }
    return null;
  }
}
