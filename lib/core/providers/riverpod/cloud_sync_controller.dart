import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/services/cloud_sync/cloud_sync_result.dart';
import 'package:yunmeng/core/services/cloud_sync/cloud_sync_service.dart';
import 'package:yunmeng/core/services/cloud_sync/remote_storage.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_models.dart';

/// 云同步状态快照
///
/// 不可变值对象：全部字段取自 [CloudSyncService] 的当前取值，服务每次通知
/// 变化时整体替换实例，由 Riverpod 通过 == 判断是否需要重建监听组件。
/// 这里只做读取镜像，不复制任何同步逻辑，避免两份状态口径不一致。
@immutable
class CloudSyncState {
  const CloudSyncState({
    required this.isConnected,
    required this.syncRevision,
    required this.isBusy,
    required this.isSyncing,
    required this.lastSyncTime,
    required this.lastSyncReport,
    required this.syncHistory,
    required this.monthRequestCount,
    required this.monthUploadBytes,
    required this.monthDownloadBytes,
    required this.monthUploadRemaining,
    required this.monthDownloadRemaining,
    required this.hasMonthlyTrafficQuota,
    required this.syncProgress,
    required this.pendingRisk,
    required this.syncFailed,
    required this.hasUnsyncedChanges,
    required this.syncCooldownRemaining,
    required this.syncThrottleCount,
    required this.hasDeferredAutoSync,
    required this.nextAutoSyncAt,
    required this.storageKind,
    required this.serverUrl,
    required this.username,
    required this.remoteDir,
    required this.chapterPackingEnabled,
    required this.platformLabel,
    required this.isJianguoyun,
    required this.syncIntervalMinutes,
    required this.isRealtimeSync,
  });

  /// 从服务取一份当前快照
  factory CloudSyncState.fromService(CloudSyncService service) {
    return CloudSyncState(
      isConnected: service.isConnected,
      syncRevision: service.syncRevision,
      isBusy: service.isBusy,
      isSyncing: service.isSyncing,
      lastSyncTime: service.lastSyncTime,
      lastSyncReport: service.lastSyncReport,
      syncHistory: List<SyncReport>.unmodifiable(service.syncHistory),
      monthRequestCount: service.monthRequestCount,
      monthUploadBytes: service.monthUploadBytes,
      monthDownloadBytes: service.monthDownloadBytes,
      monthUploadRemaining: service.monthUploadRemaining,
      monthDownloadRemaining: service.monthDownloadRemaining,
      hasMonthlyTrafficQuota: service.hasMonthlyTrafficQuota,
      syncProgress: service.syncProgress,
      pendingRisk: service.pendingRisk,
      syncFailed: service.syncFailed,
      hasUnsyncedChanges: service.hasUnsyncedChanges,
      syncCooldownRemaining: service.syncCooldownRemaining,
      syncThrottleCount: service.syncThrottleCount,
      hasDeferredAutoSync: service.hasDeferredAutoSync,
      nextAutoSyncAt: service.nextAutoSyncAt,
      storageKind: service.storageKind,
      serverUrl: service.serverUrl,
      username: service.username,
      remoteDir: service.remoteDir,
      chapterPackingEnabled: service.chapterPackingEnabled,
      platformLabel: service.platformLabel,
      isJianguoyun: service.isJianguoyun,
      syncIntervalMinutes: service.syncIntervalMinutes,
      isRealtimeSync: service.isRealtimeSync,
    );
  }

  // ================= 连接状态 =================

  /// 是否已连接云服务
  final bool isConnected;

  /// 数据落地版本号
  ///
  /// 同步进度与忙碌状态变化时不会递增，只有远端数据真正写入本地后才 +1，
  /// 消费方据此判断是否需要重新读盘
  final int syncRevision;

  /// 是否正在执行连接相关的耗时操作
  final bool isBusy;

  /// 是否正在执行同步
  ///
  /// 与 [isBusy] 分开：连接类操作会置忙，同步不会。界面据此判断按钮可用性，
  /// 避免同步进行中还能点「同步预演」再发一轮远端列举
  final bool isSyncing;

  /// 上次同步时间（null 表示尚未同步过）
  final DateTime? lastSyncTime;

  /// 上次同步的结果报告（null 表示尚未同步过）
  final SyncReport? lastSyncReport;

