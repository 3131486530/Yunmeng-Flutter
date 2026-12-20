import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';
import 'package:uuid/uuid.dart';

import 'package:yunmeng/core/models/name_gen/name_dictionary.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/utils/color_utils.dart';
import 'package:yunmeng/core/utils/no_transition_route.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/shared/widgets/qw_text_field.dart';

/// 打开词典编辑页
///
/// [dictionary] 为空表示新建词典，否则表示编辑该词典；
/// 返回编辑后的词典对象；用户放弃编辑时返回 null。
///
/// 词典等同于一个章节：页面标题即词典名，正文即词条，一行一条。
/// 页面只由「标题栏 + 单个编辑器」两层构成，不做任何按键盘高度增删
/// 子节点的布局调整，因此输入法弹起时组件树结构不变、焦点不丢失。
Future<NameDictionary?> pushNameDictionaryEditorPage({
  required BuildContext context,
  NameDictionary? dictionary,
}) {
  return Navigator.of(context).push<NameDictionary>(
    NoTransitionPageRoute<NameDictionary>(
      builder: (_) => NameDictionaryEditorPage(dictionary: dictionary),
    ),
  );
}

/// 词典编辑页（章节式）
class NameDictionaryEditorPage extends StatefulWidget {
  const NameDictionaryEditorPage({super.key, this.dictionary});

  /// 待编辑的词典，为空表示新建
  final NameDictionary? dictionary;

  @override
  State<NameDictionaryEditorPage> createState() =>
      _NameDictionaryEditorPageState();
}

class _NameDictionaryEditorPageState extends State<NameDictionaryEditorPage> {
  late final TextEditingController _nameController;
  late final FocusNode _nameFocusNode;
  late final FocusNode _editorFocusNode;
  late final CodeLineEditingController _editor;

  /// 随机前缀字数（0 表示无前缀）
  late int _prefixLength;

  /// 随机后缀字数（0 表示无后缀）
  ///
  /// 与前缀互斥：任一时刻只有一侧可大于 0。
  late int _suffixLength;

  @override
  void initState() {
    super.initState();
    final NameDictionary? dictionary = widget.dictionary;
    _nameController = TextEditingController(text: dictionary?.name ?? '');
    _nameFocusNode = FocusNode();
    _editorFocusNode = FocusNode();
    final affix = NameDictionary.resolveAffix(
      dictionary?.prefixLength ?? 0,
      dictionary?.suffixLength ?? 0,
    );
    _prefixLength = affix.prefix;
    _suffixLength = affix.suffix;

    // 词条以顿号连接成一段连续文本，空词典保持空白
    final List<String> entries = dictionary == null
        ? const <String>[]
        : (dictionary.isEntryList ? dictionary.entries : dictionary.allEntries);
    _editor = CodeLineEditingController.fromText(entries.join('、'));
  }

  @override
  void dispose() {
    _nameController.dispose();
    _nameFocusNode.dispose();
    _editorFocusNode.dispose();
    _editor.dispose();
    super.dispose();
  }

  /// 解析编辑器正文为词条列表
  ///
  /// 以顿号为主，兼容换行、逗号分隔；去空词条并去重，保持原有顺序。
  List<String> _parseEntries(String text) {
    final Set<String> result = <String>{};
    for (final String raw in text.split(RegExp(r'[\r\n、，,]+'))) {
      final String entry = raw.trim();
      if (entry.isNotEmpty) result.add(entry);
    }
    return result.toList();
  }

  /// 保存并返回
  void _handleSave() {
    final String name = _nameController.text.trim();
    final NameDictionary? origin = widget.dictionary;
    final NameDictionary dictionary = NameDictionary.entryList(
      id: origin?.id ?? const Uuid().v4(),
      name: name.isEmpty ? '未命名词典' : name,
      entries: _parseEntries(_editor.text),
      orderIndex: origin?.orderIndex ?? NameDictionary.customOrderStart,
      prefixLength: _prefixLength,
    suffixLength: _suffixLength,
    );
    Navigator.of(context).pop(dictionary);
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: QwTextField(
          controller: _nameController,
          focusNode: _nameFocusNode,
          decoration: InputDecoration(
            isDense: true,
            border: InputBorder.none,
            hintText: '词典名',
            hintStyle: context.titleMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          style: context.titleMedium,
          maxLines: 1,
          textInputAction: TextInputAction.done,
          // 只让标题输入框自己失焦，不清理整个焦点域，避免编辑器被动重建
          onTapOutside: (_) => _nameFocusNode.unfocus(),
        ),
        actions: [
          TextButton(
            onPressed: _handleSave,
            child: const Text('保存'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            _buildAffixSelector(context),
            Expanded(child: _buildEditor(context)),
          ],
        ),
      ),
    );
  }

