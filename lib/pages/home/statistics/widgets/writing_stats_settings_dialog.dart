import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/providers/riverpod/writing_stats_controller.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';
import 'package:yunmeng/shared/widgets/qw_text_field.dart';

/// 显示字数统计设置弹窗
///
/// 集中管理字数统计的设置：每日字数目标、是否包含粘贴字数、是否包含设定字数、
/// 是否记录今日章节字数，以及空闲判定时间。
Future<void> showWritingStatsSettingsDialog({
  required BuildContext context,
}) {
  return showDialogBase(
    context: context,
    title: '统计设置',
    width: 380,
    height: 400,
    adaptiveHeight: true,
    content: const _WritingStatsSettingsContent(),
  );
}

/// 统计设置弹窗内容
///
/// 各项设置直接读写全局字数统计状态，弹窗本身不持有状态实例
class _WritingStatsSettingsContent extends ConsumerStatefulWidget {
  const _WritingStatsSettingsContent();

  @override
  ConsumerState<_WritingStatsSettingsContent> createState() =>
      _WritingStatsSettingsContentState();
}

class _WritingStatsSettingsContentState
    extends ConsumerState<_WritingStatsSettingsContent> {
  /// 空闲判定时间的最小值（秒）
  static const int _minIdleSeconds = 1;

  /// 空闲判定时间的最大值（秒）
  static const int _maxIdleSeconds = 3600;

  /// 每日字数目标的上限（字）
  static const int _maxDailyGoal = 1000000;

  /// 空闲判定时间输入框控制器
  late final TextEditingController _idleController;

  /// 空闲判定时间输入框焦点节点（失焦时校正数值）
  late final FocusNode _idleFocusNode;

  /// 每日字数目标输入框控制器
  late final TextEditingController _goalController;

  /// 每日字数目标输入框焦点节点（失焦时校正数值）
  late final FocusNode _goalFocusNode;

  @override
  void initState() {
    super.initState();
    _idleController = TextEditingController(
      text: ref.read(writingStatsProvider).idleThresholdSeconds.toString(),
    );
    _idleFocusNode = FocusNode()..addListener(_handleIdleFocusChanged);
    _goalController = TextEditingController(
      text: ref.read(writingStatsProvider).dailyWordGoal.toString(),
    );
    _goalFocusNode = FocusNode()..addListener(_handleGoalFocusChanged);
  }

  @override
  void dispose() {
    // 先移除焦点监听，避免销毁过程中触发数值校正
    _idleFocusNode.removeListener(_handleIdleFocusChanged);
    _idleFocusNode.dispose();
    _idleController.dispose();
    _goalFocusNode.removeListener(_handleGoalFocusChanged);
    _goalFocusNode.dispose();
    _goalController.dispose();
    super.dispose();
  }

  /// 空闲判定时间输入变化
  ///
  /// 输入合法数值时立即保存，非法或超出范围时等待失焦统一校正
  void _handleIdleChanged(String text) {
    final int? seconds = int.tryParse(text);
    if (seconds == null) return;
    if (seconds < _minIdleSeconds || seconds > _maxIdleSeconds) return;
    ref.read(writingStatsProvider.notifier).setIdleThresholdSeconds(seconds);
  }

  /// 空闲判定时间输入框失焦时校正数值
  void _handleIdleFocusChanged() {
    if (_idleFocusNode.hasFocus) return;

    final int? seconds = int.tryParse(_idleController.text);
    // 输入为空或非法时恢复为已保存的值
    if (seconds == null) {
      _idleController.text =
          ref.read(writingStatsProvider).idleThresholdSeconds.toString();
      return;
    }
    // 超出范围时收敛到允许区间并写回输入框
    final int clamped = seconds.clamp(_minIdleSeconds, _maxIdleSeconds).toInt();
    _idleController.text = clamped.toString();
    ref.read(writingStatsProvider.notifier).setIdleThresholdSeconds(clamped);
  }

  /// 每日字数目标输入变化
  ///
  /// 允许输入 0（表示取消目标），超过上限时等待失焦统一校正
  void _handleGoalChanged(String text) {
    final int? goal = int.tryParse(text);
    if (goal == null) return;
    if (goal > _maxDailyGoal) return;
    ref.read(writingStatsProvider.notifier).setDailyWordGoal(goal);
  }

  /// 每日字数目标输入框失焦时校正数值
  void _handleGoalFocusChanged() {
    if (_goalFocusNode.hasFocus) return;

    final int? goal = int.tryParse(_goalController.text);
    // 输入为空或非法时恢复为已保存的值
    if (goal == null) {
      _goalController.text =
          ref.read(writingStatsProvider).dailyWordGoal.toString();
      return;
    }
    // 超出范围时收敛到允许区间并写回输入框
    final int clamped = goal.clamp(0, _maxDailyGoal).toInt();
    _goalController.text = clamped.toString();
    ref.read(writingStatsProvider.notifier).setDailyWordGoal(clamped);
  }

  @override
  Widget build(BuildContext context) {
    final stats = ref.watch(writingStatsProvider);
    final notifier = ref.read(writingStatsProvider.notifier);

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SettingTile(
            icon: Icons.insights_rounded,
            title: '每日字数目标',
            subtitle: stats.hasDailyWordGoal
                ? '今日数据与日历按该目标显示达成情况，填 0 取消目标'
                : '设定每日目标后可查看达成进度，填 0 表示不设目标',
            trailing: _buildGoalInput(context),
          ),
          const _SettingDivider(),
          _SettingTile(
            icon: Icons.content_paste_rounded,
            title: '包含粘贴字数',
            subtitle: '统计时计入粘贴产生的字数',
            trailing: QwSwitch(
              value: stats.includePasteWords,
              onChanged: (_) => notifier.toggleIncludePasteWords(),
            ),
          ),
          const _SettingDivider(),
          _SettingTile(
            icon: Icons.format_list_bulleted,
            title: '包含设定字数',
            subtitle: '开启后编辑设定项产生的字数计入统计',
            trailing: QwSwitch(
              value: stats.includeSettingWords,
              onChanged: notifier.setIncludeSettingWords,
            ),
          ),
          const _SettingDivider(),
          _SettingTile(
            icon: Icons.menu_book_outlined,
            title: '章节字数',
            subtitle: '只记录今日所有章节的字数，跨天自动清空',
            trailing: QwSwitch(
              value: stats.chapterWordCountEnabled,
              onChanged: notifier.setChapterWordCountEnabled,
            ),
          ),
          const _SettingDivider(),
          _SettingTile(
            icon: Icons.local_cafe_outlined,
            title: '空闲判定时间',
            subtitle: '超过该时间无编辑活动即视为空闲',
            trailing: _buildIdleInput(context),
          ),
        ],
      ),
    );
  }

  /// 构建每日字数目标输入框
  Widget _buildGoalInput(BuildContext context) {
    return _buildNumberInput(
      context,
      controller: _goalController,
      focusNode: _goalFocusNode,
      suffix: '字',
      hintText: '目标',
      onChanged: _handleGoalChanged,
    );
  }

  /// 构建空闲判定时间输入框
  Widget _buildIdleInput(BuildContext context) {
    return _buildNumberInput(
      context,
      controller: _idleController,
      focusNode: _idleFocusNode,
      suffix: '秒',
      onChanged: _handleIdleChanged,
    );
  }

  /// 构建窄幅数字输入框
  ///
  /// 两处输入项的边框、内边距与字号保持一致，仅后缀与回调不同
  Widget _buildNumberInput(
    BuildContext context, {
    required TextEditingController controller,
    required FocusNode focusNode,
    required String suffix,
    required ValueChanged<String> onChanged,
    String? hintText,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final inputTheme = Theme.of(context).inputDecorationTheme;

    // 以主题输入框边框为基础收小圆角，保留启用、聚焦等状态原有的边框颜色
    OutlineInputBorder smallRadius(InputBorder? border) {
      final BorderRadius radius = BorderRadius.circular(6);
      return border is OutlineInputBorder
          ? border.copyWith(borderRadius: radius)
          : OutlineInputBorder(borderRadius: radius);
    }

    return SizedBox(
      width: 92,
      child: QwTextField(
        controller: controller,
        focusNode: focusNode,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        textAlign: TextAlign.center,
        onChanged: onChanged,
        onSubmitted: (_) => focusNode.unfocus(),
        style: context.bodyMedium,
        decoration: InputDecoration(
          isDense: true,
          hintText: hintText,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 8,
          ),
          suffixText: suffix,
          suffixStyle: context.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
          border: smallRadius(inputTheme.border),
          enabledBorder: smallRadius(inputTheme.enabledBorder),
          focusedBorder: smallRadius(inputTheme.focusedBorder),
        ),
      ),
    );
  }
}

/// 统计设置项
///
/// 左侧图标 + 标题说明，右侧放置开关或输入控件。
class _SettingTile extends StatelessWidget {
  /// 设置项图标
  final IconData icon;

  /// 设置项标题
  final String title;

  /// 设置项说明
  final String subtitle;

  /// 右侧控件
  final Widget trailing;

  const _SettingTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 图标容器
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: colorScheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(icon, size: 17, color: colorScheme.primary),
          ),
          const SizedBox(width: 12),
          // 标题与说明
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: context.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: context.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          trailing,
        ],
      ),
    );
  }
}

/// 设置项之间的细分割线
class _SettingDivider extends StatelessWidget {
  const _SettingDivider();

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.only(left: 44),
      child: Divider(
        height: 1,
        thickness: 1,
        color: colorScheme.outlineVariant.withValues(alpha: 0.4),
      ),
    );
  }
}
