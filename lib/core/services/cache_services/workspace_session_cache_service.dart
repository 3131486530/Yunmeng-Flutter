import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yunmeng/core/models/cache_models/workspace_session_cache.dart';
import 'package:yunmeng/core/services/cache_services/cache_service.dart';

/// 工作台会话缓存服务
///
/// 专门管理工作台的标签页会话数据，使用独立的缓存文件（workspace_session.cache）
///
/// 缓存内容包括：
/// - 每本书最后一次退出工作台时打开的标签页列表
/// - 退出时选中的标签页索引
///
/// 使用方式：
/// ```dart
/// // 初始化（在 main.dart 中）
/// await WorkspaceSessionCacheService.instance.initialize();
///
/// // 保存会话
/// await WorkspaceSessionCacheService.instance.saveSession(
///   bookUuid: 'book-uuid',
///   tabs: entries,
///   currentIndex: 2,
/// );
///
/// // 获取会话
/// final session = WorkspaceSessionCacheService.instance.getSession('book-uuid');
/// ```
class WorkspaceSessionCacheService extends CacheService<WorkspaceSessionCacheData> {
  // ================= 单例模式 =================

  static final WorkspaceSessionCacheService instance = WorkspaceSessionCacheService._internal();

  /// 私有构造函数
  WorkspaceSessionCacheService._internal() : super('workspace_session');

  // ================= 云同步常量 =================

  /// 同步实体的稳定标识
  static const String syncEntityId = 'workspaceSession';

  /// SharedPreferences 中记录同步时间戳的键
  static const String _syncStampKey = 'sync_stamp_workspace_session';

  /// 最早时间戳
  static const String _epochStamp = '1970-01-01T00:00:00.000Z';

  /// 最近一次修改时间（UTC，ISO8601）
  String? _syncStamp;

  // ================= 状态属性 =================

  /// 当前缓存的会话数据（内存中的副本）
  WorkspaceSessionCacheData _data = const WorkspaceSessionCacheData();

  /// 获取当前会话数据（只读访问）
  ///
  /// 注意：此方法返回的是内存中的数据，不会触发文件读取
  WorkspaceSessionCacheData get data => _data;

  // ================= 初始化方法 =================

  /// 初始化工作台会话缓存服务
  ///
  /// 该方法会：
  /// 1. 调用基类的 initialize() 创建缓存目录和文件路径
  /// 2. 尝试从 workspace_session.cache 文件加载已有的缓存数据
  /// 3. 如果文件不存在或读取失败，则使用空数据
  @override
  Future<void> initialize() async {
    try {
      // 先初始化基类（创建缓存目录等）
      await super.initialize();

      // 尝试从文件加载数据
      final loadedData = await load();

      if (loadedData != null) {
        _data = loadedData;
        debugPrint('WorkspaceSessionCacheService: 已从缓存文件加载数据');
      } else {
        debugPrint('WorkspaceSessionCacheService: 使用空数据（缓存文件不存在或为空）');
      }

      // 读取同步时间戳，用于与其它设备比较新旧
      try {
        final prefs = await SharedPreferences.getInstance();
        _syncStamp = prefs.getString(_syncStampKey);
      } catch (e) {
        debugPrint('WorkspaceSessionCacheService 读取同步时间戳失败: $e');
      }
    } catch (e, stackTrace) {
      debugPrint('WorkspaceSessionCacheService 初始化失败: $e');
      debugPrint('堆栈跟踪: $stackTrace');
      // 初始化失败时使用空数据，确保应用能正常运行
      _data = const WorkspaceSessionCacheData();
    }
  }

  // ================= 反序列化实现 =================

  @override
  WorkspaceSessionCacheData fromJson(Map<String, dynamic> json) {
    return WorkspaceSessionCacheData.fromJson(json);
  }

  // ================= 会话管理方法 =================

  /// 获取指定书籍的标签页会话
  ///
  /// [bookUuid] 书籍 UUID
  /// 返回会话，如果不存在则返回 null
  BookTabSession? getSession(String bookUuid) {
    return _data.getSession(bookUuid);
  }

  /// 保存指定书籍的标签页会话
  ///
  /// [bookUuid] 书籍 UUID
  /// [tabs] 打开的标签页列表
  /// [currentIndex] 当前选中的标签页索引
  Future<bool> saveSession({
    required String bookUuid,
    required List<TabSessionEntry> tabs,
    required int currentIndex,
  }) async {
    _data = _data.withSession(
      bookUuid,
      BookTabSession(tabs: tabs, currentIndex: currentIndex),
    );
    return await save(_data);
  }

  /// 移除指定书籍的会话缓存
  ///
  /// [bookUuid] 书籍 UUID
  Future<bool> removeBook(String bookUuid) async {
    _data = _data.withoutBook(bookUuid);
    return await save(_data);
  }

  /// 清空所有会话缓存
  Future<bool> clearAll() async {
    _data = _data.clear();
    return await save(_data);
  }

  // ================= 云同步支持 =================

  /// 保存会话时同步刷新修改时间，使其它设备能判定这是较新的操作记忆
  @override
  Future<bool> save(WorkspaceSessionCacheData data) async {
    final saved = await super.save(data);
    if (saved) {
      await _writeSyncStamp(DateTime.now().toUtc().toIso8601String());
    }
    return saved;
  }

  /// 写入同步时间戳
  Future<void> _writeSyncStamp(String stamp) async {
    _syncStamp = stamp;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_syncStampKey, stamp);
    } catch (e) {
      debugPrint('WorkspaceSessionCacheService 写入同步时间戳失败: $e');
    }
  }

  /// 构建参与云同步的会话实体
  ///
  /// 记录每本书上次打开的标签页与选中位置，换设备打开同一本书时
  /// 能直接回到上次的编辑现场
  Map<String, dynamic> buildSyncEntity() {
    return {
      'uuid': syncEntityId,
      'updatedAt': _syncStamp ?? _epochStamp,
      'payload': _data.toJson(),
    };
  }

  /// 应用云端同步下来的会话
  Future<void> applySyncedData(Map<String, dynamic> entity) async {
    final payload = entity['payload'];
    if (payload is! Map) return;

    final WorkspaceSessionCacheData remote;
    try {
      remote = WorkspaceSessionCacheData.fromJson(
        Map<String, dynamic>.from(payload),
      );
    } catch (e) {
      debugPrint('WorkspaceSessionCacheService 解析云端会话失败: $e');
      return;
    }

    final stamp = entity['updatedAt'] as String? ?? _epochStamp;
    _data = remote;
    // 直接调用基类保存，避免把远端时间戳覆盖为当前时间
    await super.save(remote);
    await _writeSyncStamp(stamp);

    debugPrint('WorkspaceSessionCacheService 已应用云端会话');
  }
}