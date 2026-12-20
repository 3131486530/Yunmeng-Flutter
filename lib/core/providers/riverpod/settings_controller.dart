import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/services/settings_service.dart';

/// 设置变更快照
///
/// 设置项本身仍由 [SettingsService] 持有并负责落盘，本状态只承担「变更新鲜度」：
/// 每次设置发生变更（保存成功、回滚、云端覆盖等）时 [revision] 递增，
/// 消费方 watch 它即可在设置变化后重建；具体取值仍直接读 [SettingsService.instance]，
/// 避免把上百处读取点全量搬迁到 Riverpod。
class SettingsState {
  const SettingsState({this.revision = 0});

  /// 变更代次，每次设置变化自增
  final int revision;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is SettingsState && other.revision == revision);

  @override
  int get hashCode => revision.hashCode;
}

/// 设置变更广播控制器
///
/// 服务层每次通知变更时递增 [SettingsState.revision]，
/// 从而把原先基于 ChangeNotifier 的广播转成 Riverpod 状态变化。
class SettingsController extends Notifier<SettingsState> {
  @override
  SettingsState build() {
    final SettingsService engine = SettingsService.instance;
    engine.onChanged = _onServiceChanged;
    ref.onDispose(() => engine.onChanged = null);
    return const SettingsState();
  }

  /// 服务层变更回调
  void _onServiceChanged() {
    state = SettingsState(revision: state.revision + 1);
  }
}

/// 设置变更广播
final NotifierProvider<SettingsController, SettingsState> settingsProvider =
    NotifierProvider<SettingsController, SettingsState>(
      SettingsController.new,
    );