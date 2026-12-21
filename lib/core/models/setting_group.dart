import 'package:yunmeng/core/utils/safe_time.dart';


/// 设定分组模型
///
/// 定义了设定分组在数据库中的数据结构
/// 设定分组属于某本书籍，包含排序索引以支持拖拽排序
/// 类似于章节的分卷，是设定的分组容器
class SettingGroupModel {
  /// 主键：0 表示新记录，由数据库自增分配
  int id = 0;

  // 唯一索引字段：同一值不可重复
  String uuid = ''; // 分组唯一ID（UUID）

  /// 所属书籍 UUID
  String bookUuid = '';

  /// 分组名称
  String name = '';

  /// 排序索引（用于分组在列表中的显示顺序）
  int orderIndex = 0;

  /// 展开状态（true 表示展开，false 表示折叠）
  bool isExpanded = true;

  /// 创建时间
  DateTime createdAt = DateTime.now();

  /// 最后修改时间
  DateTime updatedAt = DateTime.now();

  SettingGroupModel(); // 默认构造函数

  /// 创建副本
  SettingGroupModel copyWith({
    String? uuid,
    String? bookUuid,
    String? name,
    int? orderIndex,
    bool? isExpanded,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return SettingGroupModel()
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
  factory SettingGroupModel.fromJson(Map<String, dynamic> json) {
    return SettingGroupModel()
      ..uuid = json['uuid'] as String? ?? ''
      ..bookUuid = json['bookUuid'] as String? ?? ''
      ..name = json['name'] as String? ?? ''
      ..orderIndex = json['orderIndex'] as int? ?? 0
      ..isExpanded = json['isExpanded'] as bool? ?? true
      ..createdAt = safeTime(json['createdAt'])
      ..updatedAt = safeTime(json['updatedAt']);
  }
}
