import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/constants/punctuation_symbols.dart';
import 'package:yunmeng/core/providers/workspace_provider.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/pages/workspace/editor/novel_editor.dart';
import 'package:yunmeng/pages/workspace/editor/outline_editor.dart';
import 'package:yunmeng/pages/workspace/right_sidebar/widgets/quick_input_symbols_dialog.dart';
import 'package:yunmeng/shared/widgets/qw_dialogs.dart';
import 'package:yunmeng/shared/widgets/qw_snackbar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/workspace_controller.dart';

/// 显示插入符号面板
///
/// 符号取自「编辑符号列表」中的同一份配置，与移动端快捷输入栏保持一致；
/// 成对符号按「标点自动补全」设置决定是否同时补上结束符号。
Future<void> showQuickSymbolPanel(BuildContext context) async {
  final PunctuationSymbol? picked = await showDialogBase<PunctuationSymbol>(
    context: context,
    title: '插入符号',
    subtitle: '点击符号插入到正文光标处',
    titleIcon: Icons.tag_rounded,
    width: 460,
    height: 440,
    content: const _QuickSymbolContent(),
  );
  if (!context.mounted || picked == null) return;
  if (_insertSymbol(context, picked)) return;
  SnackBarService.show(context, '请先打开要输入的章节');
}

/// 把符号插入当前编辑器
///
/// 返回 false 表示当前没有可插入的编辑器。成对符号在自动补全开启时
/// 插入一对并把光标置于中间，与移动端快捷输入栏的行为一致。
bool _insertSymbol(BuildContext context, PunctuationSymbol symbol) {
  final WorkspaceProvider provider = ProviderScope.containerOf(context, listen: false).read(workspaceStateProvider).instance;
  final tab = provider.currentTab;
  final state = tab?.editorKey.currentState;

  final bool autoPair =
      symbol.isPairStart && SettingsService.instance.punctuationAutoCompleteEnabled;
  final String text = autoPair ? symbol.symbol + symbol.closing! : symbol.symbol;
  final int? caret = autoPair ? symbol.symbol.length : null;

  if (state is NovelEditorState) {
    state.insertText(text, caretOffsetInText: caret);
    state.requestEditorFocus();
    return true;
  }
  if (state is OutlineEditorState) {
    // 大纲编辑器以纯文本插入，成对符号同样整体写入
    state.insertPlainText(text);
    state.requestEditorFocus();
    return true;
  }
  return false;
}

/// 插入符号面板内容
///
/// 顶部为编辑符号列表入口，下方以换行网格排布全部符号；
/// 点选后返回所选符号，由调用方在弹窗关闭后插入，避免焦点被弹窗抢走。
class _QuickSymbolContent extends StatefulWidget {
  const _QuickSymbolContent();

  @override
  State<_QuickSymbolContent> createState() => _QuickSymbolContentState();
}

class _QuickSymbolContentState extends State<_QuickSymbolContent> {
  /// 面板展示的符号列表（编辑保存后刷新）
  late List<PunctuationSymbol> _symbols;

  @override
  void initState() {
    super.initState();
    _loadSymbols();
  }

  void _loadSymbols() {
    _symbols = PunctuationSymbols.displayKeys(SettingsService.instance.quickInputSymbols);
  }

  /// 打开符号列表编辑弹窗，关闭后刷新
  Future<void> _openEditor() async {
    await showQuickInputSymbolsDialog(context: context);
    if (!mounted) return;
    setState(_loadSymbols);
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;

    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '成对符号会按「标点自动补全」设置补全另一半',
                  style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ),
              TextButton.icon(
                onPressed: _openEditor,
                icon: const Icon(Icons.edit_note_rounded, size: 18),
                label: const Text('编辑符号'),
              ),
            ],
          ),
        ),
        Expanded(
          child: _symbols.isEmpty
              ? Center(
                  child: Text(
                    '符号列表为空，点击「编辑符号」添加',
                    style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                )
              : SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _symbols
                        .map(
                          (PunctuationSymbol symbol) => _buildSymbolButton(context, symbol),
                        )
                        .toList(),
                  ),
                ),
        ),
      ],
    );
  }

  /// 单个符号按键
  Widget _buildSymbolButton(BuildContext context, PunctuationSymbol symbol) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;

    return InkWell(
      onTap: () => Navigator.of(context).pop(symbol),
      borderRadius: BorderRadius.circular(8),
      hoverColor: colorScheme.primary.withValues(alpha: 0.08),
      child: Container(
        width: 44,
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: colorScheme.outlineVariant.withValues(alpha: 0.6)),
        ),
        child: Text(
          symbol.isPairStart ? '${symbol.symbol}${symbol.closing}' : symbol.symbol,
          maxLines: 1,
          overflow: TextOverflow.visible,
          style: context.bodyMedium?.copyWith(color: colorScheme.onSurface),
        ),
      ),
    );
  }
}