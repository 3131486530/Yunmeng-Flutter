import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:yunmeng/core/data/drift_store.dart';
import 'package:yunmeng/core/models/book.dart';
import 'package:yunmeng/core/models/chapter.dart';
import 'package:yunmeng/core/models/recycle_bin.dart';
import 'package:yunmeng/core/models/recycle_item.dart';
import 'package:yunmeng/core/models/setting_item.dart';
import 'package:yunmeng/core/services/app_paths.dart';
import 'package:yunmeng/core/services/cache_services/chapter_cursor_cache_service.dart';
import 'package:yunmeng/core/services/cache_services/outline_last_edit_cache_service.dart';
import 'package:yunmeng/core/services/cloud_sync/meta_snapshot_cache.dart';
import 'package:yunmeng/core/services/cloud_sync/metadata_codec.dart';
import 'package:yunmeng/core/services/cloud_sync/metadata_merger.dart';
import 'package:yunmeng/core/services/cloud_sync/metadata_types.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_state_store.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_models.dart';
import 'package:yunmeng/core/services/cloud_sync/remote_storage.dart';
import 'package:yunmeng/core/services/recycle_item_service.dart';
import 'package:yunmeng/core/utils/relative_path_utils.dart';
import 'package:uuid/uuid.dart';

/// 按书籍存放的元数据子目录名（相对于元数据目录）
const String kBooksMetaSubDirName = 'books';

/// 元数据同步结果
class MetadataSyncResult {
  /// 写回本地的实体数量
  final int upsertCount;

  /// 从本地移除的实体数量
  final int removalCount;

  /// 推送到远端的元数据文件数量
  final int uploadedFileCount;

  /// 从远端读取到的元数据文件数量
  ///
  /// 为 0 说明远端尚无元数据，通常意味着还没有任何设备推送过
  final int remoteFileCount;

  /// 存在删除记录、等待清理正文目录的书籍 UUID
  ///
  /// 远端目录的删除不可逆，交由调用方在风险确认通过后执行
  final Set<String> deletedBookUuids;

  /// 存在删除记录、等待清理远端文件的自定义词典标识
  final Set<String> deletedDictIds;

  /// 存在删除记录、等待清理远端文件的自定义主题标识
  final Set<String> deletedThemeIds;

  /// 本次同步命中快照缓存、因此省下的元数据下载次数
  ///
  /// 按请求计费的网盘上这个数字直接对应用户少付的请求数，
  /// 命中为 0 而未命中很高时说明缓存一直没生效，值得排查
  final int cacheHitCount;

  /// 本次同步未命中快照缓存、仍需下载的元数据文件数量
  final int cacheMissCount;

  const MetadataSyncResult({
    this.upsertCount = 0,
    this.removalCount = 0,
    this.uploadedFileCount = 0,
    this.remoteFileCount = 0,
    this.deletedBookUuids = const {},
    this.deletedDictIds = const {},
    this.deletedThemeIds = const {},
    this.cacheHitCount = 0,
    this.cacheMissCount = 0,
  });

  /// 是否存在需要上报的变化
  bool get hasChanges =>
      upsertCount > 0 || removalCount > 0 || uploadedFileCount > 0;
}

/// 元数据同步器
///
/// 负责元数据的完整往返：读取远端快照、与本地合并、落地本地改动、回写远端。
/// 该过程必须先于正文文件同步执行，本地实体具备正确的章节结构后，
/// 按章节归档打包时两端才能得到相同的分块结果
class MetadataSync {

  /// 本轮实际使用的远端元数据目录
  ///
  /// 默认新目录；老用户云端数据仍在旧目录时整轮沿用旧目录，
  /// 读写必须同源，否则新目录只有增量、旧目录数据会被判为远端已删除
  String _metaDir = kMetadataDirName;
  MetadataSync({
    required this.storage,
    required this.stateStore,
    this.merger = const MetadataMerger(),
    MetaSnapshotCache? snapshotCache,
  })  : _snapshotCache = snapshotCache ?? MetaSnapshotCache();

  /// 远端通信客户端
  final RemoteStorage storage;

  /// 本机同步状态存储
  final SyncStateStore stateStore;

  /// 元数据合并器
  final MetadataMerger merger;

  /// 远端元数据快照缓存
  ///
  /// 用于跳过内容未变化的元数据文件下载，按请求计费的网盘可省下
  /// 与书籍数量相当的请求
  final MetaSnapshotCache _snapshotCache;

  // ================= 执行入口 =================

