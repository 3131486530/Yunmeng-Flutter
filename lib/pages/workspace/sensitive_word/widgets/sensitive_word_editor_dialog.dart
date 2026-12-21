import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/sensitive_word_controller.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/shared/widgets/qw_dialogs.dart';
import 'package:yunmeng/shared/widgets/qw_snackbar.dart';
import 'package:yunmeng/shared/widgets/qw_text_field.dart';

/// 显示敏感词词库编辑弹窗
///
/// 弹窗内以多行文本承载全部词条，保存后写入书籍根目录并参与云同步。
/// 返回 true 表示词库已保存，用户取消时返回 false。
Future<bool> showSensitiveWordEditorDialog({
  required BuildContext context,
}) async {
  final result = await showDialogBase<bool>(
    context: context,
    title: '编辑敏感词库',
    subtitle: '词条以换行、空格或逗号分隔',
    titleIcon: Icons.edit_note_rounded,
    width: 520,
    height: 620,
    content: const _SensitiveWordEditorContent(),
  );
  return result ?? false;
}

/// 敏感词词库编辑弹窗内容
class _SensitiveWordEditorContent extends ConsumerStatefulWidget {
  const _SensitiveWordEditorContent();

  @override
  ConsumerState<_SensitiveWordEditorContent> createState() =>
      _SensitiveWordEditorContentState();
}

class _SensitiveWordEditorContentState
    extends ConsumerState<_SensitiveWordEditorContent> {
  /// 内容区左右留白
  static const double _horizontalPadding = 24;

  /// 词条输入控制器（以换行分隔现有词条）
  late final TextEditingController _controller;

  /// 词条输入框焦点节点
  final FocusNode _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    // 词条以顿号分隔载入，避免编辑时被展平成一行一条
    _controller = TextEditingController(
      text: ref.read(sensitiveWordProvider).words.join('、'),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  /// 退出输入框焦点
  void _unfocus() => FocusScope.of(context).unfocus();

  /// 解析输入内容
  ///
  /// 支持以换行、空格、逗号、顿号分隔，自动去除空白并去重。
  List<String> _parseWords(String raw) {
    final tokens = raw.split(RegExp(r'[\s,，、]+'));
    final result = <String>[];
    for (final token in tokens) {
      final value = token.trim();
      if (value.isNotEmpty && !result.contains(value)) {
        result.add(value);
      }
    }
    return result;
  }

  /// 保存词库
  Future<void> _handleSave() async {
    final words = _parseWords(_controller.text);
    final bool saved = await ref.read(sensitiveWordProvider.notifier).replaceAll(words);
    if (!mounted) return;
    // 写盘失败时词库已被服务回滚，不能按「已保存」关闭弹窗
    if (!saved) {
      SnackBarService.show(context, '保存词库失败，请重试');
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      // 仅保留上下留白，左右留白交由输入区与按钮行分别处理
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: _horizontalPadding,
              ),
              child: QwTextField(
                  controller: _controller,
                  focusNode: _focusNode,
                  onTapOutside: (_) => _unfocus(),
                  style: context.bodyMedium,
                  maxLines: null,
                  expands: true,
                  textAlignVertical: TextAlignVertical.top,
                  decoration: InputDecoration(
                    hintText: '用「、」分隔词条',
                    hintStyle: context.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.7,
                      ),
                    ),
                    filled: true,
                    fillColor: colorScheme.surfaceContainerHighest.withValues(
                      alpha: 0.5,
                    ),
                    isDense: true,
                    contentPadding: const EdgeInsets.all(12),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
            ),
          ),
          // 底部按钮
          Padding(
            padding: const EdgeInsets.fromLTRB(
              _horizontalPadding,
              12,
              _horizontalPadding,
              0,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: const Text('取消'),
                ),
                const SizedBox(width: 12),
                FilledButton(
                  onPressed: _handleSave,
                  style: FilledButton.styleFrom(
                    backgroundColor: colorScheme.primary,
                  ),
                  child: const Text('保存'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
