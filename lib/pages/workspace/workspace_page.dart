import 'dart:async';
import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/settings_controller.dart';
import 'package:yunmeng/core/providers/workspace_provider.dart';
import 'package:yunmeng/core/providers/window_provider.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/utils/tab_close_guard.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/core/utils/word_count_utils.dart';
import 'package:yunmeng/shared/dialogs/word_count_dialog.dart';
import 'package:yunmeng/shared/widgets/mobile_contents_card_scope.dart';
import 'package:yunmeng/pages/workspace/editor/utils/shortcut_catalog.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';
import 'left_sidebar/left_sidebar.dart';
import 'right_sidebar/right_sidebar.dart';
import 'editor/editor_container.dart';
import 'editor/outline_editor.dart';
import 'widgets/cloud_sync_status_icon.dart';
import 'widgets/mobile_workspace_app_bar.dart';
import 'widgets/mobile_quick_input_bar.dart';
import 'widgets/mobile_outline_toolbar.dart';
import 'package:yunmeng/core/providers/riverpod/workspace_controller.dart';

/// 工作台页面
class WorkspacePage extends StatelessWidget {
  // 书籍ID，从书架传过来
  final String bookId;

  // 主窗口ID（用于向主窗口发送消息）

  // 同窗口模式下的书籍保存回调（保存章节后通知书架刷新）
  final VoidCallback? onBookSaved;

  const WorkspacePage({super.key, required this.bookId, this.onBookSaved});

  @override
  Widget build(BuildContext context) {
    // 工作区状态统一由 workspaceStateProvider 提供，
    // 实例的创建与释放在 _WorkspaceContentState 的 attach/detach 中完成
    return _WorkspaceContent(bookId: bookId, onBookSaved: onBookSaved);
  }
}

// 工作台内容组件
class _WorkspaceContent extends ConsumerStatefulWidget {
  // 书籍ID
  final String bookId;

  // 主窗口ID（用于向主窗口发送消息）

  // 同窗口模式下的书籍保存回调（保存章节后通知书架刷新）
  final VoidCallback? onBookSaved;

  const _WorkspaceContent({required this.bookId, this.onBookSaved});

  @override
  ConsumerState<_WorkspaceContent> createState() => _WorkspaceContentState();
}

class _WorkspaceContentState extends ConsumerState<_WorkspaceContent> with WidgetsBindingObserver {
  // 上一次已知的可用宽度，避免重复更新
  double _lastKnownWidth = 0;

  // 工作区控制器引用，dispose 时用来释放本次工作区实例
  WorkspaceController? _workspaceController;

  // 软键盘当前是否弹出
  // 只记录显示状态而非键盘高度：键盘升降过程中内边距逐帧变化，
  // 若布局直接依赖内边距，整个工作台会在动画期间逐帧重建，导致掉帧且界面跟不上键盘
  bool _keyboardVisible = false;

  // 移动端右抽屉的 Scaffold 控制器，用于将右侧面板状态同步到抽屉开合
  final GlobalKey<ScaffoldState> _mobileScaffoldKey = GlobalKey<ScaffoldState>();

  // 移动端右抽屉是否已完成首次状态同步
  // 首次同步只校正面板状态，不自动弹出抽屉
  bool _mobileRightDrawerSynced = false;

  // 移动端目录浮动卡片是否打开，用于同步顶部目录入口的选中高亮
  bool _isMobileContentsCardOpen = false;

  // 移动端右侧面板浮动卡片是否打开：驱动返回键收起与关闭后的状态回写
  bool _isMobileRightPanelCardOpen = false;

  // 卡片正在异步弹出，避免同一帧内重复打开
  bool _isMobileRightPanelCardOpening = false;

  // 编辑区卡片的缓存实例及构建依据
  // 键盘弹出动画期间，Scaffold 会逐帧缩小 body 的可用高度并触发 LayoutBuilder 重建，
  // 复用同一份实例可让框架只重新布局编辑区，而不重建整棵编辑器子树
  Widget? _cachedEditorCard;
  bool _cachedEditorCardHideTabBar = false;
  bool _cachedEditorCardIsFullscreen = false;
  Color? _cachedEditorCardSurface;

  // 移动端左侧目录抽屉占屏幕宽度的比例
  static const double _mobileDrawerWidthFactor = 0.75;

