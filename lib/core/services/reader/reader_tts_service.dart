import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 阅读模式语音朗读服务
///
/// 只与系统 TTS 引擎打交道：准备中文语音、设置语速、朗读一段文本，
/// 并在朗读结束/出错时回调。段落遍历、自动翻页与循环策略都由阅读模式页面决定，
/// 服务不持有任何界面状态，便于页面随时停止与重入。
///
/// 朗读直接调用安卓系统 `TextToSpeech`（见 MainActivity 的同名方法组），
/// 不再依赖第三方 TTS 插件：所需能力只有「初始化、选语言、调语速、朗读、停止」五项，
/// 自己封装比引入一个长期无人维护的插件更可控。
class ReaderTtsService {
  ReaderTtsService();

  /// 与 MainActivity 约定的原生通道（复用应用已有的通道）
  static const MethodChannel _channel = MethodChannel('com.Yunmeng.love/native');

  /// 原生侧朗读事件通道：读完与出错由系统回传
  static const MethodChannel _events = MethodChannel('com.Yunmeng.love/native_tts');

  /// 语速档位（Android 引擎 1.0 为最快，0.5 约等于正常语速）
  static const List<double> rateSteps = <double>[0.38, 0.5, 0.65];

  static const String _rateKey = 'reader_tts_rate';
  static const String _loopKey = 'reader_tts_loop_chapter';

  /// 一段朗读结束（正常读完）
  VoidCallback? onComplete;

  /// 朗读出错
  void Function(Object error)? onError;

  bool _ready = false;

  /// 设备无可用 TTS 引擎时置位，避免反复尝试
  bool _unsupported = false;
  bool _prefsLoaded = false;

  /// 事件回调是否已挂到通道上
  bool _listening = false;

  double _rate = 0.5;
  bool _loopChapter = false;

  double get rate => _rate;
  bool get loopChapter => _loopChapter;
  bool get unsupported => _unsupported;

  /// 当前语速的中文标签
  String get rateLabel {
    if (_rate <= rateSteps.first + 0.001) return '慢';
    if (_rate >= rateSteps.last - 0.001) return '快';
    return '正常';
  }

