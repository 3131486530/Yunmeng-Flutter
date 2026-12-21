import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:yunmeng/core/models/outline_note.dart';
import 'package:yunmeng/core/services/cloud_sync/cloud_sync_service.dart';
import 'package:yunmeng/core/services/workspace/book_folder_service.dart';
import 'package:yunmeng/core/services/workspace/outline_companion_store.dart';

/// 大纲备注服务
///
/// 负责单个设定项「节点备注与附加图片」的持久化读写：
/// - 备注与图片文件名保存在设定项的合并伴生 `.json` 中，
///   与大纲 Markdown 分离，避免备注内容影响导出与备份正文；
/// - 图片文件存放在设定项文件所在目录的 image 文件夹下，
///   插入时复制、删除时同步移除，并通知云同步。
class OutlineNoteService {
  /// 读取设定项的备注内容
  ///
  /// 文件不存在或格式非法时返回空内容。
  Future<OutlineNoteFile> read(String? settingItemFilePath) async {
    final Map<String, OutlineNoteData> notes =
        await OutlineCompanionStore.instance.readNotes(settingItemFilePath);
    return OutlineNoteFile(nodes: notes);
  }

  /// 保存设定项的备注内容
  ///
  /// [nodes] 为节点路径到备注与图片数据的映射；
  /// 没有任何内容时清空对应字段，避免残留旧备注。
  Future<CompanionWriteResult> save({
    required String? settingItemFilePath,
    required Map<String, OutlineNoteData> nodes,
  }) {
    return OutlineCompanionStore.instance.updateNotesWithResult(settingItemFilePath, nodes);
  }

  /// 随设定项文件移动迁移节点附加图片
  ///
  /// 设定项移动到其他分组后所在目录改变，节点引用的图片需要一并搬到新目录的
  /// image 文件夹，避免图片路径失效；目标目录中已存在同名文件时保留原有文件。
  Future<void> moveImages({
    required String? oldSettingItemFilePath,
    required String? newSettingItemFilePath,
    required Iterable<String> imageFileNames,
  }) async {
    final String? oldDirectory = BookFolderService.settingImageDirectory(oldSettingItemFilePath);
    final String? newDirectory = BookFolderService.settingImageDirectory(newSettingItemFilePath);
    if (oldDirectory == null || newDirectory == null || oldDirectory == newDirectory) return;

    try {
      bool moved = false;
      for (final String fileName in imageFileNames) {
        if (fileName.isEmpty) continue;

        // 文件名同样要过校验：迁移发生在设定项改名/移动时，
        // 未校验的名字会让源路径与目标路径跳出 image 目录
        final String? oldImagePath = BookFolderService.settingImageFilePath(
          oldSettingItemFilePath,
          fileName,
        );
        if (oldImagePath == null) continue;
        final File source = File(oldImagePath);
        if (!await source.exists()) continue;

        final String? newImagePath = BookFolderService.settingImageFilePath(
          newSettingItemFilePath,
          fileName,
        );
        if (newImagePath == null) continue;
        final File target = File(newImagePath);
        if (await target.exists()) continue;

        final Directory targetDir = target.parent;
        if (!await targetDir.exists()) {
          await targetDir.create(recursive: true);
        }
        // 图片按内容命名后可能被多个设定项共用，直接搬走会让原位置的引用变成破图，
        // 因此先复制到新目录，再确认原目录不再有引用时才清理源文件
        await source.copy(target.path);
        final bool stillReferenced = await _isImageStillReferenced(
          settingItemFilePath: oldSettingItemFilePath,
          imageFileName: fileName,
        );
        if (!stillReferenced && await source.exists()) {
          await source.delete();
        }
        moved = true;
      }
      // 图片位置发生变化，交由云同步服务安排一次同步
      if (moved) CloudSyncService.instance.notifyLocalChange();
    } catch (e) {
      debugPrint('迁移备注图片失败: $e');
    }
  }

  /// 将选中的图片复制到设定项的 image 目录
  ///
  /// 复制成功后返回图片文件名（不含路径），供节点记录。文件名由图片内容摘要生成：
  /// 同一张图无论插入多少次、在哪台设备插入，都会得到同一个文件名，
  /// 本地不再产生重复副本，云端也不会因反复插入而重复占用空间。
  Future<String?> importImage({
    required String? settingItemFilePath,
    required String sourcePath,
  }) async {
    final String? imageDirectory = BookFolderService.settingImageDirectory(settingItemFilePath);
    if (imageDirectory == null) return null;

    try {
      final File source = File(sourcePath);
      if (!await source.exists()) return null;

      final Directory targetDir = Directory(imageDirectory);
      if (!await targetDir.exists()) {
        await targetDir.create(recursive: true);
      }

      final int sourceSize = await source.length();
      final String digest = await _contentDigestOf(source);
      final String fileName = await _dedupedFileName(
        targetDir: targetDir,
        digest: digest,
        extension: _imageExtensionOf(sourcePath),
        sourceSize: sourceSize,
      );
      final File target = File('$imageDirectory${Platform.pathSeparator}$fileName');

      // 同内容的图片已经存在时直接复用，不重复写盘
      if (!await target.exists()) {
        await source.copy(target.path);
        // 图片文件参与云同步，只有真正新增文件时才需要安排同步
        CloudSyncService.instance.notifyLocalChange();
      }
      return fileName;
    } catch (e) {
      debugPrint('插入备注图片失败: $e');
      return null;
    }
  }

