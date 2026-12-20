import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_text.dart';

/// 連載状態の配色
///
/// 站点给的是已翻译好的状态文案，颜色按文案固定映射；
/// 未知名一律走中性灰，站点新增状态时也不会取不到颜色。
Color kakuyomuStatusColor(String label) {
  switch (label) {
    case '連載中':
      return const Color(0xFF1B7F4B);
    case '完結':
      return const Color(0xFF1B5E9B);
    case '休載中':
      return const Color(0xFF9A5B00);
    case '公開終了':
      return const Color(0xFF6B6B6B);
    default:
      return const Color(0xFF7A7A7A);
  }
}

/// 連載状態の小徽标
///
/// 列表页与作品详情页共用，[compact] 用于列表卡片这种一行里塞多个元素的位置。
class KakuyomuStatusBadge extends StatelessWidget {
  const KakuyomuStatusBadge({
    super.key,
    required this.label,
    this.compact = false,
  });

  /// 状态文案，来自 kakuyomuSerialStatusLabel
  final String label;

  /// 更紧凑的尺寸，列表卡片使用
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final Color color = kakuyomuStatusColor(label);
    final TextStyle? baseStyle = Theme.of(context).textTheme.labelSmall;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 8,
        vertical: compact ? 1 : 3,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(compact ? 6 : 8),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        // 「連載中」「完結」这类状态词全汉字、没有假名，默认的假名判定会
        // 一直返回原文；它们全站只有四种取值，按 [force] 走一次在线翻译
        // 之后全部命中缓存，不再占用额度。
        kakuTranslate(label, priority: true, force: true),
        style: baseStyle?.copyWith(
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}