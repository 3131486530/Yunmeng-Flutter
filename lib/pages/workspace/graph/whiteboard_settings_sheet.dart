import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/font_service_controller.dart';
import 'package:yunmeng/core/services/font_service.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/utils/bottom_overlay.dart';
import 'package:yunmeng/core/utils/color_utils.dart';
import 'package:yunmeng/shared/dialogs/color_picker_dialog.dart';
import 'package:yunmeng/shared/widgets/qw_dropdown.dart';
import 'package:yunmeng/shared/widgets/qw_snackbar.dart';

/// 弹出白板设置面板
///
/// 白板节点的字体、字号与字体颜色完全独立于正文设置，
/// 由用户自行导入字体文件并单独配色
Future<void> showWhiteboardSettingsSheet(BuildContext context) {
  return showFocusSafeBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => const WhiteboardSettingsSheet(),
  );
}

/// 白板设置面板
///
/// 提供节点字体（可导入自定义字体）、字号与字体颜色（亮/暗主题分别设置）
class WhiteboardSettingsSheet extends StatefulWidget {
  const WhiteboardSettingsSheet({super.key});

  @override
  State<WhiteboardSettingsSheet> createState() =>
      _WhiteboardSettingsSheetState();
}

class _WhiteboardSettingsSheetState extends State<WhiteboardSettingsSheet> {
  /// 「选择字体文件…」选项的取值
  static const String _pickFontValue = '__pick_whiteboard_font__';

  /// 字体下拉框重建标记（选择字体文件后强制回显当前字体）
  int _fontDropdownNonce = 0;

  /// 标题字体下拉框重建标记
  int _headingFontDropdownNonce = 0;

  /// 白板字号候选项（8~40 号，纯数字）
  static final List<DropdownItem> _fontSizeItems = List<DropdownItem>.generate(
    33,
    (index) {
      final int size = 8 + index;
      return DropdownItem(displayText: '$size', value: '$size');
    },
  );

  /// 节点字体候选项：跟随系统 + 已导入的自定义字体 + 选择字体文件
  List<DropdownItem> _buildFontItems() {
    return [
      const DropdownItem(displayText: '跟随系统', value: ''),
      ...FontService().userFonts.map(
        (font) =>
            DropdownItem(displayText: font.displayName, value: font.fontFamily),
      ),
      const DropdownItem(displayText: '选择字体文件…', value: _pickFontValue),
    ];
  }

  /// 唤起文件选择器导入字体并应用到白板节点（[heading] 为真时应用到标题）
  Future<void> _pickFont({bool heading = false}) async {
    // 先重建下拉框，避免其把「选择字体文件」当作已选项停留在触发器上
    setState(() {
      if (heading) {
        _headingFontDropdownNonce++;
      } else {
        _fontDropdownNonce++;
      }
    });

    PlatformFile? result;
    try {
      result = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['ttf', 'otf', 'ttc'],
      );
    } catch (e) {
      if (mounted) SnackBarService.show(context, '无法打开文件选择器');
      return;
    }

    // 选择器可能返回空列表，此时取 single 会抛 StateError，按「未选择」处理
    final String? path =
        result?.path;
    if (path == null) return; // 用户取消了选择
    // 文件选择器返回后再取 context，先确认 State 仍在树上
    if (!mounted) return;

