import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/settings_controller.dart';
import 'package:yunmeng/core/models/graph/graph_document.dart';
import 'package:yunmeng/core/services/graph_service.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/utils/color_utils.dart';
import 'package:yunmeng/core/utils/sentence_lead_span.dart';
import 'package:yunmeng/pages/workspace/graph/widgets/graph_canvas_painter.dart';
import 'package:yunmeng/shared/dialogs/board_node_detail_card.dart';
import 'package:yunmeng/shared/widgets/qw_dialogs.dart';
import 'package:yunmeng/shared/widgets/qw_snackbar.dart';

/// 白板编辑页
///
/// 画布内核：节点自由摆放、连线、拖拽、缩放平移、文本与详情编辑。
/// 节点高度按文本实测自适应，连线锚点与卡片同高。
class GraphEditorPage extends ConsumerStatefulWidget {
  const GraphEditorPage({
    super.key,
    required this.bookTitle,
    required this.document,
  });

  /// 所属书籍（用于定位 graphs 目录）
  final String bookTitle;

  /// 待编辑的白板文档
  final GraphDocument document;

  @override
  ConsumerState<GraphEditorPage> createState() => _GraphEditorPageState();
}

class _GraphEditorPageState extends ConsumerState<GraphEditorPage> {
  /// 画布最小逻辑尺寸（缩放前），节点超出时按需扩张
  static const double _minCanvasSize = 3000;

  /// 新建节点的默认尺寸（高度首次渲染后按文本实测替换）
  static const double _nodeWidth = 150;
  static const double _nodeHeight = 56;

  /// 自动保存防抖时长
  static const Duration _saveDebounce = Duration(milliseconds: 800);

  late GraphDocument _doc;
  final Set<String> _selected = <String>{};

  /// 画布缩放平移控制器（用于「适配屏幕」一键定位到全部节点）
  final TransformationController _transform = TransformationController();

  /// 当前画布可视区域尺寸（由 LayoutBuilder 写入，用于「适配屏幕」换算缩放）
  Size _viewport = const Size(360, 640);

  /// 是否已完成首帧定位（避免每次重建都重置视图）
  bool _viewInitialized = false;

  /// 点击「适配屏幕」前的视图，用于第二次点击还原
  Matrix4? _matrixBeforeFit;

  /// 当前是否处于「适配全图」状态
  bool _fittedView = false;

  Timer? _saveTimer;
  bool _dirty = false;

  /// 保存失败提示只弹一次，避免重试期间反复打扰
  bool _saveFailureNotified = false;

  /// 页面销毁后仍允许补做的重试次数
  int _orphanRetry = 0;

  /// 是否正在拖动节点（拖动期间关闭画布平移，避免手势冲突）
  bool _dragging = false;

  /// 拖动开始时的坐标快照：节点标识 -> [x, y]
  Map<String, List<double>> _moveBefore = <String, List<double>>{};

  /// 连线模式下已选中的起点节点
  String? _linkFrom;