  /// 执行一次元数据同步
  Future<MetadataSyncResult> run() async {
    await _snapshotCache.load();
    // 缓存计数是跨次累计的，这里先记下起点，结束时用差值体现本次省下的请求
    final hitBefore = _snapshotCache.hitCount;
    final missBefore = _snapshotCache.missCount;
    final remote = await _loadRemote();

    // 远端元数据整体缺失但本地留有同步基线，说明远端数据已被清空，
    // 应按重新建立关联处理：基线归零后本地内容会作为全新数据完整推送
    final isRemoteCleared = remote.fileCount == 0 && stateStore.hasBaselines;
    if (isRemoteCleared) {
      debugPrint('远端元数据为空且本地留有基线，按重新关联处理');
      stateStore.clearSyncBaselines();
      _snapshotCache.clear();
    }

    // 本地书库整体丢失（数据库被重建、初始化未完成）时不能推导删除：
    // 此时本地「没有实体」不是用户删除，推上去就会清空云端全部书籍与章节
    final bool libraryLooksLost = await _libraryLooksLost();

    final outcome = await merger.merge(
      remote: remote.combined,
      baselineKeys: _effectiveBaselineKeys(),
      allowBaselineDeletions: !libraryLooksLost,
    );

    // 先安置被移除实体的正文文件，再删除实体本身
    final removalCount = await _applyRemovals(outcome);
    await _applyUpserts(outcome);
    final uploadedFileCount = await _pushMerged(outcome.merged, remote);
    // 缓存只在同步完整跑完时落盘，失败中断时下轮仍按远端真实内容校正
    await _snapshotCache.save();

    // 基线更新为本次合并后的存活实体，未成功完成同步时不会走到这里
    stateStore.setEntityBaselines(outcome.aliveKeys);

    return MetadataSyncResult(
      upsertCount: outcome.localUpserts.values.fold(
        0,
        (sum, items) => sum + items.length,
      ),
      removalCount: removalCount,
      uploadedFileCount: uploadedFileCount,
      remoteFileCount: remote.fileCount,
      deletedBookUuids: deletedBookUuidsOf(outcome.merged),
      deletedDictIds: deletedDictIdsOf(outcome.merged),
      deletedThemeIds: deletedThemeIdsOf(outcome.merged),
      cacheHitCount: _snapshotCache.hitCount - hitBefore,
      cacheMissCount: _snapshotCache.missCount - missBefore,
    );
  }

  // ================= 删除判定修正 =================

  /// 构造供合并器使用的实体基线
  ///
  /// 元数据同步先于正文文件同步：远端词典/主题实体在本轮合并结束后就会写进
  /// 实体基线，而对应的 JSON 文件要到下一阶段才下载。若本轮同步因风险确认、
  /// 网络失败或退出而中止，下一次同步会看到「基线中有、本地文件却不存在」，
  /// 从而把它误判成用户删除，进而把云端文件也一并删掉，词典就再也同步不过来。
  ///
  /// 词典与主题的本地实体完全由磁盘文件推导，因此可借助文件层的同步基线区分
  /// 两种缺失：文件基线中留有记录说明该文件曾在本机落盘，此时缺失才可能是真正的删除；
  /// 没有记录说明文件从未下载成功，本次不参与删除判定，交给文件层继续补齐。
  /// 其它集合仍沿用原基线，保持既有删除语义。
  Map<String, Set<String>> _effectiveBaselineKeys() {
    final baselines = <String, Set<String>>{
      for (final entry in stateStore.entityBaselines.entries)
        entry.key: Set<String>.of(entry.value),
    };
    final fileBaselines = stateStore.baselines;

    void keepOnlyLanded(String collection, String Function(String) fileKeyOf) {
      final keys = baselines[collection];
      if (keys == null || keys.isEmpty) return;
      baselines[collection] = keys
          .where((id) => fileBaselines.containsKey(fileKeyOf(id)))
          .toSet();
    }

    keepOnlyLanded(kDictsCollection, dictSyncKeyOf);
    keepOnlyLanded(kThemesCollection, themeSyncKeyOf);
    return baselines;
  }

