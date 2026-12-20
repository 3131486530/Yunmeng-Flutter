import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/home_state_controller.dart';
import 'package:yunmeng/core/services/home_navigation_service.dart';
import 'package:yunmeng/pages/home/about/about_page.dart';
import 'package:yunmeng/pages/home/bookshelf/bookshelf.dart';
import 'package:yunmeng/pages/home/cloud_sync/cloud_sync_page.dart';
import 'package:yunmeng/pages/home/help/help_page.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_page.dart';
import 'package:yunmeng/pages/home/recycle_bin/recycle_bin_page.dart';
import 'package:yunmeng/pages/home/settings/settings_page.dart';
import 'package:yunmeng/pages/home/statistics/stats_page.dart';
import 'package:yunmeng/pages/home/tools/translation_settings_page.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';

/// 主页面
class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> {
  @override
  void initState() {
    super.initState();
    // 菜单栏等外部入口通过该通知器请求切换主页内的页面
    HomeNavigationService.request.addListener(_handleNavigationRequest);
    // 请求可能在主页挂载前发出，首帧后补处理一次
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _handleNavigationRequest(),
    );
  }

  @override
  void dispose() {
    HomeNavigationService.request.removeListener(_handleNavigationRequest);
    super.dispose();
  }

  /// 响应外部入口的页面切换请求
  void _handleNavigationRequest() {
    final HomePageEnum? page = HomeNavigationService.consume();
    if (page == null || !mounted) return;
    ref.read(homeStateProvider.notifier).setPage(page);
  }

  @override
  Widget build(BuildContext context) {
    // 云同步状态由根部 ProviderScope 提供，侧边栏角标与云同步页面共享同一份状态
    return const _CompactHomeShell();
  }
}

// ---------------------------------------------------------
// 共用构件
// ---------------------------------------------------------

/// 构建主页面的页面列表
///
/// 索引顺序与 HomePageEnum.pageIndex 保持一致
List<Widget> _buildHomePages() {
  return [
    // Index 0: 书架
    // 注册书架 Provider，管理书籍列表
    const BookshelfPage(),

    // Index 1: 字数统计（Provider 已在 app 级别注册，便于书架页面更新时自动刷新）
    const StatsPage(),

    // Index 2: 回收站（数据由 Riverpod 提供，无需页面级 Provider 注册）
    const RecycleBinPage(),

    // Index 3: 云同步（Provider 已在主页面层级注册，侧边栏的待确认角标需要共用）
    const CloudSyncPage(),

    // Index 4: 全局设置
    const SettingsPage(),

    // Index 5: 关于
    const AboutPage(),

    // Index 6: 帮助
    const HelpPage(),

    // Index 7: 轻小说
    const KakuyomuPage(),

    // Index 8: 在线翻译（设置「更多」分组入口进入）
    const TranslationSettingsPage(),

  ];
}

// 标题栏右侧的主题切换按钮
// ---------------------------------------------------------
// 移动端外壳：底部导航栏 + 左侧抽屉 + 内容区
// ---------------------------------------------------------

class _CompactHomeShell extends ConsumerStatefulWidget {
  const _CompactHomeShell();

  @override
  ConsumerState<_CompactHomeShell> createState() => _CompactHomeShellState();
}

class _CompactHomeShellState extends ConsumerState<_CompactHomeShell> {
  /// 子页面的索引集合
  ///
  /// 不在底部导航中占位的页面（回收站、云同步、关于、帮助、轻小说、在线翻译）
  /// 作为子页面，进入与返回它们时播放滑动动效
  static final Set<int> _subPageIndices = HomePageEnum.values
      .where((page) => !HomeState.rootPages.contains(page))
      .map((page) => page.pageIndex)
      .toSet();

  /// 连续两次返回的间隔阈值，超过该时长则重新开始计数
  static const Duration _backExitInterval = Duration(seconds: 2);

  /// 上一次按下返回键的时间，用于判断是否退出应用
  DateTime? _lastBackPressedAt;

