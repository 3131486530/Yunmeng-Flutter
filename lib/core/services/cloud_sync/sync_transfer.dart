import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:yunmeng/core/services/cloud_sync/chapter_archive.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_models.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_state_store.dart';
import 'package:yunmeng/core/services/cloud_sync/remote_storage.dart';
import 'package:yunmeng/core/services/cloud_sync/workspace_indexer.dart';

/// 续传辅助文件后缀：记录下载临时文件对应的远端版本
///
/// 必须同样以 [kSyncTempSuffix] 结尾，索引与远端列举才会把它当作临时文件跳过
final String _kPartMetaSuffix = '.part-meta$kSyncTempSuffix';

/// 云同步传输执行器
///
/// 负责按同步计划执行单个逻辑文件的读取与写入，落实数据安全策略：
/// - 上传与下载都先落到临时位置，确认完整后再替换目标
/// - 下载完成后校验内容哈希，校验通过才落盘
/// - 出现冲突时保留双份，绝不覆盖用户的任何一版内容
/// - 删除远端文件时只做软删除，移动到 .trash 目录
///
/// 逻辑文件分为两类：章节归档包与普通文件，两者的落地方式不同
class SyncTransfer {
  SyncTransfer({
    required this.storage,
    required this.stateStore,
  });

  /// 远端通信客户端
  final RemoteStorage storage;

  /// 本机同步状态存储
  final SyncStateStore stateStore;

  // ================= 执行入口 =================

  /// 执行单个计划项
  ///
  /// 执行失败时抛出异常，由调用方汇总；返回本次另存出的冲突副本
  Future<List<SyncConflictCopy>> run(
    SyncPlanItem item,
    WorkspaceIndex index,
  ) async {
    switch (item.action) {
      case SyncAction.upload:
        if (isChapterChunkKey(item.key)) {
          await _uploadArchive(item, index);
        } else {
          await _uploadPlain(item);
        }
        return const [];
      case SyncAction.download:
        if (isChapterChunkKey(item.key)) {
          return await _downloadArchive(item, index);
        }
        return await _downloadPlain(item, index);
      case SyncAction.keepBoth:
        if (isChapterChunkKey(item.key)) {
          return await _keepBothArchive(item, index);
        }
        return await _keepBothPlain(item, index);
      case SyncAction.deleteRemote:
        await _deleteRemoteCompanion(item);
        return const [];
    }
  }

  // ================= 普通文件：上传与下载 =================

  /// 上传普通文件
  ///
  /// 先上传到远端的临时名称，再移动到正式路径，
  /// 保证目标文件在传输过程中不会被写坏
  ///
  /// 上传后的基线由引擎在回读远端标识后统一写入，
  /// 避免为每个文件额外发起一次属性查询，从而减少请求次数
  Future<void> _uploadPlain(SyncPlanItem item) async {
    final remotePath = storage.remotePathOf(item.key);

    // 按请求次数计费的服务端（如坚果云）直接覆盖目标路径，
    // 省掉「临时名 → 移动」的第二次请求，配额消耗减半
    if (storage.prefersDirectUpload) {
      try {
        await storage.uploadFile(item.local!.localPath, remotePath);
      } catch (e) {
        await _discardPartialRemote(
          item.key,
          remotePath,
          e,
          expectedSize: await _localFileSize(item.local!.localPath),
        );
        rethrow;
      }
      return;
    }

    final tempPath = '$remotePath$kSyncTempSuffix';
    try {
      await storage.uploadFile(item.local!.localPath, tempPath);
      await storage.moveFile(tempPath, remotePath);
    } catch (e) {
      // 中转临时名在上传或移动中断后不会再有人使用，远端列举也会跳过它，
      // 残留在云端既占空间又不会被任何流程发现，只能在这里就地清掉
      await _discardRemoteTemp(tempPath);
      rethrow;
    }
  }