  /// 判断本地书库是否整体丢失
  ///
  /// 判断依据是「本地书籍表为空，但书库目录下仍有书籍文件夹」：
  /// - 数据库被重建、迁移或初始化未完成时，表里读不到任何书，磁盘上的稿件却还在；
  /// - 用户真的把书删光时，删除流程会把书籍文件夹移入回收站，目录下不会留下文件夹。
  ///
  /// 只有前者需要跳过删除判定，后者必须照常把删除记录推到云端，否则云端数据
  /// 会在下一轮同步被还原回本地。
  Future<bool> _libraryLooksLost() async {
    final int bookCount = (await DriftStore.instance.allBooks()).length;
    if (bookCount > 0) return false;

    final String booksPath = await AppPaths.instance.getBooksPath();
    final Directory booksDir = Directory(booksPath);
    if (!await booksDir.exists()) return false;

    try {
      await for (final entity in booksDir.list(followLinks: false)) {
        if (entity is! Directory) continue;
        final String name = entity.path.split(Platform.pathSeparator).last;
        // 隐藏目录与临时目录不代表书库内容
        if (name.isEmpty || name.startsWith('.')) continue;
        debugPrint('[MetadataSync] 书籍表为空但书库目录仍有书籍文件夹: $name，'
            '本轮跳过删除判定');
        return true;
      }
    } on FileSystemException catch (e) {
      // 目录无法读取时无法判断，按正常删除处理，避免删除记录永远推不上去
      debugPrint('[MetadataSync] 检查书库目录失败: $e');
      return false;
    }
    return false;
  }

  // ================= 远端读取 =================

  /// 确定本轮使用的远端元数据目录
  ///
  /// 新目录里没有任何书籍元数据、而旧目录里有时，说明这是改名前的云端数据，
  /// 本轮直接沿用旧目录，避免把空的新目录当成「远端暂无数据」而重新上传
  Future<void> _resolveMetaDir() async {
    _metaDir = kMetadataDirName;
    try {
      final legacyEntries = await storage.listFilesWithMeta(
        storage.remotePathOf('$kLegacyMetadataDirName/$kBooksMetaSubDirName'),
      );
      if (legacyEntries.isEmpty) return;
      final entries = await storage.listFilesWithMeta(_booksMetaDirPath);
      if (entries.isNotEmpty) return;
      _metaDir = kLegacyMetadataDirName;
      debugPrint('远端元数据位于旧目录 $kLegacyMetadataDirName，本轮沿用旧目录');
    } catch (e) {
      // 旧目录不存在或列举失败都按新目录处理，探测失败不影响同步主流程
      _metaDir = kMetadataDirName;
      debugPrint('探测旧元数据目录失败，按新目录处理: $e');
    }
  }

  /// 读取远端全部元数据文件
  Future<_RemoteMetadata> _loadRemote() async {
    await _resolveMetaDir();
    final global = await _readSnapshot(kGlobalMetadataFileName);
    final perBook = <String, MetadataSnapshot>{};

    // 带 ETag 列举：与上一轮一致的书籍元数据直接复用本地缓存，不再下载
    final bookEntries = await storage.listFilesWithMeta(_booksMetaDirPath);
    final validPaths = <String>{};
    for (final entry in bookEntries) {
      final fileName = entry.key;
      if (!fileName.endsWith('.gz')) continue;
      final bookUuid = fileName.substring(0, fileName.length - '.gz'.length);
      final relativePath = '$kBooksMetaSubDirName/$fileName';
      validPaths.add('$_metaDir/$relativePath');
      final snapshot = await _readSnapshot(
        relativePath,
        contentId: entry.contentId,
      );
      if (snapshot != null) perBook[bookUuid] = snapshot;
    }
    // 远端已删除的书籍不再保留缓存，避免缓存只增不减
    _snapshotCache.retainOnly(validPaths);

    // 元数据缺失时会被当作「远端暂无数据」而不报错，此处记录实际读到的内容便于排查
    final entityCount = perBook.values.fold(
      0,
      (sum, snapshot) =>
          sum +
          snapshot.collections.values.fold(
            0,
            (inner, data) => inner + data.entities.length,
          ),
    );
    debugPrint(
      '远端元数据：书籍文件 ${perBook.length} 个，'
      '全局文件 ${global == null ? '缺失' : '存在'}，实体 $entityCount 条',
    );

    return _RemoteMetadata(
      global: global ?? MetadataSnapshot.empty,
      perBook: perBook,
      combined: _combine(global ?? MetadataSnapshot.empty, perBook.values),
      fileCount: perBook.length + (global == null ? 0 : 1),
    );
  }

  /// 读取单个元数据文件，文件不存在或内容损坏时返回 null
  ///
  /// 内容损坏按「本轮跳过该文件」处理，而不是让异常冒到同步主流程：
  /// 远端文件被改坏后会一直存在，抛异常等于每一轮都停在同一个文件上，
  /// 同步永久无法继续。跳过只会让这一份远端元数据本轮不参与合并，
  /// 本地数据不会因此被当成「远端已删除」而清理，下一轮仍会重试读取
  Future<MetadataSnapshot?> _readSnapshot(
    String relativePath, {
    String? contentId,
  }) async {
    final path = '$_metaDir/$relativePath';
    if (contentId != null) {
      final cached = _snapshotCache.read(path, contentId);
      if (cached != null) {
        final snapshot = _tryDecodeSnapshot(cached, path);
        // 缓存解析失败说明本地缓存已损坏，回落到真实下载而不是继续复用坏字节
        if (snapshot != null) return snapshot;
      }
    }

    final bytes = await storage.downloadBytesIfExists(
      storage.remotePathOf(path),
    );
    if (bytes == null) return null;
    final snapshot = _tryDecodeSnapshot(bytes, path);
    // 解析成功才写缓存，避免把坏内容写进缓存后长期复用
    if (snapshot != null && contentId != null) {
      _snapshotCache.write(path, contentId, bytes);
    }
    return snapshot;
  }

