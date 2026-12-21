import 'package:yunmeng/core/constants/constants.dart';
import 'package:yunmeng/core/services/cloud_sync/chapter_archive.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_models.dart';
import 'package:yunmeng/core/services/workspace/book_folder_service.dart';

/// 关系图在逻辑键中的目录片段：books/{uuid}/graphs/{书名}/{文件}
const String _graphsKeySegment = 'graphs';

/// 云同步计划器
///
/// 依据三方比对（本地现状、远端现状、上次同步基线）为每个逻辑文件决策处理动作。
/// 判定不依赖「谁的时间更新」，而是分别判断两端相对基线是否发生变更：
/// - 仅本地变更：上传
/// - 仅远端变更：下载
/// - 仅一端存在：补齐缺失的一方，不做删除
/// - 两端都存在且都变更：保留双份，绝不覆盖
/// - 两端都未变更：跳过
///
/// 文件的缺失是歧义的（被删除、尚未下载、本地丢失），因此本层一般不做删除决策；
/// 仅有设定项派生的伴生文件（关键词、关联、备注）与备注图片在确认本地删除时清理远端副本，
/// 避免旧副本在下次同步被重新下载。实体删除仍由元数据同步通过删除记录统一负责
class SyncPlanner {
  const SyncPlanner();

  /// 生成同步计划
  ///
  /// [localFiles] 本地逻辑文件表
  /// [remoteFiles] 远端文件清单
  /// [baselines] 上次同步基线
  /// [incompleteChunkBookUuids] 存在章节正文缺失（归档包不完整）的书籍 UUID
  ///
  /// 这类书籍的归档包数量偏少并不代表章节被删减，不能据此清理远端归档包。
  SyncPlan buildPlan({
    required List<LocalSyncFile> localFiles,
    required List<RemoteSyncFile> remoteFiles,
    required Map<String, SyncBaselineRecord> baselines,
    Set<String> incompleteChunkBookUuids = const {},
  }) {
    final localMap = {for (final file in localFiles) file.key: file};
    final remoteMap = {for (final file in remoteFiles) file.key: file};
    final localKeys = localMap.keys.toSet();

    // 逻辑键全集：任意一端存在或基线中留有记录的文件都需要比对
    final keys = <String>{
      ...localMap.keys,
      ...remoteMap.keys,
      ...baselines.keys,
    };

    final items = <SyncPlanItem>[];
    for (final key in keys) {
      final action = _decide(
        key: key,
        local: localMap[key],
        remote: remoteMap[key],
        baseline: baselines[key],
        localKeys: localKeys,
        incompleteChunkBookUuids: incompleteChunkBookUuids,
      );
      if (action == null) continue;
      items.add(
        SyncPlanItem(
          key: key,
          action: action,
          local: localMap[key],
          remote: remoteMap[key],
        ),
      );
    }

    // 按逻辑键排序，保证计划输出稳定，便于预览与排查
    items.sort((a, b) => a.key.compareTo(b.key));
    return SyncPlan(items);
  }

  /// 决策单个逻辑文件的处理动作
  ///
  /// 返回 null 表示无需处理
  SyncAction? _decide({
    required String key,
    LocalSyncFile? local,
    RemoteSyncFile? remote,
    SyncBaselineRecord? baseline,
    required Set<String> localKeys,
    required Set<String> incompleteChunkBookUuids,
  }) {
    // 译文缓存是独立备份文件，由翻译设置页直接读写远端，不参与同步差分
    if (key == kTranslationCacheSyncKey) return null;

    // 基线被标记为墓碑时，等同于没有基线，文件视为重新出现
    final hasBaseline = baseline != null && !baseline.deleted;

    // 本地相对基线是否发生变更（新增或内容改动）
    final localChanged =
        !hasBaseline || baseline.localHash != local?.contentHash;
    // 远端相对基线是否发生变更（新增或内容改动）
    final remoteChanged =
        !hasBaseline || baseline.remoteContentId != remote?.contentId;

    // 两端都不存在，无需处理
    if (local == null && remote == null) return null;

    // 仅本地存在：远端缺少该文件属于内容缺失，重新上传
    if (local != null && remote == null) return SyncAction.upload;

    // 仅远端存在：本地缺少该文件，通常重新下载；
    // 设定项伴生文件或备注图片被主动删除时改为清理远端副本
    if (local == null && remote != null) {
      if (_shouldDeleteRemoteCompanion(
        key: key,
        remote: remote,
        baseline: baseline,
        localKeys: localKeys,
      )) {
        return SyncAction.deleteRemote;
      }
      if (_shouldDeleteRemoteImage(
        key: key,
        remote: remote,
        baseline: baseline,
        localKeys: localKeys,
      )) {
        return SyncAction.deleteRemote;
      }
      if (_shouldDeleteRemoteStaleCover(
        key: key,
        remote: remote,
        baseline: baseline,
        localKeys: localKeys,
      )) {
        return SyncAction.deleteRemote;
      }
      if (_shouldDeleteRemoteChapterChunk(
        key: key,
        remote: remote,
        baseline: baseline,
        localKeys: localKeys,
        incompleteChunkBookUuids: incompleteChunkBookUuids,
      )) {
        return SyncAction.deleteRemote;
      }
      if (_shouldDeleteRemoteGraphFile(
        key: key,
        remote: remote,
        baseline: baseline,
        localKeys: localKeys,
      )) {
        return SyncAction.deleteRemote;
      }
      return SyncAction.download;
    }

    // 两端都存在
    if (!hasBaseline) return SyncAction.keepBoth; // 两端各自新增同一文件
    if (localChanged && remoteChanged) return SyncAction.keepBoth; // 两端都改
    if (localChanged) return SyncAction.upload;
    if (remoteChanged) return SyncAction.download;
    return null; // 两端均未变更，跳过
  }

