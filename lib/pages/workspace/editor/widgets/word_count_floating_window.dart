import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/constants/word_count_floating_mode.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/utils/color_utils.dart';
import 'package:re_editor/re_editor.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/settings_controller.dart';
import 'package:yunmeng/core/providers/riverpod/workspace_controller.dart';
import 'package:yunmeng/core/providers/riverpod/workspace_slice.dart';

/// 字数浮窗
///
/// 移动端叠加在编辑区上的一层半透明浮窗，实时显示当前标签页字数；
/// 开启码字速度后额外显示一行码字速度。显示位置由设置决定，
/// 位于底部时随编辑区一同被键盘上推。
/// 点击浮窗弹出「字数统计」弹窗，与底部状态栏点击字数使用同一统计页。
class WordCountFloatingWindow extends ConsumerStatefulWidget {
  const WordCountFloatingWindow({super.key, this.onTap});

  /// 点击浮窗时的回调，由外层打开字数统计弹窗；为空时不响应点击
  final VoidCallback? onTap;

  @override
  ConsumerState<WordCountFloatingWindow> createState() => _WordCountFloatingWindowState();
}

class _WordCountFloatingWindowState extends ConsumerState<WordCountFloatingWindow> {
  /// 可用的四角显示位置
  static const Set<String> _cornerPositions = {
    'topLeft',
    'topRight',
    'bottomLeft',
    'bottomRight',
  };

  /// 浮窗与编辑区边缘的间距
  ///
  /// 贴紧四角不留边距，避免右上角看起来"悬"在角落外侧
  static const double _edgeMargin = 0;

  /// 浮窗背景不透明度（半透明效果）
  static const double _backgroundOpacity = 0.72;

  /// 设置中未调整字号时使用的默认值
  static const double _defaultFontSize = 8;

  /// 字号允许的最小值与最大值
  ///
  /// 与「其它设置 - 字数浮窗 - 字号」下拉项一致。图标按 `字号 - 0.5` 计算边长，
  /// 若历史备份或手工修改的配置写入过小值会得到负尺寸并触发约束断言。
  static const double _minFontSize = 6;
  static const double _maxFontSize = 24;

  /// 当前生效的浮窗字号
  ///
  /// 独立于应用界面字号，由「其它设置 - 字数浮窗 - 字号」控制；
  /// 非有限值或非正数回落到默认值，超出区间的一律钳制到区间边界。
  double get _fontSize {
    final double size = SettingsService.instance.wordCountFloatingFontSize;
    if (!size.isFinite || size <= 0) return _defaultFontSize;
    return size.clamp(_minFontSize, _maxFontSize).toDouble();
  }

  /// 设置中自定义的浮窗字体颜色，未自定义时返回 null（跟随主题）
  Color? _customFontColor(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final String? hex = isDark
        ? SettingsService.instance.wordCountFloatingFontColorDark
        : SettingsService.instance.wordCountFloatingFontColorLight;
    if (hex == null || hex.isEmpty) return null;
    return ColorUtils.parseHex(hex);
  }

