import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:yunmeng/core/services/app_paths.dart';
import 'package:yunmeng/core/services/cloud_sync/remote_storage.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_models.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_request_counter.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_traffic_counter.dart';

/// 云同步配置存储
///
/// 负责云同步配置在本机上的持久化，配置分为两部分存放：
/// - 非敏感配置（平台类型、服务器地址、账号、远端目录、同步开关等）
///   写入 {应用根目录}/sync/config.json
/// - 密钥（WebDAV 密码）写入系统安全存储，避免以明文形式落盘
///
/// 该配置属于设备私有数据，不参与云端同步
class SyncConfigStore {
  // ================= 单例模式 =================

  static final SyncConfigStore instance = SyncConfigStore._internal();
  SyncConfigStore._internal();

  // ================= 常量定义 =================

  /// 配置文件名
  static const String _configFileName = 'config.json';

  /// WebDAV 密码在系统安全存储中的键名
  static const String _passwordKey = 'cloud_sync_password';

  /// 默认远端目录名
  static const String defaultRemoteDir = 'Yunmeng';

  /// 默认自动同步间隔（分钟）
  ///
  /// 取 15 分钟：单次写作会话通常连续停留编辑器 10~40 分钟，30 分钟档
  /// 往往整场一次都不触发，用户体感是「自动同步没开」；单次同步是增量
  /// 比对，开销与文件变化量相关而非与时间相关，15 分钟不会显著加压，
  /// 且撞限流后还有冷却阶梯兜底。
  static const int defaultSyncIntervalMinutes = 15;

  /// 打开书籍前预同步的最小时间差（分钟）
  ///
  /// 与自动同步间隔解耦：自动间隔由用户按书库规模和流量习惯设定，可能被
  /// 调到 60 分钟；若开书前同步也复用该间隔，跨设备写作时会长时间拉不到
  /// 远端新内容，读到旧版本再编辑，冲突副本会明显变多。因此单独用一个短
  /// 阈值，只在「刚同步过」时才跳过。
  ///
  /// 取 5 分钟而非更短的 2 分钟：坚果云对每 30 分钟的 WebDAV 请求次数有
  /// 硬上限（免费账号约 600 次），而一次同步会递归列出云端目录、请求数随
  /// 书库规模增长。书架与编辑器之间来回切换时，2 分钟阈值可能触发十余次
  /// 同步，容易把窗口配额吃掉；5 分钟能把开书带来的额外同步压到个位数，
  /// 一致性损失也可忽略。
  static const int bookOpenSyncMinAgeMinutes = 5;

  // ================= 状态属性 =================

  /// 存储平台
  RemoteStorageKind storageKind = RemoteStorageKind.webDav;

  /// 服务器地址（WebDAV）
  String serverUrl = '';

  /// 登录账号（WebDAV）
  String username = '';

  /// 云端同步数据存放目录
  String remoteDir = defaultRemoteDir;

  /// 是否已建立连接
  bool isConnected = false;

  /// 上次同步完成时间
  DateTime? lastSyncTime;

  /// 上次同步的结果报告
  ///
  /// 只保留聚合数字与少量失败明细，随配置一起落盘：同步失败的状态与原因
  /// 需要在应用重启后仍然可见，否则用户回来只看到一个时间点，
  /// 无法判断上次到底是同步成功还是中断了
  SyncReport? lastSyncReport;

  /// 最近几次同步的结果报告（最新在前）
  ///
  /// 单份 [lastSyncReport] 只能说明「上一次」，用户想判断「是不是一直在失败」
  /// 时缺一条时间轴；这里保留最近几次的聚合结果，够看出趋势又不会让配置
  /// 文件随同步次数无限膨胀
  final List<SyncReport> syncHistory = [];

  /// 同步历史最多保留的条数
  static const int maxSyncHistory = 5;

  /// 自动同步间隔（分钟），固定为默认值，不再由用户选择
  int syncIntervalMinutes = defaultSyncIntervalMinutes;

  /// 是否启用实时同步
  ///
  /// 实时同步已下线：本地保存不再驱动同步，只按周期定时器执行。
  /// 为兼容既有调用方保留该判定，恒为 false
  bool get isRealtimeSync => false;

  /// WebDAV 登录密码（仅保存在内存与系统安全存储中）
  String _password = '';
  String get password => _password;

  /// 系统安全存储实例
  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage();

  /// 配置文件完整路径
  String? _configFilePath;

  /// 是否已初始化
  bool _isInitialized = false;
  bool get isInitialized => _isInitialized;

  // ================= 初始化方法 =================

  /// 初始化配置存储
  ///
  /// 从本机读取已保存的云同步配置，应在应用启动时调用
  Future<void> initialize() async {
    if (_isInitialized) {
      debugPrint('SyncConfigStore 已经初始化，跳过重复初始化');
      return;
    }

    // 确保 AppPaths 已初始化
    if (!AppPaths.instance.isInitialized) {
      await AppPaths.instance.initialize();
    }

    // 构建配置文件路径
    final syncPath = await AppPaths.instance.getSyncPath();
    _configFilePath = '$syncPath${Platform.pathSeparator}$_configFileName';

    await _load();
    _isInitialized = true;
    debugPrint('SyncConfigStore 初始化完成');
  }

