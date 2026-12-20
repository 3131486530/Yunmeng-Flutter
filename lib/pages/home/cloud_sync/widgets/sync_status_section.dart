import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/providers/riverpod/bookshelf_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/cloud_sync_controller.dart';
import 'package:yunmeng/core/router/router.dart';
import 'package:yunmeng/core/services/cloud_sync/cloud_sync_result.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_models.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_traffic_counter.dart';
import 'package:yunmeng/pages/home/settings/setting_widgets.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';
import 'sync_conflict_dialog.dart';
import 'sync_preview_dialog.dart';
import 'sync_report_dialog.dart';

/// 云同步 - 数据同步分组
///
/// 展示当前连接状态与上次同步时间，提供手动同步入口
class SyncStatusSection extends ConsumerStatefulWidget {
  const SyncStatusSection({super.key});

  @override
  ConsumerState<SyncStatusSection> createState() => _SyncStatusSectionState();
}

/// 数据同步分组的状态
///
/// 只承载展示用的计时数据：同步与限流状态仍由服务层维护，
/// 这里不复制任何同步状态，避免两份口径不一致
class _SyncStatusSectionState extends ConsumerState<SyncStatusSection> {
  /// 秒级刷新定时器
  ///
  /// 已用时与限流倒计时都是随时间在变的数字，只在状态变化时重建的话，
  /// 数字会长时间停在同一格，看起来像卡死；因此仅在需要走秒时开启
  Timer? _ticker;

  /// 本轮同步的起始时刻，仅用于展示已用时
  DateTime? _syncStartedAt;

  /// 预演/连接等忙碌操作的起始时刻
  ///
  /// 这些操作同样要拉一轮远端清单，期间既没有计划也没有进度，
  /// 需要一个起始时刻把「已用时」撑起来
  DateTime? _busyStartedAt;

  /// 上次看到的已完成数量及其时刻，用于判断传输是否长时间没有推进
  int? _lastDone;
  DateTime _lastProgressAt = DateTime.now();

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  /// 按当前状态启停秒级刷新
  void _syncTicker({required bool syncing, required bool coolingDown}) {
    if (!syncing && !coolingDown) {
      _ticker?.cancel();
      _ticker = null;
      return;
    }
    _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(cloudSyncProvider);
    final syncing = state.isSyncing;
    // 起点在进入同步时记一次，结束后清空，下一轮从头计时
    if (syncing) {
      _syncStartedAt ??= DateTime.now();
    } else {
      _syncStartedAt = null;
      _lastDone = null;
    }
    // 预演期间只置忙、不给进度，没有这一笔起始时刻，「已用时」只能停在 0 秒
    if (state.isBusy) {
      _busyStartedAt ??= DateTime.now();
    } else {
      _busyStartedAt = null;
    }
    _syncTicker(
      syncing: syncing || state.isBusy,
      coolingDown: state.syncCooldownRemaining != null,
    );
    final progressTile = _buildProgressTile(context, state);
    final cooldownTile = _buildCooldownTile(context, state);
    final pendingRiskTile = _buildPendingRiskTile(context, state);
    final conflictTile = _buildConflictTile(context, state);
    final historyTile = _buildHistoryTile(context, state);
    final requestTile = _buildRequestCountTile(context, state);
    final trafficTile = _buildTrafficTile(context, state);

    return SettingSectionCard(
      title: '数据同步',
      children: [
        _buildStatusTile(context, state),
        _buildLastSyncTile(context, state),
        // ignore: use_null_aware_elements
        if (historyTile != null) historyTile,
        // ignore: use_null_aware_elements
        if (requestTile != null) requestTile,
        // ignore: use_null_aware_elements
        if (trafficTile != null) trafficTile,
        // ignore: use_null_aware_elements
        if (cooldownTile != null) cooldownTile,
        // ignore: use_null_aware_elements
        if (progressTile != null) progressTile,
        // ignore: use_null_aware_elements
        if (pendingRiskTile != null) pendingRiskTile,
        // ignore: use_null_aware_elements
        if (conflictTile != null) conflictTile,
        _buildSyncActionRow(context, state),
      ],
    );
  }