  /// 最近几次同步的结果报告（最新在前）
  final List<SyncReport> syncHistory;

  /// 本月本机已发起的远端请求次数（近似值）
  final int monthRequestCount;

  /// 本月已上传的字节数
  final int monthUploadBytes;

  /// 本月已下载的字节数
  final int monthDownloadBytes;

  /// 本月剩余上传额度（字节）
  final int monthUploadRemaining;

  /// 本月剩余下载额度（字节）
  final int monthDownloadRemaining;

  /// 当前账号是否有每月限量流量（坚果云免费账号才有）
  final bool hasMonthlyTrafficQuota;

  /// 当前同步进度（没有待处理的文件时为 null）
  final SyncProgress? syncProgress;

  /// 待用户确认的高风险同步（null 表示没有）
  final SyncRiskAssessment? pendingRisk;

  /// 上次同步是否失败
  final bool syncFailed;

  /// 本机是否还有尚未推送到云端的改动
  final bool hasUnsyncedChanges;

  /// 云端限流冷却的剩余时长（null 表示未处于冷却期）
  final Duration? syncCooldownRemaining;

  /// 连续限流次数（0 表示当前未限流）
  final int syncThrottleCount;

  /// 本轮冷却期内是否有同步请求被暂缓
  final bool hasDeferredAutoSync;

  /// 下次自动同步的计划时间点（null 表示当前不会有自动触发）
  ///
  /// 未连接、限流冷却中、应用在后台时为空。界面用它与当前时刻相减
  /// 展示倒计时，让「每 15 分钟一次」有一个看得见的落点
  final DateTime? nextAutoSyncAt;

  // ================= 存储与账号配置 =================

  /// 存储平台类型
  final RemoteStorageKind storageKind;

  /// 已保存的服务器地址（WebDAV）
  final String serverUrl;

  /// 已保存的登录账号（WebDAV）
  final String username;

  /// 已保存的远端目录
  final String remoteDir;

  /// 章节是否以归档包上传（仅坚果云为 true）
  final bool chapterPackingEnabled;

  /// 当前平台的识别结果
  final String platformLabel;

  /// 当前是否指向坚果云
  final bool isJianguoyun;

  // ================= 同步设置 =================

  /// 自动同步间隔（分钟，恒为正数）
  final int syncIntervalMinutes;

  /// 是否启用实时同步（已下线，恒为 false）
  final bool isRealtimeSync;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CloudSyncState &&
        other.isConnected == isConnected &&
        other.syncRevision == syncRevision &&
        other.isBusy == isBusy &&
        other.isSyncing == isSyncing &&
        other.lastSyncTime == lastSyncTime &&
        other.lastSyncReport == lastSyncReport &&
        listEquals(other.syncHistory, syncHistory) &&
        other.monthRequestCount == monthRequestCount &&
        other.monthUploadBytes == monthUploadBytes &&
        other.monthDownloadBytes == monthDownloadBytes &&
        other.monthUploadRemaining == monthUploadRemaining &&
        other.monthDownloadRemaining == monthDownloadRemaining &&
        other.hasMonthlyTrafficQuota == hasMonthlyTrafficQuota &&
        other.syncProgress == syncProgress &&
        other.pendingRisk == pendingRisk &&
        other.syncFailed == syncFailed &&
        other.hasUnsyncedChanges == hasUnsyncedChanges &&
        other.syncCooldownRemaining == syncCooldownRemaining &&
        other.syncThrottleCount == syncThrottleCount &&
        other.hasDeferredAutoSync == hasDeferredAutoSync &&
        other.nextAutoSyncAt == nextAutoSyncAt &&
        other.storageKind == storageKind &&
        other.serverUrl == serverUrl &&
        other.username == username &&
        other.remoteDir == remoteDir &&
        other.chapterPackingEnabled == chapterPackingEnabled &&
        other.platformLabel == platformLabel &&
        other.isJianguoyun == isJianguoyun &&
        other.syncIntervalMinutes == syncIntervalMinutes &&
        other.isRealtimeSync == isRealtimeSync;
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
        isConnected,
        syncRevision,
        isBusy,
        isSyncing,
        lastSyncTime,
        lastSyncReport,
        Object.hashAll(syncHistory),
        monthRequestCount,
        monthUploadBytes,
        monthDownloadBytes,
        monthUploadRemaining,
        monthDownloadRemaining,
        hasMonthlyTrafficQuota,
        syncProgress,
        pendingRisk,
        syncFailed,
        hasUnsyncedChanges,
        syncCooldownRemaining,
        syncThrottleCount,
        hasDeferredAutoSync,
        nextAutoSyncAt,
        storageKind,
        serverUrl,
        username,
        remoteDir,
        chapterPackingEnabled,
        platformLabel,
        isJianguoyun,
        syncIntervalMinutes,
        isRealtimeSync,
      ]);
}

