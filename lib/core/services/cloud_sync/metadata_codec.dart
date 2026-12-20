import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// 解码策略：远端元数据属于外部输入，任何解压/JSON 结构问题都收敛成
// MetadataDecodeException 由上层跳过该文件；单条墓碑记录字段非法时只丢该条，
// 不允许整份快照因一条坏数据而作废，否则坏文件会让每轮同步重复失败。

/// 元数据文件的格式版本
const int kMetadataFormatVersion = 1;

/// 远端元数据存放目录
///
/// 位于同步根目录下的内部目录，不参与正文文件的同步
const String kMetadataDirName = '.yunmeng/meta';

/// 改名前的远端元数据目录
///
/// 老用户的云端元数据仍在这里，读取时若新目录没有内容则回退到本目录，
/// 写入继续沿用实际读到的目录，避免新目录只写入增量后旧数据被当成已删除
const String kLegacyMetadataDirName = '.quickwrite/meta';

/// 全局元数据文件名（存放不隶属于某本书的集合）
const String kGlobalMetadataFileName = 'global.json.gz';

/// 单个书籍的元数据文件名
const String kBookMetadataFileName = 'book.json.gz';

/// 单个集合在快照中的数据
///
/// 实体记录当前有效的元数据，墓碑记录已发生的删除。
/// 缺少墓碑时无法区分「远端删除了该实体」与「该实体本地新增、尚未上传」，
/// 前者会在合并时被误判为新增而复活
class MetadataCollectionData {
  /// 实体列表，每项为对应模型的完整 JSON
  final List<Map<String, dynamic>> entities;

  /// 墓碑列表
  final List<MetadataTombstone> tombstones;

  const MetadataCollectionData({
    this.entities = const [],
    this.tombstones = const [],
  });

  /// 空数据
  static const MetadataCollectionData empty = MetadataCollectionData();

  /// 是否存在任何内容
  bool get isEmpty => entities.isEmpty && tombstones.isEmpty;

  Map<String, dynamic> toJson() => {
    'entities': entities,
    'tombstones': tombstones.map((item) => item.toJson()).toList(),
  };

  factory MetadataCollectionData.fromJson(Map<String, dynamic> json) {
    final entities = <Map<String, dynamic>>[];
    final rawEntities = json['entities'];
    if (rawEntities is List) {
      for (final item in rawEntities) {
        if (item is Map<String, dynamic>) entities.add(item);
      }
    }

    final tombstones = <MetadataTombstone>[];
    final rawTombstones = json['tombstones'];
    if (rawTombstones is List) {
      for (final item in rawTombstones) {
        if (item is Map<String, dynamic>) {
          // 单条删除记录字段异常时丢弃该条，其余集合仍可正常参与合并
          final tombstone = MetadataTombstone.tryFromJson(item);
          if (tombstone != null) tombstones.add(tombstone);
        }
      }
    }

    return MetadataCollectionData(entities: entities, tombstones: tombstones);
  }
}

/// 元数据快照解析失败
///
/// 表示远端元数据文件无法解压或不是合法的 JSON 结构，属于「单个文件损坏」，
/// 由调用方决定跳过该文件还是提示用户，避免异常直接打断整轮同步
class MetadataDecodeException implements Exception {
  /// 失败原因
  final String message;

  const MetadataDecodeException(this.message);

  @override
  String toString() => '元数据解析失败: $message';
}

/// 元数据快照
///
/// 一个快照对应远端的一个元数据文件，可同时承载多个集合，
/// 便于把一本书的书籍信息、分卷、章节、设定等存放在同一个文件中
class MetadataSnapshot {
  /// 格式版本
  final int version;

  /// 集合名 → 集合数据
  final Map<String, MetadataCollectionData> collections;

  const MetadataSnapshot({
    this.version = kMetadataFormatVersion,
    this.collections = const {},
  });

  /// 空快照
  static const MetadataSnapshot empty = MetadataSnapshot();

  /// 获取指定集合的数据，不存在时返回空数据
  MetadataCollectionData operator [](String collection) =>
      collections[collection] ?? MetadataCollectionData.empty;

  /// 是否存在任何内容
  bool get isEmpty => collections.values.every((data) => data.isEmpty);

  /// 生成仅包含指定集合的快照
  MetadataSnapshot only(Set<String> names) {
    return MetadataSnapshot(
      collections: {
        for (final entry in collections.entries)
          if (names.contains(entry.key)) entry.key: entry.value,
      },
    );
  }