  /// 连接状态：展示当前云服务的连接情况
  Widget _buildStatusTile(BuildContext context, CloudSyncState state) {
    final colorScheme = Theme.of(context).colorScheme;
    if (!state.isConnected) {
      return SettingTile(
        icon: Icons.cloud_off_outlined,
        title: '未连接',
        subtitle: '请先在服务连接中完成配置并建立连接',
        accentColor: colorScheme.onSurfaceVariant,
      );
    }

    // 连接正常但上次同步出错时如实展示异常：只显示「已连接」会让用户
    // 误以为云端内容已经是最新的，而实际上仍有改动没推上去
    if (state.syncFailed) {
      // 有报告时把这次失败留下的证据直接摆出来，
      // 比一句笼统的「请检查网络或云盘设置」更有利于用户判断要不要处理
      final detail = _describeFailureDetail(state.lastSyncReport);
      // 连接期间失败会在一分钟后自补一次，这里说清楚，
      // 用户才不用一边盯着「未完成」一边犹豫要不要手动点；限流期间不会补，
      // 冷却阶梯已经写明恢复时间，就别再承诺重试
      final retryHint = state.syncCooldownRemaining == null
          ? '将在一分钟后自动重试一次'
          : '点击重试';
      return SettingTile(
        icon: Icons.cloud_sync_outlined,
        title: '已连接 · 上次同步未完成',
        subtitle: detail.isEmpty
            ? '请检查网络或云盘设置，$retryHint'
            : '$detail，$retryHint',
        accentColor: colorScheme.error,
        onTap: _retryTap(context, state),
      );
    }

    return SettingTile(
      icon: Icons.cloud_done_outlined,
      title: '已连接',
      // 自动同步已没有开关，连上后总是按固定间隔执行，这里不必再分情况
      subtitle: '数据将按固定间隔自动同步，也可点下方「立即同步」',
    );
  }

  /// 上次同步：展示完成时间与本次传输的数量摘要，点击可查看失败明细
  Widget _buildLastSyncTile(
    BuildContext context,
    CloudSyncState state,
  ) {
    final lastSyncTime = state.lastSyncTime;
    final report = state.lastSyncReport;
    // 本地仍有未推送的改动时在同一条里说明，
    // 避免用户看到「上次同步」就默认云端已经是最新内容
    final pendingHint = state.hasUnsyncedChanges ? '（本地有未同步的改动）' : '';

    // 三种情况分开写：已成功同步过、从未成功且无报告、从未成功但留有报告
    // （后者说明有过一次尝试没走完，需要把摘要带出来）
    final String subtitle;
    if (lastSyncTime != null) {
      subtitle =
          '${_formatTime(lastSyncTime)}${_describeReport(report)}$pendingHint';
    } else if (report == null) {
      subtitle = '尚未同步过';
    } else {
      subtitle = '尚未同步成功${_describeReport(report)}$pendingHint';
    }

    return SettingTile(
      icon: Icons.schedule_outlined,
      title: '上次同步',
      subtitle: subtitle,
      trailing: report == null
          ? null
          : const Icon(Icons.chevron_right, size: 20),
      onTap: report == null
          ? null
          : () => showSyncReportDialog(
              context,
              report,
              onConflictHandled: (conflict) => _handleConflict(context, conflict),
              onEntriesDismissed: (failureKeys, integrityKeys, abortedKeys) =>
                  _dismissEntries(context, failureKeys, integrityKeys, abortedKeys),
              onRetryRequested: _retryFiles,
            ),
    );
  }

  /// 同步历史：列出最近几次同步的结果，便于回看是否在反复失败
  ///
  /// 只有一次记录时不给入口：内容与「上次同步」完全重复，
  /// 多一个点进去结果一样的入口只是噪音
  Widget? _buildHistoryTile(
    BuildContext context,
    CloudSyncState state,
  ) {
    final history = state.syncHistory;
    if (history.length < 2) return null;
    return SettingTile(
      icon: Icons.history_outlined,
      title: '同步历史',
      subtitle: '最近 ${history.length} 次同步的结果',
      trailing: const Icon(Icons.chevron_right, size: 20),
      onTap: () => _showHistoryDialog(context, history),
    );
  }

