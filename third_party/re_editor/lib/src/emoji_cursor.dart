part of re_editor;

/// emoji 光标：用一段可自定义的文本（默认 🕸）替代默认竖条光标。
///
/// 占位约定（与「光标位置在前」的观感对齐）：
/// 1. 图案水平中心对准插入点 `dx`，即落在前后两个字之间的缝隙上，
///    不偏向任何一侧，也不会把前一个字整段盖住；
/// 2. 图案垂直方向整体下移一个图案高度：顶部落在行底附近，
///    图案本身悬在行的下方（下一行的上半部），不再占用本行字面空间；
/// 3. 字号按行高比例缩放，行高变化时图案大小随之变化，
///    但始终只占行高的一半左右，保持「挂在两字之间下方」的观感。
class EmojiCursor {
  const EmojiCursor._();

  /// 默认 emoji 图案
  static const String defaultText = '🕸';

  /// 字号相对行高的比例
  static const double _fontSizeRatio = 0.46;

  /// 图案底边相对行顶的基准位置比例（以行底为基准）
  static const double _bottomRatio = 1.0;

  /// 图案默认下移距离，单位是图案自身高度（1.0 即下移一个 emoji）
  static const double _defaultDropRatio = 1.0;

  /// 文本排版结果缓存：光标每帧重绘，避免重复 layout
  static final Map<String, TextPainter> _painterCache = <String, TextPainter>{};

  /// 取（或创建）指定文本与字号的排版对象
  static TextPainter _obtainPainter(String text, double fontSize) {
    final String key = '${text}_${fontSize.toStringAsFixed(2)}';
    TextPainter? painter = _painterCache[key];
    if (painter != null) {
      return painter;
    }
    if (_painterCache.length > 32) {
      _painterCache.clear();
    }
    painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontSize: fontSize, height: 1.0),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    _painterCache[key] = painter;
    return painter;
  }

  /// 在光标位置绘制 emoji 图案。
  ///
  /// [caretOffset] 中 `dx` 是插入点（两个字之间）的水平位置，`dy` 是该行顶部；
  /// [lineHeight] 为当前行高；[text] 为要显示的图案（通常为单个 emoji）；
  /// [dropRatio] 为图案相对行底的下移距离（以图案高度为单位），
  /// 正文编辑器用 1.0 让图案悬在行下方，单行输入框用 0.0 避免被裁切。
  static void paint(
    Canvas canvas, {
    required Offset caretOffset,
    required double lineHeight,
    required String text,
    double opacity = 1.0,
    double dropRatio = _defaultDropRatio,
  }) {
    if (lineHeight <= 6 || text.isEmpty) {
      return;
    }
    final double alpha = opacity.clamp(0.0, 1.0).toDouble();
    if (alpha <= 0.01) {
      return;
    }

    final TextPainter painter = _obtainPainter(
      text,
      lineHeight * _fontSizeRatio,
    );
    if (painter.width <= 0 || painter.height <= 0) {
      return;
    }

    // 水平居中于插入点：图案跨在前后两个字的缝隙上
    final double left = caretOffset.dx - painter.width / 2;
    // 先以行底为基准，再整体下移一个图案高度，让图案悬在行的下方
    final double baseBottom = caretOffset.dy + lineHeight * _bottomRatio;
    final double bottom = baseBottom + painter.height * dropRatio;
    final double top = bottom - painter.height;
    final Rect bounds = Rect.fromLTWH(left, top, painter.width, painter.height);

    final bool needLayer = alpha < 0.999;
    if (needLayer) {
      // emoji 多为彩色字形，单纯改文字颜色无法控制透明度，用图层整体降透明
      canvas.saveLayer(
        bounds,
        Paint()..color = Color.fromRGBO(0, 0, 0, alpha),
      );
    }
    painter.paint(canvas, Offset(left, top));
    if (needLayer) {
      canvas.restore();
    }
  }
}