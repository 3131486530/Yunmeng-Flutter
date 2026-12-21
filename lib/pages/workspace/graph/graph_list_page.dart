import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/models/graph/graph_document.dart';
import 'package:yunmeng/core/services/graph_service.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/utils/color_utils.dart';
import 'package:yunmeng/core/utils/no_transition_route.dart';
import 'package:yunmeng/pages/workspace/graph/graph_editor_page.dart';
import 'package:yunmeng/pages/workspace/graph/whiteboard_settings_sheet.dart';
import 'package:yunmeng/shared/widgets/qw_snackbar.dart';

/// 白板列表页
///
/// 从侧滑栏「工具」进入：上方新建空白画布，
/// 下方列出该书已有的白板，点击进入画布编辑。
class GraphListPage extends StatefulWidget {
  const GraphListPage({super.key, required this.bookTitle});

  /// 当前书籍标题（白板存放在该书目录下的 graphs 子目录）
  final String bookTitle;

  @override
  State<GraphListPage> createState() => _GraphListPageState();
}

class _GraphListPageState extends State<GraphListPage> {
  List<GraphDocument> _documents = const <GraphDocument>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final documents = await GraphService.instance.list(widget.bookTitle);
    if (!mounted) return;
    setState(() {
      _documents = documents;
      _loading = false;
    });
  }

  Future<void> _create() async {
    final doc = GraphService.instance.create();
    final ok = await GraphService.instance.save(widget.bookTitle, doc);
    if (!mounted) return;
    if (!ok) {
      _toast('创建失败，请检查存储权限');
      return;
    }
    await _openEditor(doc);
  }

  Future<void> _openEditor(GraphDocument doc) async {
    await Navigator.of(context).push(
      NoTransitionPageRoute<bool>(
        builder: (_) =>
            GraphEditorPage(bookTitle: widget.bookTitle, document: doc),
      ),
    );
    await _reload();
  }

  Future<void> _delete(GraphDocument doc) async {
    final confirmed = await showDialog<bool>(
      context: context,
      // 全局无动画：删除确认弹窗直接出现
      animationStyle: AnimationStyle.noAnimation,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除白板'),
        content: Text('确定删除「${doc.title}」？删除后该白板的节点与连线将一并移除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final ok = await GraphService.instance.delete(widget.bookTitle, doc.id);
    if (!mounted) return;
    if (!ok) {
      _toast('删除失败');
      return;
    }
    await _reload();
  }

  void _toast(String message) {
    // 统一走无动画提示条，不做滑入滑出
    SnackBarService.show(context, message);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('白板')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _reload,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                children: [
                  GridView.count(
                    crossAxisCount: 2,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: 2.4,
                    children: [_buildTemplateCard(theme)],
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Text('我的白板', style: theme.textTheme.titleSmall),
                      const SizedBox(width: 8),
                      Text(
                        '${_documents.length}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (_documents.isEmpty)
                    _buildEmpty(theme)
                  else
                    for (final doc in _documents)
                      _buildDocumentTile(theme, doc),
                ],
              ),
            ),
    );
  }

  Widget _buildTemplateCard(ThemeData theme) {
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _create(),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Icon(
                Icons.dashboard_customize_outlined,
                size: 22,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '白板',
                  style: theme.textTheme.bodyMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                icon: const Icon(Icons.tune_rounded, size: 20),
                tooltip: '白板设置',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                onPressed: () => showWhiteboardSettingsSheet(context),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 白板名跟随白板设置里的标题字体、字号与颜色
  TextStyle _boardTitleStyle(ThemeData theme) {
    final SettingsService settings = SettingsService.instance;
    final String? hex = theme.brightness == Brightness.dark
        ? settings.whiteboardHeadingFontColorDark
        : settings.whiteboardHeadingFontColorLight;
    final TextStyle base =
        theme.textTheme.bodyMedium ?? const TextStyle(fontSize: 14);
    return base.copyWith(
      fontFamily: settings.whiteboardHeadingFontFamily,
      fontSize: settings.whiteboardHeadingFontSize,
      color: hex != null && hex.isNotEmpty
          ? ColorUtils.parseHex(hex)
          : theme.colorScheme.onSurface,
    );
  }

  Widget _buildDocumentTile(ThemeData theme, GraphDocument doc) {
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: theme.colorScheme.surfaceContainerHighest,
          child: Icon(Icons.dashboard_customize_outlined, size: 20),
        ),
        title: Text(
          doc.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: _boardTitleStyle(theme),
        ),
        subtitle: Text(
          '${doc.nodes.length} 节点 · ${_formatTime(doc.updatedAt)}',
          style: theme.textTheme.bodySmall,
        ),
        trailing: IconButton(
          icon: const Icon(Icons.delete_outline_rounded),
          tooltip: '删除',
          onPressed: () => _delete(doc),
        ),
        onTap: () => _openEditor(doc),
      ),
    );
  }

  Widget _buildEmpty(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Column(
        children: [
          Icon(
            Icons.account_tree_outlined,
            size: 44,
            color: theme.colorScheme.outline,
          ),
          const SizedBox(height: 10),
          Text(
            '还没有画布，点上方画布开始',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  String _formatTime(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }
}
