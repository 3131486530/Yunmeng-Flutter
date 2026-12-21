
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart';
import 'package:yunmeng/app.dart';
import 'package:yunmeng/core/data/drift_store.dart';
import 'package:yunmeng/core/services/app_info_service.dart';
import 'package:yunmeng/core/services/backup_service.dart';
import 'package:yunmeng/core/services/database_service.dart';
import 'package:yunmeng/core/startup/deferred_bootstrap.dart';
import 'package:yunmeng/core/services/cloud_sync/cloud_sync_service.dart';
import 'package:yunmeng/core/services/font_service.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_cover_cache.dart';
import 'package:yunmeng/core/utils/highlight_range_worker.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/services/cache_services/misc_cache_service.dart';
import 'package:yunmeng/core/services/cache_services/window_cache_service.dart';
import 'package:yunmeng/core/router/router.dart';
import 'package:yunmeng/pages/home/cloud_sync/widgets/sync_conflict_dialog.dart';
import 'package:yunmeng/pages/home/cloud_sync/widgets/sync_risk_dialog.dart';
import 'package:yunmeng/shared/widgets/qw_snackbar.dart';

/// 首帧之后初始化的服务完成信号
///
/// 云同步要在启动同步开始前完成初始化，自动打开上次作品也要等它，
/// 否则启动同步信号尚未建立，等待会直接穿透。
Future<void>? _postFrameServicesReady;

/// 首帧后服务的启动延迟
///
/// 冷启动时用户的第一批点击集中落在书架出现后的两三秒内，
/// 云同步初始化与包信息读取要读配置、读状态、走平台通道，
/// 紧贴首帧执行就会与这批点击抢主 isolate。留出这一段空档，
/// 让首屏先稳稳拿到输入响应，再开始起非首屏必需的服务。
const Duration _postFrameServicesDelay = Duration(milliseconds: 1500);

/// 过期备份清理的启动延迟
///
/// 清理要遍历备份目录，属于成片的 IO，放到首次操作窗口之外再跑，
/// 用户不主动进设置页时几乎无感。
const Duration _backupCleanupDelay = Duration(seconds: 10);

