import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_models.dart';

/// 云同步调度器
///
/// 负责挑选自动同步的执行时机，真正的同步动作由上层通过 [onTrigger] 提供：
/// - 按设定的时间间隔周期性触发（实时同步已下线，本地保存不再驱动同步）
/// - 服务端限流（坚果云等按请求计费的网盘）后进入冷却期，冷却期内不再发起任何自动同步
///
/// 该类只关心「什么时候同步」，不关心「怎么同步」，
/// 是否满足同步条件由上层在 [onTrigger] 中判断
class SyncScheduler {
  SyncScheduler({
    required this.onTrigger,
    this.onCooldownChanged,
  });

  /// 限流后的冷却时长阶梯
  ///
  /// 连续被判限流时逐级拉长，直到上限；一次成功同步后立即归零。
  /// 坚果云对请求频率有硬性限制，撞限后立刻重试只会继续被拒，
  /// 冷却期让服务端的计数窗口自然衰减
  static const List<Duration> throttleSteps = [
    Duration(seconds: 30),
    Duration(minutes: 1),
    Duration(minutes: 3),
    Duration(minutes: 5),
    Duration(minutes: 10),
  ];

  /// 触发同步的动作
  final Future<void> Function(SyncTrigger trigger) onTrigger;

  /// 冷却状态变化时的通知
  ///
  /// 界面据此刷新「限流暂停」提示，冷却结束时也能及时恢复常规状态
  final void Function()? onCooldownChanged;

  /// 内容变化的防抖定时器
  Timer? _debounceTimer;

  /// 周期性同步定时器
  Timer? _intervalTimer;

  /// 限流冷却结束的定时器
  Timer? _cooldownTimer;
  /// 冷却期内每秒通知界面刷新，使剩余时间实时递减
  Timer? _cooldownTickTimer;

  /// 是否处于实时同步模式
  bool _realtime = false;

  /// 当前生效的周期
  Duration? _interval;

  /// 连续触发限流的次数，用于选择冷却时长
  int _throttleCount = 0;

  /// 冷却结束的时间点，为空表示未处于冷却期
  DateTime? _cooldownUntil;

  /// 冷却期内是否被丢弃过同步请求
  bool _skippedDuringCooldown = false;

  /// 下次自动同步的计划时间点，为空表示当前没有在跑的周期计时
  DateTime? _nextRunAt;

  /// 应用进入后台的时刻，为空表示当前处于前台、计时正常运行
  DateTime? _pausedAt;

  /// 是否因应用处于后台而暂停了计时
  bool get isPaused => _pausedAt != null;

  /// 冷却剩余时长，未处于冷却期时返回 null
  Duration? get cooldownRemaining {
    final until = _cooldownUntil;
    if (until == null) return null;
    final left = until.difference(DateTime.now());
    return left.isNegative ? null : left;
  }

  /// 当前连续限流次数
  int get throttleCount => _throttleCount;

  /// 下次自动同步的计划时间点
  ///
  /// 返回 null 表示当前不会自动触发：未设置间隔、处于限流冷却期、
  /// 应用在后台暂停计时，或已 [stop]。界面据此倒计时，避免用户只看到
  /// 「每 15 分钟一次」却不知道下一轮离现在还有多久
  DateTime? get nextRunAt => _nextRunAt;

  /// 本轮冷却期内是否有同步请求被暂缓
  ///
  /// 冷却结束会自动补一次，界面据此说明「结束后会自动补同步」，
  /// 避免用户以为这次改动要等到下一个同步间隔才会推上去
  bool get hasDeferredSync => _skippedDuringCooldown;

  /// 通知本地内容发生了变化
  ///
  /// 实时同步已下线，本地保存不再触发同步，此方法保留为空实现以兼容既有调用点；
  /// 自动同步只由周期定时器、启动/退出同步与手动同步驱动
  void notifyLocalChange() {}

