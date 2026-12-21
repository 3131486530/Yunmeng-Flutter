import 'package:flutter/foundation.dart';
import 'package:yunmeng/core/services/cloud_sync/metadata_codec.dart';
import 'package:yunmeng/core/services/cloud_sync/metadata_types.dart';

/// 删除记录的保留时长
///
/// 超过该时长后，持有旧副本的设备已不太可能再推回被删除的实体，
/// 此时可以清理记录以控制数据量
const Duration kTombstoneRetention = Duration(days: 30);

/// 元数据合并结果
class MetadataMergeOutcome {
  /// 需要写入本地的实体（集合名 → 实体 JSON 列表）
  final Map<String, List<Map<String, dynamic>>> localUpserts;

  /// 需要从本地移除的实体（集合名 → 被移除实体的 JSON 列表）
  ///
  /// 保留被移除实体本身的信息，便于调用方在删除前安置其正文文件
  final Map<String, List<Map<String, dynamic>>> localRemovals;

  /// 合并后应推送到远端的快照
  final MetadataSnapshot merged;

  /// 合并后各集合的存活实体标识，用于更新同步基线
  final Map<String, Set<String>> aliveKeys;

  const MetadataMergeOutcome({
    required this.localUpserts,
    required this.localRemovals,
    required this.merged,
    required this.aliveKeys,
  });

  /// 是否存在本地改动
  bool get hasLocalChanges =>
      localUpserts.values.any((items) => items.isNotEmpty) ||
      localRemovals.values.any((items) => items.isNotEmpty);
}

/// 元数据合并器
///
/// 对每个集合按实体做「较新者胜」的合并，并借助删除记录处理删除：
/// - 实体之间：修改时间较新的一方胜出；时间相同时按内容比较，保证两端结果一致
/// - 实体与删除记录之间：同样按时间比较，较新的一方胜出，
///   因此「删除后又恢复」的实体会因时间更新而保留
///
/// 本地的删除由同步基线推导：基线中存在、当前本地不存在的实体即视为本地已删除，
/// 无需在应用的各删除路径上埋点
class MetadataMerger {
  const MetadataMerger();

  /// 执行一次元数据合并
  ///
  /// [remote] 远端快照
  /// [baselineKeys] 上次同步完成时各集合的存活实体标识
  /// [allowBaselineDeletions] 为 false 时不推导任何本地删除，只做
  /// 「远端 → 本地」的补齐。调用方在判定本地数据库疑似重建（或整体丢失）时
  /// 传入 false，避免把「本地没有实体」当成用户删除而清空云端数据。
  Future<MetadataMergeOutcome> merge({
    required MetadataSnapshot remote,
    required Map<String, Set<String>> baselineKeys,
    bool allowBaselineDeletions = true,
  }) async {
    final now = DateTime.now();
    final upserts = <String, List<Map<String, dynamic>>>{};
    final removals = <String, List<Map<String, dynamic>>>{};
    final mergedCollections = <String, MetadataCollectionData>{};
    final aliveKeys = <String, Set<String>>{};

    // 第一阶段：先读出每个集合的本地实体，把「读取/解析失败」与「真的为空」
    // 区分开。删除判定会直接向云端推送删除记录，误判一次就会清掉有效数据。
    final localByType = <String, List<Map<String, dynamic>>>{};
    final loadFailedTypes = <String>{};
    for (final type in kMetadataEntityTypes) {
      List<Map<String, dynamic>> entities;
      try {
        entities = await type.loadAll();
        // 标识解析同样可能因脏数据抛错，提前校验，避免合并中途抛出中断整轮同步
        for (final entity in entities) {
          type.keyOf(entity);
        }
      } catch (e) {
        // 读取失败不能等价于「实体已被全部删除」：这里只做「远端 → 本地」的补齐，
        // 不推导任何删除，避免把读取异常当成删除清掉云端数据
        debugPrint('[MetadataMerger] 读取本地 ${type.name} 失败，本轮跳过删除判定: $e');
        entities = const [];
        loadFailedTypes.add(type.name);
      }
      localByType[type.name] = entities;
    }

    // 第二阶段：删除判定只在两种情况下降级为「仅远端 → 本地补齐」，
    // 其余情况一律照常推导删除：
    // 1. 调用方判定本地书库整体丢失（数据库被重建/初始化未完成）；
    // 2. 该集合本轮读取或标识解析失败。
    //
    // 不再用「多个集合同时为空」这类数量启发式：用户删光所有书、清空所有卷章时
    // 同样会出现多个集合同时为空，一旦降级跳过，删除记录就永远推不上去，
    // 云端数据会在下一轮同步被还原回本地，表现为「删掉的书/卷/章自己复活」。
    if (!allowBaselineDeletions) {
      debugPrint(
        '[MetadataMerger] 调用方判定本地书库整体丢失，本轮跳过删除判定，仅按远端结果补齐',
      );
    }

    for (final type in kMetadataEntityTypes) {
      final baseline = baselineKeys[type.name] ?? const <String>{};
      final localEntities =
          localByType[type.name] ?? const <Map<String, dynamic>>[];
      final bool skipBaselineDeletions =
          !allowBaselineDeletions || loadFailedTypes.contains(type.name);

      final result = mergeCollection(
        type: type,
        localEntities: localEntities,
        remoteData: remote[type.name],
        baselineKeys: baseline,
        now: now,
        allowBaselineDeletions: !skipBaselineDeletions,
      );

      if (result.upserts.isNotEmpty) upserts[type.name] = result.upserts;
      if (result.removals.isNotEmpty) removals[type.name] = result.removals;
      aliveKeys[type.name] = result.aliveKeys;

      if (!result.data.isEmpty) mergedCollections[type.name] = result.data;
    }

    return MetadataMergeOutcome(
      localUpserts: upserts,
      localRemovals: removals,
      merged: MetadataSnapshot(collections: mergedCollections),
      aliveKeys: aliveKeys,
    );
  }

