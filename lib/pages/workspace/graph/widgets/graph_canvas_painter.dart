import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/models/graph/graph_document.dart';

/// 关系图画布底层绘制器
///
/// 负责绘制点状网格与全部连线；节点本身是真实 Widget，
/// 由调用方叠在上面，这里的绘制只使用节点坐标做几何计算，不参与命中测试。
class GraphCanvasPainter extends CustomPainter {
  GraphCanvasPainter({
    required this.nodes,
    required this.edges,
    required this.gridColor,
    required this.edgeColor,
    required this.labelColor,
    required this.labelBackground,
    this.showGrid = true,
  });

  /// 节点表（标识 -> 节点）
  final Map<String, GraphNode> nodes;

  /// 全部连线
  final List<GraphEdge> edges;

  /// 网格点颜色
  final Color gridColor;

  /// 连线颜色
  final Color edgeColor;

  /// 连线说明文字颜色
  final Color labelColor;

  /// 连线说明底色
  final Color labelBackground;

  /// 是否绘制点状网格
  final bool showGrid;

  /// 网格间距
  static const double _gridStep = 80;

  /// 网格点半径
  static const double _dotRadius = 1.2;

  @override
  void paint(Canvas canvas, Size size) {
    if (showGrid) _paintGrid(canvas, size);
    _paintEdges(canvas);
  }

  void _paintGrid(Canvas canvas, Size size) {
    final paint = Paint()..color = gridColor;
    for (double x = 0; x <= size.width; x += _gridStep) {
      for (double y = 0; y <= size.height; y += _gridStep) {
        canvas.drawCircle(Offset(x, y), _dotRadius, paint);
      }
    }
  }

  void _paintEdges(Canvas canvas) {
    final linePaint = Paint()
      ..color = edgeColor
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;

    for (final edge in edges) {
      final from = nodes[edge.fromId];
      final to = nodes[edge.toId];
      if (from == null || to == null) continue;


      final start = Offset(from.x + from.width / 2, from.y + from.height / 2);
      final end = Offset(to.x + to.width / 2, to.y + to.height / 2);
      final direction = end - start;
      if (direction.distance < 1) continue;

      // 终点方向单位向量，连线收在节点边缘外侧，避免压住节点
      final unit = direction / direction.distance;
      final startPoint = _edgePoint(from, unit);
      final endPoint = _edgePoint(to, -unit);

      canvas.drawLine(startPoint, endPoint, linePaint);
      _paintArrow(canvas, endPoint, unit, edgeColor);
      if (edge.label.isNotEmpty) {
        _paintLabel(canvas, (startPoint + endPoint) / 2, edge.label);
      }
    }
  }

  /// 计算连线与节点边框的交点
  Offset _edgePoint(GraphNode node, Offset unit) {
    final centerX = node.x + node.width / 2;
    final centerY = node.y + node.height / 2;
    final halfWidth = node.width / 2;
    final halfHeight = node.height / 2;
    if (unit.dx == 0 && unit.dy == 0) return Offset(centerX, centerY);

    // 取横向与纵向到达边框所需比例的较小值
    final scaleX = unit.dx == 0 ? double.infinity : halfWidth / unit.dx.abs();
    final scaleY = unit.dy == 0 ? double.infinity : halfHeight / unit.dy.abs();
    final scale = math.min(scaleX, scaleY);
    return Offset(centerX + unit.dx * scale, centerY + unit.dy * scale);
  }

  /// 绘制箭头
  void _paintArrow(Canvas canvas, Offset tip, Offset unit, Color color) {
    const double length = 12;
    const double spread = 0.42;
    final angle = math.atan2(unit.dy, unit.dx);
    final left = Offset(
      tip.dx - length * math.cos(angle - spread),
      tip.dy - length * math.sin(angle - spread),
    );
    final right = Offset(
      tip.dx - length * math.cos(angle + spread),
      tip.dy - length * math.sin(angle + spread),
    );
    final paint = Paint()..color = color;
    canvas.drawPath(
      Path()
        ..moveTo(tip.dx, tip.dy)
        ..lineTo(left.dx, left.dy)
        ..lineTo(right.dx, right.dy)
        ..close(),
      paint,
    );
  }

  /// 绘制连线说明
  void _paintLabel(Canvas canvas, Offset anchor, String text) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontSize: 12, color: labelColor),
      ),
      textDirection: ui.TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: 160);

    final rect = Rect.fromCenter(
      center: anchor,
      width: painter.width + 12,
      height: painter.height + 6,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(4)),
      Paint()..color = labelBackground,
    );
    painter.paint(canvas, Offset(rect.left + 6, rect.top + 3));
  }

  @override
  bool shouldRepaint(covariant GraphCanvasPainter oldDelegate) => true;
}
