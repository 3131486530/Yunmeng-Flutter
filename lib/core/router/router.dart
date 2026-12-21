import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';import 'package:yunmeng/core/providers/riverpod/bookshelf_controller.dart';
import 'package:yunmeng/pages/home/home_page.dart';
import 'package:yunmeng/pages/workspace/workspace_page.dart';

/// 应用根导航器的键
///
/// 供脱离页面上下文弹窗的场景使用（如同步风险确认），不依赖具体页面是否打开
final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

/// 全局路由实例
/// 
/// 负责管理应用的路由配置，包括：
/// - 路由表
/// - 处理路由跳转
final GoRouter appRouter = GoRouter(
  navigatorKey: appNavigatorKey,
  initialLocation: '/', // 软件启动后的第一个页面路径
  routes: [
    // 路由1：书架页 (根路径)
    GoRoute(
      path: '/',
      builder: (context, state) => const HomePage(),
    ),

    // 路由2：工作台页 (带有动态参数 :bookId)
    GoRoute(
      // :bookId 是一个动态参数，比如 /workspace/123，那 bookId 就是 123
      path: '/workspace/:bookId',
      pageBuilder: (context, state) {
        // 从路由状态(state)中把 bookId 提取出来
        final bookId = state.pathParameters['bookId']!;

        // 打开工作台
        // 设置保存回调：章节保存后自动刷新书架的最近编辑显示
        final page = WorkspacePage(
          bookId: bookId,
          onBookSaved: () {
            // 通过根部 ProviderScope 取得书架控制器并刷新数据
            // 工作台关闭时可能仍在收尾（如释放前补齐一次刷新），
            // 此时页面上下文已失效，跳过以免触发未挂载上下文的查找异常
            if (!context.mounted) return;
            ProviderScope.containerOf(context).read(bookshelfProvider.notifier).refresh();
          },
        );

        // 工作台无过渡动画，从书架点击作品直接切换到编辑界面
        return NoTransitionPage(
          key: state.pageKey,
          child: page,
        );

      },
    ),
  ],

);