  /// 删除设定项 image 目录下的图片文件
  ///
  /// 文件不存在时直接视为成功，避免残留引用阻塞删除操作。
  /// 图片按内容命名后会被多个节点、多个设定项共用，因此删除前先扫描设定目录，
  /// 仍被任何设定项正文或伴生数据引用时只解除当前引用，不删文件，避免破图。
  Future<void> deleteImage({
    required String? settingItemFilePath,
    required String imageFileName,
  }) async {
    if (imageFileName.isEmpty) return;
    final String? imagePath = BookFolderService.settingImageFilePath(
      settingItemFilePath,
      imageFileName,
    );
    if (imagePath == null) return;

    try {
      final File file = File(imagePath);
      if (!await file.exists()) return;

      final bool stillReferenced = await _isImageStillReferenced(
        settingItemFilePath: settingItemFilePath,
        imageFileName: imageFileName,
      );
      if (stillReferenced) return;
      await file.delete();
      // 图片文件参与云同步，删除后安排一次同步
      CloudSyncService.instance.notifyLocalChange();
    } catch (e) {
      debugPrint('删除备注图片失败: $e');
    }
  }

  /// 获取图片文件的扩展名（含点号）
  ///
  /// 仅保留常见图片格式，无法识别时统一按 PNG 处理，
  /// 保证复制出的文件名仍能作为图片被正常读取。
  String _imageExtensionOf(String path) {
    final int dotIndex = path.lastIndexOf('.');
    final int separatorIndex = path.lastIndexOf(Platform.pathSeparator);
    if (dotIndex <= separatorIndex) return '.png';
    final String extension = path.substring(dotIndex).toLowerCase();
    // jpeg 与 jpg 是同一种格式，统一扩展名才能让同一张图命中同一个文件名
    if (extension == '.jpeg') return '.jpg';
    const List<String> allowedExtensions = ['.jpg', '.png', '.gif', '.webp', '.bmp'];
    return allowedExtensions.contains(extension) ? extension : '.png';
  }
  /// 计算图片内容摘要（取 sha256 前 16 位十六进制）
  ///
  /// 用内容而非随机标识命名，同一份内容必然得到同一个名字，跨设备也一致。
  /// 16 位十六进制即 64 位，图片量级下碰撞概率可忽略；万一碰撞，
  /// 由 [_dedupedFileName] 按字节数与序号兜底，不会覆盖已有图片。
  Future<String> _contentDigestOf(File file) async {
    final Digest digest = await sha256.bind(file.openRead()).first;
    return digest.toString().substring(0, 16);
  }

  /// 生成按内容去重的图片文件名
  ///
  /// 同名文件已存在且字节数一致，说明就是同一张图，直接复用；
  /// 字节数不一致视为摘要碰撞，追加序号另存，绝不复用别人的文件。
  Future<String> _dedupedFileName({
    required Directory targetDir,
    required String digest,
    required String extension,
    required int sourceSize,
  }) async {
    final String primary = '$digest$extension';
    final String separator = Platform.pathSeparator;
    final File primaryFile = File('${targetDir.path}$separator$primary');
    if (!await primaryFile.exists()) return primary;
    if (await primaryFile.length() == sourceSize) return primary;

    for (int index = 1; index < 100; index++) {
      final String candidateName = '$digest-$index$extension';
      final File candidate = File('${targetDir.path}$separator$candidateName');
      if (!await candidate.exists()) return candidateName;
      if (await candidate.length() == sourceSize) return candidateName;
    }

    // 序号被占满（同摘要不同内容，理论上只会来自摘要碰撞）时改用带时间戳的名字：
    // 此处绝不能退回 primary —— 调用方在目标文件已存在时会跳过复制，
    // 返回一个内容不一致的既有文件名，会让该设定项显示成别人的图片。
    final String fallbackStem = '$digest-${DateTime.now().microsecondsSinceEpoch}';
    for (int index = 0; index < 100; index++) {
      final String candidateName = index == 0 ? '$fallbackStem$extension' : '$fallbackStem-$index$extension';
      final File candidate = File('${targetDir.path}$separator$candidateName');
      if (!await candidate.exists()) return candidateName;
    }
    return '$fallbackStem-${DateTime.now().microsecondsSinceEpoch}$extension';
  }

  /// 判断图片是否仍被所在目录的其它设定项引用
  ///
  /// 引用关系可能出现在设定项正文（Markdown）与合并伴生数据（JSON 的 image 字段）中，
  /// 因此扫描设定项所在目录下的全部文本文件，图片目录自身跳过。
  /// 文件名一旦出现即视为仍被引用并立即返回，避免无谓的全量读取。
  Future<bool> _isImageStillReferenced({
    required String? settingItemFilePath,
    required String imageFileName,
  }) async {
    if (imageFileName.isEmpty) return false;
    final String? imageDirectory = BookFolderService.settingImageDirectory(settingItemFilePath);
    if (imageDirectory == null) return false;

    final Directory settingsDir = Directory(imageDirectory).parent;
    if (!await settingsDir.exists()) return false;

    final String imagePrefix = '$imageDirectory${Platform.pathSeparator}';
    final List<FileSystemEntity> entities =
        await settingsDir.list(recursive: true, followLinks: false).toList();

    for (final FileSystemEntity entity in entities) {
      if (entity is! File) continue;
      // 图片目录内的文件是引用目标本身，不是引用来源
      if (entity.path.startsWith(imagePrefix)) continue;

      final String lowerPath = entity.path.toLowerCase();
      final bool isTextFile = lowerPath.endsWith('.md') || lowerPath.endsWith('.json');
      if (!isTextFile) continue;

      try {
        final String content = await entity.readAsString();
        if (content.contains(imageFileName)) return true;
      } catch (e) {
        // 读取失败（编码异常等）按未引用处理，避免单个坏文件阻塞删除
        debugPrint('扫描图片引用失败: $e');
      }
    }
    return false;
  }
}
