import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/router/router.dart';
import 'package:yunmeng/core/services/cloud_sync/cloud_sync_result.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_models.dart';
import 'package:yunmeng/shared/widgets/qw_snackbar.dart';
import 'sync_conflict_dialog.dart';

/// 明细处理回调：分别交出失败明细、未确认文件与限流待办的键
///
/// 三个列表一次交给上层，是为了让「连点两条」只写一次配置
typedef SyncReportEntriesDismissed = Future<void> Function(
  List<String> failureKeys,
  List<String> integrityKeys,
  List<String> abortedKeys,
);

/// 明细重试回调：交出要重试的文件键，返回本次重试的结果
///
/// 只重试点名的文件，不再跑一整轮同步：明细里通常就一两个章节没传上去，
/// 为一两个文件付一整轮的请求量在按请求数限流的平台上很容易再撞限流
typedef SyncReportRetryRequested = Future<CloudSyncResult> Function(
  List<String> keys,
);

/// 展示上次同步的结果明细
///
/// 报告本身已随配置落盘，因此这里既能展示刚结束的一次同步，
/// 也能展示应用重启之前留下的那次结果
///
/// [onConflictHandled] 冲突副本被替换掉之后的回调
/// [onEntriesDismissed] 失败明细、未确认文件或限流待办被标记已处理后的回调，
/// 三个列表分别对应失败条目、未能在云端确认的文件键与因限流没轮到的文件键
/// [onRetryRequested] 重试明细里某个文件的回调，不传则明细只读
Future<void> showSyncReportDialog(
  BuildContext context,
  SyncReport report, {
  Future<void> Function(SyncConflictCopy conflict)? onConflictHandled,
  SyncReportEntriesDismissed? onEntriesDismissed,
  SyncReportRetryRequested? onRetryRequested,
  String title = '上次同步结果',
}) {
  return showDialog<void>(
    context: context,
    builder: (context) => SyncReportDialog(
      report: report,
      onConflictHandled: onConflictHandled,
      onEntriesDismissed: onEntriesDismissed,
      onRetryRequested: onRetryRequested,
      title: title,
    ),
  );
}

/// 上次同步结果明细对话框
class SyncReportDialog extends StatefulWidget {
  /// 待展示的同步报告
  final SyncReport report;

  /// 标题
  ///
  /// 从同步历史点进来时，这一份不是「上次同步」，标题要跟着换说法，
  /// 否则用户会以为自己点错了记录
  final String title;

  /// 从明细里处理掉某个冲突副本之后的回调
  final Future<void> Function(SyncConflictCopy conflict)? onConflictHandled;

  /// 明细被标记为已处理之后的回调
  final SyncReportEntriesDismissed? onEntriesDismissed;

  /// 重试明细里某个文件的回调
  ///
  /// 只有「上次同步」那一份会传：历史报告是既成结论，
  /// 从一份旧记录里发起重试会改动当下的同步状态
  final SyncReportRetryRequested? onRetryRequested;

  const SyncReportDialog({
    super.key,
    required this.report,
    this.onConflictHandled,
    this.onEntriesDismissed,
    this.onRetryRequested,
    this.title = '上次同步结果',
  });

  @override
  State<SyncReportDialog> createState() => _SyncReportDialogState();
}

class _SyncReportDialogState extends State<SyncReportDialog> {
  /// 当前展示的报告
  ///
  /// 用户逐条标记已处理后只改本地这一份，界面立刻少一行；
  /// 真正落盘由回调交给服务层完成
  late SyncReport _report = widget.report;

  /// 本次打开弹窗后标记掉的条目数量
  ///
  /// 用于在明细全部清空后说明「不是没问题，是都处理过了」，
  /// 否则一屏只剩结论会让人以为明细丢了
  int _dismissedCount = 0;

  /// 正在重试的文件键
  ///
  /// 重试要联网传文件，几秒钟没有反馈用户会连点，这里把按下的那一条
  /// 换成转圈，其它条目保持可点
  final Set<String> _retryingKeys = <String>{};

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final accent = _report.success ? colorScheme.primary : colorScheme.error;

