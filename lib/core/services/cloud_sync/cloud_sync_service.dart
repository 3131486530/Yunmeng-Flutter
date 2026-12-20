import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/services/cloud_sync/cloud_sync_result.dart';
import 'package:yunmeng/core/services/cloud_sync/remote_storage.dart';

import 'package:yunmeng/core/services/cloud_sync/sync_config_store.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_engine.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_models.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_request_counter.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_scheduler.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_state_store.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_traffic_counter.dart';
import 'package:yunmeng/core/services/cloud_sync/webdav_client.dart';

/// 冲突副本文件名中的标记，与同步引擎的命名规则保持一致
///
/// 名字形如「原文件名(冲突-设备名-时间戳).扩展名」，云端残留的副本靠它识别
const String _conflictCopyMarker = '(冲突-';

/// 云同步服务（门面）
///
/// 作为界面层访问云同步能力的统一入口，负责：
/// - 连接配置的保存与连接状态维护
/// - 连接测试、建立连接与断开连接
/// - 调度同步引擎并聚合同步状态供界面展示
/// - 按设置安排自动同步的执行时机
class CloudSyncService with WidgetsBindingObserver {
  // ================= 单例模式 =================

  static final CloudSyncService instance = CloudSyncService._internal();
  CloudSyncService._internal();

  // ================= 状态通知 =================

  /// 状态变化回调
  ///
  /// 服务本身不再持有监听列表，状态变化统一交给 Riverpod 控制器接管：
  /// 控制器在构建时挂上回调，把服务取值搬成不可变快照
  VoidCallback? onChanged;

  /// 通知状态变化
  void _notify() => onChanged?.call();

  // ================= 常量定义 =================

  /// 应用启动后延迟执行首次同步的时长
  ///
  /// 留出时间让界面与数据库完成初始化，避免同步打断其他初始化流程
  static const Duration _startupSyncDelay = Duration(seconds: 5);

  /// 自动同步失败后等待多久补一次
  ///
  /// 短到用户还在应用里就能等到结果，又不至于跟服务端抖动正面撞上
  static const Duration _autoRetryDelay = Duration(seconds: 60);

  /// 打开书籍前等待同步完成的最长时间
  ///
  /// 同步耗时过长时不再等待，先让用户进入工作台，
  /// 未处理完的部分会在后续同步中继续完成
  static const Duration _bookOpenSyncTimeout = Duration(seconds: 3);

  // ================= 状态属性 =================

  /// 本机配置存储
  final SyncConfigStore _config = SyncConfigStore.instance;

  /// 本机同步状态存储
  final SyncStateStore _stateStore = SyncStateStore.instance;

  /// 自动同步调度器
  late final SyncScheduler _scheduler = SyncScheduler(
    // 调度器只负责挑时机，具体是「到点」「回前台」还是「冷却结束」由它带回，
    // 一路透传进报告，历史条目才说得出这一轮的来历
    onTrigger: (trigger) => _autoSync(trigger: trigger),
    // 冷却状态变化时刷新界面提示
    onCooldownChanged: _notify,
  );

  /// 是否已注册前后台生命周期监听
  ///
  /// 安卓进入后台会冻结 Dart 定时器，必须感知生命周期才能让自动同步的
  /// 计时与真实时间对齐，避免回前台时集中补触发
  bool _lifecycleObserverRegistered = false;

  /// 当前使用的远端存储客户端（未连接时为 null）
  RemoteStorage? _storage;

  /// 当前使用的同步引擎（未连接时为 null）
  SyncEngine? _engine;

  /// 正在执行的同步任务（null 表示当前没有同步在执行）
  Future<CloudSyncResult>? _runningSync;

  /// 是否已进入同步流程
  ///
  /// 需要在任务真正开始前就置位，界面才能在同步开始时的首次通知中
  /// 切换为「正在同步」，而不必等待后续进度通知
  bool _isSyncing = false;

  /// 同步执行期间是否又发生了本地变更
  ///
  /// 实时同步要求「每次保存都同步」，同步进行中的保存不能直接丢弃，
  /// 需要在其结束后补一次，否则最后一次改动会一直停留在本地
  bool _localChangePending = false;

  /// 是否存在尚未同步到云端的本地改动
  ///
  /// 本地保存后置为 true，一次同步完整成功后恢复为 false，
  /// 供界面展示当前文件的同步状态
  bool _hasUnsyncedChanges = false;

  /// 最近一次同步是否失败
  ///
  /// 同步异常或仍有项目未同步成功时置为 true，
  /// 下一次完整成功的同步后恢复为 false
  bool _lastSyncFailed = false;

  /// 待用户确认的高风险同步（null 表示没有）
  SyncRiskAssessment? _pendingRisk;

  /// 同步风险确认回调
  ///
  /// 由应用启动时注入，首次同步或影响面过大时调用；未注入时视为用户未确认
  Future<bool> Function(SyncRiskAssessment risk)? _riskConfirmHandler;

  /// 是否禁止弹出风险确认
  ///
  /// 退出阶段界面已隐藏，弹窗无人可见，此时遇到高风险同步直接跳过
  final bool _suppressRiskPrompt = false;

  /// 后台同步提示回调
  ///
  /// 由应用启动时注入，自动同步出现异常结果时用于第一时间告知用户；未注入时不提示
  void Function(String message)? _noticeHandler;

  /// 最近一次已提示的后台同步异常信息，相同的信息不重复打扰用户
  String? _lastNoticeMessage;

  /// 自动同步失败后的一次性短延时重试
  ///
  /// 失败后等满一个同步周期太久，这里补一次；但只补一次，
  /// 服务端持续异常时不反复消耗请求配额
  Timer? _autoRetryTimer;

  /// 同步冲突副本提示回调
  ///
  /// 由应用启动时注入，同步为本机版本另存出冲突副本时用于提醒用户；未注入时不提示
  void Function(List<SyncConflictCopy> conflicts)? _conflictNoticeHandler;

  /// 启动同步的完成信号
  ///
  /// 应用启动时固定安排一次同步，此处保存其完成信号，
  /// 供完整性校验等待同步结束，避免校验读到同步前的过期状态
  Completer<void>? _startupSyncSignal;

  /// 正文文件的同步进度（未同步时为 null）
  SyncProgress? _syncProgress;

  /// 是否正在执行连接相关的耗时操作
  bool _isBusy = false;
  bool get isBusy => _isBusy;

  /// 同步完成的轮次
  ///
  /// 每次同步结束后自增，供界面判断是否需要重新加载数据
  int _syncRevision = 0;
  int get syncRevision => _syncRevision;

  /// 是否已完成初始化
  bool _isInitialized = false;
  bool get isInitialized => _isInitialized;

  /// 是否正在执行同步任务
  ///
  /// 与 [isBusy] 不同，连接测试与同步预演不计入同步中，
  /// 仅表示本地与云端的同步流程正在推进
  bool get isSyncing => _isSyncing;

  /// 是否存在尚未同步到云端的本地改动
  ///
  /// 从未同步过同样视为存在未同步内容，界面可据此区分「已同步」与「未同步」
  bool get hasUnsyncedChanges => _hasUnsyncedChanges || lastSyncTime == null;

  /// 最近一次同步是否失败
  ///
  /// 与 [hasUnsyncedChanges] 不同，它表示同步过程本身出错，
  /// 用于界面提示用户检查网络或云盘设置
  bool get syncFailed => _lastSyncFailed;

  /// 自动同步因云端限流暂停的剩余时长
  ///
  /// 返回 null 表示未处于暂停状态。界面据此说明改动为何暂时停留在本地，
  /// 避免用户把「限流退避」误认为同步故障
  Duration? get syncCooldownRemaining => _scheduler.cooldownRemaining;

