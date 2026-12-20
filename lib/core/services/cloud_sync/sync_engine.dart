import 'package:flutter/foundation.dart';
import 'package:yunmeng/core/data/drift_store.dart';
import 'package:yunmeng/core/services/cloud_sync/metadata_sync.dart';
import 'package:yunmeng/core/services/cloud_sync/remote_storage.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_error_text.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_models.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_planner.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_state_store.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_transfer.dart';
import 'package:yunmeng/core/services/cloud_sync/workspace_indexer.dart';

/// 云同步引擎
///
/// 负责一次同步的完整流程，分为两个阶段：
/// 1. 元数据同步：先合并书籍、章节等实体，使本地具备正确的章节结构
/// 2. 正文同步：再索引本地文件、三方比对生成差异计划并执行传输
///
/// 两个阶段必须按此顺序执行：章节正文按固定的章节顺序划分同步单元，
/// 只有两端实体结构一致，划分结果才会一致，正文比对才有意义
class SyncEngine {
  SyncEngine({
    required RemoteStorage storage,
    required SyncStateStore stateStore,
    this.indexer = const WorkspaceIndexer(),
    this.planner = const SyncPlanner(),
    this.packChapters = true,
  }) : _storage = storage,
       _stateStore = stateStore,
       _transfer = SyncTransfer(storage: storage, stateStore: stateStore),
       _metadataSync = MetadataSync(storage: storage, stateStore: stateStore);

  /// 单次同步允许的最大并发传输数
  ///
  /// 网络传输是同步耗时的主要来源，适度并发可以明显缩短整体耗时，
  /// 但并发过高容易触发网盘限流，因此保持在较小范围
  static const int _maxConcurrency = 3;

  /// 远端通信客户端
  final RemoteStorage _storage;

  /// 本机同步状态存储
  final SyncStateStore _stateStore;

  /// 本地文件索引器
  final WorkspaceIndexer indexer;

  /// 差异计划器
  final SyncPlanner planner;

  /// 传输执行器
  final SyncTransfer _transfer;

  /// 元数据同步器
  final MetadataSync _metadataSync;

  /// 是否把章节合并为归档包传输
  ///
  /// 仅坚果云这类限制请求次数的平台开启；其余平台逐章传输，
  /// 每次同步只上传改动过的章节，节省流量
  final bool packChapters;

  // ================= 差异比对 =================

  /// 生成本次同步的差异计划
  ///
  /// 仅基于当前本地实体推演，不会改动任何数据，可用于同步前的预演
  Future<SyncPlan> buildPlan() async {
    final index = await _buildIndex();
    return _buildPlanFrom(index);
  }

  // ================= 同步执行 =================

