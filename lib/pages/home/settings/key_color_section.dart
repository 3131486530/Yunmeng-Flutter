import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/providers/riverpod/theme_controller.dart';
import 'package:yunmeng/core/theme/custom_theme.dart';
import 'package:yunmeng/core/theme/theme_palette.dart';
import 'package:yunmeng/core/utils/color_utils.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/shared/dialogs/color_picker_dialog.dart';

/// 承载「自定义颜色」的自定义主题固定 ID
const String customColorThemeId = 'custom-colors';

/// 承载「自定义颜色」的自定义主题名称
const String customColorThemeName = '自定义配色';

/// 关键的单个语义色字段描述
///
/// 描述列表中的一项关键色：显示名称、在 [KeyColors] 中的读写方式，
/// 以及基底调色板中对应的锚点颜色（未覆盖时作为取色器的初始颜色）
class _KeyColorField {
  /// 显示名称
  final String label;

  /// 读取当前关键色覆盖值
  final String? Function(KeyColors colors) read;

  /// 写入关键色覆盖值，传入 null 表示重置为未覆盖
  final KeyColors Function(KeyColors colors, String? value) write;

  /// 基底调色板中对应的锚点颜色
  final Color Function(ThemePalette palette) base;

  const _KeyColorField({
    required this.label,
    required this.read,
    required this.write,
    required this.base,
  });
}

/// 十项可编辑的关键色
///
/// 顺序即界面展示顺序，覆盖主色、强调色、背景、表面、文字、次要文字、
/// 边框、悬停背景、选中背景与错误色，未覆盖的字段沿用基底调色板锚点。
const List<_KeyColorField> _keyColorFields = <_KeyColorField>[
  _KeyColorField(
    label: '主色调',
    read: _readPrimary,
    write: _writePrimary,
    base: _basePrimary,
  ),
  _KeyColorField(
    label: '强调色',
    read: _readAccent,
    write: _writeAccent,
    base: _baseAccent,
  ),
  _KeyColorField(
    label: '页面背景',
    read: _readBackground,
    write: _writeBackground,
    base: _baseBackground,
  ),
  _KeyColorField(
    label: '表面色',
    read: _readSurface,
    write: _writeSurface,
    base: _baseSurface,
  ),
  _KeyColorField(
    label: '主要文字',
    read: _readText,
    write: _writeText,
    base: _baseText,
  ),
  _KeyColorField(
    label: '次要文字',
    read: _readTextSecondary,
    write: _writeTextSecondary,
    base: _baseTextSecondary,
  ),
  _KeyColorField(
    label: '边框',
    read: _readBorder,
    write: _writeBorder,
    base: _baseBorder,
  ),
  _KeyColorField(
    label: '悬停背景',
    read: _readHover,
    write: _writeHover,
    base: _baseHover,
  ),
  _KeyColorField(
    label: '选中背景',
    read: _readSelection,
    write: _writeSelection,
    base: _baseSelection,
  ),
  _KeyColorField(
    label: '错误色',
    read: _readError,
    write: _writeError,
    base: _baseError,
  ),
];

String? _readPrimary(KeyColors c) => c.primary;
String? _readAccent(KeyColors c) => c.accent;
String? _readBackground(KeyColors c) => c.background;
String? _readSurface(KeyColors c) => c.surface;
String? _readText(KeyColors c) => c.text;
String? _readTextSecondary(KeyColors c) => c.textSecondary;
String? _readBorder(KeyColors c) => c.border;
String? _readHover(KeyColors c) => c.hover;
String? _readSelection(KeyColors c) => c.selection;
String? _readError(KeyColors c) => c.error;

KeyColors _writePrimary(KeyColors c, String? v) => c.copyWith(primary: v);
KeyColors _writeAccent(KeyColors c, String? v) => c.copyWith(accent: v);
KeyColors _writeBackground(KeyColors c, String? v) => c.copyWith(background: v);
KeyColors _writeSurface(KeyColors c, String? v) => c.copyWith(surface: v);
KeyColors _writeText(KeyColors c, String? v) => c.copyWith(text: v);
KeyColors _writeTextSecondary(KeyColors c, String? v) =>
    c.copyWith(textSecondary: v);
KeyColors _writeBorder(KeyColors c, String? v) => c.copyWith(border: v);
KeyColors _writeHover(KeyColors c, String? v) => c.copyWith(hover: v);
KeyColors _writeSelection(KeyColors c, String? v) => c.copyWith(selection: v);
KeyColors _writeError(KeyColors c, String? v) => c.copyWith(error: v);

Color _basePrimary(ThemePalette p) => p.primary;
Color _baseAccent(ThemePalette p) => p.secondary;
Color _baseBackground(ThemePalette p) => p.scaffoldBackground;
Color _baseSurface(ThemePalette p) => p.surface;
Color _baseText(ThemePalette p) => p.text;
Color _baseTextSecondary(ThemePalette p) => p.textSecondary;
Color _baseBorder(ThemePalette p) => p.outline;
Color _baseHover(ThemePalette p) => p.hover;
Color _baseSelection(ThemePalette p) => p.selection;
Color _baseError(ThemePalette p) => p.error;

/// 已自定义的关键色数量
int countCustomKeyColors(ThemeHandle handle) {
  final KeyColors colors = handle.activeCustomTheme?.light ?? KeyColors.empty;
  return _keyColorFields
      .where((_KeyColorField field) => field.read(colors) != null)
      .length;
}

/// 当前生效的关键色覆盖值
KeyColors currentCustomKeyColors(ThemeHandle handle) =>
    handle.activeCustomTheme?.light ?? KeyColors.empty;

