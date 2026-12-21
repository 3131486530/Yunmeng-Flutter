/// 时间字段的宽容解析
///
/// 云同步与导入场景拿到的 JSON 可能来自旧版本、或被外部工具改过，
/// 时间字段出现空串、秒/毫秒时间戳或畸形字符串时，`DateTime.parse`
/// 会抛 `FormatException`，导致整个对象乃至整次同步中断且反复重试仍然失败。
DateTime safeTime(Object? value, {DateTime? fallback}) {
  final DateTime when = fallback ?? DateTime.now();
  if (value == null) return when;
  if (value is DateTime) return value;
  if (value is num) {
    return _fromEpoch(value.toInt()) ?? when;
  }
  final String text = value.toString().trim();
  if (text.isEmpty) return when;

  final DateTime? parsed = DateTime.tryParse(text);
  if (parsed != null) return parsed;

  final int? epoch = int.tryParse(text);
  if (epoch != null) {
    return _fromEpoch(epoch) ?? when;
  }
  return when;
}

/// 数字时间戳：13 位按毫秒、10 位按秒处理
DateTime? _fromEpoch(int value) {
  if (value <= 0) return null;
  final int milliseconds = value > 100000000000 ? value : value * 1000;
  try {
    return DateTime.fromMillisecondsSinceEpoch(milliseconds);
  } catch (_) {
    return null;
  }
}