  /// 下载远端文件覆盖本地
  ///
  /// 正常情况下本地版本被远端替换；只有一种例外需要保留双份：
  /// 计划生成时本地还没有这个文件，下载期间却被新建出来（用户刚保存的新章节
  /// 或新建的设定项），此时远端内容落地、本地新内容另存为冲突副本
  Future<List<SyncConflictCopy>> _downloadPlain(
    SyncPlanItem item,
    WorkspaceIndex index,
  ) async {
    final targetPath = _requireLocalPath(item.key, index);
    final remote = item.remote!;
    final local = item.local;

    final preparedHash = await _prepareDownload(targetPath, remote);

    // 冲突检测：下载期间本地文件可能已被保存动作改写（实时同步下尤其常见），
    // 此时放弃覆盖并交由下一次同步按「两端都改动」处理，避免丢掉用户最新的内容
    if (local != null && await _changedSincePlan(targetPath, local)) {
      await _discardPrepared(targetPath);
      throw StateError('本地内容在同步期间已更新，本次未覆盖: ${item.key}');
    }

    // 计划里本地不存在，但此刻文件已出现：说明同步期间被新建，
    // 直接覆盖会静默抹掉这段新内容，先把它另存出来再落地远端版本
    if (local == null && await File(targetPath).exists()) {
      final conflict = _conflictCopyOf(targetPath);
      await File(targetPath).copy(conflict.copyPath);
      final committed = await _commitDownload(targetPath, preparedHash);
      stateStore.recordSynced(
        key: item.key,
        localHash: committed.hash,
        localSize: committed.size,
        localModifiedAt: committed.modifiedAt,
        remoteContentId: remote.contentId,
      );
      debugPrint('同步期间新建的本地文件已另存为: ${conflict.copyPath}');
      return [conflict];
    }

    final committed = await _commitDownload(targetPath, preparedHash);
    stateStore.recordSynced(
      key: item.key,
      localHash: committed.hash,
      localSize: committed.size,
      localModifiedAt: committed.modifiedAt,
      remoteContentId: remote.contentId,
    );
    return const [];
  }

  /// 删除远端已失去本地对应内容的伴生文件
  ///
  /// 仅用于可从设定项内容重新派生的文件（关键词、关联）：
  /// 本地删除后旧副本不能留在远端，否则下次同步会把它重新下载回本地。
  /// 删除成功后记录墓碑，避免已删除的文件被反复处理。
  Future<void> _deleteRemoteCompanion(SyncPlanItem item) async {
    await storage.deleteFile(storage.remotePathOf(item.key));
    stateStore.markDeleted(item.key);
  }

  /// 处理普通文件的两端同时修改
  ///
  /// 远端版本落到正式路径，本地版本另存为冲突副本，两个版本都不会被丢弃；
  /// 返回另存出的冲突副本
  Future<List<SyncConflictCopy>> _keepBothPlain(
    SyncPlanItem item,
    WorkspaceIndex index,
  ) async {
    final local = item.local!;
    final targetPath = _requireLocalPath(item.key, index);
    final remote = item.remote!;

    // 先下载并校验远端内容，确认可以安全落地后再处理本地版本
    final preparedHash = await _prepareDownload(targetPath, remote);

    // 内容一致说明并非真正的冲突，直接以远端内容作为本地状态。
    // 但索引里的哈希可能已经过期：下载耗时较长，本地文件可能在此期间刚被保存过，
    // 只按索引判断「一致」会把用户最新写下的内容当成已同步状态记入基线，
    // 下一次同步便以本地为准覆盖远端，另一端在这次冲突中的版本再也无从找回。
    // 因此以磁盘上的实际内容为准，与归档包章节写入的判定保持一致
    final currentHash = await _hashOfFile(targetPath) ?? local.contentHash;
    if (preparedHash == currentHash) {
      final currentFile = File(targetPath);
      final currentStat =
          await currentFile.exists() ? await currentFile.stat() : null;
      await _discardPrepared(targetPath);
      stateStore.recordSynced(
        key: item.key,
        localHash: currentHash,
        localSize: currentStat?.size ?? local.size,
        localModifiedAt: currentStat?.modified ?? local.modifiedAt,
        remoteContentId: remote.contentId,
      );
      return const [];
    }

    // 把本地版本另存为冲突副本
    final conflict = _conflictCopyOf(targetPath);
    await File(targetPath).copy(conflict.copyPath);

    final committed = await _commitDownload(targetPath, preparedHash);
    stateStore.recordSynced(
      key: item.key,
      localHash: committed.hash,
      localSize: committed.size,
      localModifiedAt: committed.modifiedAt,
      remoteContentId: remote.contentId,
    );
    debugPrint('同步冲突已保留双份，本地版本另存为: ${conflict.copyPath}');
    return [conflict];
  }

  // ================= 章节归档包：上传与下载 =================