  /// 解析单份元数据快照，内容损坏时返回 null 并记录日志
  MetadataSnapshot? _tryDecodeSnapshot(List<int> bytes, String path) {
    try {
      return MetadataSnapshot.fromBytes(bytes);
    } catch (error) {
      debugPrint('元数据文件解析失败，本轮跳过: $path, 错误: $error');
      return null;
    }
  }

  /// 把分散的文件快照合并为一个整体快照
  static MetadataSnapshot _combine(
    MetadataSnapshot global,
    Iterable<MetadataSnapshot> perBook,
  ) {
    final collections = <String, MetadataCollectionData>{};

    void mergeIn(MetadataSnapshot snapshot) {
      for (final entry in snapshot.collections.entries) {
        final existing = collections[entry.key];
        collections[entry.key] = existing == null
            ? entry.value
            : MetadataCollectionData(
                entities: [...existing.entities, ...entry.value.entities],
                tombstones: [...existing.tombstones, ...entry.value.tombstones],
              );
      }
    }

    mergeIn(global);
    for (final snapshot in perBook) {
      mergeIn(snapshot);
    }

    return MetadataSnapshot(collections: collections);
  }

  // ================= 本地落地 =================

  /// 将合并结果写回本地
  Future<void> _applyUpserts(MetadataMergeOutcome outcome) async {
    for (final type in kMetadataEntityTypes) {
      final rawEntities = outcome.localUpserts[type.name];
      if (rawEntities == null || rawEntities.isEmpty) continue;

      // 同一批次内可能出现标识重复的实体（云端文件里同一实体被写入多次），
      // 归一化为「标识 → 实体」后只保留最后一条，避免落库时主键或唯一索引冲突；
      // 标识为空的实体无法与本地记录对应，跳过以免插入一条空标识的重复数据。
      final byKey = <String, Map<String, dynamic>>{};
      for (final entity in rawEntities) {
        final key = type.keyOf(entity);
        if (key.isEmpty) continue;
        byKey[key] = entity;
      }
      if (byKey.isEmpty) continue;

      final entities = byKey.values.toList();
      await DriftStore.instance.runTxn(() async {
        await type.putAll(entities);
      });
    }
  }

  /// 移除本地已被删除的实体，并安置其正文文件
  ///
  /// 正文文件统一移入回收站，避免删除动作直接抹掉稿件内容
  Future<int> _applyRemovals(MetadataMergeOutcome outcome) async {
    var removalCount = 0;

    for (final type in kMetadataEntityTypes) {
      final entities = outcome.localRemovals[type.name];
      if (entities == null || entities.isEmpty) continue;

      // 正文或书籍文件夹没能安置到回收站的实体不能删：删掉元数据只会留下
      // 无主文件，书架上又看不到，用户既找不回也没法清理。
      // 这类实体保留在本地，下一轮同步会再尝试安置一次。
      final Set<String> strandedKeys =
          await _disposeRemovedContent(type.name, entities);

      final keys = {
        for (final entity in entities)
          if (!strandedKeys.contains(type.keyOf(entity))) type.keyOf(entity),
      };
      if (keys.isEmpty) {
        debugPrint('[MetadataSync] ${type.name} 有 ${entities.length} 个实体'
            '未能移入回收站，本轮保留本地数据');
        continue;
      }

      try {
        await DriftStore.instance.runTxn(() async {
          await type.deleteByKeys(keys);
        });
      } catch (e) {
        // 正文与文件夹已经安置进回收站，记录却没删掉：库里仍指向原路径，
        // 用户点开章节就是空白；下一轮同步再搬一次也会因为源文件已不在而失败，
        // 于是这些内容永远停在回收站里、书架上也看不到入口。
        // 这里把本轮已安置的部分搬回原位，让整批删除失败时不生效。
        debugPrint('[MetadataSync] ${type.name} 删除本地记录失败，正在撤销回收: $e');
        await _undoDisposedContent(type.name, [
          for (final entity in entities)
            if (keys.contains(type.keyOf(entity))) entity,
        ]);
        rethrow;
      }
      removalCount += keys.length;
    }

    return removalCount;
  }