  /// 应用进入后台时暂停计时
  ///
  /// 安卓会在应用退到后台后冻结 Dart 定时器：定时器既不按点触发，
  /// 又会在回到前台时集中补触发，既让同步间隔失真，也可能一次压上多轮请求。
  /// 因此进入后台时主动停表并记录暂停时刻，回到前台再按真实流逝时长恢复
  void pause() {
    if (_pausedAt != null) return;
    _pausedAt = DateTime.now();
    _intervalTimer?.cancel();
    _intervalTimer = null;
    // 后台期间不会按原计划触发，把下次时间一并清掉
    _nextRunAt = null;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    debugPrint('应用进入后台，自动同步计时暂停');
  }

  /// 应用回到前台时恢复计时
  ///
  /// 后台停留时间已达到同步间隔时，回到前台立即补一次同步，
  /// 缩短「回到前台才开跑」的滞后；仍处于限流冷却期时由 `_trigger` 内部丢弃
  void resume() {
    final pausedAt = _pausedAt;
    if (pausedAt == null) return;
    _pausedAt = null;

    final pausedFor = DateTime.now().difference(pausedAt);
    _restartInterval();
    debugPrint('应用回到前台，后台停留 ${_formatDuration(pausedFor)}，自动同步计时已恢复');

    final interval = _interval;
    if (interval != null && pausedFor >= interval) {
      _trigger(SyncTrigger.foregroundResume);
    }
  }

  /// 设置周期性同步的间隔
  ///
  /// 实时同步已下线，[realtime] 参数仅为兼容既有调用方保留；
  /// [interval] 为 null 时不启动周期定时器
  void applyInterval(Duration? interval, {bool realtime = false}) {
    _realtime = realtime;
    _interval = interval;
    _restartInterval();

    // 输出周期同步的当前状态
    if (realtime) {
      debugPrint('自动同步已切换为实时模式，每次保存后立即同步');
    } else {
      debugPrint(
        interval == null
            ? '自动同步计时器未启动'
            : '自动同步计时器已启动，间隔 ${interval.inMinutes} 分钟',
      );
    }
  }

