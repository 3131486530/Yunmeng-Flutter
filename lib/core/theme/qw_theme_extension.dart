import 'package:material_ui/material_ui.dart';
import 'tab_colors.dart';

/// 应用主题扩展
///
/// 承载无法通过 Material [ColorScheme] 表达的补充配色。
/// 目前仅用于自定义主题注入派生出的标签页配色；内置亮/暗主题不注入该扩展，
/// 从而保证标签页配色沿用原有逻辑、行为保持不变。
@immutable
class QwThemeExtension extends ThemeExtension<QwThemeExtension> {
  /// 标签页配色覆盖（为 null 时回落到按亮度内置的配色）
  final TabColors? tabColors;

  /// 界面图标颜色覆盖（为 null 时跟随配色方案本身的图标颜色）
  ///
  /// 用于在保持当前配色方案不变的前提下，单独把界面图标换成其它颜色。
  final Color? iconTint;

  const QwThemeExtension({this.tabColors, this.iconTint});

  @override
  QwThemeExtension copyWith({TabColors? tabColors, Color? iconTint}) {
    return QwThemeExtension(
      tabColors: tabColors ?? this.tabColors,
      iconTint: iconTint ?? this.iconTint,
    );
  }

  @override
  QwThemeExtension lerp(ThemeExtension<QwThemeExtension>? other, double t) {
    if (other is! QwThemeExtension) return this;
    // 标签页配色为离散值，插值过程中直接取目标值
    return t < 0.5 ? this : other;
  }
}

/// 图标着色取值助手
///
/// 页面中显式指定图标颜色时，优先使用用户单独设置的图标颜色，
/// 未设置时回落到原有颜色，保证默认观感不变。
extension QwIconTintContext on BuildContext {
  /// 当前生效的图标颜色覆盖，未设置时为 null
  Color? get iconTintColor =>
      Theme.of(this).extension<QwThemeExtension>()?.iconTint;

  /// 取图标颜色：有覆盖时用覆盖色，否则用 [fallback]
  Color iconTintOr(Color fallback) => iconTintColor ?? fallback;
}
