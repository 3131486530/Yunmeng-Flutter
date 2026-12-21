import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// 白板节点详情浮动卡片的外框尺寸，与字数统计卡片保持一致
const double _cardFloatMargin = 16;
const double _cardMaxWidth = 360;
const double _cardRadius = 18;
const double _cardElevation = 8;

/// 以自定义浮动卡片展示白板节点的详情 / 备注
///
/// 形态与字数统计卡片、目录卡片统一：透明遮罩 showGeneralDialog 承载，
/// 卡片为 surface 底色 + elevation 8 + 18 圆角；点遮罩只关闭卡片、
/// 不穿透到下层白板画布；详情较长时在卡片内部滚动。
///
/// [title] 为卡片标题（通常取节点文本），[detail] 为只读详情正文，
/// [textStyle] 由调用方按各自白板的字号设置传入；[titleStyle] 传入后标题的
/// 字族与字号也跟随白板设置（仅把字重提到 w600），缺省时沿用主题标题样式。
Future<void> showBoardNodeDetailCard({
  required BuildContext context,
  required String title,
  required String detail,
  required TextStyle textStyle,
  TextStyle? titleStyle,
}) {
  final Size screenSize = MediaQuery.sizeOf(context);
  // 顶部状态栏取窗口视图原始内边距，避免键盘开合引起卡片位置跳动
  final double topInset =
      View.of(context).padding.top / View.of(context).devicePixelRatio;
  // 键盘占用的高度要从可用区域里扣除，否则卡片会被键盘遮住
  final double bottomInset = MediaQuery.viewInsetsOf(context).bottom;
  final double cardWidth = math.min(
    _cardMaxWidth,
    screenSize.width - _cardFloatMargin * 2,
  );
  final double maxHeight = math.max(
    200.0,
    screenSize.height - topInset - bottomInset - _cardFloatMargin * 2,
  );

  return showGeneralDialog<void>(
    transitionDuration: Duration.zero,
    context: context,
    barrierDismissible: true,
    // 遮罩全透明，层次由卡片底色与投影表达
    barrierColor: Colors.transparent,
    barrierLabel: '关闭节点详情',
    pageBuilder: (BuildContext dialogContext, _, _) {
      final ColorScheme colorScheme = Theme.of(dialogContext).colorScheme;
      // 标题字体跟随白板设置：字族、字号取白板样式，只把字重提到 w600；
      // 颜色缺失时用主题前景色兜底，避免白板未配颜色时标题不可见
      final TextStyle titleTextStyle = titleStyle == null
          ? Theme.of(dialogContext).textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w600) ??
                const TextStyle(fontWeight: FontWeight.w600)
          : titleStyle.copyWith(
              fontWeight: FontWeight.w600,
              color: titleStyle.color ?? colorScheme.onSurface,
            );
      return Stack(
        children: [
          Positioned.fill(
            child: Padding(
              padding: EdgeInsets.only(
                top: topInset + _cardFloatMargin,
                bottom: bottomInset + _cardFloatMargin,
              ),
              child: Center(
                child: SizedBox(
                  width: cardWidth,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: maxHeight),
                    child: Material(
                      color: colorScheme.surface,
                      elevation: _cardElevation,
                      borderRadius: BorderRadius.circular(_cardRadius),
                      clipBehavior: Clip.antiAlias,
                      child: RepaintBoundary(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // 标题行放在滚动内容之外，滚动时保持可见
                            Padding(
                              padding: const EdgeInsets.fromLTRB(20, 10, 8, 0),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: titleTextStyle,
                                    ),
                                  ),
                                  IconButton(
                                    onPressed: () =>
                                        Navigator.of(dialogContext).pop(),
                                    icon: const Icon(
                                      Icons.close_rounded,
                                      size: 20,
                                    ),
                                    color: colorScheme.onSurfaceVariant,
                                    visualDensity: VisualDensity.compact,
                                    tooltip: '关闭',
                                  ),
                                ],
                              ),
                            ),
                            Flexible(
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  12,
                                  20,
                                  20,
                                ),
                                child: SelectableText(detail, style: textStyle),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}
