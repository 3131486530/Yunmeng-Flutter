import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 窗口状态管理 Provider
///
/// 安卓端为单窗口全屏应用，没有窗口位置、大小、最大化、最小化与关闭概念，
/// 本 Provider 只保留界面层需要的系统全屏（沉浸式）切换，
/// 用于编辑区进入全屏写作时隐藏状态栏与导航栏。
class WindowProvider {
  // 是否处于系统全屏（沉浸式）
  bool _isFullScreen = false;

  // 设置系统全屏状态
  // 进入编辑区全屏时调用，隐藏状态栏与导航栏改为沉浸式，退出时恢复边到边
  Future<void> setFullScreen(bool fullscreen) async {
    if (_isFullScreen == fullscreen) return;
    _isFullScreen = fullscreen;
    if (fullscreen) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    // 系统栏显隐会改变可用区域，立即请求新帧避免旧帧被拉伸成文字残影
    WidgetsBinding.instance.scheduleFrame();
  }
}

// ================= Riverpod 容器 =================

/// 窗口状态容器
///
/// 安卓端窗口没有可观察的变更（全屏切换直接作用于系统 UI），
/// 因此用普通 Provider 暴露单例即可，不需要 Notifier 与监听通知。
final windowProvider = Provider<WindowProvider>((ref) => WindowProvider());