  /// 执行一次完整同步
  ///
  /// [onProgress] 用于上报正文文件的同步进度，参数依次为已处理数量与总数
  /// [onConfirmRisk] 在首次同步或影响面过大时调用，返回 false 表示用户未确认，
  /// 此时只完成元数据合并，正文传输会被中止
  Future<SyncSummary> sync({
    void Function(int done, int total)? onProgress,
    Future<bool> Function(SyncRiskAssessment risk)? onConfirmRisk,
  }) async {
    // 是否首次同步需在元数据合并前判断，合并过程本身会建立实体基线
    final isFirstSync = !_stateStore.hasBaselines;

    // 第一阶段：先合并元数据，本地实体结构就绪后再比对正文
    final metadataResult = await _metadataSync.run();

    // 被删除的词典需连带清理其远端文件，否则会在下一次同步被重新拉回
    await _applyDictDeletions(metadataResult.deletedDictIds);

    // 被删除的主题需连带清理其远端文件，否则会在下一次同步被重新拉回
    await _applyThemeDeletions(metadataResult.deletedThemeIds);

    // 第二阶段：正文同步
    final index = await _buildIndex();

    // 与计划生成共用同一次远端列举：回收站清理与差异比对都基于这份清单，
    // 避免重复请求。
    // 不再预先创建同步根目录：列举本身在目录缺失时返回空清单，
    // 而上传通道会按需创建父目录，这一层 MKCOL 属于纯粹的浪费
    final remoteFiles = await _storage.listFilesRecursive();
    final plan = _planFrom(index, remoteFiles);

    // 查找待清理的远端书籍正文目录：删除不可逆，需在执行前纳入风险预检
    final deletableBookDirs = await _metadataSync.findDeletableBookDirs(
      metadataResult.deletedBookUuids,
    );

    // 风险预检：删除云端目录、首次同步或影响面过大时交由上层决定是否继续
    final risk = SyncRiskAssessment(
      isFirstSync: isFirstSync,
      planItemCount: plan.totalCount,
      localFileCount: index.files.length,
      uploadCount: plan.uploadCount,
      downloadCount: plan.downloadCount,
      conflictCount: plan.conflictCount,
      deletedBookDirCount: deletableBookDirs.length,
    );
    if (risk.needsConfirmation &&
        (onConfirmRisk == null || !await onConfirmRisk(risk))) {
      // 未确认时不清理远端目录，保留已完成的元数据合并结果，正文留待下次同步
      await _stateStore.save();
      return SyncSummary(
        outcomes: const [],
        cancelled: true,
        risk: risk,
        metadataUpsertCount: metadataResult.upsertCount,
        metadataRemovalCount: metadataResult.removalCount,
        metadataRemoteFileCount: metadataResult.remoteFileCount,
        metadataCacheHitCount: metadataResult.cacheHitCount,
        metadataCacheMissCount: metadataResult.cacheMissCount,
      );
    }

    // 确认通过后再执行不可逆的远端清理。
    // 先按回收站记录清理具体文件，再删除整本书的正文目录
    try {
      final removedRemoteKeys = await _deleteRecycledRemoteFiles(
        remoteFiles: {for (final file in remoteFiles) file.key: file},
      );
      // 计划建立在清理前的远端清单上：刚被删掉的残留文件仍留在计划里，
      // 继续按计划下载只会拿到 404 并把本次同步标成失败，故剔除后重建计划
      final SyncPlan effectivePlan = removedRemoteKeys.isEmpty
          ? plan
          : _planFrom(
              index,
              [
                for (final file in remoteFiles)
                  if (!removedRemoteKeys.contains(file.key)) file,
              ],
            );
      final deletedBookDirCount = await _metadataSync.deleteBookDirs(
        deletableBookDirs,
      );

      // 服务端开始限流时置位，用于提前停止派发新任务
      var rateLimited = false;
      final tasks = <Future<SyncOutcome> Function()>[];
      for (final item in effectivePlan.items) {
        tasks.add(() async {
          final outcome = await _runItem(item, index);
          if (!outcome.success && outcome.rateLimited) rateLimited = true;
          return outcome;
        });
      }

      final outcomes = await _runWithLimit(
        tasks,
        _maxConcurrency,
        // 限流后不再派发新任务，已在传输的文件照常传完，
        // 没轮到的项走下面的 abortedKeys 记录，下次同步自动重新纳入
        () => rateLimited,
        onProgress: onProgress,
      );
      // 限流后不再派发新任务，计划里没轮到的那批要记下键：
      // 只报「还剩 N 个」时用户无法判断是不是某个重要文件被跳过了
      final doneKeys = {for (final outcome in outcomes) outcome.key};
      final abortedKeys = [
        for (final item in effectivePlan.items)
          if (!doneKeys.contains(item.key)) item.key,
      ];
      final integrityMissingKeys = await _applyUploadBaselines(
        effectivePlan,
        outcomes,
      );
      // 扫描阶段可能更新了章节正文的哈希缓存，统一落盘以便下次同步直接复用
      await _stateStore.save();

      return SyncSummary(
        outcomes: outcomes,
        abortedCount: effectivePlan.items.length - outcomes.length,
        abortedKeys: abortedKeys,
        metadataUpsertCount: metadataResult.upsertCount,
        metadataRemovalCount: metadataResult.removalCount,
        metadataRemoteFileCount: metadataResult.remoteFileCount,
        metadataCacheHitCount: metadataResult.cacheHitCount,
        metadataCacheMissCount: metadataResult.cacheMissCount,
        deletedBookDirCount: deletedBookDirCount,
        risk: risk,
        integrityIssueCount: integrityMissingKeys.length,
        integrityMissingKeys: integrityMissingKeys,
      );
    } catch (_) {
      // 执行阶段中途失败（远端清理、传输、基线写回任一步抛异常）时，
      // 本次已上传的文件基线与扫描得到的章节哈希缓存只存在内存里。
      // 直接抛出会让这些记录全部丢失，下次同步把已经传完的文件重新上传一遍，
      // 在坚果云这种按请求数限流的平台上很容易再次触发限流。
      // 这里先落盘再抛出，保留错误语义的同时不丢掉已完成的进度。
      try {
        await _stateStore.save();
      } catch (saveError) {
        debugPrint('同步失败后保存同步状态失败: $saveError');
      }
      rethrow;
    }
  }

