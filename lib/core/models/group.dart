import 'package:yunmeng/core/utils/safe_time.dart';


/// 书籍分组模型
/// 
/// 用于对书籍进行分类管理，用户可以自定义分组名称
class GroupModel {
  /// 主键：0 表示新记录，由数据库自增分配
  int id = 0;

  /// 分组名称
  String name = '';

  /// 分组唯一标识符
  String uuid = '';

  /// 排序索引（用于分组在列表中的显示顺序）
  int orderIndex = 0;

  /// 创建时间
  DateTime createdAt = DateTime.now();

  /// 最后修改时间
  DateTime updatedAt = DateTime.now();

  GroupModel();

  /// 创建副本
  GroupModel copyWith({
    String? name,
    String? uuid,
    int? orderIndex,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return GroupModel()
      ..id = id
      ..name = name ?? this.name
      ..uuid = uuid ?? this.uuid
      ..orderIndex = orderIndex ?? this.orderIndex
      ..createdAt = createdAt ?? this.createdAt
      ..updatedAt = updatedAt ?? this.updatedAt;
  }

  /// 转换为 JSON
  Map<String, dynamic> toJson() {
    return {
      'uuid': uuid,
      'name': name,
      'orderIndex': orderIndex,
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': updatedAt.toIso8601String(),
    };
  }

  /// 从 JSON 创建
  factory GroupModel.fromJson(Map<String, dynamic> json) {
    return GroupModel()
      ..uuid = json['uuid'] as String? ?? ''
      ..name = json['name'] as String? ?? ''
      ..orderIndex = json['orderIndex'] as int? ?? 0
      ..createdAt = safeTime(json['createdAt'])
      ..updatedAt = safeTime(json['updatedAt']);
  }
}
