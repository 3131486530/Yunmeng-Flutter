import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/core/utils/word_count_utils.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 浮卡与屏幕边缘的最小留白，与工具卡片、目录卡片一致
const double _cardFloatMargin = 16;

/// 浮卡最大宽度
const double _cardMaxWidth = 380;

/// 浮卡圆角，与目录卡片、格式设置卡片一致
const double _cardRadius = 18;

/// 浮卡材质抬升高度，与目录卡片、格式设置卡片一致
const double _cardElevation = 8;

/// 以自定义浮动卡片形式显示字数统计
///
/// 与格式设置卡片、目录卡片、右侧面板卡片同一套形态：透明遮罩的
/// showGeneralDialog 承载，卡片为 surface 底色 + elevation 8 + 18 圆角，
/// 点击遮罩仅关闭卡片、不穿透到下层编辑器；内容超出可用高度时卡片内滚动。
Future<void> showWordCountCard({
  required BuildContext context,
  required WordCountResult result,
  required String chapterTitle,
}) {
  final Size screenSize = MediaQuery.sizeOf(context);
  // 顶部状态栏取窗口视图的原始内边距，避免键盘开合引起卡片位置跳动
  final double topInset = View.of(context).padding.top / View.of(context).devicePixelRatio;
  // 键盘占用的高度要从可用区域里扣除，否则卡片会被键盘遮住
  final double bottomInset = MediaQuery.viewInsetsOf(context).bottom;
  final double cardWidth = math.min(_cardMaxWidth, screenSize.width - _cardFloatMargin * 2);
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
    barrierLabel: '关闭字数统计',
    pageBuilder: (BuildContext dialogContext, _, _) => Stack(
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
                    color: Theme.of(dialogContext).colorScheme.surface,
                    elevation: _cardElevation,
                    borderRadius: BorderRadius.circular(_cardRadius),
                    clipBehavior: Clip.antiAlias,
                    // 卡片内容加绘制隔离：开合只改变浮层，无需重绘统计列表
                    child: RepaintBoundary(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildWordCountCardHeader(dialogContext),
                          // 统计内容超出可用高度时由卡片内部滚动
                          Flexible(
                            child: SingleChildScrollView(
                              child: _WordCountDialogContent(
                                result: result,
                                chapterTitle: chapterTitle,
                              ),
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
    ),
  );
}

/// 卡片顶部标题行：标题与关闭按钮
///
/// 关闭按钮只收起卡片，不影响编辑器状态，关闭后由调用方把光标还给正文。
Widget _buildWordCountCardHeader(BuildContext dialogContext) {
  final ColorScheme colorScheme = Theme.of(dialogContext).colorScheme;
  return Padding(
    padding: const EdgeInsets.fromLTRB(20, 10, 8, 0),
    child: Row(
      children: [
        Text(
          '字数统计',
          style: dialogContext.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
        const Spacer(),
        IconButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          icon: const Icon(Icons.close_rounded, size: 20),
          color: colorScheme.onSurfaceVariant,
          visualDensity: VisualDensity.compact,
          tooltip: '关闭',
        ),
      ],
    ),
  );
}

/// 字数统计对话框内容
class _WordCountDialogContent extends StatelessWidget {
  final WordCountResult result;
  final String chapterTitle;

  const _WordCountDialogContent({
    required this.result,
    required this.chapterTitle,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 章节标题
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: colorScheme.primaryContainer.withValues(alpha: 0.3),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  chapterTitle,
                  style: context.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 8),
                Text(
                  '${result.wordCount} 字',
                  style: context.displayMedium?.copyWith(fontWeight: FontWeight.bold, color: colorScheme.primary),
                ),
              ],
            ),
          ),

          const SizedBox(height: 20),

          // 详细统计列表
          _buildStatItem(context, '字数', result.wordCount, Icons.text_fields),
          _buildStatItem(context, '中文字符', result.chineseChars, Icons.translate),
          _buildStatItem(context, '非中文单词', result.nonChineseWords, Icons.abc),
          _buildStatItem(context, '段落数', result.paragraphs, Icons.article_outlined),
          _buildStatItem(context, '标点符号', result.punctuation, Icons.abc),
          _buildStatItem(context, '数字', result.numbers, Icons.pin),
          _buildStatItem(context, '字符数（含空格、换行）', result.characters, Icons.space_bar),
          _buildStatItem(context, '字符数（不含空格、换行）', result.charactersWithoutSpaces, Icons.text_fields_outlined),
        ],
      ),
    );
  }

  /// 构建统计项
  Widget _buildStatItem(BuildContext context, String label, int count, IconData icon) {
    final colorScheme = Theme.of(context).colorScheme;
    
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Icon(
            icon,
            size: 18,
            color: context.iconTintOr(colorScheme.onSurfaceVariant),
          ),
          const SizedBox(width: 12),
          Text(
            label,
            style: context.bodyLarge?.copyWith(color: colorScheme.onSurface),
          ),
          const Spacer(),
          Text(
            count.toString(),
            style: context.titleMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}