  // ================= 正文安置 =================

  /// 在删除实体前安置其正文文件
  ///
  /// 返回未能成功安置的实体标识，返回空集合表示全部安置完成。
  Future<Set<String>> _disposeRemovedContent(
    String collection,
    List<Map<String, dynamic>> entities,
  ) async {
    switch (collection) {
      case kChaptersCollection:
        return _recycleChapters(entities);
      case kSettingItemsCollection:
        return _recycleSettingItems(entities);
      case kBooksCollection:
        return _recycleBooks(entities);
      default:
        return const <String>{};
    }
  }

  /// 将章节正文移入回收站
  Future<Set<String>> _recycleChapters(
    List<Map<String, dynamic>> entities,
  ) async {
    final worksPath = await AppPaths.instance.getBooksPath();
    final recycleService = RecycleItemService.instance;
    final titleByBookUuid = await _bookTitles();
    final nameByVolumeUuid = await _volumeNames();
    final stranded = <String>{};
    for (final json in entities) {
      final chapter = ChapterModel.fromJson(json);
      final bookTitle = titleByBookUuid[chapter.bookUuid];
      // 书本轮也在删除时，整个文件夹已随书移入回收站，正文无需单独安置
      if (bookTitle == null || chapter.filePath.isEmpty) continue;
      final bool moved = await recycleService.moveChapterToRecycleBin(
        chapter: chapter,
        bookTitle: bookTitle,
        volumeName: nameByVolumeUuid[chapter.volumeUuid] ?? '',
        chapterFilePath: _joinPath([
          worksPath,
          bookTitle,
          'chapters',
          relativePathToPlatform(chapter.filePath),
        ]),
      );
      // 章节已移入回收站，其光标位置缓存不再有意义
      if (moved) {
        await ChapterCursorCacheService.instance.removeChapter(
          bookUuid: chapter.bookUuid,
          chapterUuid: chapter.uuid,
        );
      } else {
        // 正文没能移入回收站：保留章节元数据，避免正文变成无主文件
        debugPrint('章节正文移入回收站失败，保留章节元数据: ${chapter.uuid}');
        stranded.add(chapter.uuid);
      }
    }
    return stranded;
  }

  /// 将设定项正文移入回收站
  Future<Set<String>> _recycleSettingItems(
    List<Map<String, dynamic>> entities,
  ) async {
    final worksPath = await AppPaths.instance.getBooksPath();
    final recycleService = RecycleItemService.instance;
    final titleByBookUuid = await _bookTitles();
    final nameByGroupUuid = await _settingGroupNames();
    final stranded = <String>{};
    for (final json in entities) {
      final item = SettingItemModel.fromJson(json);
      final bookTitle = titleByBookUuid[item.bookUuid];
      // 书本轮也在删除时，整个文件夹已随书移入回收站，设定文件无需单独安置
      if (bookTitle == null || item.filePath.isEmpty) continue;
      final bool moved = await recycleService.moveSettingItemToRecycleBin(
        item: item,
        bookTitle: bookTitle,
        groupName: nameByGroupUuid[item.groupUuid] ?? '',
        itemFilePath: _joinPath([
          worksPath,
          bookTitle,
          'settings',
          relativePathToPlatform(item.filePath),
        ]),
      );
      // 设定项已移入回收站，其上次编辑节点缓存不再有意义
      if (moved) {
        await OutlineLastEditCacheService.instance.removeSettingItem(
          bookUuid: item.bookUuid,
          settingItemUuid: item.uuid,
        );
      } else {
        // 设定文件没能移入回收站：保留设定项元数据，避免文件变成无主内容
        debugPrint('设定文件移入回收站失败，保留设定项元数据: ${item.uuid}');
        stranded.add(item.uuid);
      }
    }
    return stranded;
  }