  /// 判断本地缺失的远端伴生文件是否应删除远端副本
  ///
  /// 满足以下条件时才删除，避免误删：
  /// - 上次同步留有基线，说明该伴生文件曾在本地存在
  /// - 远端内容自上次同步后未变化，其他设备新增的内容不被覆盖
  /// - 对应的设定项正文仍在本地，书籍目录整体不可用时不会误删云端文件
  bool _shouldDeleteRemoteCompanion({
    required String key,
    required RemoteSyncFile remote,
    required SyncBaselineRecord? baseline,
    required Set<String> localKeys,
  }) {
    if (baseline == null || baseline.deleted) return false;
    if (!BookFolderService.isSettingCompanionFile(key)) return false;

    final String? mainKey = _mainSettingKeyOf(key);
    if (mainKey == null || !localKeys.contains(mainKey)) return false;

    return baseline.remoteContentId == remote.contentId;
  }

  /// 由伴生文件逻辑键推导设定项正文的逻辑键
  ///
  /// 伴生文件与设定项文件同目录同名，仅扩展名不同。
  String? _mainSettingKeyOf(String key) {
    for (final String suffix in BookFolderService.settingCompanionFileSuffixes) {
      if (!key.endsWith(suffix)) continue;
      final String base = key.substring(0, key.length - suffix.length);
      return '$base${GlobalConstants.settingFileExtension}';
    }
    return null;
  }

  /// 判断本地缺失的远端白板文件是否应删除远端副本
  ///
  /// 删除白板后旧键会变成孤儿，
  /// 若不清理会在下次同步被当成缺失内容重新下载，白白占用配额。
  /// 仅在以下条件同时成立时删除，避免误删其他设备刚创建的内容：
  /// - 上次同步留有基线，说明该文件曾在本地存在
  /// - 远端内容自上次同步后未变化
  /// - 所属书籍在本地仍有内容，整本书被删除时保留云端文件
  bool _shouldDeleteRemoteGraphFile({
    required String key,
    required RemoteSyncFile remote,
    required SyncBaselineRecord? baseline,
    required Set<String> localKeys,
  }) {
    if (baseline == null || baseline.deleted) return false;
    if (!key.startsWith(kBooksKeyPrefix)) return false;

    final List<String> parts = key.substring(kBooksKeyPrefix.length).split('/');
    // 形如 books/{uuid}/graphs/{书名}/{文件}
    if (parts.length < 4 || parts[1] != _graphsKeySegment) return false;

    final String bookUuid = parts[0];
    if (bookUuid.isEmpty) return false;

    final String bookPrefix = '$kBooksKeyPrefix$bookUuid/';
    if (!localKeys.any((localKey) => localKey.startsWith(bookPrefix))) {
      return false;
    }

    return baseline.remoteContentId == remote.contentId;
  }

  /// 判断本地缺失的远端备注图片是否应删除远端副本
  ///
  /// 满足以下条件时才删除，避免误删：
  /// - 上次同步留有基线，说明该图片曾在本地存在
  /// - 远端内容自上次同步后未变化，其他设备新增的图片不被覆盖
  /// - 所属书籍在本地仍然存在，整本书被删除时不误删云端图片
  /// - 逻辑键确实落在该书的设定图片目录下（由 [isSettingImageSyncKey] 判定），
  ///   封面等非设定图片不会走到这里
  ///
  /// 这里不再要求「本书仍有设定文件」：删掉最后一条设定项后，它的备注图片已经
  /// 没有本地引用，继续保留云端副本只会让下次同步把它重新下载回本地，变成一张
  /// 无人引用的孤儿图片。因此把条件放宽为「书籍还在本地」，即该书前缀下仍有
  /// 任意文件；确认书籍是否还在由 [localKeys] 判断，与图表文件的清理口径一致。
  bool _shouldDeleteRemoteImage({
    required String key,
    required RemoteSyncFile remote,
    required SyncBaselineRecord? baseline,
    required Set<String> localKeys,
  }) {
    if (baseline == null || baseline.deleted) return false;
    if (!isSettingImageSyncKey(key)) return false;

    final String bookUuid = bookUuidOfSettingImageSyncKey(key);
    if (bookUuid.isEmpty) return false;

    // 整本书在本地已不存在：保留云端图片，交给书籍删除流程统一处理
    final String bookPrefix = '$kBooksKeyPrefix$bookUuid/';
    if (!localKeys.any((localKey) => localKey.startsWith(bookPrefix))) {
      return false;
    }

    return baseline.remoteContentId == remote.contentId;
  }