  /// 连续限流次数
  ///
  /// 冷却时长按次数逐级拉长（30 秒起，最长 10 分钟），界面据此说明
  /// 为什么这一次要等更久，而不是把变长的冷却当成新的故障
  int get syncThrottleCount => _scheduler.throttleCount;

  /// 本轮冷却期内是否有同步请求被暂缓
  ///
  /// 为真表示冷却结束后会自动补一次同步，界面需要把这件事说出来
  bool get hasDeferredAutoSync => _scheduler.hasDeferredSync;

  /// 下次自动同步的计划时间点
  ///
  /// 返回 null 表示当前不会有自动触发：未连接云服务、处于限流冷却期，
  /// 或应用在后台暂停了计时。界面用它与当前时刻相减展示倒计时，
  /// 免得用户只知道「每 15 分钟一次」却不知道下一轮什么时候来
  DateTime? get nextAutoSyncAt => _scheduler.nextRunAt;

  /// 自动同步当前是否生效
  ///
  /// 实时同步已下线，本地保存不再触发同步，因此这里只表示「已连接云服务」：
  /// 自动同步已没有开关，连上即按固定间隔执行。界面据此决定是否展示同步状态。
  bool get isRealtimeSyncActive => isConnected;

  // ================= 只读状态 =================

  /// 是否已连接云服务
  bool get isConnected => _config.isConnected;

  /// 当前同步进度（没有待处理的文件时为 null）
  SyncProgress? get syncProgress {
    final progress = _syncProgress;
    return progress == null || progress.total == 0 ? null : progress;
  }

  /// 上次同步完成时间（null 表示尚未同步过）
  DateTime? get lastSyncTime => _config.lastSyncTime;

  /// 上次同步的结果报告（尚未同步过时为 null）
  ///
  /// 报告随配置落盘，应用重启后仍可查看上次同步的成败与明细
  SyncReport? get lastSyncReport => _config.lastSyncReport;

  /// 最近几次同步的结果报告（最新在前，最多 5 条）
  ///
  /// 与 [lastSyncReport] 不同，历史是每次同步结束时的原始留痕，
  /// 不随用户逐条勾销明细而改变
  List<SyncReport> get syncHistory =>
      List<SyncReport>.unmodifiable(_config.syncHistory);

  /// 本月本机发起的远端请求次数
  ///
  /// 服务端不提供用量查询，这是按本地实际发出的请求累加得到的近似值，
  /// 用来提示用户距配额还有多远
  int get monthRequestCount => SyncRequestCounter.instance.monthCount;

  /// 本月已上传的字节数
  ///
  /// 与请求次数一样是本地累加值：坚果云不提供剩余流量查询接口，
  /// 只能按本机真实发出的字节数估算，换设备同步过的量这里看不到
  int get monthUploadBytes => SyncTrafficCounter.instance.monthUploadBytes;

  /// 本月已下载的字节数
  int get monthDownloadBytes => SyncTrafficCounter.instance.monthDownloadBytes;

  /// 本月剩余上传额度（字节）
  int get monthUploadRemaining => SyncTrafficCounter.instance.uploadRemaining;

  /// 本月剩余下载额度（字节）
  int get monthDownloadRemaining => SyncTrafficCounter.instance.downloadRemaining;

  /// 当前账号是否有「每月限量流量」这回事
  ///
  /// 1 GB 上传 / 3 GB 下载是坚果云免费账号的额度，自建的通用 WebDAV
  /// 多半不设这个限制，凭空显示一个剩余额度只会让人以为快用完了
  bool get hasMonthlyTrafficQuota => isJianguoyun;

  /// 是否仅在 Wi-Fi 下执行自动同步

  /// 待用户确认的高风险同步（null 表示没有）
  SyncRiskAssessment? get pendingRisk => _pendingRisk;

  /// 自动同步间隔（分钟），0 表示实时同步
  int get syncIntervalMinutes => _config.syncIntervalMinutes;

  /// 是否启用实时同步
  ///
  /// 实时同步在每次本地保存后立即执行一次同步，不再等待周期定时器
  bool get isRealtimeSync => _config.isRealtimeSync;

  /// 存储平台类型
  RemoteStorageKind get storageKind => _config.storageKind;

  /// 服务器地址（WebDAV）
  String get serverUrl => _config.serverUrl;

  /// 登录账号（WebDAV）
  String get username => _config.username;

  /// 远端目录
  String get remoteDir => _config.remoteDir;

  /// 章节是否以归档包的形式上传
  ///
  /// 仅坚果云需要：该平台限制每 30 分钟的请求次数，
  /// 逐章上传会迅速耗尽配额；其他平台逐章上传以节省单次同步的流量
  bool get chapterPackingEnabled => _config.connectionConfig.packsChapters;

  /// 当前平台的识别结果，用于界面提示采用的传输策略
  String get platformLabel => _config.connectionConfig.platformLabel;

  /// 当前是否指向坚果云（无论是否已连接）
  bool get isJianguoyun => isJianguoyunHost(_config.serverUrl);

  // ================= 初始化方法 =================

  /// 初始化服务
  ///
  /// 读取本机保存的连接配置与同步状态，应在应用启动时调用
  Future<void> initialize() async {
    // 前后台切换需要暂停/恢复自动同步计时，注册动作放在启动阶段完成
    _registerLifecycleObserver();

    await _config.initialize();
    await _stateStore.initialize();
    _isInitialized = true;

    // 上次同步失败的状态要在重启后延续：报告里留有失败记录，说明本地可能仍有
    // 没推上去的内容，界面不该因为重启就又变回「已连接」的一派正常。
    // 风险预检未确认属于等待用户操作，不计入失败
    final lastReport = _config.lastSyncReport;
    if (lastReport != null && !lastReport.success) {
      // 未完成（出错或被限流中断）说明计划没落地，本地仍可能有没推上去的内容；
      // 只有此前成功同步过才需要在这里补标记，首次同步本就按未同步处理
      if (_config.lastSyncTime != null) {
        _setHasUnsyncedChanges(true);
      }
      // 风险预检未确认属于等待用户操作，不计入失败
      if (!lastReport.cancelled) {
        _lastSyncFailed = true;
      }
    }

    // 本机连接配置已不完整时，重置连接状态
    if (_config.isConnected && !_hasCompleteCredentials) {
      _config.isConnected = false;
      await _config.saveConfig();
    }

    // 处于已连接状态时，提前建立客户端并开启自动同步
    if (_config.isConnected) {
      _rebuildClient();
      _applySchedulerSettings();
      _scheduleStartupSync();
    }

    // 输出初始化结果，用于确认自动同步的配置是否按预期生效
    debugPrint(
      '云同步初始化完成：已连接=${_config.isConnected}，'
      '平台=${_config.storageKind.label}，'
      '自动同步=${_config.isConnected ? '已连接' : '未连接'}，'
      '同步间隔=${_config.isRealtimeSync ? '实时' : '${_config.syncIntervalMinutes} 分钟'}，'
      '章节归档=${_config.connectionConfig.packsChapters}',
    );

    _notify();
  }

  // ================= 生命周期 =================

  /// 注册前后台切换监听
  ///
  /// 重复调用无副作用，服务为单例，正常情况下只会注册一次
  void _registerLifecycleObserver() {
    if (_lifecycleObserverRegistered) return;
    WidgetsFlutterBinding.ensureInitialized().addObserver(this);
    _lifecycleObserverRegistered = true;
  }

