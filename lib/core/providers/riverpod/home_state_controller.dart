import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/constants/material_icons.dart';

// 应用页面枚举，定义所有可用的页面及其导航标题、图标
enum HomePageEnum {
  bookshelf(0, '书架', Icons.auto_stories_rounded),
  stats(1, '字数统计', Icons.bar_chart_rounded, navLabel: '统计'),
  recycle(2, '回收站', MaterialIcons.delete),
  cloudSync(3, '云同步', Icons.cloud_outlined),
  settings(4, '设置', Icons.settings_rounded),
  about(5, '开源许可', Icons.receipt_long_outlined),
  help(6, '帮助', Icons.help_outline_rounded),
  kakuyomu(7, '轻小说', Icons.menu_book_rounded),
  translation(8, '在线翻译', Icons.translate);

  final int pageIndex; // 页面索引
  final String title; // 页面标题
  final IconData icon; // 导航中使用的图标
  final String? navLabel; // 底部导航栏中使用的简短标签，为空时使用 title

  const HomePageEnum(this.pageIndex, this.title, this.icon, {this.navLabel});
}

/// 主页导航状态快照
///
/// 不可变值对象：页面切换时整体替换实例，由 Riverpod 通过 == 判断
/// 是否需要重建监听组件，避免可变字段 + 自我赋值导致界面不刷新。
@immutable
class HomeState {
  const HomeState({
    this.currentPage = HomePageEnum.bookshelf,
    this.lastRootPage = HomePageEnum.bookshelf,
  });

  /// 当前选中的页面
  final HomePageEnum currentPage;

  /// 最近停留的根页面
  ///
  /// 子页面不在底部导航中单独占位，停留在其中时的高亮与返回都依据它定位来源页面
  final HomePageEnum lastRootPage;

  /// 在移动端底部导航中直接占位的根页面
  ///
  /// 底部导航只保留书架与轻小说两项：统计与设置在书架右上角进入，
  /// 工具页收进设置的「更多」分组，它们与云同步、回收站、关于同为子页面，
  /// 只能从根页面进入，返回时回到来源根页面
  static const List<HomePageEnum> rootPages = [
    HomePageEnum.bookshelf,
    HomePageEnum.kakuyomu,
  ];

  /// 当前页面的索引
  int get selectedIndex => currentPage.pageIndex;

  /// 当前页面是否为子页面（非在底部导航中直接占位的页面）
  bool get isSubPage => !rootPages.contains(currentPage);

  HomeState copyWith({HomePageEnum? currentPage, HomePageEnum? lastRootPage}) {
    return HomeState(
      currentPage: currentPage ?? this.currentPage,
      lastRootPage: lastRootPage ?? this.lastRootPage,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HomeState &&
          other.currentPage == currentPage &&
          other.lastRootPage == lastRootPage;

  @override
  int get hashCode => Object.hash(currentPage, lastRootPage);
}

/// 主页导航状态容器
final homeStateProvider = NotifierProvider<HomeStateController, HomeState>(
  HomeStateController.new,
);

/// 主页导航状态管理
///
/// 管理当前选中的页面，替代组件内部的 setState。
/// 成员按用途分为两区：上半区为共用的页面状态，
/// 下半区为导航专用（底部导航根页面与子页面返回）。
class HomeStateController extends Notifier<HomeState> {
  @override
  HomeState build() => const HomeState();

  // ================= 共用 =================

  /// 设置当前页面
  ///
  /// 切换到根页面时同时记录来源，供子页面返回时定位。
  void setPage(HomePageEnum page) {
    if (state.currentPage == page) return;
    final HomePageEnum lastRootPage =
        HomeState.rootPages.contains(page) ? page : state.lastRootPage;
    state = state.copyWith(currentPage: page, lastRootPage: lastRootPage);
  }

  /// 通过索引设置页面
  ///
  /// 用于通过数字索引切换页面，索引不存在时回到书架
  void setPageByIndex(int index) {
    final page = HomePageEnum.values.firstWhere(
      (p) => p.pageIndex == index,
      orElse: () => HomePageEnum.bookshelf,
    );
    setPage(page);
  }

  // ================= 移动端专用 =================

  /// 返回最近停留的根页面
  ///
  /// 子页面（云同步、回收站、关于）的返回入口统一走这里，
  /// 无论从哪个根页面进入都能正确回退
  void backToRootPage() => setPage(state.lastRootPage);
}