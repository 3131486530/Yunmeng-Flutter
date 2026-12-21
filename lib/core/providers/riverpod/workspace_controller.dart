import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/custom_highlight_controller.dart';
import 'package:yunmeng/core/providers/riverpod/outline_keyword_controller.dart';
import 'package:yunmeng/core/providers/workspace_provider.dart';

/// 工作区状态快照（不可变）
///
/// 工作区状态体量极大（正文编辑、标签页、侧边栏、会话追踪等），不适合逐字段
/// 拷贝进快照，因此这里只发布「当前工作区实例 + 修订号」：实例依旧由
/// [WorkspaceProvider] 承载，每次该实例发出通知时修订号自增，依赖
/// `ref.watch(workspaceStateProvider)` 的组件随之重建，语义等价于迁移前的
/// `ref.watch(workspaceStateProvider).instance`。
@immutable
class WorkspaceSnapshot {
  const WorkspaceSnapshot({this.workspace, this.revision = 0});

  /// 当前工作区实例，页面未挂载（[WorkspaceController.attach] 之前）时为 null
  final WorkspaceProvider? workspace;

  /// 修订号：工作区每次通知都会自增，用于触发依赖方重建
  final int revision;

  /// 是否已挂载工作区实例
  bool get isAttached => workspace != null;

  /// 当前工作区实例，未挂载时抛出明确错误，避免调用方拿到 null 后延迟崩溃
  WorkspaceProvider get instance {
    final WorkspaceProvider? current = workspace;
    if (current == null) {
      throw StateError('工作区尚未初始化：需在 WorkspacePage 挂载后才能访问工作区状态');
    }
    return current;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorkspaceSnapshot &&
          other.revision == revision &&
          identical(other.workspace, workspace);

  @override
  int get hashCode => Object.hash(identityHashCode(workspace), revision);
}

/// 工作区控制器
///
/// 保留迁移前的页面级生命周期：进入工作区时 [attach] 创建实例，退出时
/// [detach] 释放（等价原先挂在 WorkspacePage 上的 ChangeNotifierProvider）。
class WorkspaceController extends Notifier<WorkspaceSnapshot> {
  WorkspaceProvider? _workspace;
  int _revision = 0;

  /// 容器释放后不再回写状态
  bool _containerDisposed = false;

  @override
  WorkspaceSnapshot build() {
    ref.onDispose(() {
      _containerDisposed = true;
      _release();
    });
    return const WorkspaceSnapshot();
  }

  /// 当前工作区实例（未挂载时抛错）
  WorkspaceProvider get workspace => state.instance;

  /// 进入工作区：创建实例并接管其通知
  void attach() {
    if (_workspace != null) return;
    final WorkspaceProvider created = WorkspaceProvider();
    _workspace = created;
    created.onChanged = _handleWorkspaceChanged;
    // 工作区内部持有自定义高亮服务，实例创建后把它挂到独立的高亮控制器上，
    // 让高亮配置变更走 Riverpod 通知，而不是混在工作区的整体刷新里
    ref.read(customHighlightProvider.notifier).attach(created.customHighlightService);
    ref.read(outlineKeywordProvider.notifier).attach(created.outlineKeywordService);
    _publish();
  }

  /// 退出工作区：释放实例（等价原页面级 provider 的 dispose）
  void detach() => _release();

  void _handleWorkspaceChanged() => _publish();

  void _publish() {
    if (_containerDisposed) return;
    state = WorkspaceSnapshot(workspace: _workspace, revision: ++_revision);
  }

  void _release() {
    final WorkspaceProvider? current = _workspace;
    if (current == null) return;
    // 容器已释放时不能再读写其它 provider，只做本地摘除
    if (!_containerDisposed) {
      ref.read(customHighlightProvider.notifier).detach();
      ref.read(outlineKeywordProvider.notifier).detach();
    }
    _workspace = null;
    current.dispose();
    _publish();
  }
}

/// 工作区全局 Provider（由根部 ProviderScope 提供）
///
/// 命名刻意与各页面中的局部变量 `workspaceProvider` 区分，避免作用域内遮蔽。
final NotifierProvider<WorkspaceController, WorkspaceSnapshot>
workspaceStateProvider =
    NotifierProvider<WorkspaceController, WorkspaceSnapshot>(
      WorkspaceController.new,
    );