  /// 合并单个集合
  ///
  /// 该方法是合并的最小单元，不依赖数据库，便于独立验证
  CollectionMergeResult mergeCollection({
    required MetadataEntityType type,
    required List<Map<String, dynamic>> localEntities,
    required MetadataCollectionData remoteData,
    required Set<String> baselineKeys,
    required DateTime now,
    bool allowBaselineDeletions = true,
  }) {
    final localByKey = {
      for (final entity in localEntities) type.keyOf(entity): entity,
    };
    final remoteByKey = {
      for (final entity in remoteData.entities) type.keyOf(entity): entity,
    };

    // 删除记录：以远端记录为基础，并补上本地新发生的删除
    final tombstones = <String, DateTime>{};
    for (final tombstone in remoteData.tombstones) {
      final existing = tombstones[tombstone.uuid];
      if (existing == null || tombstone.deletedAt.isAfter(existing)) {
        tombstones[tombstone.uuid] = tombstone.deletedAt;
      }
    }
    // 基线中存在、当前本地不存在，说明本地删除了该实体
    if (allowBaselineDeletions) {
      for (final key in baselineKeys) {
        if (key.isEmpty || localByKey.containsKey(key)) continue;
        final previous = tombstones[key];
        // 本地新推导出的删除记录不能把远端更晚的删除时间往回拨：设备时钟偏慢时
        // 直接取 now 会让删除时间落后于实体自身的修改时间，第三台设备合并时
        // 会把这个已删除的实体重新复活。
        tombstones[key] =
            previous == null || now.isAfter(previous) ? now : previous;
      }
    }

    final upserts = <Map<String, dynamic>>[];
    final removals = <Map<String, dynamic>>[];
    final aliveEntities = <Map<String, dynamic>>[];
    final aliveKeys = <String>{};

    final allKeys = <String>{
      ...localByKey.keys,
      ...remoteByKey.keys,
      ...tombstones.keys,
    };

    for (final key in allKeys) {
      final local = localByKey[key];
      final remoteEntity = remoteByKey[key];
      final winner = _pickEntity(local, remoteEntity);

      // 删除记录与实体按时间比较，较新的一方胜出
      final deletedAt = tombstones[key];
      final isDeleted =
          winner == null ||
          (deletedAt != null &&
              !metadataUpdatedAtOf(winner).isAfter(deletedAt));

      if (isDeleted) {
        // 实体被删除：本地若存在则移除，删除记录保留以便传达给其他设备
        if (local != null) removals.add(local);
        continue;
      }

      // 实体胜出：删除记录不再需要保留，并作为存活实体继续参与同步
      tombstones.remove(key);
      final mergedEntity = _mergeOrderFields(
        local: local,
        remote: remoteEntity,
        winner: winner,
        orderFields: type.orderFields,
      );
      aliveEntities.add(mergedEntity);
      aliveKeys.add(key);

      // 本地与合并结果不一致时才需要写回
      if (local == null ||
          canonicalEntityOf(local) != canonicalEntityOf(mergedEntity)) {
        upserts.add(mergedEntity);
      }
    }

    // 清理过期的删除记录
    final retainedTombstones = <MetadataTombstone>[
      for (final entry in tombstones.entries)
        if (now.difference(entry.value) < kTombstoneRetention)
          MetadataTombstone(uuid: entry.key, deletedAt: entry.value),
    ];

    return CollectionMergeResult(
      data: MetadataCollectionData(
        entities: aliveEntities,
        tombstones: retainedTombstones,
      ),
      upserts: upserts,
      removals: removals,
      aliveKeys: aliveKeys,
    );
  }

