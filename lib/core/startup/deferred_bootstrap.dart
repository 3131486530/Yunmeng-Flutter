import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:yunmeng/core/services/cache_services/chapter_cursor_cache_service.dart';
import 'package:yunmeng/core/services/cache_services/custom_color_cache_service.dart';
import 'package:yunmeng/core/services/cache_services/name_gen_cache_service.dart';
import 'package:yunmeng/core/services/cache_services/outline_last_edit_cache_service.dart';
import 'package:yunmeng/core/services/cache_services/workspace_session_cache_service.dart';
import 'package:yunmeng/core/services/font_service.dart';
import 'package:yunmeng/core/services/settings_service.dart';

/// 首帧之后才需要的服务初始化
///
/// 章节光标位置、大纲上次编辑节点、自定义颜色、敏感词词库、随机取名词典、
/// 工作台会话恢复、系统字体枚举，这些只在进入工作台或设置页后才用到。
/// 若都放在 runApp() 之前串行 await，冷启动时首帧会被一路推迟，
/// 表现出来就是打开应用先停在一屏空白启动页上。
///
/// 这些服务本身还分轻重：系统字体枚举要遍历系统字体目录并逐个解析文件头，
/// 随机取名词典与敏感词词库要读 JSON 再解析，都是 CPU/IO 密集任务。
/// 一旦紧贴首帧执行，书架虽然已经画出来，主 isolate 却被连续占住，
/// 用户看到的就是「书架能看见、点哪儿都没反应」。因此这里按轻重分两批：
/// 轻量服务在首帧之后立即初始化，重量服务再延后一批启动。

/// 重量服务批次延迟启动时长
///
/// 词库词典要读 JSON 再解析，系统字体要逐个读文件头，这些同步解析段
/// 一旦落在书架刚画出来的那两三秒里，正好和用户的第一批点击抢主 isolate。
/// 这里把整批推到首次操作窗口之后：用户正常点开书或进设置时，
/// 由 [startHeavyServices] 提前拉起，不必等这段延迟。
const Duration _heavyServicesDelay = Duration(milliseconds: 3500);

/// 等待首帧的上限
///
/// 正常情况下首帧很快完成；窗口不可见等异常场景下不能无限等下去，
/// 超过上限就直接开始初始化。
const Duration _firstFrameTimeout = Duration(milliseconds: 400);

/// 延迟启动的总体完成信号
final Completer<void> _deferredBootstrapCompleter = Completer<void>();

/// 是否已经启动过，保证初始化只跑一次
bool _deferredBootstrapStarted = false;

/// 提前拉起重量服务的请求信号
final Completer<void> _heavyServicesRequest = Completer<void>();

/// 请求立即初始化重量服务
///
/// 用户点开作品或设置页时这些数据马上就要用，不必再等
/// [_heavyServicesDelay] 那段延迟；一直停留在书架时才会等到延迟到点。
void startHeavyServices() {
  if (!_heavyServicesRequest.isCompleted) {
    _heavyServicesRequest.complete();
  }
}

/// 等待延迟启动的服务全部就绪
///
/// 进入工作台前必须 await 本方法：编辑器依赖的章节光标位置、大纲定位节点、
/// 自定义颜色、敏感词词库、系统字体都由这些服务提供，提前进入会先按空数据渲染一次。
///
/// 等待即代表调用方马上要用工作台数据（打开作品、自动打开上次作品、
/// 冒烟测试），因此顺带请求立即拉起重量服务，避免干等延迟。
Future<void> get deferredBootstrapReady {
  startHeavyServices();
  return _deferredBootstrapCompleter.future;
}

/// 启动延迟服务初始化（幂等，重复调用复用同一份完成信号）
/// 敏感词词库初始化入口
///
/// 词库状态由 Riverpod 控制器持有，启动流程拿不到 Provider，
/// 由根组件在首帧挂载时把初始化方法注入进来。
Future<void> Function()? _sensitiveWordInitialize;

/// 注入敏感词词库初始化方法（根组件 initState 调用）
void bindSensitiveWordInitializer(Future<void> Function() initializer) {
  _sensitiveWordInitialize = initializer;
}

void startDeferredBootstrap() {
  if (_deferredBootstrapStarted) return;
  _deferredBootstrapStarted = true;
  unawaited(_bootstrapDeferredServices());
}

/// 分两批初始化首帧不必需的服务
///
/// 单个服务失败只记日志，不阻断其余服务，也不阻断后续启动流程。
Future<void> _bootstrapDeferredServices() async {
  try {
    await _waitFirstFrame();

    // 第一批：轻量服务，读写体积小，进入工作台时必用
    await _initializeSerially(<Future<void> Function()>[
      ChapterCursorCacheService.instance.initialize,
      OutlineLastEditCacheService.instance.initialize,
      CustomColorCacheService.instance.initialize,
      WorkspaceSessionCacheService.instance.initialize,
    ]);

    // 等满延迟，或被工作台提前请求唤醒，两者先到先跑
    await Future.any<void>(<Future<void>>[
      Future<void>.delayed(_heavyServicesDelay),
      _heavyServicesRequest.future,
    ]);

    // 第二批：重量服务，需要解析词库词典与枚举系统字体
    await _initializeSerially(<Future<void> Function()>[
      () => _sensitiveWordInitialize?.call() ?? Future<void>.value(),
      NameGenCacheService.instance.initialize,
      () => FontService().initialize(),
    ]);

    // 字体列表加载完成后再校验，避免与本机字体枚举相互竞争
    try {
      await SettingsService.instance.validateFontAvailability();
    } catch (e) {
      debugPrint('字体可用性校验失败: $e');
    }
  } catch (e) {
    debugPrint('延迟启动服务初始化失败: $e');
  } finally {
    if (!_deferredBootstrapCompleter.isCompleted) {
      _deferredBootstrapCompleter.complete();
    }
  }
}

/// 等首帧绘制完成，避免初始化和书架首屏抢主线程
Future<void> _waitFirstFrame() async {
  try {
    await Future.any<void>(<Future<void>>[
      SchedulerBinding.instance.endOfFrame,
      Future<void>.delayed(_firstFrameTimeout),
    ]);
  } catch (e) {
    debugPrint('等待首帧失败: $e');
  }
}

/// 逐个初始化，并在每项之后让出一次事件循环
///
/// 不用 Future.wait 一次压上全部任务，是为了避免多个服务的同步解析段连续占用
/// 主 isolate：每让出一次，积压的点击与绘制就有机会先执行。
Future<void> _initializeSerially(List<Future<void> Function()> tasks) async {
  for (final Future<void> Function() task in tasks) {
    try {
      await task();
    } catch (e) {
      debugPrint('延迟启动服务初始化失败: $e');
    }
    await Future<void>.delayed(Duration.zero);
  }
}