  /// 判断远端遗留的旧封面是否应删除
  ///
  /// 封面在本地固定命名 `cover.<扩展名>`，逻辑键随之带扩展名。换封面时若图片格式变了
  /// （如 jpg 换成 png），本地会删掉旧文件并改用新键，远端旧扩展名的副本因此失去本地对应内容。
  /// 满足以下条件时才删除，避免误删：
  /// - 上次同步留有基线，说明该封面曾在本地存在
  /// - 远端内容自上次同步后未变化，其他设备新传的封面不被覆盖
  /// - 同一本书在本地已有另一个扩展名的封面，说明是同一封面换了格式
  bool _shouldDeleteRemoteStaleCover({
    required String key,
    required RemoteSyncFile remote,
    required SyncBaselineRecord? baseline,
    required Set<String> localKeys,
  }) {
    if (baseline == null || baseline.deleted) return false;

    final List<String> segments = key.split('/');
    if (segments.length != 3 || segments[1].isEmpty) return false;
    if (!segments[2].startsWith('cover.')) return false;

    final String coverPrefix = '$kBooksKeyPrefix${segments[1]}/cover.';
    final bool hasOtherCover = localKeys.any(
      (localKey) => localKey != key && localKey.startsWith(coverPrefix),
    );
    if (!hasOtherCover) return false;

    return baseline.remoteContentId == remote.contentId;
  }

  /// 判断远端遗留的章节归档包是否应删除
  ///
  /// 章节按每 kChapterChunkSize 章分块，删减章节后本地包数量变少，尾部残留的归档包
  /// 既没有本地内容引用，又会在下次同步被当成缺失内容下载回来。满足以下条件时才删除：
  /// - 上次同步留有基线，且远端内容自上次同步后未变化
  /// - 本地这本书仍有归档包，且该包序号超出本地最大序号（即尾部章节已被删减）
  /// - 该书的本地归档包完整（不存在章节正文缺失），否则数量偏少不能作为删减依据
  bool _shouldDeleteRemoteChapterChunk({
    required String key,
    required RemoteSyncFile remote,
    required SyncBaselineRecord? baseline,
    required Set<String> localKeys,
    required Set<String> incompleteChunkBookUuids,
  }) {
    if (baseline == null || baseline.deleted) return false;
    if (!isChapterChunkKey(key)) return false;

    final int? remoteIndex = _chunkIndexOf(key);
    if (remoteIndex == null) return false;

    final List<String> segments = key.split('/');
    if (segments.length != 4 || segments[1].isEmpty) return false;

    // 本书存在正文缺失导致的不完整归档包时，本地包数量偏少不代表章节被删减，
    // 直接放弃清理，避免把云端保存完好的章节包误删
    if (incompleteChunkBookUuids.contains(segments[1])) return false;

    final String chapterPrefix = '$kBooksKeyPrefix${segments[1]}/chapters/';

    int? maxLocalIndex;
    for (final String localKey in localKeys) {
      if (!localKey.startsWith(chapterPrefix)) continue;
      final int? localIndex = _chunkIndexOf(localKey);
      if (localIndex == null) continue;
      if (maxLocalIndex == null || localIndex > maxLocalIndex) {
        maxLocalIndex = localIndex;
      }
    }

    // 本地一个归档包都没有时，可能是书籍尚未加载，不能据此判定章节已删空
    if (maxLocalIndex == null) return false;
    if (remoteIndex <= maxLocalIndex) return false;

    return baseline.remoteContentId == remote.contentId;
  }

  /// 解析章节归档包逻辑键中的块序号，非归档包返回 null
  int? _chunkIndexOf(String key) {
    final List<String> segments = key.split('/');
    if (segments.length != 4 || segments[2] != 'chapters') return null;
    final String fileName = segments[3];
    if (!fileName.endsWith(kArchiveExtension)) return null;
    return int.tryParse(
      fileName.substring(0, fileName.length - kArchiveExtension.length),
    );
  }
}