  /// 读取本地保存的语速与单章循环偏好
  Future<void> loadPreferences() async {
    if (_prefsLoaded) return;
    _prefsLoaded = true;
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      _rate = _nearestStep(prefs.getDouble(_rateKey) ?? 0.5);
      _loopChapter = prefs.getBool(_loopKey) ?? false;
    } catch (_) {
      // 偏好读取失败按默认值处理，不影响朗读本身
    }
  }

  /// 切换语速档位并持久化
  Future<void> cycleRate() async {
    final int index = rateSteps.indexOf(_rate);
    _rate = rateSteps[(index < 0 ? 1 : index + 1) % rateSteps.length];
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_rateKey, _rate);
    } catch (error) {
      // 持久化失败不影响本次语速切换，但重启后会退回默认语速，留一条线索便于排查
      debugPrint('语速偏好保存失败: $error');
    }
    if (!_ready) return;
    await _applyRate();
  }

  /// 设置是否单章循环朗读并持久化
  Future<void> setLoopChapter(bool value) async {
    _loopChapter = value;
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_loopKey, value);
    } catch (error) {
      // 同上：本次循环设置已生效，只是没能存盘，重启后会回到关闭状态
      debugPrint('单章循环偏好保存失败: $error');
    }
  }

  /// 准备引擎：选择中文语音、应用语速、挂上回调
  ///
  /// 返回 false 表示当前设备没有可用的 TTS 引擎（或缺少中文语音）。
  Future<bool> ensureReady() async {
    if (_ready) return true;
    if (_unsupported) return false;
    await loadPreferences();
    try {
      final bool initialized =
          await _channel.invokeMethod<bool>('ttsInit') ?? false;
      if (!initialized) {
        // 引擎初始化失败（设备未安装或被禁用），不再重试
        _unsupported = true;
        return false;
      }

      bool languageReady = false;
      for (final String language in <String>['zh-CN', 'zh_CN', 'zh']) {
        final bool available = await _channel.invokeMethod<bool>(
              'ttsIsLanguageAvailable',
              <String, Object?>{'language': language},
            ) ??
            false;
        if (!available) continue;
        final bool applied = await _channel.invokeMethod<bool>(
              'ttsSetLanguage',
              <String, Object?>{'language': language},
            ) ??
            false;
        if (!applied) continue;
        languageReady = true;
        break;
      }
      if (!languageReady) {
        // 部分引擎不报告语言可用性，仍按中文尝试一次
        await _channel.invokeMethod<bool>(
          'ttsSetLanguage',
          <String, Object?>{'language': 'zh-CN'},
        );
      }

      await _applyRate();
      _events.setMethodCallHandler(_handleEvent);
      _listening = true;
      _ready = true;
      return true;
    } on MissingPluginException catch (error) {
      // 当前平台根本没有注册朗读通道，属于确定的“设备不支持”，不再重试
      debugPrint('设备缺少语音朗读能力: $error');
      _unsupported = true;
      return false;
    } catch (error) {
      // 其余异常多为引擎正在初始化或系统侧繁忙，属于临时失败。
      // 若一并标记为不支持，本次会话内后续朗读请求都会被直接拒绝，
      // 用户只能重启应用才能恢复；这里只让本次准备失败，下次点击重新尝试。
      debugPrint('准备语音朗读引擎失败: $error');
      return false;
    }
  }

  /// 朗读一段文本，读完由 [onComplete] 通知
  Future<void> speak(String text) async {
    final String trimmed = text.trim();
    if (trimmed.isEmpty) return;
    try {
      final bool started = await _channel.invokeMethod<bool>(
            'ttsSpeak',
            <String, Object?>{'text': trimmed},
          ) ??
          false;
      if (!started) {
        // 原生侧拒绝朗读时立刻回调出错，避免页面一直停在「正在朗读」状态
        onError?.call('语音引擎未能开始朗读');
      }
    } catch (error) {
      onError?.call(error);
    }
  }

  /// 停止朗读（同时丢弃未播完的队列）
  Future<void> stop() async {
    try {
      await _channel.invokeMethod<bool>('ttsStop');
    } catch (error) {
      // 引擎已卸载或通道未就绪时 stop 会抛，此时本就没有声音在播，按已停止处理
      debugPrint('停止朗读失败: $error');
    }
  }

  /// 释放引擎与回调
  Future<void> dispose() async {
    onComplete = null;
    onError = null;
    if (_listening) {
      _listening = false;
      _events.setMethodCallHandler(null);
    }
    await stop();
    // 引擎已停止，下次进入阅读模式需要重新准备（重设语速与回调）
    _ready = false;
  }

  /// 语速、音调、音量一起下发（音调与音量固定为 1.0）
  Future<void> _applyRate() async {
    try {
      await _channel.invokeMethod<bool>(
        'ttsSetSpeechRate',
        <String, Object?>{'rate': _rate},
      );
      await _channel.invokeMethod<bool>('ttsSetPitch', <String, Object?>{'pitch': 1.0});
      await _channel.invokeMethod<bool>('ttsSetVolume', <String, Object?>{'volume': 1.0});
    } catch (error) {
      // 语速/音调/音量下发失败会让用户「调了没反应」，必须留痕，否则无从定位
      debugPrint('朗读参数下发失败: $error');
    }
  }

  /// 处理原生侧回传的朗读事件
  Future<void> _handleEvent(MethodCall call) async {
    switch (call.method) {
      case 'onComplete':
        onComplete?.call();
        break;
      case 'onError':
        onError?.call(call.arguments ?? '未知错误');
        break;
    }
  }

  /// 取与给定语速最接近的档位
  static double _nearestStep(double value) {
    double best = rateSteps[1];
    double distance = (value - best).abs();
    for (final double step in rateSteps) {
      final double current = (value - step).abs();
      if (current < distance) {
        best = step;
        distance = current;
      }
    }
    return best;
  }
}