  /// 前缀 / 后缀选项
  ///
  /// 两者互斥：选择「前 N 字」时后缀自动回到「无后缀」并禁用；选择「后 N 字」
  /// 时前缀自动回到「无前缀」并禁用，因此不会出现前后缀同时替换。
  Widget _buildAffixSelector(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
      child: Row(
        children: [
          _buildAffixDropdown(
            value: _prefixLength,
            maxLength: NameDictionary.maxPrefixLength,
            enabled: _suffixLength == 0,
            label: (int length) => length == 0 ? '无前缀' : '前 $length 字',
            onChanged: (int value) => setState(() {
              _prefixLength = NameDictionary.clampPrefixLength(value);
              if (_prefixLength > 0) _suffixLength = 0;
            }),
          ),
          IconButton(
            onPressed: () => _showAffixHelp(context),
            icon: const Icon(Icons.help_outline, size: 18),
            color: colorScheme.onSurfaceVariant,
            tooltip: '前后缀用法',
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
          ),
          const SizedBox(width: 8),
          _buildAffixDropdown(
            value: _suffixLength,
            maxLength: NameDictionary.maxSuffixLength,
            enabled: _prefixLength == 0,
            label: (int length) => length == 0 ? '无后缀' : '后 $length 字',
            onChanged: (int value) => setState(() {
              _suffixLength = NameDictionary.clampSuffixLength(value);
              if (_suffixLength > 0) _prefixLength = 0;
            }),
          ),
        ],
      ),
    );
  }

  /// 单个前后缀下拉：0 显示「无前缀 / 无后缀」，其余显示「前 N 字 / 后 N 字」
  ///
  /// [enabled] 为 false 时下拉置灰不可选，但仍显示 0 对应的无前后缀文案，
  /// 与互斥后的真实状态保持一致。
  Widget _buildAffixDropdown({
    required int value,
    required int maxLength,
    required bool enabled,
    required String Function(int length) label,
    required ValueChanged<int> onChanged,
  }) {
    return DropdownButton<int>(
      value: value,
      isDense: true,
      borderRadius: BorderRadius.circular(10),
      items: <DropdownMenuItem<int>>[
        for (int i = 0; i <= maxLength; i++)
          DropdownMenuItem<int>(value: i, child: Text(label(i))),
      ],
      onChanged: enabled
          ? (int? next) {
              if (next == null) return;
              onChanged(next);
            }
          : null,
    );
  }

  /// 显示前后缀用法的浮动说明卡片
  ///
  /// 不用对话框样式：小卡片浮在内容之上、无标题栏，点空白处即关闭。
  Future<void> _showAffixHelp(BuildContext context) {
    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭前后缀说明',
      barrierColor: Colors.black.withValues(alpha: 0.12),
      transitionDuration: Duration.zero,
      pageBuilder: (
        BuildContext dialogContext,
        Animation<double> animation,
        Animation<double> secondaryAnimation,
      ) {
        final Size screen = MediaQuery.sizeOf(dialogContext);
        return Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: EdgeInsets.only(
              left: 16,
              right: 16,
              top: MediaQuery.paddingOf(dialogContext).top + 72,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: screen.width > 392 ? 360 : screen.width - 32,
              ),
              child: _buildAffixHelpCard(dialogContext),
            ),
          ),
        );
      },
      transitionBuilder: (
        BuildContext context,
        Animation<double> animation,
        Animation<double> secondaryAnimation,
        Widget child,
      ) {
        return FadeTransition(
          opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
          child: child,
        );
      },
    );
  }

  /// 前后缀用法说明卡片
  Widget _buildAffixHelpCard(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextStyle? body = context.bodySmall?.copyWith(
      color: colorScheme.onSurfaceVariant,
      height: 1.6,
    );
    return Material(
      color: colorScheme.surface,
      elevation: 6,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '前后缀用法',
              style: context.titleSmall?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text('无前缀 / 无后缀：词条原样参与随机抽取。', style: body),
            const SizedBox(height: 6),
            Text(
              '前 N 字：先随机抽一个词条，取它的前 N 个字作为新前缀；'
              '再随机抽一个词条，把它的前 N 个字替换成该前缀。',
              style: body,
            ),
            const SizedBox(height: 6),
            Text(
              '后 N 字：先随机抽一个词条，取它的后 N 个字作为新后缀；'
              '再随机抽一个词条，把它的后 N 个字替换成该后缀。',
              style: body,
            ),
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.4,
                ),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '示例（前缀 2 字）\n'
                '词条：腐朽的木棍、锋利的匕首、破旧的皮甲、生锈的铁剑\n'
                '可能生成：锋利的木棍、生锈的铁剑、破旧的皮甲\n\n'
                '示例（后缀 2 字）\n'
                '可能生成：腐朽的木棍、锋利的匕首、破旧的铁剑',
                style: body,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '前缀与后缀不能同时启用：选了任意一侧，另一侧自动回到'
              '「无前缀」或「无后缀」。',
              style: body,
            ),
            const SizedBox(height: 6),
            Text('词条本身不足 N 个字时不替换，保持原样。', style: body),
          ],
        ),
      ),
    );
  }

  /// 全屏编辑器：正文以顿号分隔词条
  Widget _buildEditor(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    // 正文字体与章节编辑器保持一致，保证词条排版和写作界面同源
    final settings = SettingsService.instance.settings;
    final bool breathing = true &&
        SettingsService.instance.settings.breathingCursorEnabled;
    return CodeEditor(
      controller: _editor,
      focusNode: _editorFocusNode,
      autofocus: false,
      wordWrap: true,
      hint: '用「、」分隔词条',
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      staticCursor: SettingsService.instance.settings.staticCursorEnabled,
      breathingCursor: breathing,
      style: CodeEditorStyle(
        fontSize: settings.fontSize,
        fontFamily: settings.fontFamily.isEmpty ? null : settings.fontFamily,
        fontHeight: settings.lineHeight,
        letterSpacing: settings.letterSpacing,
        textColor: ColorUtils.getFontColorForTheme(context),
        backgroundColor: Colors.transparent,
        cursorColor:
            ColorUtils.getCursorColorForTheme(context, colorScheme.primary),
        cursorWidth: 2,
        selectionColor: colorScheme.primary.withValues(alpha: 0.25),
        highlightColor: colorScheme.primary.withValues(alpha: 0.25),
      ),
    );
  }
}
