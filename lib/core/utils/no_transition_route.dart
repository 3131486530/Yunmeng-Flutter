import 'package:material_ui/material_ui.dart';

/// 无过渡动画的页面路由
///
/// 白板相关页面（图谱列表、画布、大纲只读投影）之间是连续进入的层级关系，
/// 系统默认的滑动过渡会让新旧两层页面同时位移，出现拖影与顿挫感。
/// 这里直接替换页面，跳过进出场动画，进入观感更干脆。
class NoTransitionPageRoute<T> extends PageRouteBuilder<T> {
  NoTransitionPageRoute({
    required WidgetBuilder builder,
    super.settings,
  }) : super(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (
            BuildContext context,
            Animation<double> animation,
            Animation<double> secondaryAnimation,
          ) =>
              builder(context),
        );
}

/// 关闭页面转场动画的转场构建器
///
/// 主题里把它注册给所有平台后，任何仍用 MaterialPageRoute 的跳转也会立即完成画面替换：
/// 不再播放系统默认的缩放淡入（Zoom）或横向滑动，进入与返回都没有过渡过程。
class NoTransitionPageTransitionsBuilder extends PageTransitionsBuilder {
  const NoTransitionPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}