  /// 将书籍文件夹移入回收站
  ///
  /// 与本地删除书籍的做法保持一致：建立回收站记录并移动整个文件夹。
  /// 文件夹移动失败时返回该书标识，调用方据此保留书籍元数据，
  /// 避免书从书架消失、内容却留在磁盘上而无从恢复
  Future<Set<String>> _recycleBooks(
    List<Map<String, dynamic>> entities,
  ) async {
    final worksPath = await AppPaths.instance.getBooksPath();
    final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
    final stranded = <String>{};
    for (final json in entities) {
      final book = BookModel.fromJson(json);
      if (book.title.isEmpty) continue;
      final recycleFolderName = const Uuid().v4();
      try {
        final directory = Directory(_joinPath([worksPath, book.title]));
        final recycleFolderPath = _joinPath([recycleBinPath, recycleFolderName]);
        bool moved = false;
        if (await directory.exists()) {
          await directory.rename(recycleFolderPath);
          moved = true;
        }
        try {
          await DriftStore.instance.saveRecycleBin(
            RecycleBinModel.fromBookModel(book, recycleFolderName),
          );
        } catch (_) {
          // 目录已搬进回收站但回收项没写成：书架上还留着这本书的记录，
          // 内容却已经离开作品目录，回收站里又没有入口，等于彻底不可见。
          // 这里把目录搬回原位，让本轮同步维持原状、下轮重试
          if (moved) {
            try {
              await Directory(recycleFolderPath).rename(
                _joinPath([worksPath, book.title]),
              );
            } catch (moveBackError) {
              debugPrint('回收项写入失败后搬回书籍目录失败: $moveBackError');
            }
          }
          rethrow;
        }
      } catch (e) {
        // 文件夹或回收站记录没能建好：保留书籍元数据，否则书会从书架消失、
        // 内容却留在磁盘上，既没有回收站记录也找不回来
        debugPrint('书籍文件夹移入回收站失败，本轮保留书籍元数据: $e');
        stranded.add(book.uuid);
      }
    }
    return stranded;
  }

  // ================= 撤销安置 =================

  /// 撤销 [_disposeRemovedContent] 已完成的安置
  ///
  /// 仅在随后的「删除本地记录」失败时调用：把刚移入回收站的正文或书籍文件夹
  /// 搬回原位，使「安置正文 + 删除记录」这一组动作失败时整体不生效
  Future<void> _undoDisposedContent(
    String collection,
    List<Map<String, dynamic>> entities,
  ) async {
    if (entities.isEmpty) return;

    switch (collection) {
      case kChaptersCollection:
        await _undoRecycledChapters(entities);
        return;
      case kSettingItemsCollection:
        await _undoRecycledSettingItems(entities);
        return;
      case kBooksCollection:
        await _undoRecycledBooks(entities);
        return;
      default:
        return;
    }
  }

  /// 把已移入回收站的章节正文搬回原路径
  Future<void> _undoRecycledChapters(
    List<Map<String, dynamic>> entities,
  ) async {
    final worksPath = await AppPaths.instance.getBooksPath();
    final recycleService = RecycleItemService.instance;
    final titleByBookUuid = await _bookTitles();
    for (final json in entities) {
      final chapter = ChapterModel.fromJson(json);
      final bookTitle = titleByBookUuid[chapter.bookUuid];
      if (bookTitle == null || chapter.filePath.isEmpty) continue;
      try {
        final restored = await recycleService.undoRecycle(
          itemUuid: chapter.uuid,
          itemType: RecycleItemType.chapter.value,
          originalFilePath: _joinPath([
            worksPath,
            bookTitle,
            'chapters',
            relativePathToPlatform(chapter.filePath),
          ]),
        );
        if (!restored) {
          debugPrint('撤销章节回收未生效，正文仍留在回收站: ${chapter.uuid}');
        }
      } catch (e) {
        debugPrint('撤销章节回收异常: ${chapter.uuid}，$e');
      }
    }
  }

  /// 把已移入回收站的设定项正文搬回原路径
  Future<void> _undoRecycledSettingItems(
    List<Map<String, dynamic>> entities,
  ) async {
    final worksPath = await AppPaths.instance.getBooksPath();
    final recycleService = RecycleItemService.instance;
    final titleByBookUuid = await _bookTitles();
    for (final json in entities) {
      final item = SettingItemModel.fromJson(json);
      final bookTitle = titleByBookUuid[item.bookUuid];
      if (bookTitle == null || item.filePath.isEmpty) continue;
      try {
        final restored = await recycleService.undoRecycle(
          itemUuid: item.uuid,
          itemType: RecycleItemType.setting.value,
          originalFilePath: _joinPath([
            worksPath,
            bookTitle,
            'settings',
            relativePathToPlatform(item.filePath),
          ]),
        );
        if (!restored) {
          debugPrint('撤销设定项回收未生效，正文仍留在回收站: ${item.uuid}');
        }
      } catch (e) {
        debugPrint('撤销设定项回收异常: ${item.uuid}，$e');
      }
    }
  }

