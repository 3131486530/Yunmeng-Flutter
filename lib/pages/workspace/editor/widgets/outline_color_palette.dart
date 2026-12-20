import 'package:material_ui/material_ui.dart';

/// 大纲编辑器颜色调色板
///
/// 提供八种颜色（红橙黄绿青蓝紫灰），每种颜色包含：
/// - [foreground]：字体颜色用色（较深，保证在浅色背景上可读）
/// - [background]：字底颜色用色（较浅，保证深色字体在上可读）
///
/// 任意字体色与字底色搭配时，前景色均深于同色系背景色，确保可读性。
/// 蓝色字底色特意采用青蓝色调（Light Blue 100），与浅色主题的选区背景色
/// （纯蓝色 `#ADD6FF`）做出视觉区分。
class OutlineColorPalette {
  OutlineColorPalette._();

  /// 单个颜色项
  ///
  /// 前景色统一加深到与首个红色 `#CF1818` 同一明度区间，避免内置颜色在浅色
  /// 画布上偏浅看不清；符号栏字色、节点关键词等使用本调色板的地方一并跟随。
  static const List<({Color foreground, Color background, String name})> colors = [
    (foreground: Color(0xFFCF1818), background: Color(0xFFFFCDD2), name: '红色'),
    (foreground: Color(0xFFD25600), background: Color(0xFFFFE0B2), name: '橙色'),
    (foreground: Color(0xFFBF8500), background: Color(0xFFFFF3C4), name: '黄色'),
    (foreground: Color(0xFF21813D), background: Color(0xFFC8E6C9), name: '绿色'),
    (foreground: Color(0xFF0E7A85), background: Color(0xFFB2EBF2), name: '青色'),
    // 蓝色字底用 Light Blue 100（带青调），与选区色 #ADD6FF 区分
    (foreground: Color(0xFF14509E), background: Color(0xFFB3E5FC), name: '蓝色'),
    (foreground: Color(0xFF5E1A8A), background: Color(0xFFE1BEE7), name: '紫色'),
    // 灰色：前景用深灰，背景用浅灰
    (foreground: Color(0xFF4F4F4F), background: Color(0xFFE0E0E0), name: '灰色'),
  ];

  /// 按主题明暗调整颜色亮度，使其作为文字色时在对应背景上保持可读
  ///
  /// 颜色自身不变色相与明暗倾向，只把亮度过低/过高的颜色拉回可读区间：
  /// 暗色主题下提亮，浅色主题下压暗。
  static Color readableTextColor(Color color, Brightness brightness) {
    final HSLColor hsl = HSLColor.fromColor(color);
    if (brightness == Brightness.dark) {
      return hsl
          .withLightness(hsl.lightness.clamp(0.62, 0.78).toDouble())
          .withSaturation(hsl.saturation.clamp(0.45, 0.9).toDouble())
          .toColor();
    }
    return hsl.withLightness(hsl.lightness.clamp(0.28, 0.46).toDouble()).toColor();
  }

  /// 构建带颜色指示条的菜单图标
  ///
  /// 在图标底部叠加一条固定颜色的指示条，用于字体颜色、字底颜色等菜单项；
  /// [iconColor] 为当前图标颜色（含悬停/禁用状态），与普通菜单项保持一致。
  static Widget buildColorBarIcon(IconData icon, Color iconColor, Color indicatorColor) {
    return SizedBox(
      width: 18,
      height: 18,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(icon, size: 18, color: iconColor),
          // 颜色指示条，叠加在图标底部
          Positioned(
            bottom: -1,
            child: Container(width: 16, height: 4, decoration: BoxDecoration(color: indicatorColor)),
          ),
        ],
      ),
    );
  }

}
