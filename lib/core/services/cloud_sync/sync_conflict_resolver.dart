import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_models.dart';

/// 同步冲突处理
///
/// 负责在用户选择冲突副本后，把副本内容落回正式文件，
/// 使下一次同步能够把用户确认的版本推送到云端
class SyncConflictResolver {
  SyncConflictResolver._();

  /// 用冲突副本替换正式文件
  ///
  /// 先复制到正式文件旁的临时文件，再重命名覆盖目标，避免写入中途失败留下半截内容；
  /// 替换成功后删除冲突副本，避免同一内容以副本形式长期残留。
  /// 副本不存在时抛出异常，由调用方提示用户
  static Future<void> replaceWithCopy(SyncConflictCopy conflict) async {
    final copyFile = File(conflict.copyPath);
    if (!await copyFile.exists()) {
      throw StateError('冲突副本已不存在');
    }

    final originalFile = File(conflict.originalPath);
    final originalDir = originalFile.parent;
    if (!await originalDir.exists()) {
      await originalDir.create(recursive: true);
    }

    // 临时文件使用唯一名，避免与同步流程正在写入的
    // <目标>.qwsync-tmp 互相覆盖；后缀仍保留在末尾，确保
    // 索引器与云端列举继续忽略这类半成品
    final tempFile = File(
      '${conflict.originalPath}'
      '${DateTime.now().microsecondsSinceEpoch}$kSyncTempSuffix',
    );

    await copyFile.copy(tempFile.path);
    try {
      // 目标已存在时 rename 会直接替换，避免出现「先删除再改名」的空窗
      await tempFile.rename(conflict.originalPath);
    } catch (e) {
      // 替换失败时清理临时文件，避免残留半成品干扰后续同步；
      // 清理本身失败不得掩盖原始异常
      try {
        if (await tempFile.exists()) {
          await tempFile.delete();
        }
      } catch (cleanupError) {
        // 清理替换用临时文件失败不能盖掉原始异常，下面仍要 rethrow
        debugPrint('冲突替换临时文件清理失败: ${tempFile.path}，$cleanupError');
      }
      rethrow;
    }

    // 正式文件已持有用户选择的版本，副本不再需要保留；
    // 替换此时已成功，删除副本失败只记录日志，避免向用户误报替换失败
    try {
      await copyFile.delete();
    } catch (e) {
      debugPrint('冲突副本删除失败: ${conflict.copyPath}，$e');
    }
    debugPrint('已用冲突副本替换正式文件: ${conflict.originalPath}');
  }
}