    // 无 WidgetRef 的 State 内直接经 ProviderScope 取控制器，保证字体列表随之刷新
    final info = await ProviderScope.containerOf(
      context,
      listen: false,
    ).read(fontProvider.notifier).importFontFile(path);
    if (!mounted) return;
    if (info == null) {
      SnackBarService.show(context, '字体文件无法解析，请更换字体文件');
      return;
    }
    if (heading) {
      await SettingsService.instance.updateWhiteboardHeadingFontFamily(
        info.fontFamily,
      );
    } else {
      await SettingsService.instance.updateWhiteboardFontFamily(
        info.fontFamily,
      );
    }
    if (mounted) setState(() {});
  }

  /// 弹出字体颜色选择面板（跟随主题 / 自定义颜色）
  ///
  /// [heading] 为真时读写标题颜色，否则读写节点正文颜色
  Future<void> _showColorSheet(
    BuildContext context, {
    bool heading = false,
  }) async {
    final colorScheme = Theme.of(context).colorScheme;
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final SettingsService settings = SettingsService.instance;
    final String? currentHex = heading
        ? (isDark
              ? settings.whiteboardHeadingFontColorDark
              : settings.whiteboardHeadingFontColorLight)
        : (isDark
              ? settings.whiteboardFontColorDark
              : settings.whiteboardFontColorLight);

    await showFocusSafeBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: Icon(
                  Icons.palette_outlined,
                  color: colorScheme.onSurfaceVariant,
                ),
                title: const Text('跟随主题'),
                subtitle: const Text('使用当前主题的文字颜色'),
                trailing: currentHex == null || currentHex.isEmpty
                    ? const Icon(Icons.check_rounded, size: 20)
                    : null,
                onTap: () async {
                  Navigator.of(sheetContext).pop();
                  if (heading) {
                    await SettingsService.instance
                        .updateWhiteboardHeadingFontColorLight(null);
                    await SettingsService.instance
                        .updateWhiteboardHeadingFontColorDark(null);
                  } else {
                    await SettingsService.instance
                        .updateWhiteboardFontColorLight(null);
                    await SettingsService.instance
                        .updateWhiteboardFontColorDark(null);
                  }
                  if (mounted) setState(() {});
                },
              ),
              ListTile(
                leading: Icon(
                  Icons.colorize_outlined,
                  color: colorScheme.onSurfaceVariant,
                ),
                title: const Text('自定义颜色'),
                subtitle: const Text('从调色板中选择白板文字颜色'),
                onTap: () async {
                  Navigator.of(sheetContext).pop();
                  await ColorPickerDialog.show(
                    context: context,
                    title: heading ? '白板标题颜色' : '白板字体颜色',
                    initialColorHex: currentHex,
                    onColorSelected: (colorHex) async {
                      if (heading) {
                        if (isDark) {
                          await SettingsService.instance
                              .updateWhiteboardHeadingFontColorDark(colorHex);
                        } else {
                          await SettingsService.instance
                              .updateWhiteboardHeadingFontColorLight(colorHex);
                        }
                      } else {
                        if (isDark) {
                          await SettingsService.instance
                              .updateWhiteboardFontColorDark(colorHex);
                        } else {
                          await SettingsService.instance
                              .updateWhiteboardFontColorLight(colorHex);
                        }
                      }
                      if (mounted) setState(() {});
                    },
                  );
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  /// 颜色预览行
  Widget _buildColorRow(
    BuildContext context, {
    required String label,
    required String subtitle,
    required String? hex,
    VoidCallback? onTap,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final bool isCustom = hex != null && hex.isNotEmpty;
    final Color previewColor = isCustom
        ? ColorUtils.parseHex(hex)
        : colorScheme.onSurface;

    return InkWell(
      onTap: onTap ?? () => _showColorSheet(context),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        child: Row(
          children: [
            Icon(
              Icons.color_lens_outlined,
              size: 20,
              color: colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: Theme.of(context).textTheme.bodyMedium),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                color: previewColor,
                shape: BoxShape.circle,
                border: Border.all(color: colorScheme.outlineVariant),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              isCustom ? hex.toUpperCase() : '跟随主题',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: colorScheme.onSurfaceVariant),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final settings = SettingsService.instance;
    final bool isDark = theme.brightness == Brightness.dark;
    final String? currentHex = isDark
        ? settings.whiteboardFontColorDark
        : settings.whiteboardFontColorLight;
    final String? currentHeadingHex = isDark
        ? settings.whiteboardHeadingFontColorDark
        : settings.whiteboardHeadingFontColorLight;

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Text('白板设置', style: theme.textTheme.titleMedium),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                '正文',
                style: theme.textTheme.titleSmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
            // 字体
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Icon(
                    Icons.font_download_outlined,
                    size: 20,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 12),
                  Text('字体', style: theme.textTheme.bodyMedium),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: CustomDropdown(
                key: ValueKey('whiteboard-font-$_fontDropdownNonce'),
                width: double.infinity,
                value: settings.whiteboardFontFamily ?? '',
                items: _buildFontItems(),
                onChanged: (value) {
                  if (value == _pickFontValue) {
                    _pickFont();
                    return;
                  }
                  SettingsService.instance.updateWhiteboardFontFamily(
                    value.isEmpty ? null : value,
                  );
                  setState(() {});
                },
              ),
            ),
            const SizedBox(height: 18),
            // 字号
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Icon(
                    Icons.format_size,
                    size: 20,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 12),
                  Text('字号', style: theme.textTheme.bodyMedium),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: CustomDropdown(
                width: double.infinity,
                value: '${settings.whiteboardFontSize.round()}',
                items: _fontSizeItems,
                onChanged: (value) {
                  final size = double.tryParse(value);
                  if (size == null) return;
                  SettingsService.instance.updateWhiteboardFontSize(size);
                  setState(() {});
                },
              ),
            ),
            const SizedBox(height: 18),
            // 字体颜色
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text('字体颜色', style: theme.textTheme.bodyMedium),
            ),
            const SizedBox(height: 4),
            _buildColorRow(
              context,
              label: '亮色主题',
              subtitle: '浅色界面下白板节点的文字颜色',
              hex: settings.whiteboardFontColorLight,
            ),
            _buildColorRow(
              context,
              label: '暗色主题',
              subtitle: '深色界面下白板节点的文字颜色',
              hex: settings.whiteboardFontColorDark,
            ),
            // 当前主题取色提示
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
              child: Text(
                currentHex == null || currentHex.isEmpty
                    ? '正文颜色跟随界面'
                    : '当前主题下正文颜色为 ${currentHex.toUpperCase()}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            // 标题：详情弹窗标题与大纲白板的一级节点
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Text(
                '标题',
                style: theme.textTheme.titleSmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Icon(
                    Icons.title,
                    size: 20,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 12),
                  Text('标题字体', style: theme.textTheme.bodyMedium),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: CustomDropdown(
                key: ValueKey('whiteboard-heading-font-$_headingFontDropdownNonce'),
                width: double.infinity,
                value: settings.whiteboardHeadingFontFamily ?? '',
                items: _buildFontItems(),
                onChanged: (value) {
                  if (value == _pickFontValue) {
                    _pickFont(heading: true);
                    return;
                  }
                  SettingsService.instance.updateWhiteboardHeadingFontFamily(
                    value.isEmpty ? null : value,
                  );
                  setState(() {});
                },
              ),
            ),
            const SizedBox(height: 18),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Icon(
                    Icons.format_size,
                    size: 20,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 12),
                  Text('标题字号', style: theme.textTheme.bodyMedium),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: CustomDropdown(
                width: double.infinity,
                value: '${settings.whiteboardHeadingFontSize.round()}',
                items: _fontSizeItems,
                onChanged: (value) {
                  final size = double.tryParse(value);
                  if (size == null) return;
                  SettingsService.instance.updateWhiteboardHeadingFontSize(size);
                  setState(() {});
                },
              ),
            ),
            const SizedBox(height: 18),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text('标题颜色', style: theme.textTheme.bodyMedium),
            ),
            const SizedBox(height: 4),
            _buildColorRow(
              context,
              label: '亮色主题',
              subtitle: '浅色界面下白板标题的颜色',
              hex: settings.whiteboardHeadingFontColorLight,
              onTap: () => _showColorSheet(context, heading: true),
            ),
            _buildColorRow(
              context,
              label: '暗色主题',
              subtitle: '深色界面下白板标题的颜色',
              hex: settings.whiteboardHeadingFontColorDark,
              onTap: () => _showColorSheet(context, heading: true),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
              child: Text(
                currentHeadingHex == null || currentHeadingHex.isEmpty
                    ? '标题颜色跟随界面'
                    : '当前主题下标题颜色为 ${currentHeadingHex.toUpperCase()}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
