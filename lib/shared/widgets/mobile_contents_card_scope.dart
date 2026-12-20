import 'package:material_ui/material_ui.dart';

/// 移动端目录浮动卡片的关闭作用域
///
/// 目录在移动端以透明遮罩的浮层卡片承载，卡片位于弹窗路由内，
/// 面板里的关闭入口拿不到承载它的 Scaffold 抽屉状态，
/// 因此由卡片在构建内容时向下提供关闭回调，
/// 让「打开章节/设定项后收起目录」等行为保持可用
class MobileContentsCardScope extends InheritedWidget {
  /// 关闭当前目录浮动卡片
  final VoidCallback onClose;

  const MobileContentsCardScope({super.key, required this.onClose, required super.child});

  /// 读取所在目录卡片的关闭作用域，不在卡片内时返回 null
  static MobileContentsCardScope? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<MobileContentsCardScope>();
  }

  @override
  bool updateShouldNotify(MobileContentsCardScope oldWidget) => onClose != oldWidget.onClose;
}

/// 收起移动端目录
///
/// 目录以浮动卡片展示时弹出卡片路由；
/// 未处于卡片内时退回抽屉关闭逻辑，兼容侧边栏的其他展示形态
void closeMobileContentsPanel(BuildContext context) {
  

  final scope = MobileContentsCardScope.maybeOf(context);
  if (scope != null) {
    scope.onClose();
    return;
  }
  Scaffold.maybeOf(context)?.closeDrawer();
}

/// 新建类对话框结束后收起移动端目录
///
/// 新建章节 / 设定的对话框在成功回调之后才自行关闭，若在回调里
/// 立即关闭目录卡片，会先把对话框路由弹掉，随后对话框再 pop 一次
/// 就会误关下层页面。因此延后一帧、等对话框真正出栈后再收起目录。
void closeMobileContentsPanelAfterDialog(BuildContext context) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!context.mounted) return;
    closeMobileContentsPanel(context);
  });
}