  /// 本月流量：坚果云免费账号每月只有 1 GB 上传、3 GB 下载
  ///
  /// 服务端不提供剩余额度查询，这里显示的是本机累加的近似值（换设备、
  /// 清配置都会重新计数），所以统一用「约」，避免把估算值说成官方数字。
  /// 额度按自然月重置，每月 1 号自动回到满额
  Widget? _buildTrafficTile(
    BuildContext context,
    CloudSyncState state,
  ) {
    // 只有坚果云有这套额度，自建 WebDAV 凭空显示剩余额度反而误导
    if (!state.isConnected) return null;
    if (!state.hasMonthlyTrafficQuota) return null;

    const uploadQuota = SyncTrafficCounter.monthlyUploadQuota;
    const downloadQuota = SyncTrafficCounter.monthlyDownloadQuota;
    final uploadRemaining = state.monthUploadRemaining;
    final downloadRemaining = state.monthDownloadRemaining;
    // 只剩一成时提醒：额度用尽后上传会被服务端直接拒绝，
    // 那时同步会持续失败，事到临头才知道不如提前一句
    final low = uploadRemaining < uploadQuota ~/ 10 ||
        downloadRemaining < downloadQuota ~/ 10;

    return SettingTile(
      icon: low ? Icons.warning_amber_outlined : Icons.swap_vert,
      accentColor: low ? Theme.of(context).colorScheme.tertiary : null,
      title: '本月流量',
      subtitle:
          '上传约剩 ${_formatTrafficBytes(uploadRemaining)}'
          '（共 ${_formatTrafficBytes(uploadQuota)}）\n'
          '下载约剩 ${_formatTrafficBytes(downloadRemaining)}'
          '（共 ${_formatTrafficBytes(downloadQuota)}），每月 1 号重置'
          '${low ? '。额度快用完了，用尽后同步会被云端拒绝' : ''}',
    );
  }

  /// 本月请求次数：坚果云按月限制请求数，提前提示比撞上限制再干等更友好
  ///
  /// 这是本机累加的近似值：换设备、清配置都会重新计数，真实用量以服务端为准，
  /// 所以文案只写「约」不写「剩余」，避免给出一个不准确的额度
  Widget? _buildRequestCountTile(
    BuildContext context,
    CloudSyncState state,
  ) {
    if (!state.isConnected) return null;
    final count = state.monthRequestCount;
    if (count <= 0) return null;
    // 只有数字不给参照，用户看不出这个量算多算少；超过阈值就换一套说法，
    // 并在图标上换配色，让「该收一收了」这件事一眼可见
    final overThreshold = count >= _requestCountWarnThreshold;
    return SettingTile(
      icon: overThreshold
          ? Icons.warning_amber_outlined
          : Icons.data_usage_outlined,
      accentColor: overThreshold
          ? Theme.of(context).colorScheme.tertiary
          : null,
      title: '本月请求次数',
      subtitle: overThreshold
          ? '约 $count 次，已超过 $_requestCountWarnThreshold 次：'
                '若云盘开始提示限流，可先断开连接，待冷却结束后再连上'
          : '约 $count 次（本机统计，含自动与手动同步，仅供参考）',
    );
  }

  /// 本月请求次数的提醒阈值
  ///
  /// 云盘对 WebDAV 请求普遍有频率与总量限制，免费账号尤其紧；15 分钟一轮的
  /// 自动同步在改动频繁时一天就能攒下上百次请求。这里给一个数量级参考值，
  /// 超过后提前把用量说出来，比撞上限流再回头找原因省事
  static const int _requestCountWarnThreshold = 3000;