  // ================= 读取方法 =================

  /// 从本机加载配置
  Future<void> _load() async {
    // 读取非敏感配置
    if (_configFilePath != null) {
      final configFile = File(_configFilePath!);
      if (await configFile.exists()) {
        try {
          final jsonMap =
              json.decode(await configFile.readAsString())
                  as Map<String, dynamic>;
          storageKind = RemoteStorageKind.fromId(
            _readConfigString(jsonMap, 'storageKind'),
          );
          serverUrl = _readConfigString(jsonMap, 'serverUrl') ?? '';
          username = _readConfigString(jsonMap, 'username') ?? '';
          remoteDir = _readConfigString(jsonMap, 'remoteDir') ?? defaultRemoteDir;
          isConnected = _readConfigBool(jsonMap, 'isConnected') ?? false;
          final String? rawLastSyncTime =
              _readConfigString(jsonMap, 'lastSyncTime');
          lastSyncTime = rawLastSyncTime == null
              ? null
              : DateTime.tryParse(rawLastSyncTime);
          final rawLastSyncReport = jsonMap['lastSyncReport'];
          lastSyncReport = rawLastSyncReport is Map
              ? SyncReport.fromJson(
                  Map<String, dynamic>.from(rawLastSyncReport),
                )
              : null;
          // 历史报告里同样可能带脏字段，逐条按 SyncReport 的宽容解析还原，
          // 读坏一条就少一条，不影响其余配置
          final Object? rawSyncHistory = jsonMap['syncHistory'];
          syncHistory.clear();
          if (rawSyncHistory is List) {
            for (final raw in rawSyncHistory) {
              if (raw is Map && syncHistory.length < maxSyncHistory) {
                syncHistory.add(
                  SyncReport.fromJson(Map<String, dynamic>.from(raw)),
                );
              }
            }
          }
          // 请求计数与月份一起还原：存下的月份不是本月时，计数器会自行按零处理
          SyncRequestCounter.instance.restore(
            month: _readConfigString(jsonMap, 'requestCountMonth') ?? '',
            count: _readConfigInt(jsonMap, 'requestCount') ?? 0,
          );
          // 流量同理：月份对不上就按本月零用量起算，额度在 1 号已经恢复
          SyncTrafficCounter.instance.restore(
            month: _readConfigString(jsonMap, 'trafficMonth') ?? '',
            uploadBytes: _readConfigInt(jsonMap, 'trafficUpload') ?? 0,
            downloadBytes: _readConfigInt(jsonMap, 'trafficDownload') ?? 0,
          );
          // 间隔不再提供档位选择，历史配置里的 10/30/60 与表示实时同步的 0
          // 一律按固定间隔执行，避免脏数据让同步退化为高频请求
          syncIntervalMinutes = defaultSyncIntervalMinutes;
        } catch (e) {
          debugPrint('读取云同步配置失败: $e');
        }
      }
    }

    // 只有在确实保存过连接配置时才访问系统密钥环。
    //
    // 安卓端密钥由系统 Keystore 托管，读取不会弹系统认证对话框；
    // 这里仍保留判断，避免没用过云同步的用户被无谓触发密钥访问。
    if (serverUrl.isEmpty) {
      return;
    }

    // 读取密钥
    try {
      _password = await _secureStorage.read(key: _passwordKey) ?? '';
    } catch (e) {
      debugPrint('读取云同步密码失败: $e');
    }
  }

  // ================= 报告记录 =================

  /// 记录一次同步结果
  ///
  /// 同时更新「上次同步」与历史列表。历史里保留的是每次同步结束时的原始结果：
  /// 用户事后逐条勾销明细只改动 [lastSyncReport]，不回写历史，
  /// 否则回头翻记录时会看到「每次都成功」，那反而掩盖了当时的失败
  void recordSyncReport(SyncReport report) {
    final previous = lastSyncReport;
    // 上一轮没收尾的冲突副本要接着记进本轮结果：报告是整份覆盖写的，
    // 直接换掉的话，那些还躺在磁盘上的副本就从设置页消失了，
    // 用户只剩自己去文件管理器翻找这一条路。
    // 接手前先按磁盘实存情况收敛：副本被删掉或已替换回正式文件后，
    // 路径若继续接力下去，份数会一轮轮只增不减
    lastSyncReport = previous == null
        ? report
        : report.withCarriedConflicts(previous.withExistingConflictCopies());
    // 历史仍存本轮同步的原始结果：那一栏要回答的是「当时发生了什么」，
    // 把上一轮遗留的副本算进来会把当时的数字与结论都搅浑
    syncHistory.insert(0, report);
    if (syncHistory.length > maxSyncHistory) {
      syncHistory.removeRange(maxSyncHistory, syncHistory.length);
    }
  }

  // ================= 保存方法 =================

