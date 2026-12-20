import 'package:flex_color_picker/flex_color_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:yunmeng/core/utils/color_utils.dart';
import 'package:yunmeng/shared/widgets/qw_dialogs.dart';
import 'package:yunmeng/shared/widgets/qw_text_field.dart';

/// 颜色选择器对话框
class ColorPickerDialog {
  /// 显示颜色选择器对话框
  ///
  /// [context] - BuildContext
  /// [title] - 对话框标题
  /// [initialColorHex] - 初始颜色的十六进制字符串（#RRGGBB 格式，null 表示使用主题默认颜色）
  /// [onColorSelected] - 颜色选择完成后的回调，参数为选择的颜色（十六进制字符串格式）
  static Future<void> show({
    required BuildContext context,
    required String title,
    required String? initialColorHex,
    required ValueChanged<String> onColorSelected,
  }) async {
    // 获取初始颜色，既作为色板的起始颜色，也用于初始化文本控制器
    final Color initColor = ColorUtils.parseHexOrGetDefault(initialColorHex, context);

    final String? selectedHex = await showDialogBase<String>(
      context: context,
      title: title,
      subtitle: '输入十六进制色值或点选色板颜色',
      titleIcon: Icons.palette_outlined,
      width: 360,
      // 高度随内容自适应，超出该高度时内容整体滚动
      height: 520,
      adaptiveHeight: true,
      content: _ColorPickerDialogContent(initialColor: initColor),
    );

    // 仅在用户确认颜色后回传，取消或直接关闭弹窗时不触发回调
    if (selectedHex != null) onColorSelected(selectedHex);
  }

  /// 私有构造函数，防止实例化
  ColorPickerDialog._();
}

/// 颜色选择器对话框内容
class _ColorPickerDialogContent extends StatefulWidget {
  /// 初始颜色
  final Color initialColor;

  const _ColorPickerDialogContent({required this.initialColor});

  @override
  State<_ColorPickerDialogContent> createState() => _ColorPickerDialogContentState();
}

class _ColorPickerDialogContentState extends State<_ColorPickerDialogContent> {
  /// HEX 文本控制器（不含 # 号）
  late final TextEditingController _textController;

  /// 色板当前选中的颜色，与文本框保持双向同步
  late Color _currentColor;

  /// 防止色板回写文本框时再次触发文本监听造成循环
  bool _syncingText = false;

  @override
  void initState() {
    super.initState();
    _currentColor = widget.initialColor;
    _textController = TextEditingController(text: ColorUtils.toHex(widget.initialColor).substring(1));
    _textController.addListener(_onHexTextChanged);
  }

  @override
  void dispose() {
    _textController.removeListener(_onHexTextChanged);
    _textController.dispose();
    super.dispose();
  }

  /// 文本框中输入满 6 位十六进制色值时，同步刷新色板选中颜色
  void _onHexTextChanged() {
    if (_syncingText) return;
    final String text = _textController.text;
    if (text.length != 6) return;
    final Color? parsed = ColorUtils.tryParseHex(text);
    if (parsed == null || parsed == _currentColor) return;
    setState(() => _currentColor = parsed);
  }

  /// 色板选色后回写文本框，保持两处显示一致
  void _onPickerColorChanged(Color color) {
    final String hex = ColorUtils.toHex(color).substring(1);
    setState(() => _currentColor = color);
    if (_textController.text.toUpperCase() == hex.toUpperCase()) return;
    _syncingText = true;
    _textController.text = hex;
    _textController.selection = TextSelection.collapsed(offset: hex.length);
    _syncingText = false;
  }

  /// 确认选择并回传颜色
  ///
  /// 优先使用文本框中的值，其次使用色板追踪的最终颜色
  void _confirm() {
    final String hex = _textController.text.isNotEmpty
        ? '#${_textController.text}'
        : ColorUtils.toHex(_currentColor);
    Navigator.of(context).pop(hex);
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 色板：Material 主色板 + HSV 色轮，关闭透明度（本应用只存 #RRGGBB）
          // onColorChanged 同步刷新对话框内的当前颜色并回写文本框
          ColorPicker(
            color: _currentColor,
            onColorChanged: _onPickerColorChanged,
            pickersEnabled: const <ColorPickerType, bool>{
              ColorPickerType.primary: true,
              ColorPickerType.accent: false,
              ColorPickerType.wheel: true,
            },
            enableShadesSelection: true,
            enableOpacity: false,
            showColorCode: false,
            showColorName: false,
            showMaterialName: false,
            showRecentColors: false,
            enableTooltips: false,
            width: 32,
            height: 32,
            padding: EdgeInsets.zero,
            columnSpacing: 12,
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 12, 8, 20),
            child: QwTextField(
              controller: _textController,
              autofocus: false,
              maxLines: 1,
              textAlignVertical: TextAlignVertical.center,
              maxLength: 6,
              inputFormatters: [
                _UpperCaseTextFormatter(),
                FilteringTextInputFormatter.allow(RegExp(_kValidHexPattern)),
              ],
              decoration: InputDecoration(
                isDense: true,
                hintText: '颜色值',
                counterText: '',
                prefixIcon: const Icon(Icons.tag, size: 18),
                prefixIconConstraints: const BoxConstraints(minWidth: 40),
                filled: true,
                fillColor: colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: colorScheme.primary, width: 1.4),
                ),
              ),
            ),
          ),
          // 操作按钮：取消 / 确定
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('取消')),
              const SizedBox(width: 12),
              FilledButton(onPressed: _confirm, child: const Text('确定')),
            ],
          ),
        ],
      ),
    );
  }
}

/// 把输入的十六进制色值统一转成大写，避免与色板回写值大小写不一致
class _UpperCaseTextFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    return newValue.copyWith(text: newValue.text.toUpperCase());
  }
}

/// 十六进制色值允许的字符集（不含 # 号，长度由 maxLength 限制）
const String _kValidHexPattern = r'[0-9a-fA-F]';