    return AlertDialog(
      title: Row(
        children: [
          Icon(
            _report.success
                ? Icons.cloud_done_outlined
                : Icons.cloud_off_outlined,
            size: 20,
            color: accent,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(widget.title)),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _headline,
                style: theme.textTheme.titleSmall?.copyWith(color: accent),
              ),
              const SizedBox(height: 4),
              Text(
                '时间：${_formatTime(_report.finishedAt)}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 2),
              // 来源与时间并列：同一条「未完成」，定时器跑的要多查网络与配额，
              // 自己点的那次则要先看看是不是点得太频繁
              Text(
                _triggerLine,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              ..._buildCountRows(theme),
              // 有明细时这段提示是多余的，明细段自己会说清是哪些文件
              if (_report.rateLimited && _report.abortedKeys.isEmpty) ...[
                const SizedBox(height: 12),
                _buildNote(
                  theme,
                  '本轮被云端限流，剩余内容留待下次同步自动继续',
                  colorScheme.tertiary,
                ),
              ],
              if (_report.failedCount > 0) ...[
                const SizedBox(height: 16),
                _buildSectionTitle(theme, '失败明细'),
                Text(
                  '核对过原因后可标记为已处理，不再重复提示',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                for (final failure in _report.failures)
                  _buildFailureRow(theme, failure),
                _buildOverflowNote(
                  theme,
                  _report.failedCount - _report.failures.length,
                  '项失败未逐条列出，下次同步会重新尝试',
                ),
              ],
              if (_report.conflictCopyPaths.isNotEmpty ||
                  _report.conflictCopies.isNotEmpty ||
                  _report.conflictCount > 0) ...[
                const SizedBox(height: 16),
                _buildSectionTitle(theme, '另存的双份文件'),
                Text(
                  '两端都改过同一文件时，本机版本被另存到下列位置',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                for (final path in _report.conflictCopyPaths)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      path,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                // 报告是事后复查的地方：看完「多出了哪几份」通常会接着处理，
                // 这里直接给一个能逐个对比、用副本替换的入口
                if (!_readOnly && _report.conflictCopies.isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: () => showSyncConflictDialog(
                        appNavigatorKey,
                        _report.conflictCopies,
                        onHandled: _handleConflictHandled,
                      ),
                      child: Text(
                        '处理这些副本（${_report.conflictCopies.length}）',
                      ),
                    ),
                  ),
                _buildOverflowNote(
                  theme,
                  _report.conflictCount - _report.conflictCopyPaths.length,
                  '份副本未逐条列出',
                ),
              ],
              if (_report.abortedCount > 0) ...[
                const SizedBox(height: 16),
                _buildSectionTitle(theme, '待下次同步的文件'),
                Text(
                  '服务端限流后暂停派发，这些文件留到下次同步自动重新纳入；'
                  '确认后会从提示中移除',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                for (final key in _report.abortedKeys)
                  _buildKeyRow(
                    theme,
                    key,
                    _readOnly ? null : () => _dismissAborted(key),
                  ),
                _buildOverflowNote(
                  theme,
                  _report.abortedCount - _report.abortedKeys.length,
                  '项未逐条列出，下次同步会自动重新纳入',
                ),
              ],
              if (_report.integrityIssueCount > 0) ...[
                const SizedBox(height: 16),
                _buildSectionTitle(theme, '未能在云端确认的文件'),
                Text(
                  '上传后云端查不到这些文件，自查过云端内容后可标记为已处理',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                for (final key in _report.integrityMissingKeys)
                  _buildKeyRow(
                    theme,
                    key,
                    _readOnly ? null : () => _dismissIntegrity(key),
                    // 上传后云端查不到的文件重传一次就能补上，
                    // 比让用户自己去云端核对更省事
                    onRetry: _readOnly || widget.onRetryRequested == null
                        ? null
                        : () => _retryFiles(<String>[key]),
                    retrying: _retryingKeys.contains(key),
                  ),
                _buildOverflowNote(
                  theme,
                  _report.integrityIssueCount -
                      _report.integrityMissingKeys.length,
                  '项未逐条列出，可在下次同步后复查',
                ),
              ],
              if (_report.message.trim().isNotEmpty) ...[
                const SizedBox(height: 16),
                _buildSectionTitle(theme, '结果说明'),
                _CollapsibleMessage(
                  text: _report.message,
                  style: theme.textTheme.bodySmall,
                ),
              ],
              // 明细被清空后补一句去向，避免用户以为明细读取失败
              if (_dismissedCount > 0) ...[
                const SizedBox(height: 16),
                _buildNote(
                  theme,
                  '已标记处理的条目不再重复提示；下次同步成功后会整份结果更新',
                  colorScheme.onSurfaceVariant,
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (!_readOnly && _pendingDismissibleCount > 0)
          TextButton(
            onPressed: _dismissAllPending,
            child: Text('全部标记已处理（$_pendingDismissibleCount）'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  /// 可一键勾销的待办条数：失败明细、未在云端确认、待下次同步三类
  ///
  /// 冲突副本要逐条保留位置信息，不纳入批量处理
  int get _pendingDismissibleCount =>
      _report.failures.length +
      _report.integrityMissingKeys.length +
      _report.abortedKeys.length;

  /// 是否只读展示
  ///
  /// 同步历史里的报告是过去的结论，勾销与替换只对「上次同步」那一份生效；
  /// 调用方没接回调时就把这些入口藏起来，免得点下去毫无反应
  bool get _readOnly =>
      widget.onConflictHandled == null && widget.onEntriesDismissed == null;

  /// 报告结论：区分未执行、未完成与成功三种情况
  String get _headline {
    if (_report.cancelled) return '本次同步未执行';
    return _report.success ? '同步成功' : '同步未完成';
  }

  /// 各项数量统计，数量为 0 的项不展示，避免一屏都是 0
  List<Widget> _buildCountRows(ThemeData theme) {
    final rows = <Widget>[];
    void add(String label, int count) {
      if (count <= 0) return;
      rows.add(_buildCountRow(theme, label, '$count 个'));
    }

    // 需要处理的项排在前面，点开摘要就能直接看到，不用往下翻
    add('失败', _report.failedCount);
    add('待下次同步', _report.abortedCount);
    add('未能在云端确认', _report.integrityIssueCount);
    add('上传', _report.uploadCount);
    add('下载', _report.downloadCount);
    add('清理云端伴生文件', _report.deleteRemoteCount);
    add('保留双份', _report.conflictCount);

    if (rows.isEmpty) {
      rows.add(
        Text(
          _report.success ? '本轮没有需要传输的内容' : '本轮没有可统计的传输记录',
          style: theme.textTheme.bodySmall,
        ),
      );
    }
    return rows;
  }

  /// 单行数量统计
  Widget _buildCountRow(ThemeData theme, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Expanded(child: Text(label, style: theme.textTheme.bodyMedium)),
          Text(
            value,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  /// 单条失败明细：文件键一行，失败原因紧随其后，右侧可标记已处理
  Widget _buildFailureRow(ThemeData theme, SyncReportFailure failure) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  failure.key,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  failure.rateLimited
                      ? '${failure.message}（服务端限流）'
                      : failure.message,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (!_readOnly)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (widget.onRetryRequested != null)
                  _buildRetryButton(
                    () => _retryFiles(<String>[failure.key]),
                    busy: _retryingKeys.contains(failure.key),
                  ),
                _buildDismissButton(() => _dismissFailure(failure)),
              ],
            ),
        ],
      ),
    );
  }

  /// 单条文件键：键名一行，右侧可标记已处理
  ///
  /// 「未能在云端确认」与「因限流没轮到」都只是列一串键，
  /// 展示形式一致，差别只在勾销后落到哪个字段
  Widget _buildKeyRow(
    ThemeData theme,
    String key,
    VoidCallback? onDismiss, {
    VoidCallback? onRetry,
    bool retrying = false,
  }) {
    return Row(
      children: [
        Expanded(
          child: Text(
            key,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall,
          ),
        ),
        if (onRetry != null) _buildRetryButton(onRetry, busy: retrying),
        // 只读展示时只留键名，右侧不留一个点了没反应的勾
        if (onDismiss != null) _buildDismissButton(onDismiss),
      ],
    );
  }

  /// 重试按钮：传文件比标记已处理耗时，按下后原地换成转圈
  Widget _buildRetryButton(VoidCallback onPressed, {bool busy = false}) {
    return IconButton(
      onPressed: busy ? null : onPressed,
      icon: busy
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.refresh, size: 18),
      tooltip: busy ? '重试中' : '重试这个文件',
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
    );
  }

  /// 标记为已处理的按钮
  Widget _buildDismissButton(VoidCallback onPressed) {
    return IconButton(
      onPressed: onPressed,
      icon: const Icon(Icons.check, size: 18),
      tooltip: '标记为已处理',
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
    );
  }

  /// 重试明细里的文件
  ///
  /// 重试成功的条目已由服务层从落盘报告里去掉，弹窗里这份快照也要跟着去掉，
  /// 否则用户会以为点了没反应；仍失败时保留原条目，原因等下一轮同步刷新
  Future<void> _retryFiles(List<String> keys) async {
    final handler = widget.onRetryRequested;
    if (handler == null || keys.isEmpty) return;
    setState(() {
      _retryingKeys.addAll(keys);
    });
    try {
      final result = await handler(keys);
      if (!mounted) return;
      if (result.success) {
        setState(() {
          _report = _report
              .withoutFailures(keys)
              .withoutIntegrityIssues(keys);
        });
      }
      SnackBarService.show(context, result.message);
    } catch (e) {
      debugPrint('重试同步文件失败: $e');
    } finally {
      if (mounted) {
        setState(() {
          _retryingKeys.removeAll(keys);
        });
      }
    }
  }

  /// 冲突副本被替换掉之后同步刷新本弹窗
  ///
  /// 弹窗展示的是打开那一刻的快照，处理完不减去这一份，
  /// 用户会以为刚才的确认没生效
  Future<void> _handleConflictHandled(SyncConflictCopy conflict) async {
    setState(() {
      _report = _report.withoutConflicts([conflict.copyPath]);
    });
    try {
      await widget.onConflictHandled?.call(conflict);
    } catch (e) {
      debugPrint('冲突副本处理状态回写失败: $e');
    }
  }

  /// 标记一条失败明细为已处理
  Future<void> _dismissFailure(SyncReportFailure failure) async {
    setState(() {
      _report = _report.withoutFailures([failure.key]);
      _dismissedCount++;
    });
    await _persist([failure.key], const [], const []);
  }

  /// 标记一条未确认文件为已处理
  Future<void> _dismissIntegrity(String key) async {
    setState(() {
      _report = _report.withoutIntegrityIssues([key]);
      _dismissedCount++;
    });
    await _persist(const [], [key], const []);
  }

  /// 标记一条限流待办为已处理
  ///
  /// 勾掉的是「已看过、知道留到下次」这件事，不是让文件跳过同步：
  /// 下次同步仍会照常重新纳入
  Future<void> _dismissAborted(String key) async {
    setState(() {
      _report = _report.withoutAborted([key]);
      _dismissedCount++;
    });
    await _persist(const [], const [], [key]);
  }

  /// 一次性把三类待办全部标记为已处理
  ///
  /// 一次同步往往会攒下七八条明细，逐条点既费时又容易漏；
  /// 勾掉只表示「已看过」，下次同步仍会照常重新纳入
  Future<void> _dismissAllPending() async {
    final failureKeys = [for (final f in _report.failures) f.key];
    final integrityKeys = [for (final k in _report.integrityMissingKeys) k];
    final abortedKeys = [for (final k in _report.abortedKeys) k];
    final total =
        failureKeys.length + integrityKeys.length + abortedKeys.length;
    if (total == 0) return;
    setState(() {
      _report = _report
          .withoutFailures(failureKeys)
          .withoutIntegrityIssues(integrityKeys)
          .withoutAborted(abortedKeys);
      _dismissedCount += total;
    });
    await _persist(failureKeys, integrityKeys, abortedKeys);
  }

  /// 把标记结果交给上层落盘
  ///
  /// 界面已经先更新了，写盘失败不该把用户的点击弹回去，
  /// 所以这里只留调试日志：下次同步会整份结果覆盖
  Future<void> _persist(
    List<String> failureKeys,
    List<String> integrityKeys,
    List<String> abortedKeys,
  ) async {
    try {
      await widget.onEntriesDismissed?.call(
        failureKeys,
        integrityKeys,
        abortedKeys,
      );
    } catch (e) {
      debugPrint('同步明细处理状态回写失败: $e');
    }
  }

  /// 分组小标题
  Widget _buildSectionTitle(ThemeData theme, String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        title,
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  /// 明细只保留了前若干项时补一句，避免出现「有数量却没条目」的空段
  Widget _buildOverflowNote(ThemeData theme, int rest, String tail) {
    if (rest <= 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        '另有 $rest $tail',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  /// 附加说明
  Widget _buildNote(ThemeData theme, String text, Color color) {
    return Text(
      text,
      style: theme.textTheme.bodySmall?.copyWith(color: color),
    );
  }

  /// 触发来源与耗时
  ///
  /// 旧报告没有记录耗时，此时只报来源，不写「耗时未知」占位
  String get _triggerLine {
    final source = '触发：${_report.trigger.label}';
    final elapsed = _report.elapsed;
    if (elapsed == null) return source;
    return '$source · 耗时 ${_formatElapsed(elapsed)}';
  }

  /// 格式化一次同步的耗时
  ///
  /// 无改动的同步经常不足一秒，这里按「不足 1 秒」说明，
  /// 避免「耗时 0 秒」被读成没有真正执行
  String _formatElapsed(Duration duration) {
    if (duration.inMilliseconds < 1000) return '不足 1 秒';
    final seconds = duration.inSeconds;
    if (seconds < 60) return '$seconds 秒';
    final minutes = seconds ~/ 60;
    final rest = seconds % 60;
    return rest == 0 ? '$minutes 分钟' : '$minutes 分 $rest 秒';
  }

  /// 格式化时间
  String _formatTime(DateTime time) {
    return '${time.year}-'
        '${time.month.toString().padLeft(2, '0')}-'
        '${time.day.toString().padLeft(2, '0')} '
        '${time.hour.toString().padLeft(2, '0')}:'
        '${time.minute.toString().padLeft(2, '0')}:'
        '${time.second.toString().padLeft(2, '0')}';
  }
}

/// 结果说明的可折叠文本
///
/// 同步结果里的错误文案常直接带上服务端原话，一行能铺满整屏，
/// 把下方的待办明细挤出视野；默认只露三行，需要时再展开
class _CollapsibleMessage extends StatefulWidget {
  const _CollapsibleMessage({
    required this.text,
    this.style,
  });

  /// 完整文案
  final String text;

  /// 文本样式（为空时沿用外层默认样式）
  final TextStyle? style;

  /// 折起时保留的行数
  final int collapsedLines = 3;

  @override
  State<_CollapsibleMessage> createState() => _CollapsibleMessageState();
}

class _CollapsibleMessageState extends State<_CollapsibleMessage> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(widget.style);
    return LayoutBuilder(
      builder: (context, constraints) {
        // 先量一遍实际排版行数：文案没超过折起行数时不该出现展开按钮
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: widget.collapsedLines,
          textDirection: Directionality.of(context),
        )..layout(maxWidth: constraints.maxWidth);
        final overflows = painter.didExceedMaxLines;
        painter.dispose();

        if (!overflows) {
          return Text(widget.text, style: style);
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.text,
              style: style,
              maxLines: _expanded ? null : widget.collapsedLines,
              overflow: _expanded ? TextOverflow.clip : TextOverflow.ellipsis,
            ),
            TextButton(
              onPressed: () => setState(() => _expanded = !_expanded),
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                alignment: Alignment.centerLeft,
              ),
              child: Text(_expanded ? '收起' : '展开全文'),
            ),
          ],
        );
      },
    );
  }
}
