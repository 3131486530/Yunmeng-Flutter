import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/providers/workspace_provider.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/utils/code_line_selection_utils.dart';
import 'package:yunmeng/core/utils/paragraph_formatter.dart';
import 'package:yunmeng/pages/workspace/editor/novel_editor.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/settings_controller.dart';
import 'package:yunmeng/core/providers/riverpod/workspace_controller.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 段落整理的执行结果
enum ParagraphFormatResult {
  /// 已按规则改写正文
  applied,

  /// 正文为空
  empty,

  /// 正文已符合规则，无需改写
  unchanged,

  /// 当前标签页没有正文（如设定项）
  unsupported,
}

/// 依据整理设置改写当前标签页正文
///
/// 仅对拥有文本控制器的标签页（章节、设定项正文）生效，改写过程不产生编辑事件，
/// 完成后标记已修改并触发自动保存。整理前后光标按字符对应关系还原，
/// 不会因为整篇重排被拉回文首。
ParagraphFormatResult applyParagraphFormat(WorkspaceProvider provider) {
  final tab = provider.currentTab;
  if (tab == null || tab.textController == null) {
    return ParagraphFormatResult.unsupported;
  }

  final controller = tab.textController!;
  final String currentText = controller.text;
  if (currentText.isEmpty) {
    return ParagraphFormatResult.empty;
  }

  // 记录整理前光标所在的扁平偏移量，整理后按同一处文字还原
  final selection = controller.selection;
  // 选择范围未初始化时 extent 为 -1，此时按文首处理
  final bool hasCaret =
      selection.extentIndex >= 0 && selection.extentOffset >= 0;
  final int caretOffset = hasCaret
      ? CodeLineSelectionUtils.flatOffsetOf(
          currentText,
          selection.extentIndex,
          selection.extentOffset,
        )
      : 0;

  final ParagraphFormatOutput output = ParagraphFormatter.format(
    currentText,
    cursorOffset: caretOffset,
  );
  final String formattedText = output.text;
  if (formattedText == currentText) {
    return ParagraphFormatResult.unchanged;
  }

  final int caret = output.cursorOffset.clamp(0, formattedText.length);

  // 程序化改写全文，不产生编辑事件
  tab.resetWordCountBaseline();
  NovelEditorState.runSilently(() {
    controller.text = formattedText;
    controller.selection = CodeLineSelectionUtils.collapsedSelection(
      formattedText,
      caret,
    );
  });

  // 视口回到光标所在行，整理后仍停留在原来阅读/书写的位置
  final state = tab.editorKey.currentState;
  if (state is NovelEditorState) {
    state.scrollToCursor();
  }

  // 标记为已修改并更新字数统计
  if (!tab.isModified) {
    tab.isModified = true;
    provider.notifyTabModified(tab.id);
  }
  tab.updateWordCount();
  provider.notifyWordCountUpdated();

  // 触发自动保存
  provider.triggerAutoSave();

  return ParagraphFormatResult.applied;
}

/// 整理结果的提示文案
String paragraphFormatResultMessage(ParagraphFormatResult result) {
  switch (result) {
    case ParagraphFormatResult.applied:
      return '已按规则整理段落';
    case ParagraphFormatResult.unchanged:
      return '当前正文已符合整理规则，无需改动';
    case ParagraphFormatResult.empty:
      return '当前正文为空，无需整理';
    case ParagraphFormatResult.unsupported:
      return '当前标签页没有正文，无法整理';
  }
}

/// 快捷输入栏「立即整理正文」：按已保存的规则直接整理，不打开设置卡片
///
/// 整理后把焦点还给编辑器，光标留在整理前停留的位置，
/// 连续排版时不必重新点一次正文。
Future<void> runInstantParagraphFormat(BuildContext context) async {
  final provider = ProviderScope.containerOf(context, listen: false).read(workspaceStateProvider).instance;
  FocusManager.instance.primaryFocus?.unfocus();

  final ParagraphFormatResult result = applyParagraphFormat(provider);
  if (context.mounted) {
    SnackBarService.show(context, paragraphFormatResultMessage(result));
  }

  provider.restoreEditorFocus();
  await Future<void>.delayed(const Duration(milliseconds: 32));
  if (!provider.currentEditorHasFocus) provider.restoreEditorFocus();
}