  @override
  void initState() {
    super.initState();
    _doc = widget.document;
    if (_doc.nodes.length > GraphService.softNodeLimit) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _toast('节点数已超过 ${GraphService.softNodeLimit}，编辑可能卡顿');
        }
      });
    }
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _transform.dispose();
    // 退出时兜底落盘，避免最后一次改动未写入
    if (_dirty) {
      GraphService.instance.save(widget.bookTitle, _doc);
    }
    super.dispose();
  }

  /// 当前白板节点文字样式
  ///
  /// 字体、字号与颜色取自白板独立设置（未设置时跟随主题）
  TextStyle _nodeTextStyle(ThemeData theme) {
    final settings = SettingsService.instance;
    final String? hex = theme.brightness == Brightness.dark
        ? settings.whiteboardFontColorDark
        : settings.whiteboardFontColorLight;
    final base = theme.textTheme.bodyMedium ?? const TextStyle(fontSize: 14);
    return base.copyWith(
      fontFamily: settings.whiteboardFontFamily,
      fontSize: settings.whiteboardFontSize,
      color: hex != null && hex.isNotEmpty
          ? ColorUtils.parseHex(hex)
          : theme.colorScheme.onSurface,
    );
  }

  /// 当前白板标题文字样式（详情卡片标题等）
  ///
  /// 标题字体、字号与颜色取自白板独立设置，未设置时跟随主题
  TextStyle _headingTextStyle(ThemeData theme) {
    final settings = SettingsService.instance;
    final String? hex = theme.brightness == Brightness.dark
        ? settings.whiteboardHeadingFontColorDark
        : settings.whiteboardHeadingFontColorLight;
    final base = theme.textTheme.bodyMedium ?? const TextStyle(fontSize: 14);
    return base.copyWith(
      fontFamily: settings.whiteboardHeadingFontFamily,
      fontSize: settings.whiteboardHeadingFontSize,
      color: hex != null && hex.isNotEmpty
          ? ColorUtils.parseHex(hex)
          : theme.colorScheme.onSurface,
    );
  }

  // ===================== 保存 =====================

  void _markDirty() {
    _dirty = true;
    _saveTimer?.cancel();
    _saveTimer = Timer(_saveDebounce, _saveNow);
  }

  Future<void> _saveNow() async {
    _saveTimer?.cancel();
    if (!_dirty) return;
    final ok = await GraphService.instance.save(widget.bookTitle, _doc);
    if (ok) {
      _dirty = false;
      _saveFailureNotified = false;
      _orphanRetry = 0;
      return;
    }
    // 保存失败时保留脏标记并延迟重试；否则一次瞬时 IO 失败后改动会长期不落盘
    if (!mounted) {
      // 已经销毁（例如保存途中被返回关闭）：dispose 的兜底写入此时已执行过，
      // 若就此返回，这次改动就彻底丢失。这里在不打扰用户的前提下补做有限次重试。
      if (_orphanRetry < 3) {
        _orphanRetry++;
        _saveTimer = Timer(const Duration(seconds: 2), _saveNow);
      }
      return;
    }
    if (!_saveFailureNotified) {
      _saveFailureNotified = true;
      _toast('白板保存失败，稍后自动重试');
    }
    _saveTimer = Timer(const Duration(seconds: 2), _saveNow);
  }

  // ===================== 基础操作 =====================

  /// 变更文档并触发重建与延迟保存
  void _commit(VoidCallback change) {
    // 先落数据：弹窗确认后页面可能已被关闭，此时仍需保留用户改动
    change();
    _markDirty();
    // 页面已销毁时不再重建，改动由 dispose 兜底或延迟保存写盘
    if (mounted) setState(() {});
  }

  /// 画布宽度：至少 [_minCanvasSize]，节点超出时向外扩张
  double get _canvasWidth {
    double width = _minCanvasSize;
    for (final node in _doc.nodes) {
      final right = node.x + node.width + 400;
      if (right > width) width = right;
    }
    return width;
  }

  /// 画布高度：至少 [_minCanvasSize]，节点超出时向外扩张
  double get _canvasHeight {
    double height = _minCanvasSize;
    for (final node in _doc.nodes) {
      final bottom = node.y + node.height + 400;
      if (bottom > height) height = bottom;
    }
    return height;
  }

  void _toast(String message) {
    // 异步流程（保存失败重试等）可能在页面销毁后回到这里
    if (!mounted) return;
    // 统一走无动画提示条，不做滑入滑出
    SnackBarService.show(context, message);
  }

  // ===================== 节点操作 =====================

  void _addNode() {
    if (_doc.nodes.length >= GraphService.softNodeLimit * 2) {
      _toast('节点数量已达上限，请拆分白板');
      return;
    }
    final int index = _doc.nodes.length;
    // 新节点落在当前视野正中间，连续添加时轻微错开，避免完全重叠
    final Offset center = _viewCenterInCanvas();
    final double shift = (index % 6) * 18;
    final node = GraphNode(
      id: GraphService.instance.newNodeId(),
      text: '新节点',
      x: math.max(0, center.dx - _nodeWidth / 2 + shift),
      y: math.max(0, center.dy - _nodeHeight / 2 + shift),
      width: _nodeWidth,
      height: _nodeHeight,
    );
    _doc.nodes.add(node);
    _commit(() {
      _selected
        ..clear()
        ..add(node.id);
    });
    if (_doc.nodes.length > GraphService.softNodeLimit) {
      _toast('节点超过 ${GraphService.softNodeLimit} 个，编辑可能卡顿');
    }
  }

  void _deleteSelected() {
    if (_selected.isEmpty) return;
    final nodes = _doc.nodes
        .where((n) => _selected.contains(n.id))
        .toList(growable: false);
    if (nodes.isEmpty) return;
    final ids = nodes.map((n) => n.id).toSet();
    final edges = _doc.edges
        .where((e) => ids.contains(e.fromId) || ids.contains(e.toId))
        .toList(growable: false);

    _doc.nodes.removeWhere((n) => ids.contains(n.id));
    final edgeIds = edges.map((e) => e.id).toSet();
    _doc.edges.removeWhere((e) => edgeIds.contains(e.id));
    _commit(() {
      _selected.clear();
      _linkFrom = null;
    });
  }

  // ===================== 节点筛选 =====================

  /// 当前应渲染的节点标识集合
  Set<String> _visibleIds() => _doc.nodes.map((n) => n.id).toSet();

  Future<void> _editText(GraphNode node) async {
    await showInputDialog(
      context: context,
      title: '编辑文本',
      hintText: '节点文本',
      initialValue: node.text,
      maxLines: 3,
      allowEmpty: true,
      onConfirm: (value) async {
        final String text = value.trim();
        if (text.isEmpty || text == node.text) return null;
        node.text = text;
        _commit(() {});
        return null;
      },
    );
  }

  // ===================== 连线操作 =====================

  void _startLink() {
    if (_selected.length != 1) {
      _toast('请先选中一个节点作为起点');
      return;
    }
    setState(() {
      _linkFrom = _selected.first;
    });
  }

  void _createEdge(String fromId, String toId) {
    final exists = _doc.edges.any(
      (e) =>
          e.fromId == fromId && e.toId == toId ||
          e.fromId == toId && e.toId == fromId,
    );
    if (exists) {
      _toast('两个节点已经连线');
      return;
    }
    final edge = GraphEdge(
      id: GraphService.instance.newEdgeId(),
      fromId: fromId,
      toId: toId,
    );
    _doc.edges.add(edge);
    _commit(() {});
  }

  Future<void> _editEdgeLabel(GraphEdge edge) async {
    await showInputDialog(
      context: context,
      title: '连线说明',
      hintText: '如：师徒、敌对、隶属',
      initialValue: edge.label,
      allowEmpty: true,
      onConfirm: (value) async {
        final String label = value.trim();
        if (label == edge.label) return null;
        edge.label = label;
        _commit(() {});
        return null;
      },
    );
  }

  void _deleteEdgesOfSelection() {
    if (_selected.isEmpty) return;
    final edges = _doc.edges
        .where(
          (e) => _selected.contains(e.fromId) || _selected.contains(e.toId),
        )
        .toList();
    if (edges.isEmpty) {
      _toast('选中节点没有连线');
      return;
    }
    final ids = edges.map((e) => e.id).toSet();
    _doc.edges.removeWhere((e) => ids.contains(e.id));
    _commit(() {});
  }

  // ===================== 手势 =====================

  void _onTapNode(GraphNode node) {
    final linkFrom = _linkFrom;
    if (linkFrom != null) {
      if (linkFrom != node.id) {
        _createEdge(linkFrom, node.id);
      }
      _commit(() {
        _linkFrom = null;
        _selected
          ..clear()
          ..add(node.id);
      });
      return;
    }
    // 单选：点空白外的其他节点直接切换选中，重复点击同一节点取消选中
    _commit(() {
      if (_selected.contains(node.id)) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..add(node.id);
      }
    });
  }

  void _onNodeDragStart(GraphNode node) {
    _dragging = true;
    _moveBefore = <String, List<double>>{};
    final Set<String> targets = <String>{node.id};
    for (final id in targets) {
      final target = _doc.findNode(id);
      if (target != null) _moveBefore[id] = <double>[target.x, target.y];
    }
  }

  void _onNodeDragUpdate(GraphNode node, Offset delta) {
    // 以拖动起点记录的节点为准，拖动过程中位置快照只服务这一个节点
    final List<String> targets = _moveBefore.isEmpty
        ? <String>[node.id]
        : _moveBefore.keys.toList();
    setState(() {
      for (final id in targets) {
        final target = _doc.findNode(id);
        if (target == null) continue;
        final maxX = _canvasWidth - target.width;
        final maxY = _canvasHeight - target.height;
        target.x = (target.x + delta.dx).clamp(0.0, maxX).toDouble();
        target.y = (target.y + delta.dy).clamp(0.0, maxY).toDouble();
      }
    });
    _markDirty();
  }

  void _onNodeDragEnd() {
    _dragging = false;
    if (_moveBefore.isEmpty) return;
    final after = <String, List<double>>{};
    final before = <String, List<double>>{};
    _moveBefore.forEach((id, positions) {
      final target = _doc.findNode(id);
      if (target == null) return;
      if (target.x == positions[0] && target.y == positions[1]) return;
      before[id] = positions;
      after[id] = <double>[target.x, target.y];
    });
    _moveBefore = <String, List<double>>{};
    if (after.isEmpty) return;
    setState(() {});
  }

  // ===================== 标题 =====================

  Future<void> _rename() async {
    await showInputDialog(
      context: context,
      title: '重命名白板',
      hintText: '白板名称',
      initialValue: _doc.title,
      allowEmpty: true,
      onConfirm: (value) async {
        final String title = value.trim();
        if (title.isEmpty || title == _doc.title) return null;
        _commit(() => _doc.title = title);
        return null;
      },
    );
  }

  // ===================== 构建 =====================

  @override
  Widget build(BuildContext context) {
    // 白板字体 / 字号 / 颜色设置变化后重绘节点
    ref.watch(settingsProvider.select((state) => state.revision));
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: '返回',
          onPressed: () async {
            await _saveNow();
            if (context.mounted) Navigator.of(context).pop(true);
          },
        ),
        title: InkWell(
          onTap: _rename,
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _doc.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    // 白板名跟随白板设置里的标题字体、字号与颜色
                    style: _headingTextStyle(theme)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  Icons.edit_outlined,
                  size: 16,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.subject_rounded),
            tooltip: '编辑选中节点详情',
            onPressed: _editSelectedDetail,
          ),
          IconButton(
            icon: Icon(
              _fittedView
                  ? Icons.zoom_in_map_outlined
                  : Icons.fit_screen_outlined,
            ),
            tooltip: _fittedView ? '还原视图' : '适配屏幕',
            onPressed: _fitScreen,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Focus(
        autofocus: true,
        child: Stack(
          children: [
            Positioned.fill(child: _buildCanvas(theme)),
            if (_linkFrom != null)
              Positioned(
                left: 12,
                right: 12,
                top: 12,
                child: _buildLinkBanner(theme),
              ),
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
              child: SafeArea(child: _buildBottomBar(theme)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCanvas(ThemeData theme) {
    final visible = _visibleIds();
    return ClipRect(
      child: LayoutBuilder(
        builder: (context, constraints) {
          _viewport = Size(constraints.maxWidth, constraints.maxHeight);
          if (!_viewInitialized && !_viewport.isEmpty) {
            _viewInitialized = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _centerInitialView();
            });
          }
          return InteractiveViewer(
            constrained: false,
            transformationController: _transform,
            minScale: 0.1,
            maxScale: 4,
            boundaryMargin: const EdgeInsets.all(1600),
            // 拖动节点期间关闭画布平移，避免手势互相抢
            panEnabled: !_dragging,
            child: SizedBox(
              width: _canvasWidth,
              height: _canvasHeight,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: GraphCanvasPainter(
                        nodes: <String, GraphNode>{
                          for (final node in _doc.nodes)
                            if (visible.contains(node.id)) node.id: node,
                        },
                        edges: _doc.edges,
                        gridColor: theme.colorScheme.outlineVariant.withValues(
                          alpha: 0.5,
                        ),
                        edgeColor: theme.colorScheme.outline,
                        labelColor: theme.colorScheme.onSurfaceVariant,
                        labelBackground: theme.colorScheme.surface,
                      ),
                    ),
                  ),
                  for (final node in _doc.nodes)
                    if (visible.contains(node.id)) _buildNode(theme, node),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  bool _heightSyncScheduled = false;

  /// 按卡片宽度实测文本高度；变化时回写模型，保证连线锚点与卡片同高
  double _syncNodeHeight(ThemeData theme, GraphNode node) {
    final double measured = _measureNodeHeight(theme, node);
    if ((measured - node.height).abs() > 0.5) {
      node.height = measured;
      if (!_heightSyncScheduled) {
        _heightSyncScheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _heightSyncScheduled = false;
          if (mounted) _commit(() {});
        });
      }
    }
    return measured;
  }

  /// 用与卡片相同的字号、内边距与换行宽度测高，下限 36
  double _measureNodeHeight(ThemeData theme, GraphNode node) {
    final TextStyle style = _nodeTextStyle(theme);
    final TextPainter painter = TextPainter(
      text: SentenceLeadSpan.build(
        node.text,
        baseStyle: style,
        enabled: SettingsService.instance.outlineSentenceLeadEnabled,
      ),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
      maxLines: null,
    )..layout(maxWidth: math.max(40, node.width - 22));
    // 上下内边距 6+6，另留 2 像素吸收字体度量误差
    final double height = painter.height + 14;
    painter.dispose();
    return height < 36 ? 36 : height;
  }

  Widget _buildNode(ThemeData theme, GraphNode node) {
    final isSelected = _selected.contains(node.id);
    final isLinkSource = _linkFrom == node.id;
    final borderColor = isLinkSource
        ? theme.colorScheme.tertiary
        : isSelected
        ? theme.colorScheme.primary
        : theme.colorScheme.outlineVariant;
    final TextStyle labelStyle = _nodeTextStyle(theme)
        .copyWith(fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400);

    // 高度随文本实测：连线锚点与卡片用同一高度，长文本不再被省略号截断
    final double cardHeight = _syncNodeHeight(theme, node);

    return Positioned(
      left: node.x,
      top: node.y,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _onTapNode(node),
        onLongPress: () => _editText(node),
        onPanStart: (_) => _onNodeDragStart(node),
        onPanUpdate: (details) => _onNodeDragUpdate(node, details.delta),
        onPanEnd: (_) => _onNodeDragEnd(),
        onPanCancel: _onNodeDragEnd,
        child: SizedBox(
          width: node.width,
          height: cardHeight,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: node.width,
                height: cardHeight,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: borderColor,
                    width: isSelected || isLinkSource ? 2 : 1,
                  ),
                ),
                child: Text.rich(
                  SentenceLeadSpan.build(
                    node.text,
                    baseStyle: labelStyle,
                    enabled:
                        SettingsService.instance.outlineSentenceLeadEnabled,
                  ),
                  textAlign: TextAlign.center,
                  softWrap: true,
                  textScaler: TextScaler.noScaling,
                ),
              ),
              // 有详情的节点右上角带一个详情符号，点它查看，不额外标注底色
              if (node.detail.isNotEmpty)
                Positioned(
                  right: 4,
                  top: 4,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => unawaited(_viewNodeDetail(node)),
                    child: Container(
                      width: 16,
                      height: 16,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: theme.colorScheme.surface,
                        border: Border.all(
                          color: theme.colorScheme.outlineVariant,
                        ),
                      ),
                      child: Icon(
                        Icons.visibility_outlined,
                        size: 11,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLinkBanner(ThemeData theme) {
    return Material(
      elevation: 2,
      borderRadius: BorderRadius.circular(10),
      color: theme.colorScheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(
              Icons.timeline_rounded,
              size: 18,
              color: theme.colorScheme.onTertiaryContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '连线模式：点击目标节点完成连线',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onTertiaryContainer,
                ),
              ),
            ),
            TextButton(
              onPressed: () => setState(() => _linkFrom = null),
              child: const Text('取消'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomBar(ThemeData theme) {
    final selectedNodes = _doc.nodes
        .where((n) => _selected.contains(n.id))
        .toList(growable: false);
    final hasSelection = selectedNodes.isNotEmpty;

    return Material(
      elevation: 3,
      borderRadius: BorderRadius.circular(14),
      color: theme.colorScheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          children: [
            if (!hasSelection)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    '点按选中节点，双指缩放，拖动空白处平移',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              )
            else ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  '已选 ${selectedNodes.length}',
                  style: theme.textTheme.labelMedium,
                ),
              ),
              const Spacer(),
              if (selectedNodes.length == 1)
                _barButton(
                  theme,
                  icon: Icons.edit_outlined,
                  label: '文本',
                  onTap: () => _editText(selectedNodes.first),
                ),
              _barButton(
                theme,
                icon: Icons.timeline_rounded,
                label: '连线',
                onTap: _startLink,
              ),
              PopupMenuButton<String>(
                tooltip: '更多',
                onSelected: (value) {
                  if (value == 'clearEdges') _deleteEdgesOfSelection();
                  if (value == 'edgeLabel') {
                    _editFirstEdgeLabel(selectedNodes.first);
                  }
                },
                itemBuilder: (context) => const [
                  PopupMenuItem(value: 'edgeLabel', child: Text('编辑连线说明')),
                  PopupMenuItem(value: 'clearEdges', child: Text('删除相关连线')),
                ],
              ),
              _barButton(
                theme,
                icon: Icons.delete_outline_rounded,
                label: '删除',
                onTap: _deleteSelected,
              ),
              _barButton(
                theme,
                icon: Icons.close_rounded,
                label: '取消',
                onTap: () => setState(() => _selected.clear()),
              ),
            ],
            if (!hasSelection)
              FilledButton.tonalIcon(
                onPressed: _addNode,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('新建节点'),
              ),
            if (!hasSelection) const SizedBox(width: 4),
            if (hasSelection)
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: IconButton(
                  icon: const Icon(Icons.add_rounded),
                  tooltip: '新建节点',
                  onPressed: _addNode,
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _editFirstEdgeLabel(GraphNode node) {
    final edges = _doc.edgesOf(node.id);
    if (edges.isEmpty) {
      _toast('该节点没有连线');
      return;
    }
    _editEdgeLabel(edges.first);
  }

  Widget _barButton(
    ThemeData theme, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        minimumSize: const Size(0, 36),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 20),
          Text(label, style: theme.textTheme.labelSmall),
        ],
      ),
    );
  }

  // ===================== 视图 =====================

  /// 当前视口中心在画布坐标系下的位置
  ///
  /// 画布变换只有缩放与平移，直接按矩阵分量反算，无需构造求逆矩阵
  Offset _viewCenterInCanvas() {
    final Matrix4 matrix = _transform.value;
    final double scale = matrix[0] == 0 ? 1 : matrix[0];
    return Offset(
      (_viewport.width / 2 - matrix[12]) / scale,
      (_viewport.height / 2 - matrix[13]) / scale,
    );
  }

  /// 首帧定位：空白白板对齐画布中心，已有节点时居中到节点范围
  ///
  /// 这里只做 1:1 平移、不改缩放，保证新建白板与再次打开时节点都是原始大小
  void _centerInitialView() {
    if (_viewport.isEmpty) return;
    double cx = _canvasWidth / 2;
    double cy = _canvasHeight / 2;
    if (_doc.nodes.isNotEmpty) {
      double minX = double.infinity;
      double minY = double.infinity;
      double maxX = -double.infinity;
      double maxY = -double.infinity;
      for (final node in _doc.nodes) {
        minX = math.min(minX, node.x);
        minY = math.min(minY, node.y);
        maxX = math.max(maxX, node.x + node.width);
        maxY = math.max(maxY, node.y + node.height);
      }
      cx = (minX + maxX) / 2;
      cy = (minY + maxY) / 2;
    }
    _transform.value = Matrix4.identity()
      ..setEntry(0, 3, _viewport.width / 2 - cx)
      ..setEntry(1, 3, _viewport.height / 2 - cy);
  }

  /// 全部节点的真实包围盒
  ///
  /// 节点坐标普遍远离画布原点（新节点落在视野中心），不能从 (0,0) 起算，
  /// 否则平移量按 0 起点算，内容会被推到右下角
  Rect get _nodeBounds {
    if (_doc.nodes.isEmpty) return Rect.zero;
    double minX = double.infinity;
    double minY = double.infinity;
    double maxX = 0;
    double maxY = 0;
    for (final node in _doc.nodes) {
      minX = math.min(minX, node.x);
      minY = math.min(minY, node.y);
      maxX = math.max(maxX, node.x + node.width);
      maxY = math.max(maxY, node.y + node.height);
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }

  /// 适配屏幕：把全部节点缩放到当前视口内并居中；再次点击还原原视图
  void _fitScreen() {
    if (_fittedView) {
      final Matrix4? rest = _matrixBeforeFit;
      setState(() {
        _fittedView = false;
        if (rest != null) _transform.value = rest.clone();
      });
      return;
    }
    final Rect bounds = _nodeBounds;
    // 顶部 12 给连线提示条、底部 96 给工具栏，左右各留 24
    const double sideMargin = 24;
    const double topMargin = 12;
    const double bottomMargin = 96;
    if (bounds.isEmpty) {
      setState(() {
        _matrixBeforeFit = _transform.value.clone();
        _fittedView = true;
        _transform.value = Matrix4.identity();
      });
      return;
    }
    final double availWidth = math.max(1, _viewport.width - sideMargin * 2);
    final double availHeight = math.max(
      1,
      _viewport.height - topMargin - bottomMargin,
    );
    final double scale = math
        .min(availWidth / bounds.width, availHeight / bounds.height)
        .clamp(0.1, 1.0)
        .toDouble();
    final double dx =
        (_viewport.width - bounds.width * scale) / 2 - bounds.left * scale;
    final double dy =
        topMargin +
        (availHeight - bounds.height * scale) / 2 -
        bounds.top * scale;
    // 直接写矩阵分量：缩放 + 平移，把内容居中放进当前视口
    setState(() {
      _matrixBeforeFit = _transform.value.clone();
      _fittedView = true;
      _transform.value = Matrix4.identity()
        ..setEntry(0, 0, scale)
        ..setEntry(1, 1, scale)
        ..setEntry(0, 3, dx)
        ..setEntry(1, 3, dy);
    });
  }

  // ===================== 节点详情 =====================

  /// 选中节点是否可作为单个操作对象
  GraphNode? get _singleSelected =>
      _selected.length == 1 ? _doc.findNode(_selected.first) : null;

  /// 点击右上角详情符号：弹出节点详情弹窗（只读）
  ///
  /// 改用自定义浮动卡片：透明遮罩 + surface 底色 + elevation 8 + 18 圆角，
  /// 点遮罩只关闭卡片、不穿透到画布，详情过长时在卡片内部滚动。
  /// 卡片只展示节点详情正文（字体、字号、颜色跟随白板设置），
  /// 不提供编辑动作，编辑入口保留在顶部菜单。
  Future<void> _viewNodeDetail(GraphNode node) async {
    if (mounted) {
      setState(() {
        _selected
          ..clear()
          ..add(node.id);
      });
    }
    final String detail = node.detail.trim();
    if (detail.isEmpty) return;
    final String trimmedText = node.text.trim();
    final String title = trimmedText.isEmpty ? '节点详情' : trimmedText;
    // 详情改为自定义浮动卡片，与目录卡片、字数统计卡片同一套形态
    await _showNodeDetailCard(detail, title);
  }

  /// 以自定义浮动卡片展示节点详情
  ///
  /// 复用共享卡片入口，形态与字数统计卡片、目录卡片一致；
  /// 字号沿用白板设置，详情较长时在卡片内部滚动。
  Future<void> _showNodeDetailCard(String detail, String title) {
    // 正文用白板正文设置，标题用白板标题设置（卡片内再加粗）
    return showBoardNodeDetailCard(
      context: context,
      title: title,
      detail: detail,
      textStyle: _nodeTextStyle(Theme.of(context)),
      titleStyle: _headingTextStyle(Theme.of(context)),
    );
  }

  /// 编辑节点详情：只写详情字段，不动节点底色
  Future<void> _showNodeDetail(GraphNode node) async {
    await showInputDialog(
      context: context,
      title: node.text.isEmpty ? '编辑节点详情' : node.text,
      hintText: '人口、特产、剧情线索…',
      confirmText: '保存',
      initialValue: node.detail,
      maxLines: 6,
      allowEmpty: true,
      // 输入内容跟随白板设置的字体、字号与颜色
      textStyle: _nodeTextStyle(Theme.of(context)),
      onConfirm: (value) async {
        _commit(() => node.detail = value.trim());
        return null;
      },
    );
  }

  /// 顶部入口：编辑当前选中节点的详情
  void _editSelectedDetail() {
    final node = _singleSelected;
    if (node == null) {
      _toast('先选中一个节点');
      return;
    }
    unawaited(_showNodeDetail(node));
  }
}
