import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

/// 主动收起软键盘并释放当前输入焦点
///
/// 弹窗内的输入框在弹窗关闭时仍持有焦点，键盘会随焦点回落「先弹出再收起」，
/// 表现为明显的闪动。因此在触发创建 / 确认 / 取消的第一时间就收起键盘，
/// 再执行弹窗关闭或数据提交。
Future<void> dismissSoftKeyboard() async {
  // 先释放焦点，避免 pop 之后框架把焦点交还给下层输入框而再次拉起键盘
  FocusManager.instance.primaryFocus?.unfocus(disposition: UnfocusDisposition.scope);
  await hideSoftKeyboardOnly();
}

/// 仅隐藏软键盘，不改变焦点归属
Future<void> hideSoftKeyboardOnly() async {
  try {
    await SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
  } catch (_) {
    // 部分平台或测试环境未实现 TextInput 通道，忽略即可
  }
}

/// 收起软键盘并关闭当前弹窗路由
///
/// 弹窗路由出栈时，框架会把焦点交还给下层路由记住的输入框
/// （如已打开的设定 / 章节编辑器），键盘会被重新拉起，随后又因页面变化收起，
/// 表现为「先弹出再收起」的闪动。因此除了出栈前释放焦点，
/// 出栈当帧与紧随其后的一小段时间内各再隐藏一次键盘，压住这次反弹。
Future<void> dismissSoftKeyboardAndPop(BuildContext context) async {
  await dismissSoftKeyboard();
  if (!context.mounted) return;

  Navigator.of(context).pop();

  // 出栈后的一小段时间内持续隐藏键盘：路由出栈会把焦点交还下层路由记住的输入框，
  // 下层编辑器也可能在内容读取完成后主动聚焦，两者都会重新拉起键盘
  unawaited(_suppressSoftKeyboardWindow());
}

/// 收起软键盘并在一小段时间内持续压制键盘反弹（不关闭任何路由）
///
/// 移动端目录里切换章节 / 设定时，点击瞬间先把键盘收起，再关闭目录浮层；
/// 否则目录项获取焦点会把键盘拉起，浮层收起后又随焦点变化消失，表现为闪一下。
/// 下层编辑器读取内容完成后也可能主动聚焦，因此这里在收键盘后继续压制一小段时间。
Future<void> dismissSoftKeyboardBeforeContentsSwitch() async {
  await dismissSoftKeyboard();
  unawaited(_suppressSoftKeyboardWindow());
}

/// 在弹窗出栈后的一小段时间内持续隐藏软键盘
///
/// 单次隐藏只能压住出栈当帧的键盘反弹，而下层编辑器的主动聚焦往往延迟到
/// 内容加载完成之后，因此按帧间隔连续隐藏一小段时间，覆盖这段时机差
Future<void> _suppressSoftKeyboardWindow() async {
  for (var i = 0; i < 10; i++) {
    await hideSoftKeyboardOnly();
    await Future<void>.delayed(const Duration(milliseconds: 80));
  }
}