  /// 只重试指定文件键的正文同步
  ///
  /// 同步报告的失败明细需要「重试这个文件」的入口。若这里复走完整 [sync]，
  /// 元数据合并、回收站清理、远端伴生文件删除都会重做一遍：用户只想补传一个
  /// 失败的章节，却要付一整轮同步的请求量，在按请求数限流的平台上很容易刚补完
  /// 又被限流。这里只重新比对一次，然后只处理点名的键，其余文件保持原样，
  /// 删除类决策一律不做。
  ///
  /// 点名但比对后已无需传输的键（两端已一致、或本地已删除）不会出现在结果里，
  /// 由上层当作「不必再重试」处理
  Future<SyncSummary> retryKeys(Iterable<String> keys) async {
    final wanted = <String>{for (final key in keys) if (key.isNotEmpty) key};
    if (wanted.isEmpty) return SyncSummary(outcomes: const <SyncOutcome>[]);

    // 重新索引与列举远端只为一件事：拿到这些键当下的真实差异，
    // 失败时留下的旧结论不能直接拿来重传
    final index = await _buildIndex();
    final remoteFiles = await _storage.listFilesRecursive();
    final plan = _planFrom(index, remoteFiles);
    // 重试只补内容，不替用户做删除决策：本地误删造成的远端删除仍交给完整
    // 同步的风险预检去确认
    final items = <SyncPlanItem>[
      for (final item in plan.items)
        if (wanted.contains(item.key) && item.action != SyncAction.deleteRemote)
          item,
    ];
    if (items.isEmpty) return SyncSummary(outcomes: const <SyncOutcome>[]);

    final outcomes = await _runWithLimit(
      <Future<SyncOutcome> Function()>[
        for (final item in items) () => _runItem(item, index),
      ],
      _maxConcurrency,
      // 重试的是用户点名的少量文件，中途被限流也要把这一批跑完：
      // 停下只会让用户点了重试却看不到结果，再点一次又撞同一道限流
      () => false,
    );
    // 上传成功同样要补写基线，否则下次同步会把同一份内容当成两端各自新增
    final missingKeys = await _applyUploadBaselines(SyncPlan(items), outcomes);
    await _stateStore.save();

    return SyncSummary(
      outcomes: outcomes,
      integrityIssueCount: missingKeys.length,
      integrityMissingKeys: missingKeys,
    );
  }

  // ================= 内部实现 =================

  /// 清理已删除词典的远端文件
  ///
  /// 词典在文件层是普通文件，而文件层不对「本地缺失」做删除决策，
  /// 因此删除后的远端副本需在元数据确认删除记录后统一清理
  Future<void> _applyDictDeletions(Set<String> deletedDictIds) async {
    if (deletedDictIds.isEmpty) return;

    for (final id in deletedDictIds) {
      try {
        await _storage.deleteFile(_storage.remotePathOf(dictSyncKeyOf(id)));
      } catch (e) {
        // 单个词典清理失败不影响其余同步，遗留的远端文件会在下次同步重试
        debugPrint('清理远端词典失败: $id，$e');
      }
    }
  }

