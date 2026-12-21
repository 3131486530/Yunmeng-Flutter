import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/services/app_info_service.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/services/update_service.dart';

/// 启动检查的延迟时长
///
/// 首帧后先让书架稳定下来再查更新，避开冷启动的首次操作窗口。
const Duration _startupCheckDelay = Duration(seconds: 5);

/// 更新状态快照
///
/// 不可变值对象：每次变化都产生新实例，Riverpod 依赖 == 判断是否通知，
/// 避免可变对象被原地修改导致的「值没变」误判。
@immutable
class UpdateState {
  const UpdateState({this.hasUpdate = false, this.latestVersion});

  /// 是否存在比本机更新的版本
  final bool hasUpdate;

  /// 最新版本号，未检查出更新时为 null
  final String? latestVersion;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is UpdateState &&
          other.hasUpdate == hasUpdate &&
          other.latestVersion == latestVersion;

  @override
  int get hashCode => Object.hash(hasUpdate, latestVersion);
}

/// 应用更新状态容器
final updateProvider = NotifierProvider<UpdateController, UpdateState>(
  UpdateController.new,
);

/// 应用更新状态管理
///
/// 应用启动后按设置静默检查一次更新，并把检查结果保存在内存中，
/// 供侧边栏、底部导航与关于页共享展示「有更新」提示。
class UpdateController extends Notifier<UpdateState> {
  @override
  UpdateState build() => const UpdateState();

  /// 启动检查
  ///
  /// 仅在设置为「自动检查」时执行；设置为「手动」时不发起检查，
  /// 也不显示红点，避免打扰用户
  Future<void> checkOnStartup() async {
    if (!SettingsService.instance.autoCheckUpdate) return;

    // 更新检查要发网络请求，没必要挤在冷启动的前几秒：
    // 先等首帧与首次操作窗口过去，再静默查一次，用户完全无感
    try {
      await SchedulerBinding.instance.endOfFrame;
      await Future<void>.delayed(_startupCheckDelay);
    } catch (e) {
      debugPrint('更新检查启动等待失败: $e');
    }
    if (!SettingsService.instance.autoCheckUpdate) return;
    await _refresh();
  }

  /// 按最新的自动检查设置刷新状态
  ///
  /// 开启时立即检查一次；关闭时清除已检查出的更新状态与红点提示
  Future<void> applyAutoCheckSetting(bool autoCheck) async {
    if (autoCheck) {
      await _refresh();
      return;
    }
    _set(hasUpdate: false, latestVersion: null);
  }

  /// 向更新源查询最新版本并记录结果
  ///
  /// 静默执行：检查失败（如未联网）时保持当前状态，不打扰用户，
  /// 需要查看更新详情时用户可自行在关于页手动检查
  Future<void> _refresh() async {
    try {
      final result = await UpdateService.checkForUpdate(
        AppInfoService.instance.version,
      );
      _set(
        hasUpdate: result.hasUpdate,
        latestVersion: result.hasUpdate ? result.latestVersion : null,
      );
    } catch (error) {
      // 检查失败不影响使用，保持当前状态。
      // 这里不能只捕获 UpdateException：发布接口返回的字段类型与预期不符时
      // （assets 不是列表、版本号段超长等），转换过程抛的是 TypeError /
      // FormatException，漏出去会变成未处理的异步异常，启动阶段的静默检查
      // 反而会在控制台刷错误栈
      debugPrint('检查更新失败: $error');
    }
  }

  /// 更新状态，仅在内容发生变化时替换实例
  void _set({required bool hasUpdate, required String? latestVersion}) {
    final UpdateState next = UpdateState(
      hasUpdate: hasUpdate,
      latestVersion: latestVersion,
    );
    if (state == next) return;
    state = next;
  }
}