  /// 在两个实体中选出胜者
  ///
  /// 优先比较修改时间；时间相同时按规范化内容比较，
  /// 使两端对同一冲突得到相同结论
  Map<String, dynamic>? _pickEntity(
    Map<String, dynamic>? local,
    Map<String, dynamic>? remote,
  ) {
    if (local == null) return remote;
    if (remote == null) return local;

    final localTime = metadataUpdatedAtOf(local);
    final remoteTime = metadataUpdatedAtOf(remote);
    final comparison = localTime.compareTo(remoteTime);
    if (comparison != 0) return comparison > 0 ? local : remote;

    return canonicalEntityOf(local).compareTo(canonicalEntityOf(remote)) >= 0
        ? local
        : remote;
  }

  /// 合并实体的顺序字段
  ///
  /// 内容字段沿用 [winner]，顺序字段取顺序调整时间较新的一方，
  /// 使调整顺序既能同步，又不会因修改时间变化影响其他字段的合并结果
  Map<String, dynamic> _mergeOrderFields({
    required Map<String, dynamic>? local,
    required Map<String, dynamic>? remote,
    required Map<String, dynamic> winner,
    required List<String> orderFields,
  }) {
    if (orderFields.isEmpty || local == null || remote == null) return winner;

    final localOrderAt = metadataOrderUpdatedAtOf(local);
    final remoteOrderAt = metadataOrderUpdatedAtOf(remote);
    final comparison = localOrderAt.compareTo(remoteOrderAt);

    final Map<String, dynamic> orderSource;
    if (comparison > 0) {
      orderSource = local;
    } else if (comparison < 0) {
      orderSource = remote;
    } else {
      // 时间相同时按排序字段的规范化内容比较，保证两端得到相同结论
      final localOrder = _canonicalOrderFieldsOf(local, orderFields);
      final remoteOrder = _canonicalOrderFieldsOf(remote, orderFields);
      orderSource = localOrder.compareTo(remoteOrder) >= 0 ? local : remote;
    }

    final merged = Map<String, dynamic>.of(winner);
    for (final field in orderFields) {
      if (orderSource.containsKey(field)) merged[field] = orderSource[field];
    }
    // 记录本次采用的顺序时间，供后续合并继续比较
    merged[kOrderUpdatedAtField] = metadataOrderUpdatedAtOf(
      orderSource,
    ).toIso8601String();
    return merged;
  }

  /// 生成仅包含顺序字段的规范化字符串
  static String _canonicalOrderFieldsOf(
    Map<String, dynamic> entity,
    List<String> orderFields,
  ) {
    final fields = <String, dynamic>{
      for (final field in orderFields)
        if (entity.containsKey(field)) field: entity[field],
    };
    return canonicalEntityOf(fields);
  }
}

/// 单个集合的合并结果
class CollectionMergeResult {
  /// 合并后的集合数据
  final MetadataCollectionData data;

  /// 需要写入本地的实体
  final List<Map<String, dynamic>> upserts;

  /// 需要从本地移除的实体
  final List<Map<String, dynamic>> removals;

  /// 存活实体的标识
  final Set<String> aliveKeys;

  const CollectionMergeResult({
    required this.data,
    required this.upserts,
    required this.removals,
    required this.aliveKeys,
  });
}