  /// 上传章节归档包
  ///
  /// 归档先流式落盘为临时 ZIP，再以文件流上传，避免整包驻留内存；
  /// 上传结束后统一清理临时文件
  Future<void> _uploadArchive(SyncPlanItem item, WorkspaceIndex index) async {
    final sources = _requireSources(item.key, index);
    final manifest = buildManifest(sources);

    final remotePath = storage.remotePathOf(item.key);
    final tempDir = await Directory.systemTemp.createTemp('qw_sync_archive_');
    final archiveFile =
        File('${tempDir.path}${Platform.pathSeparator}chapters.zip');

    try {
      await packArchiveToFile(archiveFile, manifest, sources);

      // 同上：计费按请求数计算的服务端直传覆盖，避免多一次移动请求
      if (storage.prefersDirectUpload) {
        try {
          await storage.uploadFile(archiveFile.path, remotePath);
        } catch (e) {
          await _discardPartialRemote(
            item.key,
            remotePath,
            e,
            expectedSize: await _localFileSize(archiveFile.path),
          );
          rethrow;
        }
        return;
      }

      final tempPath = '$remotePath$kSyncTempSuffix';
      try {
        await storage.uploadFile(archiveFile.path, tempPath);
        await storage.moveFile(tempPath, remotePath);
      } catch (e) {
        // 与普通文件上传一致：中转临时文件不在同步列举范围内，
        // 中断后必须就地清掉，否则会永久占着云端空间
        await _discardRemoteTemp(tempPath);
        rethrow;
      }
    } finally {
      try {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      } catch (_) {
        // 临时文件清理失败不影响同步结果
      }
    }
  }

  /// 下载章节归档包并展开到本地
  ///
  /// 本地归档不完整时，包内已存在且与远端不一致的章节会另存为冲突副本；
  /// 返回另存出的冲突副本
  Future<List<SyncConflictCopy>> _downloadArchive(
    SyncPlanItem item,
    WorkspaceIndex index,
  ) async {
    final content = await _fetchArchiveContent(item.key);
    final result = await _writeArchiveChapters(
      key: item.key,
      index: index,
      content: content,
      keepLocalConflict: false,
    );

    _recordArchiveBaseline(item.key, item.remote!, content, result.written);
    return result.copies;
  }

  /// 直传中断后清理远端可能残缺的文件
  ///
  /// 覆盖写是原地进行的，连接中断可能留下半个文件；若不清理，
  /// 下次同步会把残缺内容当成完整版本下载，造成本地数据损坏。
  /// 只在「连响应都没拿到」的中断下清理：限流、权限不足等失败通常发生在
  /// 写入之前，此时远端仍是完整内容，不能删
  Future<void> _discardPartialRemote(
    String key,
    String remotePath,
    Object error, {
    int? expectedSize,
  }) async {
    if (error is! DioException || error.response != null) return;

    // 超时类中断时服务端可能已经收全，直接删除会把完整版本一并删掉；
    // 先核对远端大小，与本地一致即视为写入完成，保留远端内容
    if (expectedSize != null) {
      try {
        final info = await storage.fileInfo(key);
        if (info.size == expectedSize) return;
      } catch (_) {
        // 查询失败按未知处理，继续走删除，避免残缺文件被当成完整版本下载
      }
    }

    try {
      await storage.deleteFile(remotePath);
    } catch (e) {
      debugPrint('清理远端残缺文件失败: $remotePath $e');
    }
  }

  /// 静默删除远端中转临时文件
  ///
  /// [kSyncTempSuffix] 结尾的文件只用于「先写临时名再移动」的中转：
  /// 上传或移动中断后它既不会被续用，也不会出现在 [RemoteStorage.listFilesRecursive]
  /// 的结果里，留着只会长期占用云端空间。删除失败不改变本轮同步的结果判定，
  /// 因为真正决定成败的是正式路径上的文件
  Future<void> _discardRemoteTemp(String remotePath) async {
    try {
      await storage.deleteFile(remotePath);
    } catch (e) {
      debugPrint('清理远端临时文件失败: $remotePath $e');
    }
  }

  /// 读取本地文件大小，读不到时返回 null
  Future<int?> _localFileSize(String path) async {
    try {
      return await File(path).length();
    } catch (_) {
      return null;
    }
  }