  /// 保存非敏感配置
  ///
  /// 返回是否保存成功
  Future<bool> saveConfig() async {
    if (_configFilePath == null) {
      debugPrint('云同步配置路径为空，无法保存');
      return false;
    }

    try {
      final jsonMap = <String, dynamic>{
        'storageKind': storageKind.id,
        'serverUrl': serverUrl,
        'username': username,
        'remoteDir': remoteDir,
        'isConnected': isConnected,
        'lastSyncTime': lastSyncTime?.toIso8601String(),
        'lastSyncReport': lastSyncReport?.toJson(),
        'syncHistory': [for (final report in syncHistory) report.toJson()],
        // 请求计数随配置一起落盘：计数在内存里累加，只有保存配置时才写盘，
        // 避免每次请求都产生一次文件写入
        'requestCountMonth': SyncRequestCounter.instance.month,
        'requestCount': SyncRequestCounter.instance.rawCount,
        // 流量同样只在保存配置时落盘：一次同步结束写一次就够了，
        // 逐字节写盘的开销比统计本身大得多
        'trafficMonth': SyncTrafficCounter.instance.month,
        'trafficUpload': SyncTrafficCounter.instance.rawUploadBytes,
        'trafficDownload': SyncTrafficCounter.instance.rawDownloadBytes,
        'syncIntervalMinutes': defaultSyncIntervalMinutes,
      };
      final content = const JsonEncoder.withIndent('  ').convert(jsonMap);
      final String configPath = _configFilePath!;
      await File(configPath).parent.create(recursive: true);
      final File configTempFile = File('$configPath$kSyncTempSuffix');
      await configTempFile.writeAsString(content, flush: true);
      await configTempFile.rename(configPath);
      return true;
    } catch (e) {
      debugPrint('保存云同步配置失败: $e');
      return false;
    }
  }

  /// 保存密码到系统安全存储
  ///
  /// 返回是否保存成功
  Future<bool> savePassword(String value) async {
    _password = value;
    try {
      await _secureStorage.write(key: _passwordKey, value: value);
      return true;
    } catch (e) {
      debugPrint('保存云同步密码失败: $e');
      return false;
    }
  }

  // ================= 工具方法 =================

  /// 由当前保存的配置构造连接参数
  CloudConnectionConfig get connectionConfig => CloudConnectionConfig(
    kind: storageKind,
    endpoint: serverUrl,
    account: username,
    secret: password,
    remoteDir: remoteDir,
  );

  /// 规范化远端目录
  ///
  /// 去除首尾多余的斜杠与重复分隔符，丢弃 `.`、`..` 这类会逃出同步根目录的层级，
  /// 为空时使用默认目录
  static String normalizeRemoteDir(String dir) {
    final segments = <String>[];
    for (final segment in dir.trim().split('/')) {
      final value = segment.trim();
      // 空段来自重复的斜杠，`.` 与 `..` 会跳出同步根目录，一律忽略
      if (value.isEmpty || value == '.' || value == '..') continue;
      segments.add(value);
    }
    return segments.isEmpty ? defaultRemoteDir : segments.join('/');
  }

  /// 规范化服务器地址
  ///
  /// 用户经常直接粘贴域名或带尾部斜杠的地址，这里补齐 https:// 并去掉末尾斜杠，
  /// 避免地址校验通过、拼接出来的请求路径却多出斜杠；
  /// 坚果云的 WebDAV 入口固定为 dav.jianguoyun.com/dav，只填了主域名或漏了
  /// /dav 时一并纠正，否则后续所有请求都会落到 404
  static String normalizeServerUrl(String url) {
    var value = url.trim();
    if (value.isEmpty) return value;
    if (!value.contains('://')) value = 'https://$value';

    final uri = Uri.tryParse(value);
    if (uri == null || uri.host.isEmpty) return value;

    var host = uri.host;
    if (host.toLowerCase() == kJianguoyunHost) host = 'dav.$kJianguoyunHost';

    var path = uri.path;
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    if (isJianguoyunHost(host) && path.isEmpty) path = '/dav';

    return uri.replace(host: host, path: path).toString();
  }
}


// ================= 配置字段读取辅助 =================
//
// 配置 JSON 可能被外部改写（手工编辑、同步冲突副本、旧版本不兼容字段），
// 单个字段类型异常时若直接使用 `as String?` 会抛 TypeError，
// 导致外层 catch 丢弃整份配置——用户的服务器地址、账号等连接信息会整体"消失"。
// 这里逐字段做类型校验，脏字段只回落默认值，其余字段照常生效。

String? _readConfigString(Map<String, dynamic> map, String key) {
  final Object? value = map[key];
  return value is String ? value : null;
}

bool? _readConfigBool(Map<String, dynamic> map, String key) {
  final Object? value = map[key];
  return value is bool ? value : null;
}

int? _readConfigInt(Map<String, dynamic> map, String key) {
  final Object? value = map[key];
  // JSON 里的数字可能被写成 double（如 12.0），整型字段按截断处理
  if (value is int) return value;
  if (value is double) return value.toInt();
  return null;
}

