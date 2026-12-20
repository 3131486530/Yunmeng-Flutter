import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/theme_controller.dart';
import 'package:yunmeng/core/theme/builtin_themes.dart';
import 'package:yunmeng/core/theme/custom_theme.dart';
import 'package:yunmeng/core/theme/theme_palette.dart';
import 'package:yunmeng/core/utils/color_utils.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/pages/home/settings/custom_theme_editor.dart';
import 'package:yunmeng/shared/dialogs/color_picker_dialog.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';
import 'package:uuid/uuid.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 主题弹窗中的配色方案区域
///
/// 默认配色、内置主题预设与已保存的自定义主题以三列格子铺排，
/// 支持选中，自定义主题额外支持新建、编辑配色、重命名与删除，
/// 内置方案（默认配色与内置主题预设）不可编辑、不可删除
class CustomThemeSection extends ConsumerWidget {
  const CustomThemeSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeProvider = themeHandle(ref);
    final customThemes = themeProvider.customThemes;
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 标题行与新建入口
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 20, 4, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  customThemes.isEmpty
                      ? '配色方案 · 内置 ${BuiltinThemes.all.length + 1}'
                      : '配色方案 · 内置 ${BuiltinThemes.all.length + 1} · 自定义 ${customThemes.length}',
                  style: context.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: () => _createTheme(context, themeProvider),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('新建'),
              ),
            ],
          ),
        ),
        // 配色格子：默认配色、内置预设与自定义主题统一以三列格子铺排
        GridView.count(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.zero,
          crossAxisCount: 3,
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 0.9,
          children: [
            // 默认配色格：用于取消激活其它配色方案
            _ThemeEntry(
              name: '默认配色',
              previewColors: [
                ThemePalette.light.primary,
                ThemePalette.light.secondary,
                ThemePalette.light.surface,
                ThemePalette.light.onSurface,
              ],
              selected: themeProvider.activeCustomThemeId == null,
              onTap: () => themeProvider.setActiveCustomTheme(null),
            ),
            // 内置主题预设，不可编辑、不可删除，可复制为自定义主题后调整
            for (final theme in BuiltinThemes.all)
              _ThemeEntry(
                name: theme.name,
                previewColors: _previewColors(theme),
                selected: themeProvider.activeCustomThemeId == theme.id,
                onTap: () => themeProvider.setActiveCustomTheme(theme.id),
                trailing: _buildThemeMenu(themeProvider, theme, isCustom: false),
              ),
            // 已保存的自定义主题
            for (final theme in customThemes)
              _ThemeEntry(
                name: theme.name,
                previewColors: _previewColors(theme),
                selected: themeProvider.activeCustomThemeId == theme.id,
                onTap: () => themeProvider.setActiveCustomTheme(theme.id),
                isCustom: true,
                trailing: _buildThemeMenu(themeProvider, theme, isCustom: true),
              ),
          ],
        ),
        // 空态引导：说明两种创建自定义配色的途径
        if (customThemes.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
            child: Text(
              '还没有自定义配色。可点上方「新建」，或点配色格右上角菜单「复制为自定义主题」派生一份可编辑副本。',
              style: context.bodySmall?.copyWith(
                fontSize: 11,
                height: 1.4,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        // 图标颜色：保持当前配色方案不变，只切换界面图标颜色
        _IconColorRow(
          currentHex: themeProvider.uiIconColor,
          onChanged: (String? hex) => themeProvider.setUiIconColor(hex),
        ),
      ],
    );
  }

  /// 计算配色格要展示的四色：主色、强调色、背景色与文字色
  ///
  /// 应用只使用浅色模式，因此取主题浅色那一套关键色；
  /// 某个关键色未覆盖时回退到内置浅色调色板的对应颜色。
  List<Color> _previewColors(CustomTheme theme) {
    Color resolve(String? hex, Color fallback) =>
        hex != null ? ColorUtils.parseHex(hex) : fallback;

    const palette = ThemePalette.light;
    return [
      resolve(theme.light.primary, palette.primary),
      resolve(theme.light.accent, palette.secondary),
      resolve(theme.light.background, palette.surface),
      resolve(theme.light.text, palette.onSurface),
    ];
  }

  /// 构建配色格子右上角的操作菜单按钮
  ///
  /// [isCustom] 为 false 时表示内置预设，仅提供「复制为自定义主题」
  Widget _buildThemeMenu(
    ThemeHandle themeProvider,
    CustomTheme theme, {
    required bool isCustom,
  }) {
    // 借助 Builder 取得按钮自身的上下文，用于定位弹出菜单
    return Builder(
      builder: (buttonContext) {
        final colorScheme = Theme.of(buttonContext).colorScheme;
        return Tooltip(
          message: '更多操作',
          waitDuration: const Duration(milliseconds: 500),
          child: InkWell(
            onTap: () => _showThemeMenu(
              buttonContext,
              themeProvider,
              theme,
              isCustom: isCustom,
            ),
            customBorder: const CircleBorder(),
            child: Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: colorScheme.surface.withValues(alpha: 0.86),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.more_horiz,
                size: 15,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        );
      },
    );
  }

  /// 显示主题条目的操作菜单
  void _showThemeMenu(
    BuildContext buttonContext,
    ThemeHandle themeProvider,
    CustomTheme theme, {
    required bool isCustom,
  }) {
    final renderBox = buttonContext.findRenderObject() as RenderBox;
    final offset = renderBox.localToGlobal(Offset.zero);
    final size = renderBox.size;

    showMenu<String>(
      context: buttonContext,
      position: RelativeRect.fromLTRB(
        offset.dx + size.width - 120,
        offset.dy + size.height + 4,
        offset.dx + size.width,
        offset.dy + size.height,
      ),
      constraints: const BoxConstraints(minWidth: 120, maxWidth: 200),
      popUpAnimationStyle: AnimationStyle.noAnimation,
      menuPadding: const EdgeInsets.symmetric(vertical: 6),
      items: [
        PopupMenuItem<String>(
          value: 'duplicate',
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(isCustom ? '复制' : '复制为自定义主题'),
        ),
        if (isCustom) ...const [
          PopupMenuItem<String>(
            value: 'edit',
            height: 32,
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Text('编辑配色'),
          ),
          PopupMenuItem<String>(
            value: 'rename',
            height: 32,
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Text('重命名'),
          ),
          PopupMenuItem<String>(
            value: 'delete',
            height: 32,
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Text('删除'),
          ),
        ],
      ],
    ).then((value) {
      if (!buttonContext.mounted) return;
      switch (value) {
        case 'duplicate':
          _duplicateTheme(buttonContext, themeProvider, theme);
          break;
        case 'edit':
          _editTheme(buttonContext, themeProvider, theme);
          break;
        case 'rename':
          _renameTheme(buttonContext, themeProvider, theme);
          break;
        case 'delete':
          _deleteTheme(buttonContext, themeProvider, theme);
          break;
      }
    });
  }

  /// 新建主题：创建后立即激活并进入配色编辑
  Future<void> _createTheme(
    BuildContext context,
    ThemeHandle themeProvider,
  ) async {
    final theme = CustomTheme(
      id: const Uuid().v4(),
      name: '自定义主题 ${themeProvider.customThemes.length + 1}',
    );
    await themeProvider.addCustomTheme(theme);
    await themeProvider.setActiveCustomTheme(theme.id);
    if (!context.mounted) return;
    await _editTheme(context, themeProvider, theme);
  }

  /// 复制主题：以该主题的明暗两套关键色派生一个新的自定义主题并立即激活
  ///
  /// 内置预设与自定义主题都支持复制，复制出的主题可独立编辑、重命名与删除
  Future<void> _duplicateTheme(
    BuildContext context,
    ThemeHandle themeProvider,
    CustomTheme theme,
  ) async {
    final copy = CustomTheme(
      id: const Uuid().v4(),
      name: _uniqueCopyName(theme.name, themeProvider.customThemes),
      light: theme.light,
      dark: theme.dark,
    );
    await themeProvider.addCustomTheme(copy);
    await themeProvider.setActiveCustomTheme(copy.id);
    if (!context.mounted) return;
    // 复制后给出明确反馈，说明副本已生成并生效
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(
      SnackBar(
        content: Text('已复制为「${copy.name}」并切换生效'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  /// 生成不与现有自定义主题重名的副本名称
  String _uniqueCopyName(String baseName, List<CustomTheme> existing) {
    final names = existing.map((theme) => theme.name).toSet();
    String candidate = '$baseName 副本';
    int index = 2;
    while (names.contains(candidate)) {
      candidate = '$baseName 副本 $index';
      index++;
    }
    return candidate;
  }

  /// 编辑主题的关键色
  Future<void> _editTheme(
    BuildContext context,
    ThemeHandle themeProvider,
    CustomTheme theme,
  ) {
    return showCustomThemeEditor(
      context: context,
      theme: theme,
      onChanged: (updated) => themeProvider.updateCustomTheme(updated),
    );
  }

  /// 重命名主题
  Future<void> _renameTheme(
    BuildContext context,
    ThemeHandle themeProvider,
    CustomTheme theme,
  ) {
    return showInputDialog(
      context: context,
      title: '重命名主题',
      hintText: '请输入主题名称',
      initialValue: theme.name,
      onConfirm: (value) async {
        final name = value.trim();
        if (name.isEmpty) return '名称不能为空';
        await themeProvider.updateCustomTheme(theme.copyWith(name: name));
        return null;
      },
    );
  }

  /// 删除主题，删除当前激活主题时自动回落内置配色
  Future<void> _deleteTheme(
    BuildContext context,
    ThemeHandle themeProvider,
    CustomTheme theme,
  ) async {
    final confirmed = await showConfirmDialog(
      context: context,
      title: '删除主题',
      description: '确定要删除「${theme.name}」吗？此操作不可撤销。',
      type: ConfirmType.delete,
      confirmText: '删除',
    );
    if (!confirmed) return;
    await themeProvider.removeCustomTheme(theme.id);
  }
}

/// 配色方案中的一个格子
///
/// 上方是 2×2 色卡：主色、强调色、背景色与文字色各占一格，
/// 下方是配色名称；选中时描边高亮并在色卡左上角显示勾选，
/// 可操作的格子在色卡右上角叠加菜单按钮。
class _ThemeEntry extends StatelessWidget {
  /// 配色名称
  final String name;

  /// 色卡颜色，依次为主色、强调色、背景色、文字色，缺失项回退到界面当前配色
  final List<Color> previewColors;

  /// 是否为当前激活项
  final bool selected;

  /// 点击回调
  final VoidCallback onTap;

  /// 右上角叠加的附加控件（操作菜单）
  final Widget? trailing;

  /// 是否为用户自定义配色（名称后显示标记点）
  final bool isCustom;

  const _ThemeEntry({
    required this.name,
    required this.previewColors,
    required this.selected,
    required this.onTap,
    this.trailing,
    this.isCustom = false,
  });

  /// 取第 [index] 个色卡颜色，越界时回退到 [fallback]
  Color _colorAt(int index, Color fallback) =>
      index < previewColors.length ? previewColors[index] : fallback;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final Color primary = _colorAt(0, colorScheme.primary);
    final Color accent = _colorAt(1, colorScheme.secondary);
    final Color background = _colorAt(2, colorScheme.surface);
    final Color foreground = _colorAt(3, colorScheme.onSurface);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        hoverColor: colorScheme.onSurface.withValues(alpha: 0.06),
        child: Container(
          decoration: BoxDecoration(
            color: selected
                ? colorScheme.primary.withValues(alpha: 0.08)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? colorScheme.primary
                  : colorScheme.outlineVariant.withValues(alpha: 0.6),
              width: selected ? 1.8 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 色卡与角标
              Expanded(
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(7, 7, 7, 2),
                        child: Container(
                          clipBehavior: Clip.antiAlias,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: colorScheme.outlineVariant
                                  .withValues(alpha: 0.45),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(child: ColoredBox(color: primary)),
                                    Expanded(child: ColoredBox(color: accent)),
                                  ],
                                ),
                              ),
                              Expanded(
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      child: ColoredBox(color: background),
                                    ),
                                    Expanded(
                                      child: ColoredBox(color: foreground),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    // 选中标记：色卡左上角小圆勾
                    if (selected)
                      Positioned(
                        left: 11,
                        top: 11,
                        child: Container(
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                            color: colorScheme.surface,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.check_rounded,
                            size: 12,
                            color: colorScheme.primary,
                          ),
                        ),
                      ),
                    // 操作菜单：色卡右上角小按钮
                    if (trailing != null)
                      Positioned(
                        right: 2,
                        top: 2,
                        child: SizedBox(width: 24, height: 24, child: trailing),
                      ),
                  ],
                ),
              ),
              // 配色名称
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 2, 8, 7),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: context.bodySmall?.copyWith(
                          fontSize: 12,
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.w500,
                          color: selected
                              ? colorScheme.primary
                              : colorScheme.onSurface,
                        ),
                      ),
                    ),
                    if (isCustom) ...[
                      const SizedBox(width: 3),
                      Container(
                        width: 4,
                        height: 4,
                        decoration: BoxDecoration(
                          color: colorScheme.primary,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 图标颜色设置行
///
/// 用于「保持当前主题、只换图标颜色」的场景：不改变当前配色方案，
/// 仅把界面图标换成主色、强调色、文字色或自定义颜色。
class _IconColorRow extends StatelessWidget {
  /// 当前图标颜色（null 表示跟随配色方案）
  final String? currentHex;

  /// 颜色变化回调，传入 null 表示恢复跟随配色方案
  final ValueChanged<String?> onChanged;

  const _IconColorRow({required this.currentHex, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // 预设候选：跟随配色、主色、强调色、文字色
    final List<_IconColorOption> options = <_IconColorOption>[
      const _IconColorOption(label: '跟随配色', hex: null),
      _IconColorOption(label: '主色', hex: ColorUtils.toHex(colorScheme.primary)),
      _IconColorOption(label: '强调色', hex: ColorUtils.toHex(colorScheme.secondary)),
      _IconColorOption(label: '文字色', hex: ColorUtils.toHex(colorScheme.onSurface)),
    ];
    final bool isCustom = currentHex != null &&
        !options.any((_IconColorOption option) => option.hex == currentHex);

    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 14, 4, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '图标颜色',
                  style: context.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              if (isCustom)
                Text(
                  currentHex!,
                  style: context.bodySmall?.copyWith(
                    fontSize: 11,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            '保持当前配色方案，只调整界面图标颜色',
            style: context.bodySmall?.copyWith(
              fontSize: 11,
              height: 1.4,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final _IconColorOption option in options)
                _buildChip(
                  context: context,
                  label: option.label,
                  swatch: option.hex == null
                      ? null
                      : ColorUtils.parseHex(option.hex!),
                  selected: currentHex == option.hex,
                  onTap: () => onChanged(option.hex),
                ),
              _buildChip(
                context: context,
                label: '自定义',
                swatch: isCustom ? ColorUtils.parseHex(currentHex!) : null,
                selected: isCustom,
                onTap: () => ColorPickerDialog.show(
                  context: context,
                  title: '图标颜色',
                  initialColorHex: currentHex ?? ColorUtils.toHex(colorScheme.primary),
                  onColorSelected: onChanged,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 构建单个颜色候选项
  ///
  /// [swatch] 为 null 时表示「跟随配色」，不显示色块只显示文字
  Widget _buildChip({
    required BuildContext context,
    required String label,
    required Color? swatch,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? colorScheme.primary.withValues(alpha: 0.12)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected
                ? colorScheme.primary
                : colorScheme.outlineVariant.withValues(alpha: 0.8),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (swatch != null) ...[
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: swatch,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                  ),
                ),
              ),
              const SizedBox(width: 6),
            ],
            Text(
              label,
              style: context.bodySmall?.copyWith(
                fontSize: 12,
                color: selected ? colorScheme.primary : colorScheme.onSurface,
                fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 图标颜色候选项
class _IconColorOption {
  /// 显示名称
  final String label;

  /// 颜色值，null 表示跟随当前配色方案
  final String? hex;

  const _IconColorOption({required this.label, required this.hex});
}