  /// 处理章节归档包的两端同时修改
  ///
  /// 远端版本展开到本地，本地发生过修改的章节另存为冲突副本；
  /// 返回另存出的冲突副本
  Future<List<SyncConflictCopy>> _keepBothArchive(
    SyncPlanItem item,
    WorkspaceIndex index,
  ) async {
    final content = await _fetchArchiveContent(item.key);
    final result = await _writeArchiveChapters(
      key: item.key,
      index: index,
      content: content,
      keepLocalConflict: true,
    );

    _recordArchiveBaseline(item.key, item.remote!, content, result.written);
    return result.copies;
  }

  // ================= 章节归档包：内部实现 =================

  /// 获取归档包中需要打包的章节
  List<ChapterArchiveSource> _requireSources(String key, WorkspaceIndex index) {
    final members = index.archiveMembersOf(key);
    if (members == null || members.isEmpty) {
      throw StateError('无法定位章节归档内容: $key');
    }

    final sources = [
      for (final member in members)
        if (member.exists) member.toSource(),
    ];
    if (sources.isEmpty) {
      throw StateError('章节归档包中没有可上传的内容: $key');
    }
    return sources;
  }

  /// 下载并校验归档包内容
  ///
  /// 校验在写入本地之前完成，任一章节损坏都不会改动本地文件
  Future<ChapterArchiveContent> _fetchArchiveContent(String key) async {
    final remotePath = storage.remotePathOf(key);
    final tempDir = await Directory.systemTemp.createTemp('qw_sync_fetch_');
    final archiveFile =
        File('${tempDir.path}${Platform.pathSeparator}fetch.zip');

    try {
      // 先落盘再以文件流解包，避免整包字节与解包结果同时驻留内存
      await storage.downloadFile(remotePath, archiveFile.path);
      final content = unpackArchiveFile(archiveFile);
      // 旧版本可能打出"清单哈希过期"的包：正文完好，但清单沿用扫描时的旧哈希。
      // 这类包若按损坏处理，会让同步永久停在失败状态，因此按真实内容修正清单后继续；
      // 基线随之记录修正后的清单标识，下一轮同步会把自洽的新包推回远端
      return verifyArchiveContent(content, repairStaleManifest: true);
    } finally {
      try {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      } catch (_) {
        // 临时文件清理失败不影响下载结果
      }
    }
  }

  /// 将归档包中的章节写入本地
  ///
  /// [keepLocalConflict] 为 true 时，把与远端不一致的本地版本另存为冲突副本。
  /// 返回成功写入的章节数量与另存出的冲突副本
  Future<({int written, List<SyncConflictCopy> copies})> _writeArchiveChapters({
    required String key,
    required WorkspaceIndex index,
    required ChapterArchiveContent content,
    required bool keepLocalConflict,
  }) async {
    final members =
        index.archiveMembersOf(key) ?? const <ChapterArchiveMember>[];
    final localHashByUuid = {
      for (final member in members)
        if (member.exists) member.uuid: member.contentHash,
    };

    // 归档包本地不完整（缺少部分章节正文）时，本次下载是为了补齐缺失内容；
    // 此时包内其他章节可能存在尚未同步的本地修改，一并保留冲突副本，避免被远端版本覆盖
    final preserveLocal =
        keepLocalConflict || members.any((member) => !member.exists);

    var written = 0;
    final copies = <SyncConflictCopy>[];
    for (final entry in content.manifest.entries) {
      final targetPath = index.chapterPathOf(key, entry.uuid);
      if (targetPath == null) {
        // 本地尚无该章节的元数据，无法确定落点，待元数据同步建立实体后自动补齐
        debugPrint('跳过本地未知章节: ${entry.uuid}');
        continue;
      }

      // 以磁盘上的实际内容为准：同步期间本地可能刚保存过，
      // 索引中的哈希已经过期，直接覆盖会丢掉用户最新的修改
      final scannedHash = localHashByUuid[entry.uuid];
      final currentHash = await _hashOfFile(targetPath) ?? scannedHash;
      final changedSinceScan =
          currentHash != null &&
          scannedHash != null &&
          currentHash != scannedHash;

      if ((preserveLocal || changedSinceScan) &&
          currentHash != null &&
          currentHash != entry.hash) {
        final conflict = _conflictCopyOf(targetPath);
        await File(targetPath).copy(conflict.copyPath);
        copies.add(conflict);
      }

      await _writeBytesAtomically(targetPath, content.chapters[entry.uuid]!);
      written++;
    }

    return (written: written, copies: copies);
  }