  /// 展示最近的同步历史
  ///
  /// 条目只报时间与结论，看不出当时是哪几个文件出的问题，所以点进去复用
  /// 「上次同步」的报告对话框看明细：同一套排版，位置和叫法都对得上
  ///
  /// 明细只读——勾销失败、处理冲突副本仍只对「上次同步」那一份生效。
  /// 历史是既成结论，改它等于篡改当时的记录；报告对话框拿不到回调时
  /// 会自己把处理入口藏起来
  void _showHistoryDialog(BuildContext context, List<SyncReport> history) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final colorScheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          title: const Text('同步历史'),
          content: SizedBox(
            width: double.maxFinite,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: history.length,
                separatorBuilder: (_, index) => const Divider(height: 16),
                itemBuilder: (_, index) {
                  final report = history[index];
                  // 没有明细的记录（只说了失败、没记具体文件）点进去还是
                  // 同一段话，不如不给点击反馈
                  final hasDetails = report.hasDetails;
                  return InkWell(
                    onTap: hasDetails
                        ? () => showSyncReportDialog(
                            dialogContext,
                            report,
                            title: '同步结果明细',
                          )
                        : null,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${_formatTime(report.finishedAt)} · '
                          '${report.success ? '成功' : '未完成'}',
                          style: TextStyle(
                            fontSize: 13,
                            color: report.success
                                ? colorScheme.primary
                                : colorScheme.error,
                          ),
                        ),
                        const SizedBox(height: 4),
                        // 只报时间与结论时，连着一整排「未完成」看不出
                        // 是定时器在撞限流还是用户自己反复点，来源要先摆出来
                        Text(
                          _describeTrigger(report),
                          style: TextStyle(
                            fontSize: 12,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          report.message,
                          style: const TextStyle(fontSize: 12),
                        ),
                        if (hasDetails) ...[
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Text(
                                '查看明细',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colorScheme.primary,
                                ),
                              ),
                              Icon(
                                Icons.chevron_right,
                                size: 14,
                                color: colorScheme.primary,
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    );
  }

  /// 摘要里正常传输项最多占的片段数
  ///
  /// 上传、下载、保留双份、清理同时命中时整行会被撑宽，
  /// 超出部分折成合计，把宽度留给失败与未处理
  static const int _maxDoneSegments = 2;

  /// 待办摘要：失败 / 未确认 / 待下次
  ///
  /// 状态行和上次同步行都要展示这几项，共用同一套叫法，
  /// 避免同一个数量在两处叫法不同；compact 时省掉量词
  List<String> _pendingSegments(SyncReport report, {bool compact = false}) {
    return <String>[
      if (report.failedCount > 0)
        compact
            ? '失败 ${report.failedCount}'
            : '失败 ${report.failedCount} 个文件',
      if (report.abortedCount > 0)
        compact
            ? '待下次 ${report.abortedCount}'
            : '${report.abortedCount} 个待下次同步',
      if (report.integrityIssueCount > 0)
        compact
            ? '未确认 ${report.integrityIssueCount}'
            : '${report.integrityIssueCount} 个文件未在云端确认',
    ];
  }

  /// 失败摘要：说明这次到底卡住的是哪些内容
  ///
  /// 没有统计可用时退回报告里的原因文案，过长按固定长度截断，
  /// 避免把状态行撑成一段难以扫读的长句
  String _describeFailureDetail(SyncReport? report) {
    if (report == null || report.cancelled) return '';

    final pending = _pendingSegments(report);
    if (pending.isNotEmpty) return pending.join('，');

    final message = report.message.trim();
    if (message.isEmpty) return '';
    return message.length <= 40 ? message : '${message.substring(0, 40)}…';
  }

  /// 上次同步的数量摘要
  ///
  /// 只列出确实发生了的项，避免一长串 0；正常传输项超出上限时折成合计，
  /// 待办项一条都不省，让用户一眼看到还有什么要处理
  String _describeReport(SyncReport? report) {
    if (report == null) return '';
    if (report.cancelled) return ' · 本次未执行';

    final done = <String>[
      if (report.uploadCount > 0) '上传 ${report.uploadCount}',
      if (report.downloadCount > 0) '下载 ${report.downloadCount}',
      if (report.conflictCount > 0) '保留双份 ${report.conflictCount}',
      if (report.deleteRemoteCount > 0) '清理 ${report.deleteRemoteCount}',
    ];
    final doneParts = done.length <= _maxDoneSegments
        ? done
        : <String>[...done.take(_maxDoneSegments), '等 ${done.length} 项'];

    final pending = _pendingSegments(report, compact: true);
    final parts = <String>[...doneParts, ...pending];

    if (parts.isEmpty) return report.success ? '' : ' · 未完成';
    // 待办都勾销完了也要说明这次没成功，
    // 否则只剩「上传 5」会被读成已经同步完成
    if (!report.success && pending.isEmpty) parts.add('未完成');
    return ' · ${parts.join(' · ')}';
  }

  /// 限流冷却：云端判定请求过于频繁时展示，避免用户反复点按继续被拒
  ///
  /// 剩余时间由上一层的秒级刷新驱动，倒计时会自己往下走
  Widget? _buildCooldownTile(
    BuildContext context,
    CloudSyncState state,
  ) {
    final remaining = state.syncCooldownRemaining;
    if (remaining == null) return null;

    // 光说「自动恢复」有两个看不出来的问题：
    // 一是冷却时长会随连续限流次数逐级拉长，用户会以为这次格外久；
    // 二是冷却结束后会自动补一次同步，不说清就会以为改动还要等下一轮
    final notes = <String>[
      if (state.syncThrottleCount >= 2)
        '本次已是连续第 ${state.syncThrottleCount} 次限流，冷却时间会逐级拉长',
      if (state.hasDeferredAutoSync)
        '期间被暂缓的同步会在冷却结束后自动补一次',
    ];
    final base = '${_formatDuration(remaining)} 后自动恢复，期间同步与预演暂停';

    return SettingTile(
      icon: Icons.hourglass_empty_outlined,
      title: '云端限流中',
      subtitle: notes.isEmpty ? base : '$base\n${notes.join('；')}',
      accentColor: Theme.of(context).colorScheme.tertiary,
    );
  }

  /// 传输停滞多少秒后补充说明
  ///
  /// 单个大文件分片上传期间已完成数量不会增加，超过这个时长就明确说明
  /// 还在传，避免被当成同步已经断了
  static const int _stalledHintSeconds = 15;

  /// 同步进度：同步一开始就展示，位于状态与操作之间
  ///
  /// 同步的前半段（合并元数据、列举远端文件）没有文件进出，进度数字一直是 0，
  /// 旧实现只在拿到首个进度后才整行出现，用户点完按钮只看到按钮变灰，
  /// 分不清程序是在扫描还是已经卡住，因此这里把阶段与已用时一并说明
  Widget? _buildProgressTile(
    BuildContext context,
    CloudSyncState state,
  ) {
    final progress = state.syncProgress;
    // 拿到计划之前进度对象还是空的，但同步仍在进行，不能直接不显示
    if (!state.isSyncing && progress == null) {
      // 预演要等一轮远端列举，期间没有任何进度可用：只把按钮变灰，
      // 用户会以为点了没反应，这里给出一行在跑的证据
      final DateTime? busyStartedAt = _busyStartedAt;
      if (!state.isBusy || busyStartedAt == null) return null;
      final int elapsed = DateTime.now().difference(busyStartedAt).inSeconds;
      return SettingTile(
        icon: Icons.cloud_sync_outlined,
        title: '正在读取云端文件清单',
        subtitle: '比对完成后才会开始传输 · 已用时 $elapsed 秒',
        accentColor: Theme.of(context).colorScheme.tertiary,
      );
    }

    // 已完成数量变化时才重置停滞计时，两次数值变化之间即单个文件的耗时
    final done = progress?.done ?? 0;
    if (done != _lastDone) {
      _lastDone = done;
      _lastProgressAt = DateTime.now();
    }

    final elapsed = _formatDuration(
      DateTime.now().difference(_syncStartedAt ?? DateTime.now()),
    );

    final String stage;
    if (progress == null) {
      stage = '正在比对本地与云端的文件差异 · 已用时 $elapsed';
    } else if (progress.total == 0) {
      stage = '两端内容一致，正在收尾 · 已用时 $elapsed';
    } else if (progress.done == 0 && !progress.hasByteProgress) {
      stage = '准备传输 ${progress.total} 个文件 · 已用时 $elapsed';
    } else {
      final remain = progress.total - progress.done;
      final head = progress.done == 0
          ? '正在传输第 1 个文件 · 共 ${progress.total} 个'
          : '已处理 ${progress.done} / ${progress.total} 个文件 · 剩余 $remain 个';
      // 只有能拿到文件总大小时才展示字节进度，小文件不必跳字
      final bytes = progress.hasByteProgress
          ? ' · 当前文件 ${_formatBytes(progress.transferredBytes)}'
              ' / ${_formatBytes(progress.totalBytes)}'
          : '';
      stage = '$head · 已用时 $elapsed$bytes';
    }

    // 传输长时间停在同一格：补一句说明，让用户知道不是没有响应
    final stalled = DateTime.now().difference(_lastProgressAt);
    // 只要已有计划且还没传完就算在传：首个文件常常就是最大的那个，
    // 此时完成数一直是 0，若还要求 done > 0，界面会长时间停在
    // 「准备传输 N 个文件」上，看起来像卡死
    final transferring =
        progress != null && progress.total > 0 && progress.done < progress.total;
    final stalledHint = transferring && stalled.inSeconds >= _stalledHintSeconds
        ? ' · 当前文件 ${stalled.inSeconds} 秒未完成'
        : '';

    return SettingTile(
      icon: Icons.sync_outlined,
      title: '正在同步',
      subtitle: '$stage$stalledHint',
      trailing: SizedBox(
        width: 18,
        height: 18,
        // 能拿到当前文件大小时显示确定进度，拿不到就保持转圈，避免误判为卡死
        child: CircularProgressIndicator(
          strokeWidth: 2,
          value: progress?.fraction,
        ),
      ),
    );
  }

  /// 待确认提示：同步因风险较高被暂停时展示，提示用户手动确认后继续
  ///
  /// 右侧以红点标记异常状态，与侧边栏的云同步角标呼应；点击该行可直接重新发起同步
  Widget? _buildPendingRiskTile(
    BuildContext context,
    CloudSyncState state,
  ) {
    final risk = state.pendingRisk;
    if (risk == null) return null;

    final colorScheme = Theme.of(context).colorScheme;

    return SettingTile(
      icon: Icons.report_problem_outlined,
      title: '同步待确认',
      subtitle: risk.reason ?? '本次同步改动较大，确认后才能执行',
      accentColor: colorScheme.tertiary,
      trailing: Badge(
        smallSize: 10,
        backgroundColor: colorScheme.error,
      ),
      onTap: _retryTap(context, state),
    );
  }

  /// 状态行与待确认行的点击行为
  ///
  /// 与底部按钮同一口径：冷却期内服务端必定继续拒绝，点下去只会多留一条
  /// 失败记录，这里改为提示剩余多久，而不是又发起一轮同步
  VoidCallback? _retryTap(BuildContext context, CloudSyncState state) {
    if (state.isBusy) return null;
    final remaining = state.syncCooldownRemaining;
    if (remaining != null) {
      return () => SnackBarService.show(
            context,
            '云端限流中，${_formatDuration(remaining)} 后自动恢复',
          );
    }
    return () => _syncNow(context);
  }

  /// 冲突副本：上次同步为本机版本另存了双份文件时展示
  ///
  /// 这类文件不会自己消失，用户需要判断留下哪一版；
  /// 只在「上次同步」的摘要里提一句「保留双份 N」，用户看完也不会有动作，
  /// 所以单独给一行入口，直接进到可以逐个确认的列表
  Widget? _buildConflictTile(BuildContext context, CloudSyncState state) {
    final report = state.lastSyncReport;
    if (report == null || report.conflictCount <= 0) return null;

    final copies = report.conflictCopies;
    return SettingTile(
      icon: Icons.copy_all_outlined,
      title: '冲突副本',
      // 只有路径没有原文件位置的旧报告无法安全替换，退回只读的报告明细
      subtitle: copies.isEmpty
          ? '还有 ${report.conflictCount} 份双份文件未处理，可在上次同步结果中查看位置'
          : '还有 ${report.conflictCount} 份双份文件未处理，点按逐个确认是否替换当前文件',
      accentColor: Theme.of(context).colorScheme.tertiary,
      trailing: const Icon(Icons.chevron_right, size: 20),
      onTap: copies.isEmpty
          ? () => showSyncReportDialog(
              context,
              report,
              onConflictHandled: (conflict) => _handleConflict(context, conflict),
              onEntriesDismissed: (failureKeys, integrityKeys, abortedKeys) =>
                  _dismissEntries(context, failureKeys, integrityKeys, abortedKeys),
            )
          : () => showSyncConflictDialog(
              appNavigatorKey,
              copies,
              onHandled: (conflict) => _handleConflict(context, conflict),
            ),
    );
  }

  /// 冲突副本被处理掉之后回写报告
  ///
  /// 只报告「这份已经不在待办里」，份数由服务层按实际情况重算，
  /// 界面拿到通知后自然少一行或消失
  Future<void> _handleConflict(
    BuildContext context,
    SyncConflictCopy conflict,
  ) {
    return ref
        .read(cloudSyncProvider.notifier)
        .markConflictCopiesHandled([conflict.copyPath]);
  }

  /// 重试明细里点名的失败文件
  ///
  /// 只补传这几个文件，不走一整轮同步：明细里通常就一两个章节，
  /// 重跑整轮既慢又再花一遍请求额度。弹窗自己会按结果减去已成功的条目
  Future<CloudSyncResult> _retryFiles(List<String> keys) {
    return ref.read(cloudSyncProvider.notifier).retryFiles(keys);
  }

  /// 标记同步明细已处理
  ///
  /// 失败明细与未确认条目都是事后复查的待办，核对完一条就该从设置页的
  /// 提示里消失；这里只交出具体条目，统计口径由报告自己重算
  Future<void> _dismissEntries(
    BuildContext context,
    List<String> failureKeys,
    List<String> integrityKeys,
    List<String> abortedKeys,
  ) {
    return ref.read(cloudSyncProvider.notifier).dismissReportEntries(
      failureKeys: failureKeys,
      integrityKeys: integrityKeys,
      abortedKeys: abortedKeys,
    );
  }

  /// 底部操作按钮行：手动触发一次同步
  Widget _buildSyncActionRow(BuildContext context, CloudSyncState state) {
  /// 同步进行中显示的加载指示器
  const loadingIndicator = SizedBox(
    width: 16, height: 16,
    child: CircularProgressIndicator(strokeWidth: 2),
  );

  // 冷却期内服务端必定继续拒绝，按钮直接禁用，避免用户白点一轮再看到失败提示
  final cooldownRemaining = state.syncCooldownRemaining;
  final coolingDown = cooldownRemaining != null;
  // 同步进行中两个入口都要禁用：预演会再发一轮远端列举，与正在跑的任务并发
  // 抢同一份请求配额；立即同步只会复用在跑的那一轮，点了也看不到新反馈
  final syncing = state.isSyncing;
  final canSync =
      state.isConnected && !state.isBusy && !coolingDown && !syncing;
  // 预演同样要拉取远端清单并消耗配额，冷却期内一并禁用，
  // 否则用户仍能通过预演继续撞限流
  final canPreview =
      state.isConnected && !state.isBusy && !syncing && !coolingDown;

  // 按钮禁用时说明原因：只把按钮变灰，用户分辨不出是没连上、正在读清单
  // 还是正在同步，容易反复点按以为界面卡住；限流冷却同样要让按钮旁
  // 直接写明还要等多久，否则用户只看到灰着的「立即同步」
  final String? disabledHint = !state.isConnected
      ? '未连接云端，先在「服务连接」中完成配置'
      : syncing
          ? '同步进行中，完成后可再次手动同步'
          : state.isBusy
              ? '正在读取云端清单，完成后再操作'
              : cooldownRemaining != null
                  ? '云端限流中，${_formatDuration(cooldownRemaining)} 后自动恢复'
                  : null;

  return Padding(
    padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (disabledHint != null) ...[
          Text(
            disabledHint,
            textAlign: TextAlign.right,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.outline,
                ),
          ),
          const SizedBox(height: 8),
        ],
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            if (state.isBusy) ...[
              loadingIndicator,
              const SizedBox(width: 12),
            ],
            TextButton(
              onPressed: canPreview ? () => _previewSync(context) : null,
              child: const Text('同步预演'),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: canSync ? () => _syncNow(context) : null,
              icon: const Icon(Icons.sync, size: 16),
              // 预演与连接期间按钮同样不可点，文案要跟着变，
              // 否则灰着的按钮写着「立即同步」看不出正在等谁
              label: Text(
                syncing
                    ? '同步中'
                    : state.isBusy
                        ? '准备中'
                        : coolingDown
                            ? '冷却中'
                            : '立即同步',
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

  /// 格式化同步时间的显示文本
  String _formatTime(DateTime time) {
    return '${time.year}-'
        '${time.month.toString().padLeft(2, '0')}-'
        '${time.day.toString().padLeft(2, '0')} '
        '${time.hour.toString().padLeft(2, '0')}:'
        '${time.minute.toString().padLeft(2, '0')}:'
        '${time.second.toString().padLeft(2, '0')}';
  }

  /// 历史条目的来源与耗时说明
  ///
  /// 旧报告没有记这两项，此时只显示「未记录」，不要拿当前配置倒推：
  /// 那几轮跑的时候间隔可能根本不是现在这个值
  String _describeTrigger(SyncReport report) {
    final elapsed = report.elapsed;
    if (elapsed == null) return report.trigger.label;
    return '${report.trigger.label} · 耗时 ${_formatElapsed(elapsed)}';
  }

  /// 格式化一次同步的耗时
  ///
  /// 没有改动时一轮同步常常不到一秒，显示「耗时 0 秒」会让人以为没真正跑
  String _formatElapsed(Duration duration) {
    if (duration.inMilliseconds < 1000) return '不足 1 秒';
    final seconds = duration.inSeconds;
    if (seconds < 60) return '$seconds 秒';
    final minutes = seconds ~/ 60;
    final rest = seconds % 60;
    return rest == 0 ? '$minutes 分钟' : '$minutes 分 $rest 秒';
  }

/// 把字节数格式化成便于阅读的写法
  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
  /// 格式化冷却剩余时长的显示文本
  ///
  /// 不足一分钟按秒展示，更长的按分钟向上取整，
  /// 避免出现「剩余 0 分钟」这种让人以为可以立刻重试的文案
  String _formatDuration(Duration duration) {
    final total = duration.inSeconds;
    if (total < 60) return '$total 秒';
    final minutes = total ~/ 60;
    final seconds = total % 60;
    // 带上秒数：只显示整分钟时，冷却期内数字会长时间不动，
    // 用户容易以为倒计时卡住了
    if (seconds == 0) return '$minutes 分钟';
    return '$minutes 分 $seconds 秒';
  }

  /// 同步预演：比对差异但不传输文件，明细以对话框呈现
  ///
  /// 看完预演往往就是要同步，弹窗里直接给出入口；预演本身要等一轮远端
  /// 列举，期间状态可能已经变了（限流冷却、别的入口刚发起同步），
  /// 真正执行前再核一次，避免用户点了却看到「正在同步」「已被限流」
  Future<void> _previewSync(BuildContext context) async {
    final state = ref.read(cloudSyncProvider);
    final result = await ref.read(cloudSyncProvider.notifier).previewPlan();
    if (!context.mounted) return;

    // 明细里的同步入口与底部按钮同一口径：预演这轮列举期间可能刚好
    // 撞上限流冷却、后台自动同步或别的入口发起的同步，此时不该再摆出
    // 一个能点的「立即同步」
    final goSync = await showSyncPreviewDialog(
      context,
      result,
      canSync: state.isConnected &&
          !state.isBusy &&
          !state.isSyncing &&
          state.syncCooldownRemaining == null,
    );
    if (!goSync || !context.mounted) return;
    if (!state.isConnected ||
        state.isBusy ||
        state.isSyncing ||
        state.syncCooldownRemaining != null) {
      // 条件在弹窗开着的时候变了：按钮已经点下，静默返回会让用户以为
      // 程序没收到这次点击，这里按实际原因说明为什么没有开始同步
      final cooldown = state.syncCooldownRemaining;
      final String blockedReason;
      if (!state.isConnected) {
        blockedReason = '云端连接已断开，请先在「服务连接」中检查配置';
      } else if (state.isSyncing) {
        blockedReason = '同步已在进行中，请等待当前这轮完成';
      } else if (state.isBusy) {
        blockedReason = '正在读取云端清单，完成后再操作';
      } else if (cooldown != null) {
        blockedReason = '云端限流中，${_formatDuration(cooldown)} 后自动恢复';
      } else {
        blockedReason = '当前状态无法发起同步，请稍后再试';
      }
      SnackBarService.show(context, blockedReason);
      return;
    }
    await _syncNow(context);
  }

  /// 立即同步：手动执行一次完整的同步流程
  Future<void> _syncNow(BuildContext context) async {
    final bookshelf = ref.read(bookshelfProvider.notifier);
    final result = await ref.read(cloudSyncProvider.notifier).syncNow();
    if (!context.mounted) return;

    // 同步会直接改写数据库，需重新加载书架内存数据才能反映到界面
    await bookshelf.refresh();
    if (!context.mounted) return;

    SnackBarService.show(context, result.message);
  }
}

/// 把字节数写成人能读的流量单位
///
/// 额度都是 GB 级，小数位留一位就够：写「约剩 1.0 GB」比精确到字节更好读，
/// 也不会让人误以为这是个能对得上账的数字
String _formatTrafficBytes(int bytes) {
  const kb = 1024;
  const mb = kb * 1024;
  const gb = mb * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(1)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}