/// 云同步状态
///
/// 只负责把服务层的状态变化搬进 Riverpod 并转发操作入口，
/// 持久化与实际同步逻辑仍由 [CloudSyncService] 负责
final cloudSyncProvider =
    NotifierProvider<CloudSyncController, CloudSyncState>(
  CloudSyncController.new,
);

/// 云同步控制器
class CloudSyncController extends Notifier<CloudSyncState> {
  /// 云同步服务
  CloudSyncService get _service => CloudSyncService.instance;

  @override
  CloudSyncState build() {
    final service = CloudSyncService.instance;
    // 服务通过 onChanged 回调把状态变化交给 Riverpod，
    // 用同名局部函数保持引用一致，卸载时才能正确摘掉回调
    void onServiceChanged() {
      state = CloudSyncState.fromService(service);
    }

    service.onChanged = onServiceChanged;
    ref.onDispose(() {
      if (identical(service.onChanged, onServiceChanged)) {
        service.onChanged = null;
      }
    });
    return CloudSyncState.fromService(service);
  }

  // ================= 连接操作 =================

  /// 测试服务器连接
  Future<CloudSyncResult> testConnection(CloudConnectionConfig config) =>
      _service.testConnection(config);

  /// 建立连接
  Future<CloudSyncResult> connect(CloudConnectionConfig config) =>
      _service.connect(config);

  /// 断开连接
  Future<void> disconnect() => _service.disconnect();

  // ================= 同步操作 =================

  /// 执行一次同步预演（仅统计差异，不传输文件）
  Future<CloudSyncResult> previewSync() => _service.previewSync();

  /// 执行一次同步预演并取回待处理明细
  ///
  /// 设置页的预演对话框据此分组列出将要上传、下载、清理的文件
  Future<SyncPreviewResult> previewPlan() => _service.previewPlan();

  /// 执行一次完整同步
  Future<CloudSyncResult> syncNow() => _service.syncNow();

  /// 清空云端同步数据
  Future<CloudSyncResult> clearRemoteData() => _service.clearRemoteData();

  /// 扫描云端残留的冲突副本
  Future<List<String>> scanRemoteConflictCopies() =>
      _service.scanRemoteConflictCopies();

  /// 删除云端残留的冲突副本
  Future<CloudSyncResult> deleteRemoteConflictCopies(Iterable<String> keys) =>
      _service.deleteRemoteConflictCopies(keys);

  /// 记录已处理掉的冲突副本
  ///
  /// 冲突副本属于同步之后留给用户的收尾工作，处理完要从上次同步的报告里
  /// 去掉，设置页的待处理份数才会跟着减少
  Future<void> markConflictCopiesHandled(Iterable<String> copyPaths) =>
      _service.markConflictCopiesHandled(copyPaths);

  /// 标记报告里的失败明细、未确认条目或限流待办为已处理
  ///
  /// 这些条目属于事后复查的待办，用户确认过后不再重复提示
  Future<void> dismissReportEntries({
    List<String> failureKeys = const [],
    List<String> integrityKeys = const [],
    List<String> abortedKeys = const [],
  }) =>
      _service.dismissReportEntries(
        failureKeys: failureKeys,
        integrityKeys: integrityKeys,
        abortedKeys: abortedKeys,
      );

  /// 只重试上次同步报告里点名的失败文件
  ///
  /// 明细里的一条往往只是单个章节没传上去，为此跑一整轮同步既慢又再耗一遍
  /// 请求额度；重试成功的条目会由服务层从报告里勾掉
  Future<CloudSyncResult> retryFiles(Iterable<String> keys) =>
      _service.retryKeys(keys);
}