  /// 记录归档包同步完成后的状态
  ///
  /// 归档包未能在本地完整展开时不记录状态，避免下次同步把它误判为本地删除
  void _recordArchiveBaseline(
    String key,
    RemoteSyncFile remote,
    ChapterArchiveContent content,
    int writtenCount,
  ) {
    if (writtenCount < content.manifest.entries.length) {
      debugPrint('归档包未完整展开，本次不记录同步状态: $key');
      return;
    }

    // 展开后本地内容与远端完全一致，直接沿用远端清单作为双方的内容标识
    var totalSize = 0;
    for (final entry in content.manifest.entries) {
      totalSize += entry.size;
    }

    stateStore.recordSynced(
      key: key,
      localHash: manifestHashOf(content.manifest),
      localSize: totalSize,
      localModifiedAt: DateTime.now(),
      remoteContentId: remote.contentId,
    );
  }

  /// 将字节内容原子写入目标路径
  ///
  /// 先写入同目录的临时文件再重命名，避免出现写了一半的文件
  Future<void> _writeBytesAtomically(String targetPath, Uint8List bytes) async {
    final targetDir = File(targetPath).parent;
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }

    final tempFile = File('$targetPath$kSyncTempSuffix');
    await tempFile.writeAsBytes(bytes, flush: true);
    await tempFile.rename(targetPath);
  }

  // ================= 普通文件：下载落地 =================

  /// 下载远端文件到目标路径旁的临时文件并校验
  ///
  /// 返回内容的哈希，此时目标文件尚未被修改
  Future<String> _prepareDownload(
    String targetPath,
    RemoteSyncFile remote,
  ) async {
    final targetDir = File(targetPath).parent;
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }

    // 上次中断留下的临时文件只有在确认属于「同一个远端版本」时才能续传：
    // 远端可能已被其他设备改写，此时残留内容只是旧版本的前缀，用 Range 接着
    // 下载会把新旧两段拼成一个字节数恰好吻合的坏文件（大小校验挡不住）。
    // 因此把上次下载对应的远端标识记在辅助文件里，标识不一致就整份重下
    final tempFile = File('$targetPath$kSyncTempSuffix');
    final partMetaFile = File('$targetPath$_kPartMetaSuffix');
    if (await tempFile.exists()) {
      final stat = await tempFile.stat();
      final recent =
          DateTime.now().difference(stat.modified) < const Duration(minutes: 10);
      final sameRemote = await _partMetaMatches(partMetaFile, remote);
      final resumable =
          recent && sameRemote && remote.size > 0 && stat.size < remote.size;
      if (!resumable) {
        await _deleteFileQuietly(tempFile);
        await _deleteFileQuietly(partMetaFile);
      }
    }

    // 记录本次下载对应的远端版本，中断后下一轮同步据此判断能否续传
    await _writePartMeta(partMetaFile, remote);

    await storage.downloadFile(storage.remotePathOf(remote.key), tempFile.path);

    // 校验下载结果的完整性，服务端未提供大小时跳过该校验
    final downloadedSize = await tempFile.length();
    if (remote.size > 0 && downloadedSize != remote.size) {
      await _deleteFileQuietly(tempFile);
      await _deleteFileQuietly(partMetaFile);
      throw StateError('下载内容不完整（期望 ${remote.size} 字节，实际 $downloadedSize 字节）');
    }

    final digest = await sha256.bind(tempFile.openRead()).first;
    return digest.toString();
  }

  /// 将临时文件替换到目标路径
  ///
  /// 同一目录内的重命名接近原子操作，避免出现写了一半的文件
  Future<_SyncedFile> _commitDownload(
    String targetPath,
    String contentHash,
  ) async {
    await File('$targetPath$kSyncTempSuffix').rename(targetPath);
    // 内容已落到正式路径，续传辅助文件不再有用
    await _deleteFileQuietly(File('$targetPath$_kPartMetaSuffix'));

    final stat = await File(targetPath).stat();
    return _SyncedFile(
      hash: contentHash,
      size: stat.size,
      modifiedAt: stat.modified,
    );
  }

  /// 丢弃已下载到临时文件但不再需要的准备结果
  Future<void> _discardPrepared(String targetPath) async {
    await _deleteFileQuietly(File('$targetPath$kSyncTempSuffix'));
    await _deleteFileQuietly(File('$targetPath$_kPartMetaSuffix'));
  }

  /// 判断续传辅助文件是否对应当前要下载的远端版本
  Future<bool> _partMetaMatches(File metaFile, RemoteSyncFile remote) async {
    try {
      if (!await metaFile.exists()) return false;
      final List<String> lines = (await metaFile.readAsString()).split('\n');
      if (lines.length < 2) return false;
      return lines[0] == remote.contentId &&
          int.tryParse(lines[1].trim()) == remote.size;
    } catch (_) {
      // 读不出来就当作不可续传，宁可重下也不拼接来源不明的内容
      return false;
    }
  }

  /// 记录临时文件对应的远端版本，写入失败只影响续传能力，不阻断本次下载
  Future<void> _writePartMeta(File metaFile, RemoteSyncFile remote) async {
    try {
      await metaFile.writeAsString(
        '${remote.contentId}\n${remote.size}',
        flush: true,
      );
    } catch (_) {
      debugPrint('写入续传标记失败: ${metaFile.path}');
    }
  }

  /// 删除临时文件，失败不影响主流程
  Future<void> _deleteFileQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      debugPrint('清理临时文件失败: ${file.path}');
    }
  }

  // ================= 工具方法 =================

  /// 判断本地文件在生成同步计划之后是否又被改动
  ///
  /// 用「大小 + 修改时间」判断，与索引阶段的哈希缓存判据保持一致，
  /// 命中时无需读取文件内容
  Future<bool> _changedSincePlan(String targetPath, LocalSyncFile expected) async {
    final file = File(targetPath);
    if (!await file.exists()) return false;
    final stat = await file.stat();
    return stat.size != expected.size ||
        stat.modified.millisecondsSinceEpoch !=
            expected.modifiedAt.millisecondsSinceEpoch;
  }

  /// 计算本地文件的内容哈希，文件不存在时返回 null
  Future<String?> _hashOfFile(String path) async {
    final file = File(path);
    if (!await file.exists()) return null;
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  /// 获取逻辑键对应的本地路径，无法定位时抛出异常
  String _requireLocalPath(String key, WorkspaceIndex index) {
    final localPath = index.localPathOf(key);
    if (localPath == null) {
      throw StateError('无法定位本地路径: $key');
    }
    return localPath;
  }

  /// 生成冲突副本
  ///
  /// 副本命名为「原文件名(冲突-设备名-时间).扩展名」，与源文件同目录
  SyncConflictCopy _conflictCopyOf(String targetPath) {
    final dotIndex = targetPath.lastIndexOf('.');
    final separatorIndex = targetPath.lastIndexOf(Platform.pathSeparator);
    final hasExtension = dotIndex > separatorIndex;

    final basePath = hasExtension
        ? targetPath.substring(0, dotIndex)
        : targetPath;
    final extension = hasExtension ? targetPath.substring(dotIndex) : '';

    final device = stateStore.deviceName;
    final stamp = _timeStampOf(DateTime.now());
    // 时间戳只精确到秒：同一秒内对同一文件再产生一份副本时，直接写入会覆盖
    // 前一份，用户还没处理过的本地版本就此静默消失，因此遇到同名就改用递增序号
    var copyPath = '$basePath(冲突-$device-$stamp)$extension';
    var sequence = 2;
    while (File(copyPath).existsSync()) {
      copyPath = '$basePath(冲突-$device-$stamp-$sequence)$extension';
      sequence++;
    }

    return SyncConflictCopy(
      copyPath: copyPath,
      originalPath: targetPath,
    );
  }

  /// 生成日期戳（yyyyMMdd）
  String _dateStampOf(DateTime time) {
    return '${time.year}'
        '${time.month.toString().padLeft(2, '0')}'
        '${time.day.toString().padLeft(2, '0')}';
  }

  /// 生成时间戳（yyyyMMdd-HHmmss）
  String _timeStampOf(DateTime time) {
    return '${_dateStampOf(time)}-'
        '${time.hour.toString().padLeft(2, '0')}'
        '${time.minute.toString().padLeft(2, '0')}'
        '${time.second.toString().padLeft(2, '0')}';
  }
}

/// 已落盘的本地文件信息
class _SyncedFile {
  /// 内容哈希（sha256）
  final String hash;

  /// 文件大小（字节）
  final int size;

  /// 文件最后修改时间
  final DateTime modifiedAt;

  const _SyncedFile({
    required this.hash,
    required this.size,
    required this.modifiedAt,
  });
}