/// 弹出段落整理设置卡片
///
/// 卡片以半透明遮罩的浮动卡片承载：点击卡片之外仅关闭，点击「立即整理」后
/// 先关闭卡片再执行整理，并把结果以提示条告知用户
Future<void> showParagraphFormatCard(
  BuildContext context,
  WorkspaceProvider provider,
) async {
  final ParagraphFormatResult? result =
      await showGeneralDialog<ParagraphFormatResult>(
        context: context,
        barrierDismissible: true,
        barrierColor: Colors.black.withValues(alpha: 0.3),
        barrierLabel: '关闭段落整理',
        transitionDuration: Duration.zero,
        pageBuilder: (_, _, _) =>
            ParagraphFormatCard(onApply: () => applyParagraphFormat(provider)),
      );

  if (result == null || !context.mounted) return;
  SnackBarService.show(context, paragraphFormatResultMessage(result));
}

/// 段落整理设置卡片
///
/// 集中配置「段落整理」的断行规则与段落排版，并直接对当前标签页执行整理。
/// 语音码字的内容常堆积成一段，按句末标点断行后即成为正常段落。
class ParagraphFormatCard extends StatefulWidget {
  /// 卡片最大宽度
  static const double maxWidth = 340;

  /// 卡片与屏幕左右边缘的最小留白
  static const double screenMargin = 24;

  /// 点击「立即整理」时执行整理，返回值回传给弹出方用于提示
  final ParagraphFormatResult Function() onApply;

  const ParagraphFormatCard({super.key, required this.onApply});

  @override
  State<ParagraphFormatCard> createState() => _ParagraphFormatCardState();
}

class _ParagraphFormatCardState extends State<ParagraphFormatCard> {
  /// 自定义断行符号的输入框
  final TextEditingController _customMarkController = TextEditingController();