  /// 序列化为压缩后的字节内容
  ///
  /// 元数据中的新增章节等改动较为频繁，压缩可以显著降低重复上传的数据量
  Uint8List toBytes() {
    final jsonMap = <String, dynamic>{
      'version': version,
      'collections': collections.map(
        (name, data) => MapEntry(name, data.toJson()),
      ),
    };
    return Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(jsonMap))));
  }

  /// 从压缩后的字节内容反序列化
  factory MetadataSnapshot.fromBytes(List<int> bytes) {
    if (bytes.isEmpty) return MetadataSnapshot.empty;

    // 远端文件可能被外部工具改写、上传中断或写入不完整。
    // 解压与 JSON 解析统一在这里收敛为可识别的异常，交给同步流程按
    // 「单个文件损坏」处理；若直接抛出原始异常，每一轮同步都会读到
    // 同一份坏文件而永久失败
    final Map<String, dynamic> jsonMap;
    try {
      final decoded = jsonDecode(utf8.decode(gzip.decode(bytes)));
      if (decoded is! Map<String, dynamic>) {
        throw const MetadataDecodeException('快照根节点不是 JSON 对象');
      }
      jsonMap = decoded;
    } on MetadataDecodeException {
      rethrow;
    } catch (error) {
      throw MetadataDecodeException('快照解压或解析失败: $error');
    }

    final collections = <String, MetadataCollectionData>{};
    final rawCollections = jsonMap['collections'];
    if (rawCollections is Map) {
      for (final entry in rawCollections.entries) {
        final value = entry.value;
        if (value is Map<String, dynamic>) {
          collections[entry.key as String] = MetadataCollectionData.fromJson(
            value,
          );
        }
      }
    }

    // 版本字段若被写成字符串或其它类型，按当前格式版本处理，不因此拒绝整份快照
    final rawVersion = jsonMap['version'];
    return MetadataSnapshot(
      version: rawVersion is int ? rawVersion : kMetadataFormatVersion,
      collections: collections,
    );
  }

  /// 生成快照的规范化字符串
  ///
  /// 集合、实体的字段与删除记录均按名称排序，使内容相同即得到相同的字符串，
  /// 用于判断远端文件是否真的需要重写
  String canonicalString() {
    final names = collections.keys.toList()..sort();
    final buffer = StringBuffer();

    for (final name in names) {
      final data = collections[name]!;
      if (data.isEmpty) continue;

      buffer.write(name);
      final entities = data.entities.map(canonicalEntityOf).toList()..sort();
      buffer.write(entities.join('|'));

      final tombstones =
          data.tombstones
              .map((item) => '${item.uuid}@${item.deletedAt.toIso8601String()}')
              .toList()
            ..sort();
      buffer.write(tombstones.join('|'));
    }

    return buffer.toString();
  }
}

/// 生成实体的规范化字符串
///
/// 字段按名称排序后编码，消除字段顺序带来的差异，
/// 使两端对同一实体得到完全一致的结果
String canonicalEntityOf(Map<String, dynamic> entity) {
  final keys = entity.keys.toList()..sort();
  return jsonEncode({for (final key in keys) key: entity[key]});
}

/// 实体删除标记
///
/// 一旦某实体被删除，其删除记录需要在一段时间内继续参与合并，
/// 否则持有旧副本的设备会把该实体重新推回
class MetadataTombstone {
  /// 被删除实体的稳定标识
  final String uuid;

  /// 删除时间
  final DateTime deletedAt;

  const MetadataTombstone({required this.uuid, required this.deletedAt});

  Map<String, dynamic> toJson() => {
    'uuid': uuid,
    'deletedAt': deletedAt.toIso8601String(),
  };

  factory MetadataTombstone.fromJson(Map<String, dynamic> json) {
    final tombstone = tryFromJson(json);
    if (tombstone == null) {
      throw const MetadataDecodeException('删除记录字段非法');
    }
    return tombstone;
  }

  /// 容错解析删除记录，字段非法时返回 null
  ///
  /// `deletedAt` 必须能解析为 ISO 时间：外部写入或旧版本可能留下空串、
  /// 非法格式或错误类型，单条记录损坏时丢弃即可，不应让整份快照不可用
  static MetadataTombstone? tryFromJson(Map<String, dynamic> json) {
    final rawUuid = json['uuid'];
    if (rawUuid is! String || rawUuid.isEmpty) return null;

    final rawDeletedAt = json['deletedAt'];
    DateTime deletedAt;
    if (rawDeletedAt == null) {
      deletedAt = DateTime.now();
    } else if (rawDeletedAt is String) {
      final parsed = DateTime.tryParse(rawDeletedAt);
      if (parsed == null) return null;
      deletedAt = parsed;
    } else {
      return null;
    }

    return MetadataTombstone(uuid: rawUuid, deletedAt: deletedAt);
  }
}