  /// 响应应用前后台切换
  ///
  /// 退到后台时停掉周期计时，回到前台按真实流逝时长恢复：
  /// 后台停留达到间隔就立即补一次，不足间隔则照常等下一次触发
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);

    if (state == AppLifecycleState.resumed) {
      _scheduler.resume();
      return;
    }

    // 仅处理真正退到后台的状态；inactive 只是短暂失焦（下拉通知栏等），
    // 不应打断计时，否则周期同步会被反复推迟
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      _scheduler.pause();
    }
  }

  /// 注销生命周期观察者并停止同步调度器
  ///
  /// 服务是进程级单例，与 App 同生命周期，正常运行期无需调用；
  /// 这里不加 `@override`：`WidgetsBindingObserver` 并不声明 dispose()，
  /// 该方法只在测试或需要彻底停用同步时手动调用。
  void dispose() {
    if (_lifecycleObserverRegistered) {
      WidgetsBinding.instance.removeObserver(this);
      _lifecycleObserverRegistered = false;
    }
    _scheduler.stop();
  }

  // ================= 连接操作 =================

  /// 测试服务器连接是否可用
  ///
  /// 仅校验地址与凭据的正确性，不会保存配置
  Future<CloudSyncResult> testConnection(CloudConnectionConfig config) async {
    final invalidMessage = _validateConnection(config);
    if (invalidMessage != null) return CloudSyncResult.failure(invalidMessage);

    _setBusy(true);
    final client = _createClient(config);
    try {
      // 验证服务可达且鉴权通过
      await client.ping();
      // 验证远端目录可用
      await client.ensureDirectory(client.remoteDir);
      // 验证真实写入权限：只读挂载、配额耗尽等问题只有写入时才暴露
      await _probeWriteAccess(client);
      return CloudSyncResult.success(
        '连接成功，服务器可正常读写（${config.platformLabel}）',
      );
    } catch (e) {
      return CloudSyncResult.failure('连接失败：${describeRemoteError(e)}');
    } finally {
      client.dispose();
      _setBusy(false);
    }
  }

  /// 在同步目录下写入一个探针文件并删除，验证远端可写
  ///
  /// 探针放在内部目录中，不会进入同步文件列表；失败时抛出原始异常，
  /// 由调用方统一转换为可读提示
  Future<void> _probeWriteAccess(RemoteStorage client) async {
    final probePath = '${client.remoteDir}/.yunmeng/.write_probe';
    await client.uploadBytes(Uint8List.fromList(<int>[0]), probePath);
    await client.deleteFile(probePath);
  }

  /// 建立连接
  ///
  /// 连接测试通过后保存配置并标记为已连接状态
  Future<CloudSyncResult> connect(CloudConnectionConfig config) async {
    final result = await testConnection(config);
    if (!result.success) return result;

    // 持久化连接配置
    _config.storageKind = config.kind;
    _config.remoteDir = SyncConfigStore.normalizeRemoteDir(config.remoteDir);
    _config.serverUrl = config.endpoint.trim();
    _config.username = config.account.trim();
    await _config.savePassword(config.secret);
    _config.isConnected = true;
    // 自动同步已没有开关：连上即按固定间隔执行，重连也不会改变这一行为
    await _config.saveConfig();

    // 重建客户端供后续同步使用
    _rebuildClient();
    _applySchedulerSettings();
    _notify();
    return const CloudSyncResult.success('已连接云服务');
  }

  /// 是否已经连上远端
  bool get connected => _storage != null;

  /// 把译文缓存整份备份到云端
  ///
  /// 走 [kTranslationCacheSyncKey] 这个独立路径，不经过同步引擎，
  /// 因此不会影响书籍数据的差分结果；没连上远端时返回 false，
  /// 由调用方提示用户先连接云同步。
  Future<bool> backupTranslationCache(Uint8List bytes) async {
    final RemoteStorage? storage = _storage;
    if (storage == null || bytes.isEmpty) return false;
    try {
      await storage.uploadBytes(
        bytes,
        storage.remotePathOf(kTranslationCacheSyncKey),
      );
      return true;
    } catch (error) {
      debugPrint('备份译文缓存失败: $error');
      return false;
    }
  }

  /// 读取云端译文缓存，没有备份时返回 null
  Future<Uint8List?> fetchTranslationCache() async {
    final RemoteStorage? storage = _storage;
    if (storage == null) return null;
    try {
      return await storage.downloadBytesIfExists(
        storage.remotePathOf(kTranslationCacheSyncKey),
      );
    } catch (error) {
      debugPrint('读取云端译文缓存失败: $error');
      return null;
    }
  }

  /// 删除云端译文缓存，返回是否真的删掉了
  Future<bool> deleteTranslationCache() async {
    final RemoteStorage? storage = _storage;
    if (storage == null) return false;
    try {
      final String path = storage.remotePathOf(kTranslationCacheSyncKey);
      if (!await storage.exists(path)) return false;
      await storage.deleteFile(path);
      return true;
    } catch (error) {
      debugPrint('删除云端译文缓存失败: $error');
      return false;
    }
  }

  /// 断开连接
  ///
  /// 释放连接资源并停止同步，本机保留配置以便下次快速连接
  Future<void> disconnect() async {
    // 同步进行中直接释放客户端，会让这一轮同步以「连接已关闭」收场：
    // 部分文件已落地、基线却没写完，用户还会看到一条莫名失败的记录。
    // 先等这一轮跑完再断开；等待有上限，避免网络卡死时断不开连接
    final running = _runningSync;
    if (running != null) {
      _setBusy(true);
      try {
        await running.timeout(
          const Duration(seconds: 20),
          onTimeout: () => const CloudSyncResult.failure('同步耗时过长，已放弃等待'),
        );
      } catch (e) {
        // 这一轮的失败已经由同步流程自己记录，断开无需重复处理
        debugPrint('等待同步结束时出错，继续断开: $e');
      } finally {
        _setBusy(false);
      }
    }

    _scheduler.stop();
    // 断开后不再推送，之前失败的补一次也失去了意义
    _cancelAutoRetry();
    _storage?.dispose();
    _storage = null;
    _engine = null;
    _pendingRisk = null;
    _localChangePending = false;
    // 断开后本地内容不再推送，重新连接后仍需同步
    _setHasUnsyncedChanges(true);
    _config.isConnected = false;
    await _config.saveConfig();
    _notify();
  }

  // ================= 同步操作 =================

  /// 执行一次同步预演
  ///
  /// 比对本地与远端的差异并统计待处理数量，不会传输或删除任何文件
  Future<CloudSyncResult> previewSync() async {
    final result = await previewPlan();
    return result.success
        ? CloudSyncResult.success(result.message)
        : CloudSyncResult.failure(result.message);
  }

  /// 生成同步预演明细
  ///
  /// 与 [previewSync] 共用同一套比对逻辑，额外把计划项带出来，
  /// 供界面在真正同步前分组展示将要上传、下载、清理的文件；
  /// 只是比对，不会改动本地或云端任何内容
  Future<SyncPreviewResult> previewPlan() async {
    final engine = _engine;
    if (engine == null) {
      return SyncPreviewResult.failed('请先连接云服务');
    }
    // 同步进行中不再并发列举：两份任务同时拉远端清单，会成倍消耗
    // 按请求次数计费的配额（坚果云按 30 分钟窗口统计）
    if (isSyncing) {
      return SyncPreviewResult.failed('正在同步中，请等待本次同步结束后再预演');
    }

    // 冷却期内直接拒绝：预演同样要拉取远端清单，消耗按请求次数计费的配额，
    // 放行只会让服务端继续判定限流，把冷却阶梯推得更高
    final cooldown = _scheduler.cooldownRemaining;
    if (cooldown != null) {
      return SyncPreviewResult.failed(
        '云端限流中，请在 ${_describeCooldown(cooldown)} 后重试',
      );
    }

    _setBusy(true);
    try {
      final plan = await engine.buildPlan();
      return SyncPreviewResult.done(plan: plan, message: _describePlan(plan));
    } catch (e) {
      // 预演同样可能因限流或配额耗尽失败：与同步共用同一条冷却阶梯，
      // 否则用户可以在冷却之外反复预演，继续撞限流
      if (isRemoteRateLimitError(e) || isRemoteQuotaExceeded(e)) {
        _scheduler.recordThrottled();
      }
      return SyncPreviewResult.failed('同步预演失败：${describeRemoteError(e)}');
    } finally {
      _setBusy(false);
    }
  }

  /// 设置同步风险确认回调
  ///
  /// 应用启动时注入该回调，使同步被风险预检拦截时能够征求用户意见；
  /// 传入 null 表示清除，此后同步不再请求确认
  void setRiskConfirmHandler(
    Future<bool> Function(SyncRiskAssessment risk)? handler,
  ) {
    _riskConfirmHandler = handler;
  }

  /// 设置后台同步的提示回调
  ///
  /// 应用启动时注入该回调，用于把自动同步的异常结果第一时间呈现给用户；
  /// 传入 null 表示清除，此后后台同步不再提示
  void setNoticeHandler(void Function(String message)? handler) {
    _noticeHandler = handler;
  }

  /// 设置同步冲突副本的提示回调
  ///
  /// 应用启动时注入该回调，用于在同步为本机版本另存出冲突副本时弹出提示；
  /// 传入 null 表示清除，此后不再提示
  void setConflictNoticeHandler(
    void Function(List<SyncConflictCopy> conflicts)? handler,
  ) {
    _conflictNoticeHandler = handler;
  }

  /// 等待启动同步结束
  ///
  /// 未安排启动同步时立即返回，供完整性校验在同步补齐缺失文件后再进行检测
  Future<void> awaitStartupSync() async {
    final signal = _startupSyncSignal;
    if (signal == null) return;
    await signal.future;
  }

  /// 执行一次完整同步
  ///
  /// 同一时刻只允许一个同步任务，重复调用会复用正在执行的任务
  ///
  /// [trigger] 本次同步的发起来源，随结果报告一起落盘；默认按用户手动触发，
  /// 自动通路各自传入自己的来源
  Future<CloudSyncResult> syncNow({
    SyncTrigger trigger = SyncTrigger.manual,
  }) {
    if (_engine == null) {
      return Future.value(const CloudSyncResult.failure('请先连接云服务'));
    }

    // 已有任务在执行时先复用：用户此时点按的意图是「推进同一轮同步」，
    // 不该因为冷却判定而被挡回
    final running = _runningSync;
    if (running != null) {
      debugPrint('已有同步任务在执行，复用本次任务');
      return running;
    }

    // 冷却期内直接拒绝：服务端刚判定限流，此刻再发一轮请求只会继续被拒，
    // 反复点按还会把冷却阶梯推高，让恢复时间越拖越长
    final cooldown = _scheduler.cooldownRemaining;
    if (cooldown != null) {
      return Future.value(
        CloudSyncResult.failure(
          '云端限流中，请在 ${_describeCooldown(cooldown)} 后重试',
          rateLimited: true,
        ),
      );
    }

    _localChangePending = false;
    // 先标记进入同步流程并立即通知：元数据合并阶段没有任何进度回调，
    // 若等到首个进度再刷新，界面会在这段时间里一直显示成「没在同步」
    _isSyncing = true;
    _notify();
    // 计时从进入同步流程开始：真正让用户等的是元数据合并与文件传输，
    // 这段耗时写进报告，事后才看得出那次慢在哪儿
    final future = _executeSync(
      trigger: trigger,
      startedAt: DateTime.now(),
    );
    _runningSync = future;
    return future.whenComplete(() {
      _runningSync = null;
      _isSyncing = false;
      // 同步任务已结束，通知界面同步状态由「正在同步」回落
      _notify();
      _scheduleFollowUpSync();
    });
  }

  /// 清空云端同步数据
  ///
  /// 删除远端同步目录下的全部内容，本地文件不受影响。
  /// 远端内容清空后同步基线随之失效，下次同步会把本地内容作为全新数据完整推送
  Future<CloudSyncResult> clearRemoteData() async {
    final storage = _storage;
    if (storage == null) {
      return const CloudSyncResult.failure('请先连接云服务');
    }
    if (_runningSync != null) {
      return const CloudSyncResult.failure('正在同步中，请稍后再试');
    }

    _setBusy(true);
    try {
      await storage.clearDirectory(storage.remoteDir);
      // 远端目录已清空，清除目录缓存以便下次同步重新创建
      storage.resetDirectoryCache();
      _stateStore.clearSyncBaselines();
      await _stateStore.save();
      _config.lastSyncTime = null;
      // 云端已被清空，上一次同步的结果不再能说明当前两端关系，一并清除
      _config.lastSyncReport = null;
      // 历史记录同理：里面的上传、下载都指向已经不存在的内容，留着只会让人
      // 以为云端还有那些文件。清空后从零开始记，重新同步的那一轮才看得懂。
      // 磁盘上的冲突副本文件不受影响，只是不再作为待办提示
      _config.syncHistory.clear();
      await _config.saveConfig();
      // 远端已清空，本地内容需要重新推送
      _setHasUnsyncedChanges(true);
      _notify();
      return const CloudSyncResult.success('已清空云端同步数据');
    } catch (e) {
      // 清空是逐个删除的，中途失败意味着远端已经被删掉了一部分。
      // 此时若保留旧基线，下次同步会认为那些文件「已同步、无变化」而不补传，
      // 云端长期缺内容，本地却显示一切正常，用户无从发现。
      // 基线一并失效，让下次同步按全新数据完整推送一遍
      try {
        _stateStore.clearSyncBaselines();
        await _stateStore.save();
        _config.lastSyncTime = null;
        _config.lastSyncReport = null;
        _config.syncHistory.clear();
        await _config.saveConfig();
        _setHasUnsyncedChanges(true);
      } catch (resetError) {
        debugPrint('清空云端数据失败后重置同步状态失败: $resetError');
      }
      return CloudSyncResult.failure(
        '清空云端数据失败：${describeRemoteError(e)}（已重置同步状态，'
        '下次同步会重新完整上传本地内容）',
      );
    } finally {
      _setBusy(false);
    }
  }

  /// 扫描云端残留的冲突副本
  ///
  /// 冲突副本是同步为本机版本另存出的文件。本机处理完副本时只删本地那份，
  /// 云端那份仍会留着——实体文件不做删除传播，下一轮同步又会把它当成
  /// 「只在云端存在」的文件下载回来，副本就此复活。这里把云端仍存在的
  /// 副本列出来，交给用户确认后集中清理
  Future<List<String>> scanRemoteConflictCopies() async {
    final storage = _storage;
    if (storage == null) return const [];
    final files = await storage.listFilesRecursive();
    return [
      for (final file in files)
        if (file.key.contains(_conflictCopyMarker)) file.key,
    ]..sort();
  }

  /// 删除云端残留的冲突副本
  ///
  /// 逐份删除，单份失败不影响其余：残留可能已被其他设备清掉，也可能正好
  /// 撞上云盘限流，把成功与失败的数量都报出来，比整批报错更有用
  Future<CloudSyncResult> deleteRemoteConflictCopies(
    Iterable<String> keys,
  ) async {
    final storage = _storage;
    if (storage == null) {
      return const CloudSyncResult.failure('请先连接云服务');
    }
    if (_runningSync != null) {
      return const CloudSyncResult.failure('正在同步中，请稍后再试');
    }

    final targets = keys.toList(growable: false);
    if (targets.isEmpty) {
      return const CloudSyncResult.success('云端没有残留的冲突副本');
    }

    _setBusy(true);
    var deleted = 0;
    var failed = 0;
    String? firstError;
    try {
      for (final key in targets) {
        try {
          await storage.deleteFile(key);
          deleted++;
        } catch (e) {
          failed++;
          firstError ??= describeRemoteError(e);
        }
      }
    } finally {
      _setBusy(false);
      _notify();
    }

    if (failed == 0) {
      return CloudSyncResult.success('已删除 $deleted 份云端冲突副本');
    }
    return CloudSyncResult.failure(
      '已删除 $deleted 份，$failed 份失败：${firstError ?? '未知原因'}',
    );
  }

  /// 执行同步并汇总结果
  ///
  /// [trigger] 本次同步的发起来源，[startedAt] 进入同步流程的时刻，
  /// 两者都要写进结果报告
  Future<CloudSyncResult> _executeSync({
    required SyncTrigger trigger,
    required DateTime startedAt,
  }) async {
    final engine = _engine!;

    // 本轮到目前为止花了多久：正常结束与异常中断都要记下来，
    // 异常往往恰恰是最需要知道耗时的那一次
    Duration elapsedNow() => DateTime.now().difference(startedAt);

    // 是否改动了本地数据：实时同步会在每次保存后执行，
    // 若空转一轮也通知界面刷新，会让书架反复重载
    var dataChanged = false;

    _setBusy(true);
    try {
      final summary = await engine.sync(
        onProgress: _onSyncProgress,
        onConfirmRisk: _confirmRisk,
      );

      // 未获得确认时保留待确认状态，由界面引导用户手动触发
      if (summary.cancelled) {
        _pendingRisk = summary.risk;
        dataChanged = summary.hasChanges;
        // 本次未执行，本地改动仍处于未同步状态
        _setHasUnsyncedChanges(true);
        // 等待用户确认不属于同步失败
        _setSyncFailed(false);
        // 被拦下的同步同样要留痕：否则用户下次进设置页只看到时间没变，
        // 不知道这次同步其实因为风险确认被跳过了
        final cancelledMessage = _describeSummary(summary);
        await _persistSyncReport(
          SyncReport.fromSummary(
            summary,
            message: cancelledMessage,
            rateLimited: false,
            trigger: trigger,
            elapsed: elapsedNow(),
          ),
          // 被风险确认拦下也是一次同步尝试，历史里要留痕
          asNewRun: true,
        );
        _notify();
        return CloudSyncResult.failure(cancelledMessage);
      }
      _pendingRisk = null;
      dataChanged = summary.hasChanges;

      // 存在失败或中断未处理的项目时，本地仍有内容等待下次同步
      _setHasUnsyncedChanges(
        summary.failedCount > 0 || summary.abortedCount > 0,
      );
      // 有项目同步失败或被中断时，同步过程本身未完整成功
      _setSyncFailed(summary.failedCount > 0 || summary.abortedCount > 0);

      // 为本机版本另存出冲突副本时立即提醒用户，避免副本只留在磁盘上被忽略
      final conflicts = summary.conflictCopies;
      if (conflicts.isNotEmpty) {
        _conflictNoticeHandler?.call(conflicts);
      }

      // 手动与自动同步共用这一条节奏记录：被限流时拉长冷却，否则立即恢复正常节奏。
      // 之前只有自动同步会记录，用户在设置页反复点「立即同步」被限流后不会进入冷却，
      // 可以持续撞限流，反而更容易被服务端加重限制
      final rateLimited = _isThrottledSummary(summary);
      final message = _describeSummary(summary);

      // 记录本次同步的完成时间：个别文件处理失败时同样属于已执行过一次同步，
      // 失败的部分因未写入基线，会在下次同步自动重试
      _config.lastSyncTime = DateTime.now();
      // 结果报告与完成时间一起落盘，重启后仍能说明这次同步的成败与明细
      await _persistSyncReport(
        SyncReport.fromSummary(
          summary,
          message: message,
          rateLimited: rateLimited,
          trigger: trigger,
          elapsed: elapsedNow(),
        ),
        asNewRun: true,
      );

      if (rateLimited) {
        _scheduler.recordThrottled();
      } else {
        _scheduler.recordSuccess();
      }
      return CloudSyncResult.success(message, rateLimited: rateLimited);
    } catch (e) {
      // 异常发生前可能已经写入部分元数据，交由界面重新加载以保证显示一致
      dataChanged = true;
      // 同步未能完成，本地改动仍待下次同步
      _setHasUnsyncedChanges(true);
      // 记录本次同步失败，界面据此提示用户检查网络或云盘设置
      _setSyncFailed(true);
      // 限流或配额耗尽时调度器需要拉长间隔，其它异常按原节奏重试
      final throttled =
          isRemoteRateLimitError(e) || isRemoteQuotaExceeded(e);
      // 异常路径拿不到汇总结果，也要把原因写进报告：
      // 否则应用一重启，这次失败就从界面上彻底消失了
      final message = '同步失败：${describeRemoteError(e)}';
      await _persistSyncReport(
        SyncReport.failure(
          message: message,
          rateLimited: throttled,
          trigger: trigger,
          elapsed: elapsedNow(),
        ),
        asNewRun: true,
      );
      if (throttled) {
        // 与正常结果一致地记录冷却，避免手动同步异常后仍可不停重试撞限流
        _scheduler.recordThrottled();
      }
      return CloudSyncResult.failure(message, rateLimited: throttled);
    } finally {
      _syncProgress = null;
      if (dataChanged) _syncRevision++;
      _setBusy(false);
    }
  }

  /// 记录用户已经处理掉的冲突副本
  ///
  /// 冲突副本列表在同步结束后就是一份待办，用户确认完一份要能立刻从
  /// 设置页消失；这里只改动报告里的冲突部分，同步成败判定保持原样
  Future<void> markConflictCopiesHandled(Iterable<String> copyPaths) async {
    final report = _config.lastSyncReport;
    if (report == null) return;

    final remaining = report.withoutConflicts(copyPaths);
    // 没有实际变化就不落盘，避免每次关闭对话框都写一遍配置
    if (identical(remaining, report)) return;

    await _persistSyncReport(remaining);
    _clearSyncFailedIfNoPendingWork(remaining);
    _notify();
  }

  /// 待办全部处理完后解除失败标记
  ///
  /// 失败明细、未确认文件、因限流没轮到的文件与冲突副本都是留给用户
  /// 事后核对的项目，逐条处理完却还在状态行标红「上次同步未完成」，
  /// 等于一直提示一个已经查过的问题。报告自己的 success 保持原值，
  /// 历史留痕与「上次同步」的说明都不受影响
  void _clearSyncFailedIfNoPendingWork(SyncReport report) {
    if (!_lastSyncFailed) return;
    if (report.failedCount > 0 ||
        report.abortedCount > 0 ||
        report.integrityIssueCount > 0 ||
        report.conflictCount > 0) {
      return;
    }
    _setSyncFailed(false);
  }

  /// 记录用户已经确认过的报告条目
  ///
  /// 失败明细、「未能在云端确认」以及因限流没轮到的文件都是留给用户事后
  /// 复查的记录，核对完一条就不该再占着位置；几类合并成一次写入，
  /// 避免连点两次就写两遍配置。只动明细与计数，
  /// [SyncReport.success] 保持原值
  Future<void> dismissReportEntries({
    List<String> failureKeys = const [],
    List<String> integrityKeys = const [],
    List<String> abortedKeys = const [],
  }) async {
    final before = _config.lastSyncReport;
    if (before == null) return;

    var report = before;
    report = report.withoutFailures(failureKeys);
    report = report.withoutIntegrityIssues(integrityKeys);
    report = report.withoutAborted(abortedKeys);
    // 各消减方法在没命中时都原样返回，据此判断是否真的变了
    if (identical(report, before)) return;

    await _persistSyncReport(report);
    _clearSyncFailedIfNoPendingWork(report);
    _notify();
  }

  /// 只重试上次报告里点名的失败文件
  ///
  /// 失败明细里的一条通常只是单个章节没传上去。跑一整轮完整同步把元数据合并、
  /// 回收站清理都再来一遍，既慢又再花一遍请求额度；这里只重新比对并传输点名的
  /// 键，成功即从上次报告里勾掉，仍失败的留在明细里由下一轮完整同步刷新原因
  Future<CloudSyncResult> retryKeys(Iterable<String> keys) {
    final engine = _engine;
    if (engine == null) {
      return Future.value(const CloudSyncResult.failure('请先连接云服务'));
    }
    final targets = <String>[for (final key in keys) if (key.isNotEmpty) key];
    if (targets.isEmpty) {
      return Future.value(const CloudSyncResult.failure('没有需要重试的文件'));
    }
    if (_runningSync != null) {
      return Future.value(const CloudSyncResult.failure('正在同步中，请稍后再试'));
    }
    // 冷却期内的重试必定再被拒，还会把冷却阶梯推高
    final cooldown = _scheduler.cooldownRemaining;
    if (cooldown != null) {
      return Future.value(
        CloudSyncResult.failure(
          '云端限流中，请在 ${_describeCooldown(cooldown)} 后重试',
          rateLimited: true,
        ),
      );
    }

    // 与完整同步共用 _runningSync：重试期间定时同步与手动同步都会复用这一轮，
    // 不会两路并发抢同一份请求配额
    _isSyncing = true;
    _notify();
    final future = _executeRetry(engine: engine, keys: targets);
    _runningSync = future;
    return future.whenComplete(() {
      _runningSync = null;
      _isSyncing = false;
      _notify();
      _scheduleFollowUpSync();
    });
  }

  /// 执行一次只针对点名文件的重试
  ///
  /// 报告不回写历史：重试不是一次完整同步，失败明细与待办数量的变化只影响
  /// 「上次同步」那一份，历史仍保留当时真实的结论
  Future<CloudSyncResult> _executeRetry({
    required SyncEngine engine,
    required List<String> keys,
  }) async {
    // 是否改动了本地数据：下载成功后书架要重新加载
    var dataChanged = false;

    _setBusy(true);
    try {
      final summary = await engine.retryKeys(keys);
      final failed = summary.failedCount;
      final rateLimited = summary.outcomes.any(
        (outcome) => !outcome.success && outcome.rateLimited,
      );
      dataChanged = summary.outcomes.any(
        (outcome) => outcome.success && outcome.action == SyncAction.download,
      );

      // 有文件仍失败时本地就还有内容等着推上去；全部成功则红点该熄
      _setHasUnsyncedChanges(failed > 0);
      _setSyncFailed(failed > 0);

      // 重试成功的键与「比对后已无需传输」的键都要从明细里去掉：
      // 留着前一种会让用户以为重试没生效，留着后一种则是一个永远点不出动作的按钮
      final resolved = <String>[
        for (final outcome in summary.outcomes)
          if (outcome.success) outcome.key,
        if (failed == 0)
          for (final key in keys)
            if (!summary.outcomes.any((outcome) => outcome.key == key)) key,
      ];
      if (resolved.isNotEmpty) {
        await _dismissResolvedKeys(resolved);
      }

      if (summary.outcomes.isEmpty) {
        _scheduler.recordSuccess();
        return const CloudSyncResult.success('该文件当前无需传输，已从明细中移除');
      }

      if (rateLimited) {
        // 与完整同步一致地记冷却，避免点着重试继续撞限流
        _scheduler.recordThrottled();
      } else if (failed == 0) {
        _scheduler.recordSuccess();
      }
      final message = failed == 0
          ? '已重试 ${summary.outcomes.length} 个文件，全部成功'
          : '已重试 ${summary.outcomes.length} 个文件，$failed 个仍然失败';
      return failed == 0
          ? CloudSyncResult.success(message)
          : CloudSyncResult.failure(message, rateLimited: rateLimited);
    } catch (e) {
      final message = '重试失败：${describeRemoteError(e)}';
      _setHasUnsyncedChanges(true);
      _setSyncFailed(true);
      return CloudSyncResult.failure(message);
    } finally {
      _syncProgress = null;
      if (dataChanged) _syncRevision++;
      _setBusy(false);
    }
  }

  /// 把重试成功或无需再传的键从上次报告的明细里去掉
  ///
  /// 只动明细与计数，[SyncReport.success] 保持原值：那次同步确实没跑完整；
  /// 待办全部清空后由 [_clearSyncFailedIfNoPendingWork] 解除失败标记
  Future<void> _dismissResolvedKeys(Iterable<String> keys) async {
    final before = _config.lastSyncReport;
    if (before == null) return;

    final remaining = before
        .withoutFailures(keys)
        .withoutIntegrityIssues(keys);
    // 没命中时各消减方法原样返回，据此跳过无意义的写盘
    if (identical(remaining, before)) return;

    await _persistSyncReport(remaining);
    _clearSyncFailedIfNoPendingWork(remaining);
  }

  /// 记录本次同步的结果报告
  ///
  /// 报告与配置一起落盘，写盘失败只影响界面上能看到的明细，
  /// 不改变本次同步本身的成败判定
  ///
  /// [asNewRun] 为 true 表示这是一次刚结束的同步，除更新「上次同步」外
  /// 还要追加进历史；用户事后勾销明细走的是同一入口，但只更新上次结果，
  /// 不回写历史——历史要保留当时真实的成败
  Future<void> _persistSyncReport(
    SyncReport report, {
    bool asNewRun = false,
  }) async {
    if (asNewRun) {
      _config.recordSyncReport(report);
    } else {
      _config.lastSyncReport = report;
    }
    try {
      await _config.saveConfig();
    } catch (e) {
      // 报告只是给用户看的明细，写盘失败不能反过来把同步结果的判定搞乱，
      // 尤其不能覆盖掉异常路径里正在向上抛的那条真实原因
      debugPrint('同步结果报告写入失败：$e');
    }
  }

  /// 请求用户确认高风险同步
  ///
  /// 未注入确认回调时返回 false：后台自动同步无法征求用户意见，
  /// 遇到高风险操作时宁可不执行，也不做可能造成大量改动的传输；
  /// 退出阶段界面已隐藏，同样按未确认处理
  Future<bool> _confirmRisk(SyncRiskAssessment risk) async {
    if (_suppressRiskPrompt) return false;
    final handler = _riskConfirmHandler;
    if (handler == null) return false;
    return handler(risk);
  }

  // ================= 自动同步 =================

  /// 通知本地内容发生了变化
  ///
  /// 定时模式下内容静置一段时间后才会推送，避免编辑过程中的连续保存反复触发同步；
  /// 实时模式下每次保存都会安排一次同步，若此时正在同步则记为待补，
  /// 在本次同步结束后立即再同步一次，保证最后一次保存也能落到云端
  void notifyLocalChange() {
    if (!_canSyncWithCloud) return;
    // 本地内容已落盘，在同步完成前视为未同步
    _setHasUnsyncedChanges(true);
    if (_config.isRealtimeSync && _runningSync != null) {
      _localChangePending = true;
    }
    _scheduler.notifyLocalChange();
  }

  /// 自动同步的统一入口
  ///
  /// 定时同步与启动补同步共用这一个入口，只看是否已连接云盘；
  /// 不满足条件或已有同步在执行时直接跳过，异常在内部消化，不会抛给调度器
  Future<void> _autoSync({
    bool retry = false,
    SyncTrigger trigger = SyncTrigger.scheduled,
  }) async {
    if (!_canSyncWithCloud) return;

    // 存在待确认的高风险同步时不再反复尝试，避免持续消耗服务端请求配额
    final pendingRisk = _pendingRisk;
    if (pendingRisk != null) {
      // 判定口径随版本调整可能放宽，遗留的待确认状态不应永久阻塞自动同步
      if (pendingRisk.needsConfirmation) {
        debugPrint('存在待确认的高风险同步，跳过本次自动同步');
        return;
      }
      _pendingRisk = null;
      _notify();
    }

    if (_runningSync != null) {
      // 实时同步下这次保存不能被丢弃，标记为待补，由本轮同步结束时接手
      if (_config.isRealtimeSync) _localChangePending = true;
      debugPrint('已有同步任务在执行，跳过本次自动同步');
      return;
    }

    final result = await syncNow(
      trigger: retry ? SyncTrigger.autoRetry : trigger,
    );
    // 冷却节奏已由同步流程按结果统一记录，这里只把冷却状态变化推给界面，
    // 避免同一结果被重复计入阶梯（连续两次限流就会多跳一级）
    if (result.rateLimited) _notify();
    if (result.success) {
      _lastNoticeMessage = null;
      // 已经同步成功，此前安排的短延时重试没有意义，取消掉避免多打一轮请求
      _cancelAutoRetry();
      return;
    }

    debugPrint('自动同步未完成：${result.message}');
    // 首次失败才安排重试；重试本身失败就等下一个周期，不再连环重试
    // 限流不重试：冷却阶梯已按本次结果记录，立刻再打一次只会把恢复时间推得更长
    if (!retry && !result.rateLimited) _scheduleAutoRetry();
    // 同一问题不重复提示；确认弹窗关闭后本次提示仍会补上，避免状态变得无迹可寻
    if (_lastNoticeMessage == result.message) return;
    _lastNoticeMessage = result.message;
    _noticeHandler?.call(result.message);
  }

  /// 自动同步失败后安排一次短延时重试
  ///
  /// 只补一次：重试再次失败说明不是一时抖动，等下一个周期即可，
  /// 连环重试只会把服务端异常放大成本机请求配额消耗
  void _scheduleAutoRetry() {
    if (_autoRetryTimer != null) return;
    _autoRetryTimer = Timer(_autoRetryDelay, () {
      _autoRetryTimer = null;
      if (!_canSyncWithCloud) return;
      if (_pendingRisk != null || _suppressRiskPrompt) return;
      if (_scheduler.cooldownRemaining != null) {
        debugPrint('云端仍在冷却中，跳过失败重试');
        return;
      }
      debugPrint('自动同步失败后重试一次');
      unawaited(_autoSync(retry: true));
    });
  }

  /// 取消待执行的失败重试
  void _cancelAutoRetry() {
    _autoRetryTimer?.cancel();
    _autoRetryTimer = null;
  }

  /// 实时同步：本轮同步期间又发生过保存时，补一次同步
  ///
  /// 同步过程中用户仍可能继续编辑并保存，这些改动不在本轮的计划内，
  /// 若不在结束后立即补一次，最后一次改动会一直停留在本地
  void _scheduleFollowUpSync() {
    if (!_config.isRealtimeSync || !_localChangePending) return;
    // 退出阶段与待确认状态下不再自动发起，避免在不可见时消耗请求配额
    if (!_canSyncWithCloud || _pendingRisk != null || _suppressRiskPrompt) return;

    _localChangePending = false;
    // 本轮同步期间保存的改动尚未推送，补同步完成前保持未同步状态
    _setHasUnsyncedChanges(true);
    debugPrint('实时同步：本轮同步期间有新的保存，安排补同步');
    _scheduler.notifyLocalChange();
  }