  @override
  void dispose() {
    _customMarkController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final settings = SettingsService.instance;
    final double keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final cardWidth = math.min(
      ParagraphFormatCard.maxWidth,
      MediaQuery.sizeOf(context).width - ParagraphFormatCard.screenMargin * 2,
    );
    // 键盘弹出后卡片要在剩余空间内滚动，避免被输入法顶出屏幕
    final double availableHeight = math.max(
      240.0,
      MediaQuery.sizeOf(context).height - keyboardInset,
    );

    return Padding(
      padding: EdgeInsets.only(bottom: keyboardInset),
      child: Center(
        child: Material(
          color: colorScheme.surface,
          elevation: 10,
          borderRadius: BorderRadius.circular(20),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: cardWidth,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: availableHeight * 0.72),
              child: Consumer(
                builder: (context, ref, _) {
                  ref.watch(settingsProvider.select((state) => state.revision));
                  return SingleChildScrollView(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _buildHeader(context, colorScheme),
                          const SizedBox(height: 4),
                          Text(
                            '把语音码字堆在一起的正文按句末标点断开，并统一段落排版',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: colorScheme.onSurfaceVariant),
                          ),
                          _buildDivider(colorScheme),
                          _buildGroupLabel(context, colorScheme, '断行规则'),
                          const SizedBox(height: 10),
                          _buildSwitchRow(
                            context,
                            icon: Icons.short_text_rounded,
                            label: '句末标点后换行',
                            value: settings.paragraphBreakEnabled,
                            onChanged: (value) =>
                                settings.updateParagraphBreakEnabled(value),
                          ),
                          const SizedBox(height: 8),
                          _buildMarkChips(context, settings),
                          const SizedBox(height: 8),
                          _buildCustomMarkRow(context, settings),
                          const SizedBox(height: 6),
                          _buildSwitchRow(
                            context,
                            icon: Icons.merge_type_rounded,
                            label: '忽略原有换行，整篇重排',
                            value: settings.paragraphReflowEnabled,
                            onChanged: (value) =>
                                settings.updateParagraphReflowEnabled(value),
                          ),
                          _buildDivider(colorScheme),
                          _buildGroupLabel(context, colorScheme, '段落排版'),
                          const SizedBox(height: 10),
                          _buildSwitchRow(
                            context,
                            icon: Icons.format_indent_increase_rounded,
                            label: '段首缩进两个字符',
                            value:
                                settings.isFirstLineIndentEnabled &&
                                settings.isFullWidthSpaceIndentEnabled,
                            onChanged: (value) =>
                                _setCharIndent(settings, value),
                          ),
                          const SizedBox(height: 6),
                          _buildSwitchRow(
                            context,
                            icon: Icons.format_line_spacing_rounded,
                            label: '段落之间空一行',
                            value: settings.autoLineBreak,
                            onChanged: (value) =>
                                settings.updateAutoLineBreak(value),
                          ),
                          _buildDivider(colorScheme),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.icon(
                              onPressed: () =>
                                  Navigator.of(context).pop(widget.onApply()),
                              icon: const Icon(
                                Icons.auto_fix_high_rounded,
                                size: 18,
                              ),
                              label: const Text('立即整理当前正文'),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '规则会保存；把它设为快捷输入栏图标可一键整理，'
                            '整理后光标留在原处',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: colorScheme.onSurfaceVariant
                                      .withValues(alpha: 0.7),
                                ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 关闭缩进时同时关闭排版缩进，避免只留字符缩进
  Future<void> _setCharIndent(SettingsService settings, bool value) async {
    await settings.updateIsFirstLineIndentEnabled(value);
    await settings.updateIsFullWidthSpaceIndentEnabled(value);
  }

  /// 卡片标题栏（标题 + 关闭按钮）
  Widget _buildHeader(BuildContext context, ColorScheme colorScheme) {
    return Row(
      children: [
        Icon(Icons.subject_rounded, size: 18, color: colorScheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            '段落整理',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: colorScheme.onSurface,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        IconButton(
          onPressed: () => Navigator.of(context).pop(),
          icon: const Icon(Icons.close_rounded, size: 18),
          visualDensity: VisualDensity.compact,
          tooltip: '关闭',
        ),
      ],
    );
  }

  /// 分组标签（主色竖条 + 标题文字）
  Widget _buildGroupLabel(
    BuildContext context,
    ColorScheme colorScheme,
    String text,
  ) {
    return Row(
      children: [
        Container(
          width: 3,
          height: 14,
          decoration: BoxDecoration(
            color: colorScheme.primary,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          text,
          style: Theme.of(context).textTheme.titleSmall?.copyWith(
            color: colorScheme.onSurface,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  /// 分组之间的分隔线
  Widget _buildDivider(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Divider(
        height: 1,
        color: colorScheme.outlineVariant.withValues(alpha: 0.4),
      ),
    );
  }

  /// 开关设置项（图标 + 名称 + 开关）
  Widget _buildSwitchRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 18, color: context.iconTintOr(colorScheme.onSurfaceVariant)),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            label,
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ),
        QwSwitch(value: value, onChanged: onChanged),
      ],
    );
  }

  /// 断行标点多选
  ///
  /// 内置选项覆盖句末标点与成对符号的右半部分；设置里额外保存的自定义符号
  /// 以可删除的标签追加显示。
  Widget _buildMarkChips(BuildContext context, SettingsService settings) {
    final colorScheme = Theme.of(context).colorScheme;
    final bool enabled = settings.paragraphBreakEnabled;
    final List<String> selected = _splitMarks(settings.paragraphBreakMarks);
    final List<String> customMarks = selected
        .where(
          (String mark) => !ParagraphFormatter.breakMarkOptions.contains(mark),
        )
        .toList(growable: false);

    return IgnorePointer(
      ignoring: !enabled,
      child: Opacity(
        opacity: enabled ? 1 : 0.38,
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final String mark in ParagraphFormatter.breakMarkOptions)
              FilterChip(
                label: Text(mark),
                selected: selected.contains(mark),
                visualDensity: VisualDensity.compact,
                showCheckmark: false,
                selectedColor: colorScheme.primaryContainer,
                labelStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: selected.contains(mark)
                      ? colorScheme.onPrimaryContainer
                      : colorScheme.onSurfaceVariant,
                ),
                onSelected: (bool isSelected) =>
                    settings.updateParagraphBreakMarks(
                      _toggleMark(selected, mark, isSelected),
                    ),
              ),
            for (final String mark in customMarks)
              InputChip(
                label: Text(mark),
                visualDensity: VisualDensity.compact,
                selected: true,
                showCheckmark: false,
                selectedColor: colorScheme.primaryContainer,
                labelStyle: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: colorScheme.onPrimaryContainer),
                deleteIcon: const Icon(Icons.close_rounded, size: 14),
                onDeleted: () => settings.updateParagraphBreakMarks(
                  _normalizeMarks(List<String>.from(selected)..remove(mark)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 自定义断行符号输入行
  ///
  /// 输入的字符逐个并入断行标点，便于把「，」「、」「——」等符号也当作断行位置。
  Widget _buildCustomMarkRow(BuildContext context, SettingsService settings) {
    final colorScheme = Theme.of(context).colorScheme;
    final bool enabled = settings.paragraphBreakEnabled;

    return IgnorePointer(
      ignoring: !enabled,
      child: Opacity(
        opacity: enabled ? 1 : 0.38,
        child: Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 38,
                child: TextField(
                  controller: _customMarkController,
                  textInputAction: TextInputAction.done,
                  style: Theme.of(context).textTheme.bodyMedium,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '自定义断行符号，如 ，、',
                    hintStyle: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.7,
                      ),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 9,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onSubmitted: (String value) =>
                      _addCustomMarks(settings, value),
                ),
              ),
            ),
            const SizedBox(width: 6),
            IconButton(
              onPressed: () =>
                  _addCustomMarks(settings, _customMarkController.text),
              icon: const Icon(Icons.add_circle_outline_rounded, size: 20),
              visualDensity: VisualDensity.compact,
              tooltip: '添加自定义断行符号',
            ),
          ],
        ),
      ),
    );
  }

  /// 把输入框里的字符逐个并入断行标点
  Future<void> _addCustomMarks(SettingsService settings, String raw) async {
    final List<String> entered = _splitMarks(raw)
        .where((String mark) => mark.trim().isNotEmpty && mark != '\u{3000}')
        .toList(growable: false);
    _customMarkController.clear();
    if (entered.isEmpty) return;

    final List<String> selected = _splitMarks(settings.paragraphBreakMarks);
    final List<String> next = List<String>.from(selected);
    for (final String mark in entered) {
      if (!next.contains(mark)) next.add(mark);
    }
    await settings.updateParagraphBreakMarks(_normalizeMarks(next));
  }

  /// 把标点字符串拆成单字符列表
  List<String> _splitMarks(String marks) {
    return marks.runes
        .map((int code) => String.fromCharCode(code))
        .toList(growable: false);
  }

  /// 切换某个断行标点，并按固定顺序回写设置
  ///
  /// 至少保留一个标点，避免全部取消后整篇不参与断句
  String _toggleMark(List<String> selected, String mark, bool isSelected) {
    final List<String> next = List<String>.from(selected);
    if (isSelected) {
      if (!next.contains(mark)) next.add(mark);
    } else {
      next.remove(mark);
      if (next.isEmpty) return mark;
    }

    return _normalizeMarks(next);
  }

  /// 内置标点按固定顺序在前，自定义标点按添加顺序在后
  String _normalizeMarks(List<String> marks) {
    final List<String> builtin = ParagraphFormatter.breakMarkOptions
        .where(marks.contains)
        .toList(growable: false);
    final List<String> custom = marks
        .where(
          (String mark) => !ParagraphFormatter.breakMarkOptions.contains(mark),
        )
        .toList(growable: false);
    return <String>[...builtin, ...custom].join();
  }
}