  /// 处理系统返回操作
  ///
  /// 停留在子页面时返回其来源的根页面；处于底部导航页面时，
  /// 首次返回给出提示，在 [_backExitInterval] 内再次返回则退出应用。
  void _handlePop(bool didPop, HomeState homeState) {
    if (didPop) return;

    // 子页面：返回来源的根页面
    if (homeState.isSubPage) {
      ref.read(homeStateProvider.notifier).backToRootPage();
      return;
    }

    // 底部导航页面：首次返回提示用户，短时间内再次返回则退出应用
    final now = DateTime.now();
    final lastPressedAt = _lastBackPressedAt;
    if (lastPressedAt == null ||
        now.difference(lastPressedAt) > _backExitInterval) {
      _lastBackPressedAt = now;
      SnackBarService.show(context, '再按一次退出应用');
      return;
    }

    SystemNavigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final homeState = ref.watch(homeStateProvider);

    final theme = Theme.of(context);
    final bool isDark = theme.brightness == Brightness.dark;

    // 系统栏样式：状态栏与系统导航栏均为透明，让应用界面延伸到系统栏后方，
    // 图标颜色随主题明暗切换
    final SystemUiOverlayStyle overlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: theme.brightness,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: isDark
          ? Brightness.light
          : Brightness.dark,
    );

    // 返回键处理：停留在子页面时返回其来源页面，处于底部导航页面时连续两次返回退出应用
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) => _handlePop(didPop, homeState),
        child: Scaffold(
          // 不设置 AppBar：页面标题由各页面内部展示，顶部空间全部留给内容
          // 各页面自身未处理状态栏内边距，此处统一避开顶部安全区
          // 内容区：底部导航页面之间切换无动效，进入或返回子页面时播放滑动动效
          body: SafeArea(
            child: MobilePageStack(
              index: homeState.selectedIndex,
              subPageIndices: _subPageIndices,
              children: _buildHomePages(),
            ),
          ),
          bottomNavigationBar: _CompactBottomBar(
            pages: HomeState.rootPages,
            selectedIndex: _primaryIndexOf(homeState),
            onSelected: (index) => ref
                .read(homeStateProvider.notifier)
                .setPage(HomeState.rootPages[index]),
          ),
        ),
      ),
    );
  }

  /// 计算底部导航栏的选中项索引
  ///
  /// 子页面停留期间底部导航高亮其来源的根页面以便点击返回；
  /// 其余页面返回其在底部导航中的位置。
  int _primaryIndexOf(HomeState homeState) {
    final rootPages = HomeState.rootPages;
    if (homeState.isSubPage) return rootPages.indexOf(homeState.lastRootPage);
    return rootPages.indexOf(homeState.currentPage);
  }
}

// ---------------------------------------------------------
// 移动端底部导航栏
// ---------------------------------------------------------

/// 移动端底部导航栏
///
/// 与 Material 自带的 NavigationBar 不同，它不使用选中指示胶囊，
/// 仅通过图标与文字的高亮表现当前页面。
class _CompactBottomBar extends StatelessWidget {
  const _CompactBottomBar({
    required this.pages,
    required this.selectedIndex,
    required this.onSelected,
  });

  /// 需要展示的页面
  final List<HomePageEnum> pages;

  /// 当前选中项索引
  final int selectedIndex;

  /// 选中某项时的回调
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Material(
      // 复用全局导航栏主题的背景色，保持与整体风格一致
      color:
          theme.navigationBarTheme.backgroundColor ?? theme.colorScheme.surface,
      // 避开系统底部导航栏/手势条，避免导航项被遮挡
      child: SafeArea(
        top: false,
        child: SizedBox(
          // 底部导航栏高度
          height: 60,
          child: Row(
            children: [
              for (var i = 0; i < pages.length; i++)
                Expanded(child: _buildItem(context, i)),
            ],
          ),
        ),
      ),
    );
  }

  /// 构建单个导航项
  ///
  /// 选中项以主题主色高亮图标与文字，未选中项使用次级文字色。
  Widget _buildItem(BuildContext context, int index) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final bool isSelected = index == selectedIndex;
    final Color color = isSelected
        ? colorScheme.primary
        : colorScheme.onSurfaceVariant;

    return InkWell(
      onTap: () => onSelected(index),
      // 关闭水波纹与按压高亮，点击时不再出现矩形动效
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      hoverColor: Colors.transparent,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(pages[index].icon, size: 24, color: color),
          const SizedBox(height: 4),
          Text(
            // 统计等较长名称在底部导航栏使用简短标签
            pages[index].navLabel ?? pages[index].title,
            style: theme.textTheme.labelMedium?.copyWith(color: color),
          ),
        ],
      ),
    );
  }
}