void main(List<String> args) async {
  // 必须确保 Flutter 绑定初始化完成，在 main() 函数中，如果需要在 runApp() 之前调用任何异步方法或原生插件，就必须先调用ensureInitialized()这个方法
  WidgetsFlutterBinding.ensureInitialized();

  // 移动端开启边到边显示：应用界面延伸到状态栏与系统导航栏后方，
  // 由各页面通过安全区避开系统栏，保证系统栏与界面颜色统一
  {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  // 初始化设置服务（必须在其他服务初始化之前）
  // 这会创建配置目录并加载用户设置
  await SettingsService.instance.initialize();

  // 启动即注册当前界面字体：字体服务本身排在延迟队列里，
  // 若等它加载完再注册，冷启动后近十秒内界面会一直用默认字体渲染。
  // 这里只注册用户设定的那一个字体，成本很小，能保证首屏就用对字体。
  unawaited(FontService().ensureFontRegistered(SettingsService.instance.appFontFamily));

  // 初始化窗体缓存服务（用于独立管理窗体的临时性数据）
  // 包括：窗口大小、位置、最大化状态、侧边栏状态等
  await WindowCacheService.instance.initialize();

  // 初始化杂项缓存服务（用于存储分组展开状态、书架分组选择等零散数据）
  // 书架首屏要读分组选中与展开状态，必须留在首帧之前
  await MiscCacheService.instance.initialize();

  // 预打开数据库：把建表与 PRAGMA 放到首帧之前，避免首个页面读库时才阻塞
  _preopenDatabase();

  // 首帧之后才用到的服务（章节光标、大纲定位、自定义颜色、敏感词库、取名词典、
  // 工作台会话恢复、系统字体枚举）改为首帧之后分批初始化，不再卡在 runApp() 之前
  startDeferredBootstrap();

  // 应用根部包一层 ProviderScope：Riverpod 容器随应用生命周期创建。
  // 状态管理已全量迁移到 Riverpod，应用不再依赖 provider 包。
  runApp(const ProviderScope(child: MyWriterApp()));

  // 云同步与包信息都要走平台通道往返，统一放到首帧之后初始化。
  // 留在 runApp() 之前只会把首帧一路推迟：冷启动时先停一两秒空白启动页，
  // 这段时间点击没有任何界面可以响应。
  _postFrameServicesReady = _initializePostFrameServices();

  // 封面缓存预热要把上次留下的封面读回内存，读盘同样等首帧之后再跑，
  // 轻小说列表打开时首帧就能直接出图
  _warmUpCoverCache();

  // 高亮解析的后台 isolate 也提前起好：第一次写长章节时不用等 spawn，
  // 也不会因为来不及而先用主线程同步解析一遍
  unawaited(HighlightRangeExecutor.instance.warmUp());

  // 过期备份清理要遍历全部备份目录，同样等首帧之后再跑
  _scheduleBackupCleanup();

  // 启动时按设置自动打开上一次编辑的作品（不阻塞首帧渲染）
  _autoOpenLastEditedWorkOnStartup();

}

/// 预打开数据库并建表
///
/// 失败仅记录日志，绝不阻塞启动。
Future<void> _preopenDatabase() async {
  try {
    await DatabaseService.instance.openDrift();
  } catch (e) {
    debugPrint('数据库预打开失败（不影响启动）: $e');
  }
}

/// 首帧之后预热书籍化封面的磁盘缓存
///
/// 把上次启动留下的封面读回内存，翻过的书再打开是直接出图；预热失败只是少省
/// 一次读盘，不影响正常的下载与重试。
Future<void> _warmUpCoverCache() async {
  await _waitFirstFrame();
  await KakuyomuCoverCache.instance.warmUp();
}

/// 等首帧绘制完成
///
/// 窗口不可见等异常场景下 endOfFrame 可能迟迟不返回，这里只做一次性等待，
/// 调用方各自还有 try/catch 兜底，不会阻断后续流程。
Future<void> _waitFirstFrame() async {
  try {
    await SchedulerBinding.instance.endOfFrame;
  } catch (e) {
    debugPrint('等待首帧失败: $e');
  }
}

/// 首帧之后初始化依赖平台通道往返的服务
///
/// 云同步要读连接配置与同步状态，包信息要读平台包元数据，两者都要走平台通道。
/// 放在 runApp() 之前会把首帧一路推迟，冷启动时表现为先停一两秒空白启动页，
/// 而那段时间点击没有任何界面可以响应。
Future<void> _initializePostFrameServices() async {
  await _waitFirstFrame();
  await Future<void>.delayed(_postFrameServicesDelay);

  await Future.wait<void>(<Future<void>>[
    _initializeCloudSync(),
    _initializeAppInfo(),
  ]);
}

/// 初始化云同步服务并注入全局提示回调
///
/// 自动同步统一由主窗口负责；注入的回调挂在根导航器浮层上，
/// 因此同样要等首帧之后导航器已挂载才能用。
Future<void> _initializeCloudSync() async {
  try {
    await CloudSyncService.instance.initialize();
  } catch (e) {
    debugPrint('云同步初始化失败（不影响启动）: $e');
    return;
  }

  // 注入全局同步风险确认，使自动同步、启动同步等任意时机被风险预检拦截时
  // 都能立刻弹窗告知用户，而不再只依赖云同步页面的角标提示
  CloudSyncService.instance.setRiskConfirmHandler(
    (risk) => showSyncRiskDialog(appNavigatorKey, risk),
  );

  // 注入全局同步提示，使自动同步失败等情况能立即以浮动提示告知用户
  CloudSyncService.instance.setNoticeHandler(_showSyncNotice);

  // 注入全局冲突副本提示，使同步为本机版本另存出的冲突副本能立即弹窗告知用户
  // 当场处理掉的副本同样要从报告里去掉，否则设置页会一直留着
  // 这批已经确认过的文件
  CloudSyncService.instance.setConflictNoticeHandler(
    (conflicts) => showSyncConflictDialog(
      appNavigatorKey,
      conflicts,
      onHandled: (conflict) => CloudSyncService.instance
          .markConflictCopiesHandled([conflict.copyPath]),
    ),
  );
}

/// 读取应用包信息，缓存版本号供关于页与更新检查使用
Future<void> _initializeAppInfo() async {
  try {
    await AppInfoService.instance.initialize();
  } catch (e) {
    debugPrint('应用包信息读取失败（不影响启动）: $e');
  }
}

/// 首帧之后延迟清理过期备份
///
/// 清理要逐层遍历备份目录并比对时间戳，备份文件多时是成片的 IO，
/// 放到首帧之后再等两秒，避开书架首屏渲染与用户首次操作。
Future<void> _scheduleBackupCleanup() async {
  await _waitFirstFrame();
  await Future<void>.delayed(_backupCleanupDelay);

  try {
    await BackupService.instance.cleanupExpiredBackups();
  } catch (e) {
    debugPrint('过期备份清理失败（不影响启动）: $e');
  }
}

/// 启动时按设置自动打开上一次编辑的作品
///
/// 在界面完成首帧渲染后触发：若开启了相关设置，先等待启动同步补齐本地文件，
/// 再查询最近编辑的作品并跳转到其工作台。
Future<void> _autoOpenLastEditedWorkOnStartup() async {
  if (!SettingsService.instance.autoOpenLastWorkOnStartup) return;

  // 等待首帧渲染完成，确保路由器已挂载
  await WidgetsBinding.instance.endOfFrame;

  // 等待延迟启动的服务就绪，避免直接跳进工作台时编辑器先按空数据渲染一次
  await deferredBootstrapReady;

  // 等云同步在首帧之后完成初始化，再等启动同步结束，
  // 避免在作品文件尚未补齐时打开
  final postFrameReady = _postFrameServicesReady;
  if (postFrameReady != null) await postFrameReady;
  await CloudSyncService.instance.awaitStartupSync();

  // 查询最近编辑的作品（updatedAt 最大者）
  final books = await DriftStore.instance.allBooks();
  if (books.isEmpty) return;

  final recentBook = books.reduce(
    (a, b) => a.updatedAt.isAfter(b.updatedAt) ? a : b,
  );

  // 跳转到该作品的工作台
  appRouter.go('/workspace/${recentBook.uuid}');
}

/// 在根导航器的浮层上显示同步提示
///
/// 提示由服务层在任意时机发起，没有页面上下文，因此直接使用根导航器的 Overlay
void _showSyncNotice(String message) {
  final overlay = appNavigatorKey.currentState?.overlay;
  if (overlay == null) return;
  SnackBarService.showOnOverlay(overlay, message);
}