  /// 清理已删除主题的远端文件
  ///
  /// 主题在文件层是普通文件，而文件层不对「本地缺失」做删除决策，
  /// 因此删除后的远端副本需在元数据确认删除记录后统一清理
  Future<void> _applyThemeDeletions(Set<String> deletedThemeIds) async {
    if (deletedThemeIds.isEmpty) return;

    for (final id in deletedThemeIds) {
      try {
        await _storage.deleteFile(_storage.remotePathOf(themeSyncKeyOf(id)));
      } catch (e) {
        // 单个主题清理失败不影响其余同步，遗留的远端文件会在下次同步重试
        debugPrint('清理远端主题失败: $id，$e');
      }
    }
  }

  /// 扫描本地工作区
  ///
  /// 扫描结果同时携带章节正文的哈希缓存，写回状态存储后，
  /// 下次同步即可跳过未变化章节的内容读取与哈希计算
  Future<WorkspaceIndex> _buildIndex() async {
    final index = await indexer.scan(
      baselines: _stateStore.baselines,
      cachedHashes: _stateStore.hashCache,
      packChapters: packChapters,
    );

    // 扫描结果只写入独立的哈希缓存，不改动同步基线：
    // 基线必须保持「上次同步完成时」的状态，否则本地改动会被误判为已同步
    for (final entry in index.chapterHashCache.entries) {
      final cached = entry.value;
      _stateStore.cacheLocalHash(
        key: entry.key,
        hash: cached.hash,
        size: cached.size,
        modifiedAt: cached.modifiedAt,
      );
    }
    _stateStore.pruneChapterHashCache(index.chapterHashCache.keys.toSet());

    return index;
  }

  /// 结合本地索引生成差异计划
  ///
  /// 供同步预演使用：只比对不执行，不改动任何远端或本地状态
  Future<SyncPlan> _buildPlanFrom(WorkspaceIndex index) async {
    // 目录不存在时列举返回空清单，无需为预演额外发一次建目录请求
    final remoteFiles = await _storage.listFilesRecursive();
    return _planFrom(index, remoteFiles);
  }

  /// 依据本地索引与远端清单生成差异计划
  SyncPlan _planFrom(WorkspaceIndex index, List<RemoteSyncFile> remoteFiles) {
    // 只处理能在本地定位的文件：远端存在但本地数据库尚无对应实体的文件，
    // 需等待元数据同步在本机建立实体后才能落到具体路径
    final locatableFiles = [
      for (final file in remoteFiles)
        if (index.localPathOf(file.key) != null) file,
    ];

    return planner.buildPlan(
      localFiles: index.files,
      remoteFiles: locatableFiles,
      baselines: _stateStore.baselines,
      incompleteChunkBookUuids: index.incompleteChunkBookUuids,
    );
  }

