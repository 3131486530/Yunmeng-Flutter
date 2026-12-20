import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:yunmeng/core/models/quick_phrase.dart';
import 'package:yunmeng/core/providers/workspace_provider.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/utils/clipboard_state_cache.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/pages/workspace/widgets/quick_phrase_manager_dialog.dart';
import 'package:yunmeng/shared/widgets/qw_dialogs.dart';
import 'package:yunmeng/shared/widgets/qw_snackbar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/workspace_controller.dart';

/// 显示快捷短语面板
///
/// 点选短语后插入到当前编辑器光标处；没有可插入的编辑器时复制到剪贴板，
/// 与移动端快捷输入栏的插入行为保持一致。面板底部提供管理入口。
Future<void> showQuickPhrasePanel(BuildContext context) async {
  final WorkspaceProvider provider = ProviderScope.containerOf(context, listen: false).read(workspaceStateProvider).instance;
  final QuickPhrase? selected = await showDialogBase<QuickPhrase>(
    context: context,
    title: '快捷短语',
    subtitle: '点击短语即可插入正文',
    titleIcon: Icons.quickreply_rounded,
    width: 480,
    height: 520,
    content: const _QuickPhrasePicker(),
  );
  if (!context.mounted || selected == null) return;
  // 光标在标题栏时插入标题，否则插入正文；两者都没有焦点时退化为复制
  if (provider.insertTextToRecentInput(selected.content)) return;
  await Clipboard.setData(ClipboardData(text: selected.content));
  ClipboardStateCache.markHasContent();
  if (!context.mounted) return;
  SnackBarService.show(context, '已复制：${selected.displayText}');
}

/// 快捷短语选择器
///
/// 列出全部快捷短语，点击返回所选短语由调用方插入正文；
/// 底部提供「管理短语」入口，管理弹窗关闭后重新读取最新列表。
class _QuickPhrasePicker extends StatefulWidget {
  const _QuickPhrasePicker();

  @override
  State<_QuickPhrasePicker> createState() => _QuickPhrasePickerState();
}

class _QuickPhrasePickerState extends State<_QuickPhrasePicker> {
  /// 当前短语列表（与管理弹窗保存后的结果保持同步）
  late List<QuickPhrase> _phrases;

  @override
  void initState() {
    super.initState();
    _phrases = List<QuickPhrase>.of(SettingsService.instance.quickPhrases);
  }

  /// 打开管理弹窗，关闭后刷新列表
  Future<void> _openManager() async {
    await showQuickPhraseManagerDialog(context: context);
    if (!mounted) return;
    setState(() => _phrases = List<QuickPhrase>.of(SettingsService.instance.quickPhrases));
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;

    return Column(
      children: <Widget>[
        Expanded(
          child: _phrases.isEmpty
              ? Center(
                  child: Text(
                    '还没有快捷短语，点击下方「管理短语」添加',
                    style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: _phrases.length,
                  itemBuilder: (BuildContext context, int index) {
                    final QuickPhrase phrase = _phrases[index];
                    return InkWell(
                      onTap: () => Navigator.of(context).pop(phrase),
                      hoverColor: colorScheme.primary.withValues(alpha: 0.08),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        child: Row(
                          children: <Widget>[
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    phrase.displayText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: context.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: colorScheme.onSurface,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    phrase.content,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                                  ),
                                ],
                              ),
                            ),
                            Icon(Icons.add_rounded, size: 18, color: colorScheme.primary),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
        Divider(height: 1, color: colorScheme.outlineVariant.withValues(alpha: 0.5)),
        TextButton.icon(
          onPressed: _openManager,
          icon: const Icon(Icons.edit_note_rounded, size: 18),
          label: const Text('管理短语'),
        ),
      ],
    );
  }
}