  /// 把已移入回收站的书籍文件夹搬回作品目录
  ///
  /// 先搬回文件夹再删除回收记录：顺序与正文一致，最坏只残留一条指向空目录的
  /// 回收记录，不会出现「书架没有、回收站也没有」的彻底丢失
  Future<void> _undoRecycledBooks(
    List<Map<String, dynamic>> entities,
  ) async {
    final worksPath = await AppPaths.instance.getBooksPath();
    final recycleBinPath = await AppPaths.instance.getRecycleBinPath();
    for (final json in entities) {
      final book = BookModel.fromJson(json);
      if (book.title.isEmpty) continue;
      try {
        // bookUuid 没有索引，无法用 where 过滤；回收站条目规模有限，
        // 全量取回后在内存中筛选即可
        final records = (await DriftStore.instance.allRecycleBins())
            .where((record) => record.bookUuid == book.uuid)
            .toList();
        if (records.isEmpty) {
          debugPrint('未找到书籍的回收记录，无法撤销: ${book.uuid}');
          continue;
        }
        final record = records.reduce(
          (a, b) => a.deletedAt.isAfter(b.deletedAt) ? a : b,
        );
        final source = Directory(
          _joinPath([recycleBinPath, record.recycleFolderName]),
        );
        final target = Directory(_joinPath([worksPath, book.title]));
        // 原位置又被占用时不覆盖，保留回收记录让用户自己选
        if (!await source.exists()) {
          debugPrint('书籍回收目录不存在，保留回收记录: ${book.uuid}');
          continue;
        }
        if (await target.exists()) {
          debugPrint('书籍原目录已被占用，保留回收记录: ${book.uuid}');
          continue;
        }
        await source.rename(target.path);
        await DriftStore.instance.deleteRecycleBin(record.id);
      } catch (e) {
        debugPrint('撤销书籍回收失败: ${book.uuid}，$e');
      }
    }
  }

  // ================= 远端回写 =================

  /// 将合并结果写回远端
  ///
  /// 内容未变化的文件不会重写，避免每次同步都产生书籍数量级的请求
  Future<int> _pushMerged(
    MetadataSnapshot merged,
    _RemoteMetadata remote,
  ) async {
    var uploaded = 0;

    // 元数据目录只在首次同步时缺失，主动建一次远好过每个文件各撞一次 404 再补建；
    // 客户端对已建目录有缓存，后续调用不会再发起请求
    await storage.ensureDirectory(
      storage.remotePathOf('$_metaDir/$kBooksMetaSubDirName'),
    );

    final global = buildGlobalSnapshot(merged);
    if (global.canonicalString() != remote.global.canonicalString()) {
      await storage.uploadBytes(
        global.toBytes(),
        storage.remotePathOf('$_metaDir/$kGlobalMetadataFileName'),
      );
      uploaded++;
    }

    // 按书籍拆分：每本书一个文件，仅改动的那本需要重写
    final perBook = splitByBook(merged);
    final bookUuids = {...perBook.keys, ...remote.perBook.keys};
    for (final bookUuid in bookUuids) {
      final snapshot = perBook[bookUuid] ?? MetadataSnapshot.empty;
      final existing = remote.perBook[bookUuid];

      if (snapshot.isEmpty) {
        // 该书的元数据已全部清理，移除远端残留文件
        if (existing != null) {
          await storage.deleteFile(
            storage.remotePathOf(
              '$_metaDir/$kBooksMetaSubDirName/$bookUuid.gz',
            ),
          );
        }
        continue;
      }

      if (existing != null &&
          snapshot.canonicalString() == existing.canonicalString()) {
        continue;
      }

      final relativePath = '$kBooksMetaSubDirName/$bookUuid.gz';
      final path = '$_metaDir/$relativePath';
      final bytes = snapshot.toBytes();
      await storage.uploadBytes(bytes, storage.remotePathOf(path));
      // 刚写入的内容与远端此刻一致，直接登记缓存，下一轮无需再下载
      final contentId = storage.contentIdOf(path);
      if (contentId != null) _snapshotCache.write(path, contentId, bytes);
      uploaded++;
    }

    return uploaded;
  }

  /// 清理已删除书籍在远端的正文目录
  ///
  /// 文件层不做删除决策，书籍被删除后其正文目录需要在此按删除记录清理。
  /// 只依据删除记录而非「不在存活列表」判断，避免在远端元数据缺失时
  /// 把仍然有效的目录一并清掉
  ///
  /// 删除远端目录不可逆，因此拆分为「查找」与「删除」两步：
  /// 先查找出确实存在、需要清理的目录供风险预检评估，确认后再执行删除
  Future<List<String>> findDeletableBookDirs(Set<String> deletedBookUuids) async {
    if (deletedBookUuids.isEmpty) return const [];

    final remoteDirs = await storage.listDirectoryNames(_booksContentDirPath);
    return [
      for (final dirName in remoteDirs)
        if (deletedBookUuids.contains(dirName)) dirName,
    ];
  }