/// 外观设置中的「自定义配色」区域
///
/// 直接展示十项可编辑关键色，修改任意一项即写入并激活承载自定义颜色的
/// 主题，未调整的字段继续沿用基底调色板锚点；应用固定使用浅色模式。
class KeyColorSection extends ConsumerWidget {
  const KeyColorSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = Theme.of(context).colorScheme;
    final ThemeHandle handle = themeHandle(ref);
    final KeyColors colors = currentCustomKeyColors(handle);
    final int overridden = countCustomKeyColors(handle);
    const ThemePalette base = ThemePalette.light;

    final Color background =
        ColorUtils.parseHex(colors.background ?? ColorUtils.toHex(base.scaffoldBackground));
    final Color surface =
        ColorUtils.parseHex(colors.surface ?? ColorUtils.toHex(base.surface));
    final Color primary =
        ColorUtils.parseHex(colors.primary ?? ColorUtils.toHex(base.primary));
    final Color text = ColorUtils.parseHex(colors.text ?? ColorUtils.toHex(base.text));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 标题与整体重置
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 12, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '自定义配色',
                  style: context.titleLarge?.copyWith(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              if (overridden > 0)
                TextButton(
                  onPressed: () => _apply(handle, KeyColors.empty),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('全部重置', style: TextStyle(fontSize: 13)),
                ),
            ],
          ),
        ),
        // 配色预览：背景、表面、主色与文字色实时组合
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 2),
          child: _KeyColorPreview(
            background: background,
            surface: surface,
            primary: primary,
            text: text,
          ),
        ),
        // 十项关键色
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
          child: Column(
            children: [
              for (final _KeyColorField field in _keyColorFields)
                _KeyColorRow(
                  label: field.label,
                  overrideHex: field.read(colors),
                  baseColor: field.base(base),
                  onChanged: (String? value) =>
                      _apply(handle, field.write(colors, value)),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 2, 20, 14),
          child: Text(
            overridden == 0
                ? '尚未调整任何颜色，点击任意一项即可修改'
                : '已调整 $overridden / ${_keyColorFields.length} 项',
            style: context.bodySmall?.copyWith(
              fontSize: 12,
              color: colorScheme.onSurfaceVariant.withValues(alpha: 0.8),
            ),
          ),
        ),
      ],
    );
  }

  /// 写入关键色并确保承载自定义颜色的主题处于激活状态
  Future<void> _apply(ThemeHandle handle, KeyColors next) async {
    CustomTheme? target;
    for (final CustomTheme theme in handle.customThemes) {
      if (theme.id == customColorThemeId) {
        target = theme;
        break;
      }
    }

    if (target == null) {
      await handle.addCustomTheme(
        CustomTheme(
          id: customColorThemeId,
          name: customColorThemeName,
          light: next,
        ),
      );
    } else {
      await handle.updateCustomTheme(target.copyWith(light: next));
    }

    if (handle.activeCustomThemeId != customColorThemeId) {
      await handle.setActiveCustomTheme(customColorThemeId);
    }
  }
}

/// 单个关键色的编辑行：色块、名称与当前取值、重置按钮
class _KeyColorRow extends StatelessWidget {
  /// 关键色名称
  final String label;

  /// 用户覆盖的颜色，为 null 表示继承基底
  final String? overrideHex;

  /// 基底对应锚点颜色（未覆盖时生效）
  final Color baseColor;

  /// 颜色变化回调，传入 null 表示重置为继承基底
  final ValueChanged<String?> onChanged;

  const _KeyColorRow({
    required this.label,
    required this.overrideHex,
    required this.baseColor,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final bool isOverridden = overrideHex != null;
    final Color effectiveColor =
        isOverridden ? ColorUtils.parseHex(overrideHex!) : baseColor;
    final String hexText = ColorUtils.toHex(effectiveColor);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => ColorPickerDialog.show(
          context: context,
          title: label,
          initialColorHex: hexText,
          onColorSelected: onChanged,
        ),
        borderRadius: BorderRadius.circular(12),
        hoverColor: colorScheme.onSurface.withValues(alpha: 0.06),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          child: Row(
            children: [
              // 颜色预览块
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: effectiveColor,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              // 名称与当前取值
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: context.bodyMedium?.copyWith(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      isOverridden ? hexText : '默认 · $hexText',
                      style: context.bodySmall?.copyWith(
                        fontSize: 12,
                        color: colorScheme.onSurfaceVariant
                            .withValues(alpha: 0.8),
                      ),
                    ),
                  ],
                ),
              ),
              // 重置按钮：仅在已覆盖时可点击
              IconButton(
                icon: const Icon(Icons.restart_alt, size: 18),
                tooltip: '恢复默认颜色',
                onPressed: isOverridden ? () => onChanged(null) : null,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 配色实时预览条
///
/// 按当前生效的背景、表面、主色与文字色渲染示意区域，
/// 调整任意关键色后即时反映，便于判断配色是否协调。
class _KeyColorPreview extends StatelessWidget {
  /// 页面背景色
  final Color background;

  /// 表面色
  final Color surface;

  /// 主色调
  final Color primary;

  /// 主要文字颜色
  final Color text;

  const _KeyColorPreview({
    required this.background,
    required this.surface,
    required this.primary,
    required this.text,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // 主色上的文字颜色按亮度自动取黑或白，保证对比度
    final Color onPrimary =
        primary.computeLuminance() > 0.5 ? Colors.black87 : Colors.white;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.6),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 74,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
            decoration: BoxDecoration(
              color: primary,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Text(
              '主色',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: onPrimary,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              decoration: BoxDecoration(
                color: surface,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    height: 6,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: text.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    height: 6,
                    width: 92,
                    decoration: BoxDecoration(
                      color: text.withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}