/// 上报同步进度
  ///
  /// 换到下一个文件时清掉上一文件的字节进度，否则新文件的进度条
  /// 会从上一个文件的末尾接着涨，看起来像卡住了
  void _onSyncProgress(int done, int total) {
    final previous = _syncProgress;
    final sameFile = previous != null && previous.done == done;
    _syncProgress = SyncProgress(
      done: done,
      total: total,
      transferredBytes: sameFile ? previous.transferredBytes : 0,
      totalBytes: sameFile ? previous.totalBytes : 0,
    );
    _notify();
  }

  /// 上报当前文件的字节级传输进度
  void _onTransferProgress(int transferred, int total, bool _) {
    final current = _syncProgress;
    if (current == null) return;
    _syncProgress = SyncProgress(
      done: current.done,
      total: current.total,
      transferredBytes: transferred,
      totalBytes: total,
    );
    _notify();
  }

  /// 按当前设置配置自动同步的调度方式
  ///
  /// 实时同步已下线，自动同步只由周期定时器驱动
  void _applySchedulerSettings() {
    if (!_canSyncWithCloud) {
      _scheduler.applyInterval(null);
      return;
    }
    final realtime = _config.isRealtimeSync;
    _scheduler.applyInterval(
      realtime ? null : Duration(minutes: _config.syncIntervalMinutes),
      realtime: realtime,
    );
  }

  /// 安排应用启动后的首次同步
  ///
  /// 冷启动即补一次，避免书架在首个周期到来前一直显示本地旧数据；
  /// 与定时同步走同一入口，同时记录完成信号，使完整性校验能够等待同步结束
  void _scheduleStartupSync() {
    final signal = Completer<void>();
    _startupSyncSignal = signal;

    Timer(_startupSyncDelay, () async {
      try {
        await _autoSync(trigger: SyncTrigger.startup);
      } finally {
        if (!signal.isCompleted) signal.complete();
      }
    });
  }

  /// 已具备与云端通信的前提（初始化完成且已连接云盘）
  ///
  /// 自动同步已没有开关，定时同步、启动补同步、完整性校验都只看这一层判定
  bool get _canSyncWithCloud => _isInitialized && _config.isConnected;

  /// 打开书籍前是否会执行一次同步
  ///
  /// 使用独立于同步间隔的短阈值（[SyncConfigStore.bookOpenSyncMinAgeMinutes]）：
  /// 定时同步固定 15 分钟一轮，若开书前同步直接复用该间隔，跨设备写作时可能
  /// 长时间拉不到远端新内容，读到旧版本再编辑会让冲突副本明显变多。
  /// 只在「刚同步过」的极短时间内跳过，避免重复拉取
  /// 白白消耗坚果云按窗口计费的请求配额；
  /// 界面也据此决定是否展示等待提示
  bool get willSyncBeforeOpeningBook {
    if (!_canSyncWithCloud || _pendingRisk != null || _suppressRiskPrompt) {
      return false;
    }
    final lastSync = _config.lastSyncTime;
    // 从未同步过时先拉一次，否则首次打开只能看到本地空内容
    if (lastSync == null) return true;
    final minAge = Duration(
      minutes: SyncConfigStore.bookOpenSyncMinAgeMinutes,
    );
    return DateTime.now().difference(lastSync) >= minAge;
  }

  /// 打开书籍前同步一次
  ///
  /// 让工作台加载到云端的最新内容，避免读到其他设备已经更新过的版本；
  /// 已有同步任务在执行时直接等待其结束。
  /// 返回是否在等待时限内同步成功，超时或失败时由调用方提示用户后继续打开
  Future<bool> syncBeforeOpeningBook() async {
    if (!willSyncBeforeOpeningBook) return true;

    final sync =
        _runningSync ?? syncNow(trigger: SyncTrigger.beforeOpenBook);
    try {
      final result = await Future.any([
        sync,
        Future<CloudSyncResult?>.delayed(_bookOpenSyncTimeout, () => null),
      ]);
      // 结果为 null 表示等待超时，同步任务仍在后台继续执行
      if (result == null) return false;
      return result.success;
    } catch (e) {
      debugPrint('打开书籍前同步失败: $e');
      return false;
    }
  }

  // ================= 工具方法 =================

  /// 判断本机保存的连接配置是否完整
  bool get _hasCompleteCredentials =>
      WebDavClient.isValidServerUrl(
        SyncConfigStore.normalizeServerUrl(_config.serverUrl),
      ) &&
      _config.username.isNotEmpty &&
      _config.password.isNotEmpty;

  /// 按连接参数创建远端客户端
  RemoteStorage _createClient(CloudConnectionConfig config) {
    final remoteDir = SyncConfigStore.normalizeRemoteDir(config.remoteDir);
    return WebDavClient(
      // 统一补齐协议并去掉末尾斜杠，用户手工粘贴的地址也能正常使用
      serverUrl: SyncConfigStore.normalizeServerUrl(config.endpoint),
      username: config.account.trim(),
      password: config.secret,
      remoteDir: remoteDir,
    );
  }

  /// 创建或重建底层客户端与同步引擎
  ///
  /// 章节是否打包由平台决定：只有坚果云这类限制请求次数的平台才使用归档包，
  /// 其他平台逐章同步，每次只上传改动的章节
  void _rebuildClient() {
    final config = _config.connectionConfig;
    _storage?.dispose();
    _storage = _createClient(config);
    _storage?.onTransferProgress = _onTransferProgress;
    _engine = SyncEngine(
      storage: _storage!,
      stateStore: _stateStore,
      packChapters: config.packsChapters,
    );
  }

  /// 更新忙碌状态并通知界面
  void _setBusy(bool value) {
    if (_isBusy == value) return;
    _isBusy = value;
    _notify();
  }

  /// 更新「存在未同步改动」标记，仅在状态变化时通知界面
  void _setHasUnsyncedChanges(bool value) {
    if (_hasUnsyncedChanges == value) return;
    _hasUnsyncedChanges = value;
    _notify();
  }

  /// 更新「最近一次同步是否失败」标记，仅在状态变化时通知界面
  void _setSyncFailed(bool value) {
    if (_lastSyncFailed == value) return;
    _lastSyncFailed = value;
    _notify();
  }

  /// 将同步计划转换为便于用户理解的提示文本
  String _describePlan(SyncPlan plan) {
    if (!plan.hasChanges) {
      return '同步预演完成：本地与云端内容一致，无需处理';
    }

    final parts = <String>[];
    _addCountPart(parts, '上传', plan.uploadCount);
    _addCountPart(parts, '下载', plan.downloadCount);
    _addCountPart(parts, '清理伴生文件', plan.deleteCount);
    _addCountPart(parts, '保留双份', plan.conflictCount);
    return '同步预演：${parts.join('，')}（尚未实际传输）';
  }

  /// 把限流冷却的剩余时长格式化为界面可读的文案
  ///
  /// 不足一分钟按秒展示（阶梯起始档就是 30 秒），更长的按分钟向上取整，
  /// 避免出现「剩余 0 分钟」这种让人以为可以立刻重试的文案
  String _describeCooldown(Duration remaining) {
    if (remaining.inSeconds < 60) return '${remaining.inSeconds} 秒';
    return '${(remaining.inSeconds / 60).ceil()} 分钟';
  }

  /// 汇总结果是否体现出服务端限流
  ///
  /// 中途被限流中止时已完成的项目照常计入，剩余项目留待下次同步，
  /// 这种情况上层仍按成功处理，但调度器必须拉长下一次尝试的间隔
  bool _isThrottledSummary(SyncSummary summary) {
    if (summary.abortedCount > 0) return true;
    return summary.outcomes.any((outcome) => outcome.rateLimited);
  }

  /// 描述一次同步的执行结果
  String _describeSummary(SyncSummary summary) {
    // 风险预检未通过时说明暂停原因，并指出重新发起的位置
    if (summary.cancelled) {
      return '本次同步未执行：${summary.risk?.reason ?? '本次同步改动较大'}。'
          '可在云同步页面重新发起';
    }

    if (!summary.hasChanges) {
      // 没有内容变化时也把复用的快照数带出来，
      // 用户才能确认「没上传也没下载」是缓存生效，而不是同步根本没跑
      final reused = summary.metadataCacheHitCount;
      return reused > 0
          ? '同步完成：本地与云端内容一致（复用 $reused 份元数据快照）'
          : '同步完成：本地与云端内容一致';
    }

    final parts = <String>[];
    _addCountPart(parts, '远端元数据文件', summary.metadataRemoteFileCount);
    _addCountPart(parts, '缓存命中', summary.metadataCacheHitCount);
    _addCountPart(parts, '元数据更新', summary.metadataUpsertCount);
    _addCountPart(parts, '元数据删除', summary.metadataRemovalCount);
    _addCountPart(parts, '上传', summary.countOf(SyncAction.upload));
    _addCountPart(parts, '下载', summary.countOf(SyncAction.download));
    _addCountPart(parts, '清理伴生文件', summary.countOf(SyncAction.deleteRemote));
    _addCountPart(parts, '保留双份', summary.conflictCount);
    _addCountPart(parts, '清理书籍目录', summary.deletedBookDirCount);

    // 服务端限流导致中断时，说明剩余内容稍后可以继续同步
    if (summary.abortedCount > 0) {
      _addCountPart(parts, '已失败', summary.failedCount);
      final done = summary.doneCount > 0 ? '已同步 ${summary.doneCount} 个文件，' : '';
      return '同步中断：$done服务端请求频率已达上限，'
          '剩余 ${summary.abortedCount} 个稍后再试（${parts.isEmpty ? '无' : parts.join('，')}）';
    }

    _addCountPart(parts, '失败', summary.failedCount);
    final firstFailure = summary.failures.isEmpty
        ? null
        : summary.failures.first;
    final detail = firstFailure == null ? '' : '（例如：${firstFailure.message}）';
    return '同步完成：${parts.join('，')}$detail（${_describeIntegrity(summary)}）';
  }

  /// 描述同步后的完整性校验结果
  String _describeIntegrity(SyncSummary summary) {
    if (summary.integrityIssueCount == 0) return '完整性校验通过';
    final examples = summary.integrityMissingKeys.take(2).join('、');
    final detail = examples.isEmpty ? '' : '（例如：$examples）';
    return '完整性校验未通过，${summary.integrityIssueCount} 个上传文件未能在云端确认'
        '$detail，下次同步会自动重试';
  }

  /// 追加一项数量统计（数量为 0 时忽略）
  void _addCountPart(List<String> parts, String label, int count) {
    if (count > 0) parts.add('$label $count 个');
  }

  /// 校验连接参数
  ///
  /// 参数合法时返回 null，否则返回对应的错误提示
  String? _validateConnection(CloudConnectionConfig config) {
    if (config.endpoint.trim().isEmpty) return '请填写服务器地址';
    if (!WebDavClient.isValidServerUrl(
      SyncConfigStore.normalizeServerUrl(config.endpoint),
    )) {
      return '服务器地址无效，请填写以 https:// 开头的完整地址（坚果云为 https://dav.jianguoyun.com/dav/）';
    }
    if (config.account.trim().isEmpty) return '请填写账号';
    if (config.secret.isEmpty) return '请填写密码';
    return null;
  }
}
