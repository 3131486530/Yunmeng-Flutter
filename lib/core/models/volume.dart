import 'package:yunmeng/core/utils/safe_time.dart';


/// 分卷模型
///
/// 定义了分卷在数据库中的数据结构
/// 分卷属于某本书籍，包含排序索引以支持拖拽排序
class VolumeModel {
  /// 主键：0 表示新记录，由数据库自增分配
  int id = 0;

  // 唯一索引字段：同一值不可重复
  String uuid = ''; // 分卷唯一ID（UUID）

  /// 所属书籍 UUID
  String bookUuid = '';

  /// 分卷名称
  String name = '';

  /// 排序索引（用于分卷在列表中的显示顺序）
  int orderIndex = 0;

  /// 展开状态（true 表示展开，false 表示折叠）
  bool isExpanded = true;

  /// 创建时间
  DateTime createdAt = DateTime.now();

  /// 最后修改时间
  DateTime updatedAt = DateTime.now();

  VolumeModel(); // 默认构造函数

  /// 创建副本
  VolumeModel copyWith({
    String? uuid,
    String? bookUuid,
    String? name,
    int? orderIndex,
    bool? isExpanded,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return VolumeModel()
      ..id = id
      ..uuid = uuid ?? this.uuid
      ..bookUuid = bookUuid ?? this.bookUuid
      ..name = name ?? this.name
      ..orderIndex = orderIndex ?? this.orderIndex
      ..isExpanded = isExpanded ?? this.isExpanded
      ..createdAt = createdAt ?? this.createdAt
      ..updatedAt = updatedAt ?? this.updatedAt;
  }

  /// 转换为 JSON（展开状态仅存本地数据库，不参与同步）
  Map<String, dynamic> toJson() {
    return {
      'uuid': uuid,
      'bookUuid': bookUuid,
      'name': name,
      'orderIndex': orderIndex,
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': updatedAt.toIso8601String(),
    };
  }

  /// 从 JSON 创建
  factory VolumeModel.fromJson(Map<String, dynamic> json) {
    return VolumeModel()
      ..uuid = json['uuid'] as String? ?? ''
      ..bookUuid = json['bookUuid'] as String? ?? ''
      ..name = json['name'] as String? ?? ''
      ..orderIndex = json['orderIndex'] as int? ?? 0
      ..isExpanded = json['isExpanded'] as bool? ?? true
      ..createdAt = safeTime(json['createdAt'])
      ..updatedAt = safeTime(json['updatedAt']);
  }
}