  // 移动端右侧面板抽屉占屏幕宽度的比例
  static const double _mobileRightDrawerWidthFactor = 0.75;

  // 移动端抽屉的浮动边距：与工具卡片的 screenMargin 完全一致（16）
  static const double _mobileDrawerFloatMargin = 16;

  // 移动端抽屉的圆角半径：与工具卡片 Material 的 borderRadius 完全一致（18）
  static const double _mobileDrawerOuterRadius = 18;

  // 移动端抽屉的材质抬升高度：与工具卡片 Material 的 elevation 完全一致（8）
  static const double _mobileDrawerElevation = 8;

  // 注册到焦点管理器的按键提前拦截回调
  // 保存同一份引用，便于在 dispose 时精确移除
  late final KeyEventResult Function(KeyEvent) _earlyKeyHandler = _handleEarlyKeyEvent;

  @override
  void initState() {
    super.initState();
    // 进入工作区即创建本次工作区实例（等价迁移前页面级 ChangeNotifierProvider）
    final WorkspaceController? controller = ref.read(workspaceStateProvider.notifier);
    _workspaceController = controller;
    controller?.attach();
    // 监听窗口度量变化，仅用于跟踪软键盘的显示状态
    WidgetsBinding.instance.addObserver(this);
    // 全屏模式下的退出按键需在焦点分发前拦截
    // 编辑器内部绑定了 ESC 快捷键并在获取焦点时消费该按键，
    // 只有在分发前处理，才能保证正文或大纲编辑器聚焦时 ESC 依然有效
    FocusManager.instance.addEarlyKeyEventHandler(_earlyKeyHandler);
    // 初始化工作台数据
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;

      final workspaceProvider = ref.read(workspaceStateProvider).instance;

      unawaited(
        workspaceProvider.initialize(
          widget.bookId,
          onBookSaved: widget.onBookSaved,
        ),
      );

    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 挂载或窗口尺寸变化时同步键盘显示状态
    _keyboardVisible = View.of(context).viewInsets.bottom > 0;
    // 监听窗口宽度变化，更新可用宽度并自动调整边栏
    // 仅依赖尺寸一项，键盘内边距变化不会触发本页面重建
    final availableWidth = MediaQuery.sizeOf(context).width;
    if (_lastKnownWidth != availableWidth) {
      _lastKnownWidth = availableWidth;
      // 延迟到当前 build 帧结束后再更新，避免在 build 阶段调用 notifyListeners 导致报错
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ref.read(workspaceStateProvider).instance.updateAvailableWidth(availableWidth);
        }
      });
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    // 工作台布局只在移动端跟踪软键盘
    
    // 度量变化当帧布局尚未完成，键盘高度需等布局结束后读取
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final bool isVisible = View.of(context).viewInsets.bottom > 0;
      // 仅在显示状态切换时重建，键盘动画期间的连续变化被合并掉
      if (isVisible != _keyboardVisible) {
        setState(() => _keyboardVisible = isVisible);
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    FocusManager.instance.removeEarlyKeyEventHandler(_earlyKeyHandler);
    super.dispose();
    // 退出工作区：释放本次工作区实例（等价迁移前页面级 provider 的 dispose）
    _workspaceController?.detach();
    _workspaceController = null;
  }

  @override
  Widget build(BuildContext context) {
    // 底部信息栏等设置变化后需即时应用到布局
    ref.watch(settingsProvider.select((state) => state.revision));
    // 移动端采用编辑区全屏 + 左右抽屉的布局
    {
      return _buildMobileLayout(context);
    }

  }

  /// 在焦点分发前拦截按键
  ///
  /// 仅处理全屏模式下的 ESC，用于退出编辑区全屏；其余按键交回正常分发流程
  KeyEventResult _handleEarlyKeyEvent(KeyEvent event) {
    if (!mounted) return KeyEventResult.ignored;
    // 只响应按下与长按重复，抬起事件不影响退出逻辑
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.escape) return KeyEventResult.ignored;

    final WorkspaceProvider provider = ref.read(workspaceStateProvider).instance;
    if (!provider.isEditorFullscreen) return KeyEventResult.ignored;

    _toggleEditorFullscreen();
    return KeyEventResult.handled;
  }

  /// 切换编辑区全屏模式
  void _toggleEditorFullscreen() {
    final WorkspaceProvider provider = ref.read(workspaceStateProvider).instance;
    _setEditorFullscreen(!provider.isEditorFullscreen);
  }

  /// 设置编辑区全屏模式
  ///
  /// 界面元素隐藏与系统窗口全屏同步切换，使编辑区铺满整个屏幕
  void _setEditorFullscreen(bool fullscreen) {
    ref.read(workspaceStateProvider).instance.setEditorFullscreen(fullscreen);
    ref.read(windowProvider).setFullScreen(fullscreen);

    // 进入全屏后界面元素全部隐藏，通过浮动提示告知退出方式
    if (fullscreen) {
      SnackBarService.show(context, '已进入全屏，按 Esc 或 $editorFullscreenShortcutKeys 退出');
    }
  }

  /// 在顶部操作栏下方弹出移动端目录浮动卡片
  ///
  /// 目录不再以整高抽屉滑出，改为与工具卡片、格式设置卡片同款的自定义浮动卡片：
  /// 卡片贴在顶部操作栏下方、左侧留 16 的浮动边距，surface 底色 + elevation 8 + 18 圆角；
  /// 遮罩透明使正文保持可见，点击卡片之外的区域仅关闭卡片，收起后把光标还给编辑器
  Future<void> _openMobileContentsCard() async {
    if (_isMobileContentsCardOpen) return;

    final colorScheme = Theme.of(context).colorScheme;
    final screenSize = MediaQuery.sizeOf(context);
    // 顶部系统状态栏高度取窗口视图的原始内边距，避免键盘开合引起卡片位置跳动
    final topInset = View.of(context).padding.top / View.of(context).devicePixelRatio;
    // 卡片顶端对齐顶部操作栏下边缘，留 8 的呼吸距离
    final cardTop = topInset + MobileWorkspaceAppBar.contentHeight + 8;
    // 宽度沿用目录占屏 75% 的观感，同时保证左右各留 16 的浮动边距
    final cardWidth = math.min(
      screenSize.width * _mobileDrawerWidthFactor,
      screenSize.width - _mobileDrawerFloatMargin * 2,
    );
    // 高度取顶栏以下的剩余空间，内容超出时由面板内部滚动
    final cardHeight = math.max(200.0, screenSize.height - cardTop - _mobileDrawerFloatMargin);

    setState(() => _isMobileContentsCardOpen = true);
    await showGeneralDialog<void>(
      transitionDuration: Duration.zero,
      context: context,
      barrierDismissible: true,
      // 与格式设置卡片一致：遮罩全透明，层次由卡片底色与投影表达
      barrierColor: Colors.transparent,
      barrierLabel: '关闭目录',
      pageBuilder: (dialogContext, _, _) => Stack(
        children: [
          Positioned(
            left: _mobileDrawerFloatMargin,
            top: cardTop,
            width: cardWidth,
            height: cardHeight,
            child: Material(
              color: colorScheme.surface,
              elevation: _mobileDrawerElevation,
              borderRadius: BorderRadius.circular(_mobileDrawerOuterRadius),
              clipBehavior: Clip.antiAlias,
              // 卡片内容加绘制隔离：开合只改变浮层位置，无需重绘目录列表
              child: RepaintBoundary(
                // 面板里「打开章节后收起目录」仍能生效
                child: MobileContentsCardScope(
                  onClose: () => Navigator.of(dialogContext).pop(),
                  child: const LeftSidebar(forceExpanded: true),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    if (!mounted) return;
    setState(() => _isMobileContentsCardOpen = false);
    // 卡片收起后把光标还给编辑器：翻目录会打断输入，关闭后应能直接继续写
    ref.read(workspaceStateProvider).instance.restoreEditorFocus();
  }

  /// 在右侧弹出属性与工具面板的浮动卡片
  ///
  /// 与目录卡片同一套形态：贴在顶部操作栏下方、右侧留 16 的浮动边距，
  /// surface 底色 + elevation 8 + 18 圆角；遮罩透明，点击卡片之外仅收起面板。
  /// 面板内的关闭按钮仍然只调用 provider.closeRightSidebar()，
  /// 由卡片内的监听翻译成一次弹窗关闭，避免面板状态与浮层脱节。
  Future<void> _openMobileRightPanelCard() async {
    if (_isMobileRightPanelCardOpen || _isMobileRightPanelCardOpening) return;
    _isMobileRightPanelCardOpening = true;

    // 弹窗路由不在工作台 Provider 之下，先取出面板依赖的状态，在卡片内重新提供
    final WorkspaceProvider workspaceProvider = ref.read(workspaceStateProvider).instance;
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final Size screenSize = MediaQuery.sizeOf(context);
    // 顶部系统状态栏高度取窗口视图的原始内边距，避免键盘开合引起卡片位置跳动
    final double topInset = View.of(context).padding.top / View.of(context).devicePixelRatio;
    // 卡片顶端对齐顶部操作栏下边缘，留 8 的呼吸距离
    final double cardTop = topInset + MobileWorkspaceAppBar.contentHeight + 8;
    // 宽度沿用面板占屏 75% 的观感，同时保证左右各留 16 的浮动边距
    final double cardWidth = math.min(
      screenSize.width * _mobileRightDrawerWidthFactor,
      screenSize.width - _mobileDrawerFloatMargin * 2,
    );
    // 高度取顶栏以下的剩余空间，内容超出时由面板内部滚动
    final double cardHeight = math.max(200.0, screenSize.height - cardTop - _mobileDrawerFloatMargin);
    // 卡片靠右对齐，与目录卡片形成左右对称的浮动边距
    final double cardLeft = screenSize.width - _mobileDrawerFloatMargin - cardWidth;

    if (!workspaceProvider.isRightSidebarExpanded) {
      workspaceProvider.openRightSidebar(workspaceProvider.rightSidebarType);
    }
    setState(() => _isMobileRightPanelCardOpen = true);
    await showGeneralDialog<void>(
      transitionDuration: Duration.zero,
      context: context,
      barrierDismissible: true,
      // 与目录卡片一致：遮罩全透明，层次由卡片底色与投影表达
      barrierColor: Colors.transparent,
      barrierLabel: '关闭面板',
      pageBuilder: (dialogContext, _, _) => Stack(
        children: [
          Positioned(
            left: cardLeft,
            top: cardTop,
            width: cardWidth,
            height: cardHeight,
            child: Material(
              color: colorScheme.surface,
              elevation: _mobileDrawerElevation,
              borderRadius: BorderRadius.circular(_mobileDrawerOuterRadius),
              clipBehavior: Clip.antiAlias,
              // 卡片内容加绘制隔离：开合只改变浮层位置，无需重绘面板列表
              child: RepaintBoundary(
                child: Consumer(
                  // 面板内的关闭按钮只改工作区状态，这里据此收起浮层
                  builder: (BuildContext context, WidgetRef dialogRef, Widget? child) {
                    dialogRef.listen<bool>(
                      workspaceStateProvider.select(
                        (snapshot) => snapshot.instance.isRightSidebarExpanded,
                      ),
                      (bool? previous, bool next) {
                        if (next) return;
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (!dialogContext.mounted) return;
                          if (!_isMobileRightPanelCardOpen) return;
                          Navigator.of(dialogContext).pop();
                        });
                      },
                    );
                    return child ?? const SizedBox.shrink();
                  },
                  child: const RightSidebar(forceExpanded: true),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    _isMobileRightPanelCardOpening = false;
    if (!mounted) return;
    setState(() => _isMobileRightPanelCardOpen = false);
    // 遮罩点击与系统返回只收起浮层，面板状态需要在这里同步归零
    final WorkspaceProvider provider = ref.read(workspaceStateProvider).instance;
    if (provider.isRightSidebarExpanded) provider.closeRightSidebar();
    // 面板收起后把光标还给编辑器，关闭面板后可继续写作
    provider.restoreEditorFocus();
  }

  /// 构建移动端布局：编辑区全屏，目录以浮动卡片弹出，属性面板收纳为右侧抽屉
  Widget _buildMobileLayout(BuildContext context) {
    final workspaceProvider = ref.watch(workspaceStateProvider).instance;
    final colorScheme = Theme.of(context).colorScheme;
    // 右侧面板的开合与右抽屉保持同步
    _scheduleMobileRightPanelCard(workspaceProvider.isRightSidebarExpanded);

    // 横屏且输入法弹出时进入沉浸编辑：顶部操作栏与标签页栏一并收起，
    // 避免两层固定栏与键盘上方的工具栏互相挤压，同时让正文可见区域最大化；
    // 键盘收起后两层固定栏自动恢复
    final bool immersiveEditing = MediaQuery.orientationOf(context) == Orientation.landscape && _keyboardVisible;

    // 顶部系统状态栏高度：取窗口视图的原始内边距，
    // 避免依赖会随键盘升降变化的应用内边距而触发重建
    final double topInset = View.of(context).padding.top / View.of(context).devicePixelRatio;

    return PopScope(
      // 拦截系统返回键，交由 _handleMobileBack 处理，避免直接退出应用
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _handleMobileBack();
      },
      child: Scaffold(
        key: _mobileScaffoldKey,
        backgroundColor: colorScheme.secondaryContainer,
        // 左侧目录与右侧属性/工具面板都已改为浮动卡片，不再有抽屉滑出，
        // 遮罩保持透明：层次由卡片底色与投影表达，正文始终可见
        drawerScrimColor: Colors.transparent,
        // 常规状态下应用界面延伸到系统状态栏后方，由顶部操作栏自行避让系统状态栏；
        // 沉浸编辑时顶部操作栏已收起，改由下方 AnimatedPadding 避让，避免正文被系统状态栏压住。
        // 底部间距交由下方状态栏自行避让系统导航栏，此处不再重复避让
        body: SafeArea(
          top: false,
          bottom: false,
          // 正文区域加绘制隔离：抽屉滑出与收回期间正文保持静止，可直接复用已缓存的图层
          child: RepaintBoundary(
            // 屏蔽键盘内边距对子树的影响，避免整个编辑区在键盘动画期间逐帧重建
            child: _KeyboardStableMediaQuery(
              child: AnimatedPadding(
                // 沉浸编辑时补上系统状态栏高度，与顶部操作栏的收起动画同步，全程无跳动
                duration: Duration.zero,
                curve: Curves.easeOut,
                padding: EdgeInsets.only(top: immersiveEditing ? topInset : 0),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    // 键盘上方工具栏可占用的最大高度：扣除顶部操作栏（含其状态栏安全区）后的剩余高度。
                    // 沉浸编辑时顶部操作栏已收起，无需扣减；横屏等纵向空间紧张的场景下
                    // 工具栏会被压缩到该上限内，保证整列布局不溢出
                    final double chromeHeight =
                        immersiveEditing ? 0.0 : MobileWorkspaceAppBar.contentHeight + topInset;
                    final double barsMaxHeight = math.max(0.0, constraints.maxHeight - chromeHeight);

                    return Column(
                      children: [
                        // 顶部操作栏（自定义，不占用 Scaffold 的 appBar 槽位）
                        // 移动端横屏输入法弹出时收起，把纵向空间全部让给编辑区；
                        // 占满整宽由外层 SizedBox 保证，使收起/恢复动画只发生在纵向
                        SizedBox(
                          width: double.infinity,
                          child: AnimatedSize(
                            duration: Duration.zero,
                            curve: Curves.easeOut,
                            alignment: Alignment.topCenter,
                            child: immersiveEditing
                                ? const SizedBox.shrink()
                                // 监听专用的历史状态通知器，仅刷新撤销/恢复按钮的禁用态
                                // 槽位图标依赖的工作台状态由所在 build 的 ref.watch 驱动刷新
                                : ListenableBuilder(
                                    listenable: workspaceProvider.editHistoryNotifier,
                                    builder: (context, _) {
                                      final chapterTab = workspaceProvider.chapterSlotTab;
                                      final settingTab = workspaceProvider.settingSlotTab;
                                      final currentTab = workspaceProvider.currentTab;

                                      return MobileWorkspaceAppBar(
                                        onBack: _handleBackToShelf,
                                        onUndo: workspaceProvider.undo,
                                        onRedo: workspaceProvider.redo,
                                        canUndo: workspaceProvider.canUndo,
                                        canRedo: workspaceProvider.canRedo,
                                        onContents: _openMobileContentsCard,
                                        isContentsSelected: _isMobileContentsCardOpen,
                                        // 章节槽位（含章节历史备份预览）
                                        chapterSlot: chapterTab == null
                                            ? null
                                            : (
                                                title: chapterTab.title,
                                                isActive: currentTab?.id == chapterTab.id,
                                                isModified: chapterTab.isModified,
                                              ),
                                        // 设定位（含设定项历史备份预览）
                                        settingSlot: settingTab == null
                                            ? null
                                            : (
                                                title: settingTab.title,
                                                isActive: currentTab?.id == settingTab.id,
                                                isModified: settingTab.isModified,
                                              ),
                                        onSwitchChapter: chapterTab == null
                                            ? null
                                            : () => workspaceProvider.switchToTabById(chapterTab.id),
                                        onSwitchSetting: settingTab == null
                                            ? null
                                            : () => workspaceProvider.switchToTabById(settingTab.id),
                                      );
                                    },
                                  ),
                          ),
                        ),

                        // 编辑区占满剩余空间（移动端标签栏已隐藏，标签切换交由顶栏槽位图标）
                        Expanded(child: _buildEditorCard(context, hideTabBar: true)),

                        // 键盘上方的快捷输入栏（键盘弹出时显示）
                        ConstrainedBox(
                          constraints: BoxConstraints(maxHeight: barsMaxHeight),
                          child: const MobileQuickInputBar(),
                        ),

                        // 键盘上方的大纲编辑器工具栏（键盘弹出或节点批量选择模式下显示）
                        // 与快捷输入栏分属不同类型的标签页，同一时刻只会显示其中一个
                        ConstrainedBox(
                          constraints: BoxConstraints(maxHeight: barsMaxHeight),
                          child: const MobileOutlineToolbar(),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),

        // 底部状态栏（精简信息，仅保留保存状态与字数）
        // 固定在屏幕底部，键盘弹出时由输入法直接覆盖，不随输入法上移
        // 底部信息栏可在「其他设置」中关闭
        bottomNavigationBar: SettingsService.instance.bottomStatusBarEnabled
            ? SafeArea(
                top: false,
                child: _buildMobileBottomStatusBar(context),
              )
            : null,
      ),
    );
  }

  /// 右侧面板展开状态变化时弹出浮动卡片
  ///
  /// 工具栏按钮、快捷键与面板内的关闭按钮都只改 Provider 状态，
  /// 这里把「状态为展开但卡片尚未打开」翻译成一次卡片弹出；
  /// 关闭方向交给卡片内部的监听处理，避免与弹窗自身的收起重复。
  void _scheduleMobileRightPanelCard(bool expanded) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;

      // 首次同步：进入工作台时不自动弹出面板，
      // 把从缓存恢复的展开状态归零，使其与关闭状态的卡片保持一致
      if (!_mobileRightDrawerSynced) {
        _mobileRightDrawerSynced = true;
        if (expanded) ref.read(workspaceStateProvider).instance.closeRightSidebar();
        return;
      }

      if (!expanded) return;
      if (_isMobileRightPanelCardOpen || _isMobileRightPanelCardOpening) return;
      unawaited(_openMobileRightPanelCard());
    });
  }

  /// 构建编辑器卡片
  ///
  /// [hideTabBar] 为 true 时收起编辑区内部的标签页栏（移动端始终收起，改由顶栏槽位图标切换）
  /// [isFullscreen] 为 true 时为编辑区全屏模式，卡片铺满整窗且不保留外边距与圆角
  Widget _buildEditorCard(BuildContext context, {bool hideTabBar = false, bool isFullscreen = false}) {
    final Color surface = Theme.of(context).colorScheme.surface;
    // 移动端与全屏模式都让编辑区铺满可用区域：不保留外边距与圆角。
    // 原左右外边距为 left 2 / right 4，在深色主题下会露出父级底色，
    // 且左右宽度不等，视觉上右侧缝隙约为左侧两倍。
    // 构建依据未变时复用上一次的实例，使父级因约束变化重建时不连带重建编辑器子树
    if (_cachedEditorCard != null &&
        _cachedEditorCardHideTabBar == hideTabBar &&
        _cachedEditorCardIsFullscreen == isFullscreen &&
        _cachedEditorCardSurface == surface) {
      return _cachedEditorCard!;
    }
    _cachedEditorCardHideTabBar = hideTabBar;
    _cachedEditorCardIsFullscreen = isFullscreen;
    _cachedEditorCardSurface = surface;

    return _cachedEditorCard = Container(
      margin: EdgeInsets.zero,
      decoration: BoxDecoration(color: surface),
      // 裁剪子组件，确保圆角生效
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Expanded(child: EditorContainer(hideTabBar: hideTabBar)),
        ],
      ),
    );
  }

  /// 构建底部状态栏（移动端）
  ///
  /// 精简信息以防窄屏溢出：左侧显示当前文件信息（最多占状态栏一半宽度），
  /// 右侧保留主题数与字数统计
  Widget _buildMobileBottomStatusBar(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final workspaceProvider = ref.watch(workspaceStateProvider).instance;
    final currentTab = workspaceProvider.currentTab;

    return Container(
      height: 28,
      margin: const EdgeInsets.fromLTRB(2, 0, 2, 2),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(color: colorScheme.surface, borderRadius: BorderRadius.circular(6)),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 左侧文件信息最多占用状态栏一半宽度，剩余空间留给右侧统计
          final double halfWidth = constraints.maxWidth / 2;

          return Row(
            children: [
              // 左侧：当前文件信息（实时同步开启时图标反映云同步状态，过长时省略号截断，整块信息悬停显示状态说明）
              Expanded(
                // 自动保存完成后全局不再通知，这里单独监听保存状态通知器刷新
                child: ListenableBuilder(
                  listenable: workspaceProvider.tabSavedStateNotifier,
                  builder: (context, _) => CloudSyncStatusTooltip(
                    hasPendingLocalEdits: currentTab?.isModified ?? false,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: halfWidth),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CloudSyncStatusIcon(
                              size: 14,
                              hasPendingLocalEdits: currentTab?.isModified ?? false,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                currentTab?.title ?? '未打开文件',
                                style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),

              const SizedBox(width: 12),

              // 大纲标签页额外显示主题数，正文标签页仅显示字数
              if (currentTab?.usesOutlineEditor ?? false) ...[
                // 监听专用的字数通知器，主题数变化时仅重建此区域
                ListenableBuilder(
                  listenable: workspaceProvider.wordCountNotifier,
                  builder: (context, _) => Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.account_tree_outlined, size: 14),
                      const SizedBox(width: 4),
                      Text('主题：${currentTab?.topicCount ?? 0}', style: context.bodySmall),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
              ],

              // 右侧：字数统计
              _buildWordCountIndicator(context, workspaceProvider, currentTab),
            ],
          );
        },
      ),
    );
  }

  /// 构建字数统计指示（点击可打开详细字数统计弹窗）
  ///
  /// 通过 ListenableBuilder 监听专用的字数通知器，编辑器内容变化时仅重建此区域；
  /// 内部再以 ValueListenableBuilder 监听选中字数变化，避免整个状态栏与编辑器重建
  Widget _buildWordCountIndicator(BuildContext context, WorkspaceProvider provider, EditorTab? currentTab) {
    return ListenableBuilder(
      listenable: provider.wordCountNotifier,
      builder: (context, _) {
        // 获取当前章节字数
        final currentWordCount = currentTab?.wordCount ?? 0;
        // 获取选中字数通知器（为空时直接显示总字数，无需监听）
        final selectedWordCountNotifier = currentTab?.selectedWordCountNotifier;

        return MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: () => _showWordCountDialog(context, provider),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.text_fields, size: 14),
                const SizedBox(width: 4),
                if (selectedWordCountNotifier == null)
                  Text('字数：$currentWordCount 字', style: context.bodySmall)
                else
                  ValueListenableBuilder<int>(
                    valueListenable: selectedWordCountNotifier,
                    builder: (context, selectedWordCount, _) {
                      final wordCountText = selectedWordCount > 0
                          ? '字数：$selectedWordCount/$currentWordCount 字'
                          : '字数：$currentWordCount 字';
                      return Text(wordCountText, style: context.bodySmall);
                    },
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 显示字数统计弹窗
  ///
  /// 小说标签页取文本控制器内容，设定项标签页没有控制器，
  /// 需从大纲节点树导出纯文本，否则点击字数不会弹出统计。
  Future<void> _showWordCountDialog(
    BuildContext context,
    WorkspaceProvider provider,
  ) async {
    final currentTab = provider.currentTab;
    if (currentTab == null) return;

    final String text;
    if (currentTab.usesOutlineEditor) {
      final state = currentTab.editorKey.currentState;
      if (state is! OutlineEditorState) return;
      text = state.serializeToText();
    } else {
      final controller = currentTab.textController;
      if (controller == null) return;
      text = controller.text;
    }

    // 获取详细字数统计（长章节在后台 isolate 计算，避免点击后界面卡顿）
    final result = await WordCountUtils.countWordsDetailAsync(text);
    if (!context.mounted) return;

    await showWordCountCard(
      context: context,
      result: result,
      chapterTitle: currentTab.title,
    );
    if (!mounted) return;
    // 卡片收起后把光标还给编辑器，点完统计可以接着写
    provider.restoreEditorFocus();
  }

  /// 离开前确认未保存内容并保存光标与会话；返回 false 表示取消
  Future<bool> _confirmBeforeLeaving({
    required String title,
    required String descriptionTemplate,
  }) async {
    if (!mounted) return false;
    // 在 async gap 之前捕获 provider 引用，避免跨 async gap 使用 BuildContext
    final provider = ref.read(workspaceStateProvider).instance;
    final shouldLeave = await TabCloseGuard.confirmCloseWindow(
      context: context,
      provider: provider,
      title: title,
      descriptionTemplate: descriptionTemplate,
      saveText: '保存',
    );
    if (!shouldLeave) return false;
    await provider.saveAllCursorPositions();
    await provider.saveTabSession();
    return true;
  }

  /// 返回书架
  /// 返回前若存在未保存内容，弹窗让用户选择保存/不保存/取消
  Future<void> _handleBackToShelf() async {
    final shouldReturn = await _confirmBeforeLeaving(
      title: '返回书架',
      descriptionTemplate: '有 {n} 个标签页的修改尚未保存，是否在返回前保存？',
    );
    if (!shouldReturn || !mounted) return;

    // 返回前补齐节流窗口内尚未推送的书架刷新，
    // 保证书架上的最近编辑时间与字数立刻是最新的
    ref.read(workspaceStateProvider).instance.flushBookshelfRefresh();

    // 移动端工作台以 push 方式打开，返回时弹出当前页面以播放反向切换动效；
    // 工作台为唯一页面时无页面可弹出，直接跳转到书架
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
  }

  /// 处理移动端系统返回键
  ///
  /// 浮动卡片打开时优先收起卡片，与系统返回键的常规行为一致；
  /// 否则走与顶部返回按钮相同的流程返回书架（含未保存内容的确认）
  void _handleMobileBack() {
    // 目录卡片与右侧面板卡片都是独立弹窗路由，系统返回键会先收起它们；
    // 这里兜底处理卡片仍标记为打开的情况，避免直接退出工作台
    if (_isMobileContentsCardOpen || _isMobileRightPanelCardOpen) {
      Navigator.of(context).maybePop();
      return;
    }
    _handleBackToShelf();
  }

}

/// 键盘无关的 MediaQuery 包装
///
/// 软键盘升降时窗口内边距与底部安全区会逐帧变化，子树中依赖 MediaQuery 的组件
/// 会在键盘动画期间逐帧重建，既造成掉帧也让界面跟不上键盘。
/// 正文区域只关心自身排版、不需要键盘内边距，因此这里把键盘相关字段固定为
/// 键盘收起时的取值，使其在键盘升降期间保持稳定。
class _KeyboardStableMediaQuery extends StatefulWidget {
  /// 被包裹的子树
  final Widget child;

  const _KeyboardStableMediaQuery({required this.child});

  @override
  State<_KeyboardStableMediaQuery> createState() => _KeyboardStableMediaQueryState();
}

class _KeyboardStableMediaQueryState extends State<_KeyboardStableMediaQuery> {
  /// 键盘收起时的底部安全区高度
  double _bottomPadding = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final MediaQueryData data = MediaQuery.of(context);
    // 仅在键盘收起时记录：键盘弹出后底部安全区被输入法覆盖，此时取值不再有效
    if (data.viewInsets.bottom <= 0) {
      _bottomPadding = data.padding.bottom;
    }
  }

  @override
  Widget build(BuildContext context) {
    final MediaQueryData data = MediaQuery.of(context);
    return MediaQuery(
      // 清空键盘内边距并还原键盘收起时的底部安全区，使子树不随键盘升降重建
      data: data.copyWith(
        viewInsets: EdgeInsets.zero,
        padding: data.padding.copyWith(bottom: _bottomPadding),
      ),
      child: widget.child,
    );
  }
}
