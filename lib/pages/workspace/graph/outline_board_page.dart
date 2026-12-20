import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/models/graph/graph_document.dart';
import 'package:yunmeng/core/models/outline_models.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/utils/color_utils.dart';
import 'package:yunmeng/core/utils/outline_board_layout.dart';
import 'package:yunmeng/shared/dialogs/board_node_detail_card.dart';

import 'widgets/graph_canvas_painter.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 大纲的只读白板
///
/// 内容完全由大纲树投影而来：不读也不写 `.qwgraph`，退出时无需保存。
/// 点选节点后把大纲节点标识回传给编辑器，由编辑器负责滚动定位。
class OutlineBoardPage extends StatefulWidget {
  const OutlineBoardPage({
    super.key,
    required this.bookTitle,
    required this.roots,
  });

  /// 设定名，白板标题只显示该名称
  final String bookTitle;

  /// 打开视图时的大纲根节点快照
  final List<OutlineNode> roots;

  @override
  State<OutlineBoardPage> createState() => _OutlineBoardPageState();
}

class _OutlineBoardPageState extends State<OutlineBoardPage> {
  /// 投影文档；白板设置里的字号参与测量，变更后按新样式重建
  late GraphDocument _document;

  /// 当前投影使用的文字样式，用于判断设置是否发生变化
  TextStyle? _boardStyle;

  /// 上一次注入的标题文字样式
  TextStyle? _headingBoardStyle;

  /// 上一次注入的句子首字加粗放大开关
  bool? _sentenceLead;
  final TransformationController _controller = TransformationController();

  /// 画布可视区域尺寸，供「适配屏幕」换算
  Size _viewport = Size.zero;

  /// 首帧变换矩阵是否已写入；布局阶段写入后不再重复定位
  bool _initialViewApplied = false;

  /// 进入时的 1:1 视图，供「还原视图」恢复
  Matrix4? _restMatrix;