  /// 清理回收站中章节与设定项对应的远端文件
  ///
  /// 回收站只存在于本地，其中的内容不参与云同步。为让云端与本地回收状态保持一致，
  /// 每次同步会清理两类远端文件：
  /// - 仍在回收站中的项：按回收记录推导出对应的章节文件、设定文件与伴生文件
  /// - 已从回收站彻底删除的项：删除前已登记的逻辑键
  /// 从回收站恢复后记录消失，下一次同步会把文件重新上传。
  ///
  /// 返回本次确实从远端删除的键：调用方据此从同步计划中剔除已不存在的文件
  Future<Set<String>> _deleteRecycledRemoteFiles({
    required Map<String, RemoteSyncFile> remoteFiles,
  }) async {
    final deletedKeys = <String>{};
    final recycleItems = await DriftStore.instance.allRecycleItems();
    if (recycleItems.isEmpty && _stateStore.pendingRemoteDeletes.isEmpty) {
      return deletedKeys;
    }

    final chapters = await DriftStore.instance.allChapters();
    final settingItems = await DriftStore.instance.allSettingItems();

    // 数据库中仍存在的实体不参与云端清理：回收记录可能已因跨设备恢复而失效
    final chapterUuids = {for (final chapter in chapters) chapter.uuid};
    final settingItemUuids = {for (final item in settingItems) item.uuid};
    final aliveKeys = {
      for (final chapter in chapters)
        ...recycleItemRemoteKeysOf(
          isChapter: true,
          bookUuid: chapter.bookUuid,
          itemUuid: chapter.uuid,
        ),
      for (final item in settingItems)
        ...recycleItemRemoteKeysOf(
          isChapter: false,
          bookUuid: item.bookUuid,
          itemUuid: item.uuid,
        ),
    };

    final keys = <String>{};
    // 每个待清理键的「放弃时限」：远端文件在该时刻之后被改动，说明另一台设备
    // 在此期间重新上传过（典型是跨设备从回收站恢复），本机不能再把它当残留删掉，
    // 否则会把他端刚恢复的内容抹掉，且基线丢失让恢复无法再同步回来。
    final guards = <String, DateTime>{};
    void guardWith(String key, DateTime at) {
      final existing = guards[key];
      if (existing == null || at.isBefore(existing)) guards[key] = at;
    }

    for (final entry in _stateStore.pendingRemoteDeletes.entries) {
      final key = entry.key;
      // 实体已恢复时撤销登记，避免误删重新上传的云端文件
      if (aliveKeys.contains(key)) {
        _stateStore.resolveRemoteDelete(key);
        continue;
      }
      keys.add(key);
      guardWith(key, entry.value);
    }
    for (final item in recycleItems) {
      final bool alive = item.isChapter
          ? chapterUuids.contains(item.itemUuid)
          : settingItemUuids.contains(item.itemUuid);
      if (alive) continue;

      final itemKeys = recycleItemRemoteKeysOf(
        isChapter: item.isChapter,
        bookUuid: item.bookUuid,
        itemUuid: item.itemUuid,
      );
      keys.addAll(itemKeys);
      // 回收项自身的更新时间即进入回收站的时刻
      for (final key in itemKeys) {
        guardWith(key, item.updatedAt);
      }
    }

    for (final key in keys) {
      final remote = remoteFiles[key];
      // 远端不存在时无需请求，视为已清理
      if (remote != null) {
        final guard = guards[key];
        final remoteModifiedAt = remote.modifiedAt;
        if (guard != null &&
            remoteModifiedAt != null &&
            remoteModifiedAt.isAfter(
              guard.add(const Duration(seconds: 1)),
            )) {
          // 远端内容晚于本机删除动作，判定为他端恢复后重新上传：
          // 撤销登记并保留文件，让下一轮同步按正常流程重新对齐
          debugPrint('远端文件在本机回收之后被重新上传，跳过清理: $key');
          _stateStore.resolveRemoteDelete(key);
          continue;
        }
        try {
          await _storage.deleteFile(_storage.remotePathOf(key));
          deletedKeys.add(key);
          // 远端文件已删除，基线随之失效；恢复后会按新文件重新上传
          _stateStore.removeBaseline(key);
        } catch (e) {
          // 清理失败时保留登记，下次同步自动重试
          debugPrint('清理回收站对应的远端文件失败: $key，$e');
          continue;
        }
      }
      _stateStore.resolveRemoteDelete(key);
    }
    return deletedKeys;
  }