  /// 删除指定的远端书籍正文目录
  ///
  /// 返回成功删除的目录数量；单个目录删除失败不影响其余目录
  Future<int> deleteBookDirs(List<String> dirNames) async {
    var removedCount = 0;

    for (final dirName in dirNames) {
      try {
        await storage.deleteDirectoryRecursive(
          '$_booksContentDirPath/$dirName',
        );
        removedCount++;
      } catch (e) {
        debugPrint('清理书籍正文目录失败: $dirName，$e');
      }
    }

    return removedCount;
  }

  /// 收集存在删除记录、需要清理正文目录的书籍 UUID
  static Set<String> deletedBookUuidsOf(MetadataSnapshot merged) {
    return {
      for (final tombstone in merged[kBooksCollection].tombstones)
        if (tombstone.uuid.isNotEmpty) tombstone.uuid,
    };
  }

  /// 收集存在删除记录、需要清理远端文件的自定义词典标识
  static Set<String> deletedDictIdsOf(MetadataSnapshot merged) {
    return {
      for (final tombstone in merged[kDictsCollection].tombstones)
        if (tombstone.uuid.isNotEmpty) tombstone.uuid,
    };
  }

  /// 收集存在删除记录、需要清理远端文件的自定义主题标识
  static Set<String> deletedThemeIdsOf(MetadataSnapshot merged) {
    return {
      for (final tombstone in merged[kThemesCollection].tombstones)
        if (tombstone.uuid.isNotEmpty) tombstone.uuid,
    };
  }

  /// 构建全局快照
  ///
  /// 全局文件承载全局集合的实体，以及按书籍存放集合的全部删除记录。
  /// 删除记录离开实体后无法判断所属书籍，集中存放可以保证不丢失
  static MetadataSnapshot buildGlobalSnapshot(MetadataSnapshot merged) {
    final collections = <String, MetadataCollectionData>{};

    for (final name in kGlobalCollectionNames) {
      final data = merged[name];
      if (!data.isEmpty) collections[name] = data;
    }

    for (final type in kMetadataEntityTypes) {
      if (!type.perBook) continue;
      final tombstones = merged[type.name].tombstones;
      if (tombstones.isNotEmpty) {
        collections[type.name] = MetadataCollectionData(tombstones: tombstones);
      }
    }

    return MetadataSnapshot(collections: collections);
  }

  /// 把按书籍存放的实体拆分为「每本书一个快照」
  static Map<String, MetadataSnapshot> splitByBook(MetadataSnapshot merged) {
    final perBook = <String, Map<String, MetadataCollectionData>>{};

    for (final type in kMetadataEntityTypes) {
      if (!type.perBook) continue;

      for (final entity in merged[type.name].entities) {
        final bookUuid = metadataBookUuidOf(type.name, entity);
        if (bookUuid.isEmpty) continue;

        final collections = perBook.putIfAbsent(bookUuid, () => {});
        final existing = collections[type.name] ?? MetadataCollectionData.empty;
        collections[type.name] = MetadataCollectionData(
          entities: [...existing.entities, entity],
        );
      }
    }

    return {
      for (final entry in perBook.entries)
        entry.key: MetadataSnapshot(collections: entry.value),
    };
  }

  // ================= 工具方法 =================

  /// 以当前平台的分隔符拼接路径片段
  static String _joinPath(List<String> parts) =>
      parts.join(Platform.pathSeparator);

  /// 获取书籍标题映射
  Future<Map<String, String>> _bookTitles() async {
    final books = await DriftStore.instance.allBooks();
    return {for (final book in books) book.uuid: book.title};
  }

  /// 获取分卷名称映射
  Future<Map<String, String>> _volumeNames() async {
    final volumes = await DriftStore.instance.allVolumes();
    return {for (final volume in volumes) volume.uuid: volume.name};
  }

  /// 获取设定分组名称映射
  Future<Map<String, String>> _settingGroupNames() async {
    final groups = await DriftStore.instance.allSettingGroups();
    return {for (final group in groups) group.uuid: group.name};
  }

  /// 按书籍存放的元数据目录绝对路径
  String get _booksMetaDirPath =>
      storage.remotePathOf('$_metaDir/$kBooksMetaSubDirName');

  /// 书籍正文目录的绝对路径
  String get _booksContentDirPath => storage.remotePathOf('books');
}

/// 远端元数据
class _RemoteMetadata {
  /// 全局文件快照
  final MetadataSnapshot global;

  /// 每本书的文件快照
  final Map<String, MetadataSnapshot> perBook;

  /// 所有文件合并后的整体快照
  final MetadataSnapshot combined;

  /// 从远端读取到的文件数量
  final int fileCount;

  const _RemoteMetadata({
    required this.global,
    required this.perBook,
    required this.combined,
    required this.fileCount,
  });
}