  /// 记录一次因服务端限流而中止的同步
  ///
  /// 按 [throttleSteps] 逐级拉长冷却时长，冷却期内丢弃所有自动触发；
  /// 冷却结束若期间有被丢弃的同步请求，立即补一次
  void recordThrottled() {
    final next = _throttleCount + 1;
    _throttleCount = next > throttleSteps.length ? throttleSteps.length : next;
    final wait = throttleSteps[_throttleCount - 1];

    // 冷却期内周期定时器停摆，避免空跑一轮就被服务端拒绝
    _intervalTimer?.cancel();
    _intervalTimer = null;
    // 冷却期间没有可信的下次触发时间，交给冷却结束后的重启重新计算
    _nextRunAt = null;
    _debounceTimer?.cancel();
    _debounceTimer = null;

    _cooldownUntil = DateTime.now().add(wait);
    _cooldownTimer?.cancel();
    _cooldownTimer = Timer(wait, _endCooldown);
    onCooldownChanged?.call();
    // 只在冷却开始/结束时通知，界面上的「剩余 X」会一直停在初始值，
    // 用户看不出冷却是否真的在走，这里按剩余时长分级推送刷新
    _cooldownTickTimer?.cancel();
    _cooldownTickTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      final until = _cooldownUntil;
      if (until == null) {
        timer.cancel();
        return;
      }
      final left = until.difference(DateTime.now()).inSeconds;
      // 后台冻结可能让冷却结束的定时器没能按时触发，这里兜底收尾，
      // 否则界面会一直停在「余 0 秒」却仍判为冷却中
      if (left <= 0) {
        timer.cancel();
        if (_cooldownTickTimer == timer) _cooldownTickTimer = null;
        _endCooldown();
        return;
      }
      // 最后三分钟按秒刷新，让倒计时读起来是连续的；
      // 其余阶段每 10 秒刷新一次即可，避免长时间每秒重建界面
      if (left <= 180 || left % 10 == 0) onCooldownChanged?.call();
    });

    debugPrint('云端限流，自动同步冷却 ${_formatDuration(wait)}（连续第 $_throttleCount 次）');
  }

  /// 记录一次未被限流的同步
  ///
  /// 成功或与限流无关的失败都应结束冷却状态：服务端已恢复响应能力，
  /// 继续拉长间隔只会让本地改动迟迟推不上去
  void recordSuccess() {
    if (_throttleCount == 0 && _cooldownUntil == null) return;
    _throttleCount = 0;
    if (_cooldownUntil != null) {
      debugPrint('云端恢复响应，结束限流冷却');
      _endCooldown();
    }
  }

  /// 停止全部调度并清除待触发的任务
  void stop() {
    final hadTimer =
        _debounceTimer != null ||
        _intervalTimer != null ||
        _cooldownTimer != null ||
        _cooldownTickTimer != null;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _intervalTimer?.cancel();
    _intervalTimer = null;
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    _cooldownTickTimer?.cancel();
    _cooldownTickTimer = null;
    _cooldownUntil = null;
    _nextRunAt = null;
    _skippedDuringCooldown = false;

    // 调度整体停止后不再保留暂停标记，避免下次回到前台被误判为需要补同步
    _pausedAt = null;

    // 输出周期同步的当前状态
    if (hadTimer) debugPrint('自动同步计时器已停止');
  }

  /// 是否处于限流冷却期
  bool get _isCoolingDown {
    final until = _cooldownUntil;
    if (until == null) return false;
    if (DateTime.now().isBefore(until)) return true;
    _endCooldown();
    return false;
  }

  /// 结束冷却并恢复周期定时器
  void _endCooldown() {
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    _cooldownTickTimer?.cancel();
    _cooldownTickTimer = null;
    _cooldownUntil = null;
    _restartInterval();
    onCooldownChanged?.call();

    if (!_skippedDuringCooldown) return;
    _skippedDuringCooldown = false;
    _trigger(SyncTrigger.cooldownResume);
  }

  /// 按当前配置重启周期定时器
  ///
  /// 处于后台暂停状态时不启动定时器：后台冻结的定时器无法按时触发，
  /// 恢复前台时由 [resume] 统一重启
  void _restartInterval() {
    _intervalTimer?.cancel();
    final interval = _interval;
    // 冷却与后台暂停期间不挂定时器，对应的「下次同步时间」也不对外露出，
    // 否则界面会显示一个不会被兑现的时间点
    if (interval != null &&
        !_realtime &&
        _cooldownUntil == null &&
        _pausedAt == null) {
      _intervalTimer = Timer.periodic(
        interval,
        (_) => _trigger(SyncTrigger.scheduled),
      );
      _nextRunAt = DateTime.now().add(interval);
    } else {
      _intervalTimer = null;
      _nextRunAt = null;
    }
  }

  /// 触发一次同步
  ///
  /// [source] 触发本次同步的来源，随报告一起落盘，历史条目据此说明
  /// 这一轮是定时器跑的、回前台补的还是冷却结束补的
  /// 触发动作由同步流程内部消化异常，这里仅做兜底，避免异常逃逸到定时器
  void _trigger(SyncTrigger source) {
    if (_isCoolingDown) {
      _skippedDuringCooldown = true;
      debugPrint('自动同步处于限流冷却期，忽略触发（${source.label}）');
      return;
    }
    debugPrint('自动同步触发（${source.label}）');
    // 周期定时器按固定步长继续跑，这里顺手把下次时间推进一格，
    // 界面上的倒计时才与真实触发时刻对得上
    final interval = _interval;
    if (interval != null && !_realtime) {
      _nextRunAt = DateTime.now().add(interval);
    }
    onTrigger(source).catchError((Object error) {
      debugPrint('同步触发失败: $error');
    });
  }

  /// 格式化时长用于日志
  static String _formatDuration(Duration d) {
    if (d.inSeconds < 60) return '${d.inSeconds} 秒';
    return '${d.inMinutes} 分钟';
  }
}
