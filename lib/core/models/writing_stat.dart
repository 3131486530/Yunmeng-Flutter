import 'package:yunmeng/core/utils/safe_time.dart';


/// 码字统计模型
///
/// 记录每本书每天的码字统计数据，包括净增字数与码字时长。
/// 统计页面按 (bookUuid, date) 进行聚合查询，"全部书籍"由服务层汇总得出。
class WritingStatModel {
  /// 主键：0 表示新记录，由数据库自增分配
  int id = 0;

  /// 所属书籍 UUID
  String bookUuid = '';

  /// 统计日期（已归一化为当天零点，便于按天聚合）
  DateTime date = DateTime.now();

  /// 当日净增字数（保存章节时累计字数增量，删除为负、新增为正）
  int wordsAdded = 0;

  /// 当日键盘输入字数（不含粘贴，用于计算码字速度）
  int typedWords = 0;

  /// 当日码字时长（单位：秒）
  int durationSeconds = 0;

  /// 最后更新时间
  DateTime updatedAt = DateTime.now();

  WritingStatModel(); // 默认构造函数

  /// 转换为 JSON
  Map<String, dynamic> toJson() {
    return {
      'bookUuid': bookUuid,
      'date': date.toIso8601String(),
      'wordsAdded': wordsAdded,
      'typedWords': typedWords,
      'durationSeconds': durationSeconds,
      'updatedAt': updatedAt.toIso8601String(),
    };
  }

  /// 从 JSON 创建
  factory WritingStatModel.fromJson(Map<String, dynamic> json) {
    return WritingStatModel()
      ..bookUuid = json['bookUuid'] as String? ?? ''
      // 日期统一归一化为当天零点：跨设备同步/备份恢复的数据可能带时分秒或时区，
      // 若原样入库，dateEqualTo(当天零点) 永远匹配不到，会为同一天反复插入新记录。
      ..date = _normalizeDate(json['date'] as String?)
      ..wordsAdded = json['wordsAdded'] as int? ?? 0
      ..typedWords = json['typedWords'] as int? ?? 0
      ..durationSeconds = json['durationSeconds'] as int? ?? 0
      ..updatedAt = safeTime(json['updatedAt']);
  }

  /// 将日期字符串归一化为当天零点，无法解析时退回今天
  static DateTime _normalizeDate(String? raw) {
    if (raw == null || raw.isEmpty) {
      final now = DateTime.now();
      return DateTime(now.year, now.month, now.day);
    }
    final parsed = DateTime.tryParse(raw)?.toLocal() ?? DateTime.now();
    return DateTime(parsed.year, parsed.month, parsed.day);
  }
}