  /// 当前是否处于「适配全图」状态
  bool _fittedView = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncBoardStyle();
  }

  /// 同步白板设置（正文与标题各自的字体、字号、深浅色颜色），按新样式重建投影
  void _syncBoardStyle() {
    final TextStyle style = _resolveBoardTextStyle(Theme.of(context));
    final TextStyle headingStyle = _resolveBoardHeadingTextStyle(
      Theme.of(context),
    );
    // 句子首字开关会改变正文的换行宽度与实测高度，同样需要重建投影
    final bool sentenceLead =
        SettingsService.instance.outlineSentenceLeadEnabled;
    if (_boardStyle == style &&
        _headingBoardStyle == headingStyle &&
        _sentenceLead == sentenceLead) {
      return;
    }
    final bool isFirst = _boardStyle == null;
    _boardStyle = style;
    _headingBoardStyle = headingStyle;
    _sentenceLead = sentenceLead;
    OutlineBoardLayout.applyTextStyle(style);
    OutlineBoardLayout.applyHeadingTextStyle(headingStyle);
    OutlineBoardLayout.applySentenceLeadEnabled(sentenceLead);
    _document = OutlineBoardLayout.build(
      bookTitle: widget.bookTitle,
      roots: widget.roots,
    );
    if (isFirst) return;
    // 字号变化会改变节点尺寸，视图还原为 1:1 后重新定位
    _fittedView = false;
    if (_viewport != Size.zero) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _centerContent();
      });
    }
    setState(() {});
  }

  /// 白板设置里的标题字体、字号与深浅色标题颜色
  TextStyle _resolveBoardHeadingTextStyle(ThemeData theme) {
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

  /// 白板设置里的字体、字号与深浅色字体颜色
  TextStyle _resolveBoardTextStyle(ThemeData theme) {
    final SettingsService settings = SettingsService.instance;
    final String? hex = theme.brightness == Brightness.dark
        ? settings.whiteboardFontColorDark
        : settings.whiteboardFontColorLight;
    final TextStyle base =
        theme.textTheme.bodyMedium ?? const TextStyle(fontSize: 14);
    return base.copyWith(
      fontFamily: settings.whiteboardFontFamily,
      fontSize: settings.whiteboardFontSize,
      color: hex != null && hex.isNotEmpty
          ? ColorUtils.parseHex(hex)
          : theme.colorScheme.onSurface,
    );
  }

  @override
  void dispose() {
    // 退出时清掉注入样式，避免影响其它白板投影
    OutlineBoardLayout.applyTextStyle(null);
    OutlineBoardLayout.applyHeadingTextStyle(null);
    _controller.dispose();
    super.dispose();
  }

  /// 投影内容的真实包围盒（节点从留白处开始，不能从 (0,0) 起算）
  Rect get _contentBounds {
    if (_document.nodes.isEmpty) return Rect.zero;
    double minX = double.infinity;
    double minY = double.infinity;
    double maxX = 0;
    double maxY = 0;
    for (final GraphNode node in _document.nodes) {
      minX = math.min(minX, node.x);
      minY = math.min(minY, node.y);
      maxX = math.max(maxX, node.x + node.width);
      maxY = math.max(maxY, node.y + node.height);
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }

  /// 内容层尺寸（从原点铺到最右下的节点）
  Size get _contentSize {
    final Rect bounds = _contentBounds;
    return Size(math.max(bounds.right, 1), math.max(bounds.bottom, 1));
  }

  /// 首帧定位在布局阶段同步完成
  ///
  /// 此前把定位放在 postFrameCallback 里：首帧用单位矩阵绘制，节点先出现在左上角，
  /// 下一帧才跳到居中位置，打开只读白板时就会看到「从上瞬移到中间」的残影。
  /// InteractiveViewer 的变换监听在它自己的 initState 中注册，布局阶段尚未注册，
  /// 此时写入矩阵不会触发重建，可让首帧就落在最终位置。
  void _applyInitialView() {
    if (_initialViewApplied) return;
    if (_viewport.isEmpty || _contentBounds.isEmpty) return;
    _initialViewApplied = true;
    _centerContent();
  }

  /// 首帧定位：按 1:1 显示，节点与新建白板保持同样大小
  ///
  /// 内容小于视口时居中，大于视口时从左上留白处开始，超出部分靠拖动查看
  void _centerContent() {
    final Rect bounds = _contentBounds;
    final Size viewport = _viewport;
    if (bounds.isEmpty || viewport.isEmpty) return;
    const double margin = 24;
    final double dx = bounds.width + margin * 2 <= viewport.width
        ? (viewport.width - bounds.width) / 2 - bounds.left
        : margin - bounds.left;
    final double dy = bounds.height + margin * 2 <= viewport.height
        ? (viewport.height - bounds.height) / 2 - bounds.top
        : margin - bounds.top;
    _restMatrix = Matrix4.identity()
      ..setEntry(0, 3, dx)
      ..setEntry(1, 3, dy);
    _controller.value = _restMatrix!.clone();
  }

  /// 适配屏幕：把全部节点缩放到当前视口内并居中
  void _fitToViewport() {
    final Rect bounds = _contentBounds;
    final Size viewport = _viewport;
    if (bounds.isEmpty || viewport.isEmpty) return;
    // 左右各留 24、顶部留 24、底部留 64 给「只读投影」提示条
    const double sideMargin = 24;
    const double topMargin = 24;
    const double bottomMargin = 64;
    final double availWidth = math.max(1, viewport.width - sideMargin * 2);
    final double availHeight = math.max(
      1,
      viewport.height - topMargin - bottomMargin,
    );
    final double scale = math
        .min(
          math.min(availWidth / bounds.width, availHeight / bounds.height),
          1.0,
        )
        .clamp(0.1, 4.0)
        .toDouble();
    final double dx =
        (viewport.width - bounds.width * scale) / 2 - bounds.left * scale;
    final double dy =
        topMargin +
        (availHeight - bounds.height * scale) / 2 -
        bounds.top * scale;
    // 直接构造缩放 + 平移矩阵，避免依赖 Matrix4 的便捷方法在版本间差异
    _controller.value = Matrix4.identity()
      ..setEntry(0, 0, scale)
      ..setEntry(1, 1, scale)
      ..setEntry(0, 3, dx)
      ..setEntry(1, 3, dy);
  }

  /// 适配按钮：第一次看全图，第二次恢复进入时的 1:1 视图，如此循环
  void _toggleFit() {
    if (!mounted) return;
    if (_fittedView) {
      final Matrix4? rest = _restMatrix;
      setState(() {
        _fittedView = false;
        if (rest != null) _controller.value = rest.clone();
      });
      return;
    }
    setState(() {
      _fitToViewport();
      _fittedView = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final Size content = _contentSize;
    return Scaffold(
      // 与工具白板一致：画布底色跟随主题 surface
      backgroundColor: colorScheme.surface,
      appBar: AppBar(
        title: Text(
          widget.bookTitle,
          // 设定名跟随白板设置里的标题字体、字号与颜色
          style: _resolveBoardHeadingTextStyle(Theme.of(context)),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: <Widget>[
          IconButton(
            tooltip: _fittedView ? '还原视图' : '适配屏幕',
            icon: Icon(
              _fittedView
                  ? Icons.zoom_in_map_outlined
                  : Icons.fit_screen_outlined,
            ),
            onPressed: _toggleFit,
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          _viewport = Size(constraints.maxWidth, constraints.maxHeight);
          // 首帧定位必须在构建画布之前完成，否则会先画在左上再补跳
          _applyInitialView();
          return ClipRect(
            child: Stack(
              children: <Widget>[
                Positioned.fill(
                  child: InteractiveViewer(
                    constrained: false,
                    transformationController: _controller,
                    minScale: 0.1,
                    maxScale: 4,
                    // 与工具白板一致：留足边界，拖到内容外也不至于立刻卡住
                    boundaryMargin: const EdgeInsets.all(1600),
                    child: SizedBox(
                      width: math.max(content.width, 1),
                      height: math.max(content.height, 1),
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: <Widget>[
                          Positioned.fill(
                            child: CustomPaint(
                              painter: GraphCanvasPainter(
                                nodes: <String, GraphNode>{
                                  for (final GraphNode node in _document.nodes)
                                    node.id: node,
                                },
                                edges: _document.edges,
                                // 与工具白板一致：网格与连线都用实色，线条更实
                                gridColor: colorScheme.outlineVariant
                                    .withValues(alpha: 0.5),
                                edgeColor: colorScheme.outline,
                                labelColor: colorScheme.onSurfaceVariant,
                                labelBackground: colorScheme.surface,
                              ),
                              child: const SizedBox.expand(),
                            ),
                          ),
                          for (final GraphNode node in _document.nodes)
                            Positioned(
                              left: node.x,
                              top: node.y,
                              width: node.width,
                              // 不锁定高度：卡片按文本内容自适应，避免字体度量偏差裁掉末行
                              child: _OutlineBoardNodeCard(
                                node: node,
                                onTap: () => Navigator.of(
                                  context,
                                ).pop(OutlineBoardLayout.outlineIdOf(node.id)),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (_document.nodes.isEmpty)
                  const Center(
                    child: Text(
                      '大纲内容为空',
                      style: TextStyle(fontSize: 14, color: Colors.grey),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 画布上的单个只读节点卡片
class _OutlineBoardNodeCard extends StatelessWidget {
  const _OutlineBoardNodeCard({required this.node, required this.onTap});

  final GraphNode node;
  final VoidCallback onTap;

  /// 节点备注（投影时由大纲节点的 note 带入），为空时不显示查看入口
  String get _note => node.detail.trim();

  /// 查看备注：只读弹窗，不提供任何编辑动作
  Future<void> _showNote(BuildContext context) async {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    // 正文与标题分别取白板的正文字体设置与标题字体设置
    final TextStyle bodyStyle = OutlineBoardLayout.textStyleOf(
      isHeading: false,
    );
    final TextStyle headingStyle = OutlineBoardLayout.textStyleOf(
      isHeading: true,
    );
    final TextStyle noteStyle = bodyStyle.color == null
        ? bodyStyle.copyWith(color: colorScheme.onSurface)
        : bodyStyle;
    final TextStyle noteTitleStyle = headingStyle.color == null
        ? headingStyle.copyWith(color: colorScheme.onSurface)
        : headingStyle;
    final String trimmedText = node.text.trim();
    // 备注以自定义浮动卡片展示，与工具页白板、字数统计卡片同一套形态
    await showBoardNodeDetailCard(
      context: context,
      title: trimmedText.isEmpty ? '节点备注' : trimmedText,
      detail: _note,
      textStyle: noteStyle,
      titleStyle: noteTitleStyle,
    );
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    // 完全对齐工具页白板节点：浅灰容器色、1.4 描边、10 圆角、内边距 10/6、文本居中
    final TextStyle boardStyle = OutlineBoardLayout.textStyleOf(
      isHeading: node.shape == 'h1',
    );
    // 白板设置未配置字体颜色时用主题前景色兜底
    final TextStyle labelStyle = boardStyle.color == null
        ? boardStyle.copyWith(color: colorScheme.onSurface)
        : boardStyle;
    final Widget card = Material(
      color: colorScheme.surfaceContainerHighest,
      elevation: 0,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: colorScheme.outlineVariant, width: 1.4),
          ),
          alignment: Alignment.center,
          child: Text.rich(
            OutlineBoardLayout.spanOf(
              node.text,
              isHeading: node.shape == 'h1',
              baseStyle: labelStyle,
            ),
            textAlign: TextAlign.center,
            softWrap: true,
            // 跟随投影测量值，不受系统字号缩放影响
            textScaler: TextScaler.noScaling,
          ),
        ),
      ),
    );
    if (_note.isEmpty) {
      return card;
    }
    // 有备注时在卡片右上角叠加眼睛符号，点击查看备注，卡片其余区域仍回到大纲
    return Stack(
      // 透传父约束，保证叠加眼睛符号后卡片宽度仍与投影测量一致
      fit: StackFit.passthrough,
      children: <Widget>[
        card,
        Positioned(
          right: 2,
          top: 2,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => unawaited(_showNote(context)),
            child: Container(
              width: 16,
              height: 16,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: colorScheme.surface,
                border: Border.all(color: colorScheme.outlineVariant),
              ),
              child: Icon(
                Icons.visibility_outlined,
                size: 11,
                color: context.iconTintOr(colorScheme.onSurfaceVariant),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