  @override
  Widget build(BuildContext context) {
    // 设置变化（开关、显示位置、码字速度）后需重建以应用
    ref.watch(settingsProvider.select((state) => state.revision));
    // 移动端专属功能
    
    // 未开启时不显示
    if (!SettingsService.instance.wordCountFloatingEnabled) return const SizedBox.shrink();

    // 显示位置限四角；历史设置里残留的已移除取值统一回落到右上
    final String rawPosition = SettingsService.instance.wordCountFloatingPosition;
    final String position = _cornerPositions.contains(rawPosition) ? rawPosition : 'topRight';

    // 字数随数据修订号刷新，切换标签与时序刷新各自独立
    ref.watchWorkspaceSlice(
      (workspace) => (
        workspace?.currentTab,
        workspace?.sessionTracker,
        workspace?.dataStamp,
      ),
    );
    final provider = ref.read(workspaceStateProvider).instance;
    final tab = provider.currentTab;
    // 没有打开的标签页时不显示
    if (tab == null) return const SizedBox.shrink();

    // 码字速度开启时需同时监听会话追踪器，随其每秒刷新
    final tracker = provider.sessionTracker;
    final speedEnabled = SettingsService.instance.wordCountFloatingSpeedEnabled;
    final Listenable listenable = speedEnabled && tracker != null
        ? Listenable.merge([provider.wordCountNotifier, tracker])
        : provider.wordCountNotifier;
    // 两项都关闭时仍保留字数，避免浮窗变为空白
    final bool showWordCount =
        SettingsService.instance.wordCountFloatingWordCountEnabled || !speedEnabled;

    // 计算浮窗贴靠的四角位置
    final bool alignTop = position == 'topLeft' || position == 'topRight';
    final bool alignLeft = position == 'topLeft' || position == 'bottomLeft';
    // 浮窗显示样式（标准、精简、极简）
    final mode = SettingsService.instance.wordCountFloatingMode;

    // 浮窗在编辑区 Stack 内按四角绝对定位
    final Widget floatingContent = ListenableBuilder(
        listenable: listenable,
        builder: (context, _) => TextFieldTapRegion(
          // 浮窗压在编辑区之上，点击它不算“点到输入框外面”。
          // 不声明点击区域时，按下就会触发标题输入框的 tapOutside 失焦逻辑，
          // 光标与键盘一起被收走，章节标题、大纲标题尤其明显。
          child: CodeEditorTapRegion(
            // 正文是自绘编辑器，失焦判定走 re_editor 自己的点击区域
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onTap,
              child: _buildWindow(
                context,
                tab.wordCount,
                speedEnabled ? (tracker?.writingSpeed ?? 0) : null,
                mode,
                showWordCount,
              ),
            ),
          ),
        ),
    );

    return Positioned(
      top: alignTop ? _edgeMargin : null,
      bottom: alignTop ? null : _edgeMargin,
      left: alignLeft ? _edgeMargin : null,
      right: alignLeft ? null : _edgeMargin,
      child: floatingContent,
    );
  }

  /// 构建浮窗内容
  ///
  /// [writingSpeed] 非空时额外渲染一行码字速度
  /// [mode] 决定每一行展示图标、标签与数值的组合
  /// [showWordCount] 控制是否渲染本章字数行
  Widget _buildWindow(
    BuildContext context,
    int wordCount,
    int? writingSpeed,
    WordCountFloatingMode mode,
    bool showWordCount,
  ) {
    final colorScheme = Theme.of(context).colorScheme;

    return Container(
      // 上下内边距压到 1，配合行高 1.0 使浮窗整体高度约为原来的三分之二
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        // 半透明底色，保留正文可见
        color: colorScheme.surface.withValues(alpha: _backgroundOpacity),
        // 直角浮窗，不保留圆角
        borderRadius: BorderRadius.zero,
        border: Border.all(color: colorScheme.outlineVariant.withValues(alpha: 0.6)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 8,
            offset: const Offset(0, 1.5),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 本章字数
          if (showWordCount)
            _buildRow(
              context,
              icon: Icons.text_fields_rounded,
              label: '字数',
              // 设置中可隐藏「字」后缀，仅保留数字
              value: SettingsService.instance.wordCountFloatingHideWordSuffix
                  ? '$wordCount'
                  : '$wordCount 字',
              mode: mode,
            ),
          if (writingSpeed != null) ...[
            // 码字速度
            _buildRow(
              context,
              icon: Icons.speed_rounded,
              label: '速度',
              value: '$writingSpeed 字/分',
              mode: mode,
            ),
          ],
        ],
      ),
    );
  }

  /// 构建单行统计
  ///
  /// 按 [mode] 决定是否渲染图标与标签，数值始终显示
  /// 字号、字体与颜色取自字数浮窗的独立设置，不跟随应用界面字体
  Widget _buildRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String value,
    required WordCountFloatingMode mode,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final double fontSize = _fontSize;
    final String? fontFamily = SettingsService.instance.wordCountFloatingFontFamily;
    final Color? customColor = _customFontColor(context);

    // 未指定字体时不使用主题文字样式，避免继承应用界面字体
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (mode.showIcon) ...[
          Icon(icon, size: fontSize - 0.5, color: colorScheme.primary),
          const SizedBox(width: 2),
        ],
        if (mode.showLabel) ...[
          Text(
            label,
            style: TextStyle(
              fontSize: fontSize - 0.5,
              height: 1,
              fontFamily: fontFamily,
              color: customColor ?? colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 3),
        ],
        Text(
          value,
          style: TextStyle(
            fontSize: fontSize,
            height: 1,
            fontFamily: fontFamily,
            color: customColor ?? colorScheme.onSurface,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}
