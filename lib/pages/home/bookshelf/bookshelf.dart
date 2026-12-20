import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/providers/riverpod/bookshelf_controller.dart';
import 'package:yunmeng/core/providers/riverpod/cloud_sync_controller.dart';
import 'package:yunmeng/core/providers/riverpod/home_state_controller.dart';
import 'package:yunmeng/core/providers/riverpod/update_controller.dart';
import 'package:yunmeng/core/providers/riverpod/writing_stats_controller.dart';
import 'package:yunmeng/shared/dialogs/integrity_check_dialog.dart';
import 'widgets/widgets.dart';

/// 书架页面
///
/// 展示用户的书籍列表，包括：
/// - 所有书籍的网格列表，支持拖拽排序
class BookshelfPage extends ConsumerStatefulWidget {
  const BookshelfPage({super.key});

  @override
  ConsumerState<BookshelfPage> createState() => _BookshelfPageState();
}

class _BookshelfPageState extends ConsumerState<BookshelfPage> {
  // 用于控制首帧后才真正渲染拖拽网格，避免在数据加载前就渲染拖拽网格，导致异常行为
  bool _isReady = false;
  @override
  void initState() {
    super.initState();
    // 上次选择稍后处理时，重新进入界面按最新文件状态再次检测并提示
    ref.read(bookshelfProvider.notifier).refreshIntegrityPrompt();
    
    // 首帧渲染完成后的回调
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        setState(() {
          _isReady = true; // 此时窗口大小已彻底固定，可以安全渲染拖拽网格了
        });
      }
    });
  }

  /// 响应云同步状态变化
  ///
  /// 仅在同步结束（轮次增加）时刷新数据，同步进度等信息无需触发刷新
  void _onCloudSyncChanged() {
    if (!mounted) return;

    ref.read(bookshelfProvider.notifier).refresh();
    ref.read(writingStatsProvider.notifier).refresh();
  }

  @override
  Widget build(BuildContext context) {
    // 自动同步会在后台改写数据库，数据落地后重新加载书架与统计数据
    ref.listen<int>(
      cloudSyncProvider.select((snapshot) => snapshot.syncRevision),
      (previous, next) {
        if (previous == next) return;
        _onCloudSyncChanged();
      },
    );

    // 监听书架状态：状态更新时 build 会重新执行
    final state = ref.watch(bookshelfProvider);

    final Widget content;
    if (!state.isInitialized) {
      // 如果数据库还没初始化完，显示 Loading 动画
      content = const Center(child: CircularProgressIndicator());
    } else {
      // 检查是否需要显示数据完整性校验对话框
      // 是否提示由书架状态记录：用户选择稍后处理时，重新进入界面才会再次提示
      if (state.shouldShowIntegrityDialog) {
        final result = state.integrityCheckResult!;
        // 延迟显示对话框，避免在 build 中直接显示
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          if (!mounted || !state.shouldShowIntegrityDialog) return;

          ref.read(bookshelfProvider.notifier).beginIntegrityPrompt();
          final resolved = await showIntegrityCheckDialog(
            context,
            result,
          );
          ref.read(bookshelfProvider.notifier).completeIntegrityPrompt(resolved: resolved);
        });
      }

      final books = state.books;
      final recentBook = state.recentBook;

      if (books.isEmpty || recentBook == null) {
        // 如果没有数据，显示空状态插画
        content = const EmptyBookshelf();
      } else {
        // 数据加载完成，且不是空的，只展示书架网格
        content = Padding(
          // 移动端四周统一 24，避免左右留白不对称
          padding: const EdgeInsets.all(24),
          child: AllBooksGrid(books: books, isReady: _isReady),
        );
      }
    }

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 统计与设置固定在书架右上角，不随书籍网格滚动
          const _BookshelfCornerBar(),
          Expanded(child: content),
        ],
      ),
    );
  }
}

/// 书架右上角的快捷入口
///
/// 统计与设置不再占用底部导航：统计在左、设置在右；
/// 启动检查发现有新版本时，在设置图标上叠加红点提示
class _BookshelfCornerBar extends ConsumerWidget {
  const _BookshelfCornerBar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool hasUpdate = ref.watch(updateProvider).hasUpdate;

    return Padding(
      padding: const EdgeInsets.only(top: 4, right: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          _buildAction(
            context,
            icon: HomePageEnum.stats.icon,
            tooltip: HomePageEnum.stats.title,
            onPressed: () =>
                ref.read(homeStateProvider.notifier).setPage(HomePageEnum.stats),
          ),
          const SizedBox(width: 2),
          _buildAction(
            context,
            icon: HomePageEnum.settings.icon,
            tooltip: HomePageEnum.settings.title,
            showUpdateDot: hasUpdate,
            onPressed: () =>
                ref.read(homeStateProvider.notifier).setPage(HomePageEnum.settings),
          ),
        ],
      ),
    );
  }

  /// 构建单个入口图标
  Widget _buildAction(
    BuildContext context, {
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
    bool showUpdateDot = false,
  }) {
    final Color color = Theme.of(context).colorScheme.onSurfaceVariant;
    return IconButton(
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      icon: Badge(
        isLabelVisible: showUpdateDot,
        smallSize: 8,
        child: Icon(icon, size: 22, color: color),
      ),
      onPressed: onPressed,
    );
  }
}