  /// 回填上传项的基线并校验上传结果
  ///
  /// 上传完成后需要记录远端的内容标识，才能在下一次同步中判断远端是否变化。
  /// 这里在全部传输结束后统一列举一次远端，用一次目录级请求换取
  /// 每个文件一次属性查询，大幅减少请求次数；
  /// 同时核对每个已上传文件是否已在远端就位，返回未能确认的数量
  Future<List<String>> _applyUploadBaselines(
    SyncPlan plan,
    List<SyncOutcome> outcomes,
  ) async {
    final uploadedKeys = <String>{
      for (final outcome in outcomes)
        if (outcome.success && outcome.action == SyncAction.upload) outcome.key,
    };
    if (uploadedKeys.isEmpty) return const [];

    // 列举失败时不直接放弃：改为逐个上传成功的文件查询属性，
    // 只要查到就把基线写上。否则基线会整体缺失，下次同步把同一份内容
    // 当成「两端各自新增」而生成内容完全相同的冲突副本。
    Map<String, RemoteSyncFile> remoteByKey = const {};
    try {
      final List<RemoteSyncFile> remoteFiles =
          await _storage.listFilesRecursive();
      remoteByKey = {for (final file in remoteFiles) file.key: file};
    } catch (e) {
      debugPrint('回读远端内容标识失败，改为逐项查询已上传文件: $e');
    }

    final itemByKey = {for (final item in plan.items) item.key: item};

    final missingKeys = <String>[];
    for (final key in uploadedKeys) {
      final local = itemByKey[key]?.local;
      if (local == null) {
        debugPrint('上传结果校验未通过，计划中缺少本地信息: $key');
        missingKeys.add(key);
        continue;
      }

      // 清单里查不到该键时逐项查询一次：
      // 既覆盖目录列举失败，也覆盖清单未包含该文件的情况
      final RemoteSyncFile? remote =
          remoteByKey[key] ?? await _queryRemoteFileInfo(key);
      if (remote == null) {
        // 远端未能查到该文件，说明上传未真正落盘
        debugPrint('上传结果校验未通过，远端缺少: $key');
        missingKeys.add(key);
        continue;
      }

      _stateStore.recordSynced(
        key: key,
        localHash: local.contentHash,
        localSize: local.size,
        localModifiedAt: local.modifiedAt,
        remoteContentId: remote.contentId,
      );
    }

    return missingKeys;
  }

  /// 查询单个远端文件的属性
  ///
  /// 目录列举失败或清单未包含该文件时用于补齐基线；文件不存在、网络异常
  /// 一律返回 null，由调用方按「未能确认」处理，不影响上传本身的结果
  Future<RemoteSyncFile?> _queryRemoteFileInfo(String key) async {
    try {
      return await _storage.fileInfo(key);
    } catch (e) {
      debugPrint('查询远端文件属性失败 $key: $e');
      return null;
    }
  }

  /// 执行单个计划项并把异常转换为执行结果
  Future<SyncOutcome> _runItem(SyncPlanItem item, WorkspaceIndex index) async {
    try {
      final copies = await _transfer.run(item, index);
      return SyncOutcome(
        key: item.key,
        action: item.action,
        success: true,
        conflictCopies: copies,
      );
    } catch (e) {
      debugPrint('同步失败 [${item.action.name}] ${item.key}: $e');
      return SyncOutcome(
        key: item.key,
        action: item.action,
        success: false,
        message: describeSyncError(e),
        rateLimited: isRemoteRateLimitError(e),
      );
    }
  }

  /// 以受限并发执行任务
  ///
  /// [shouldStop] 返回 true 时不再派发新的任务，已派发的任务会自然结束
  /// [onProgress] 在每个任务结束后上报一次处理进度
  Future<List<SyncOutcome>> _runWithLimit(
    List<Future<SyncOutcome> Function()> tasks,
    int limit,
    bool Function() shouldStop, {
    void Function(int done, int total)? onProgress,
  }) async {
    if (tasks.isEmpty) return [];

    final outcomes = <SyncOutcome>[];
    var nextIndex = 0;
    var completed = 0;
    onProgress?.call(0, tasks.length);

    Future<void> worker() async {
      while (true) {
        if (shouldStop()) return;

        final index = nextIndex++;
        if (index >= tasks.length) return;
        outcomes.add(await tasks[index]());
        onProgress?.call(++completed, tasks.length);
      }
    }

    final workerCount = limit < tasks.length ? limit : tasks.length;
    await Future.wait(List.generate(workerCount, (_) => worker()));
    return outcomes;
  }
}
