import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/workspace_controller.dart';
import 'package:yunmeng/core/providers/workspace_provider.dart';

/// 工作区状态的切片订阅
///
/// [workspaceStateProvider] 的修订号在任意一次工作区通知后都会自增（保存、
/// 查找刷新、搜索结果分批到达、标签操作等都会触发），直接监听整个 provider
/// 会让订阅方在所有通知后无条件重建。这里把监听收窄到订阅方真正读取的字段：
/// 切片按 `==` 比较（对象字段按引用比较），切片不变则不重建。
///
/// 原地更新的容器字段（搜索结果列表等）对象引用恒定，切片比较无法感知
/// 变化；需要跟随这类字段时，把 provider 上对应的显式计数（如 searchStamp、
/// dataStamp）纳入切片。未保存标记、撤销可用态这类信号用专用通知器。
///
/// 选择器收到 null 表示工作区尚未挂载，调用方按未挂载时的默认值处理，
/// 避免在构建期直接抛错。
///
/// 用法（只关心右侧栏展开状态与宽度时）：
/// ```dart
/// ref.watchWorkspaceSlice(
///   (workspace) => (
///     workspace?.isRightSidebarExpanded ?? false,
///     workspace?.rightSidebarWidth ?? 0.0,
///   ),
/// );
/// final provider = ref.read(workspaceStateProvider).instance;
/// ```
extension WorkspaceSliceWatch on WidgetRef {
  T watchWorkspaceSlice<T>(T Function(WorkspaceProvider? workspace) select) {
    return watch(
      workspaceStateProvider.select(
        (WorkspaceSnapshot snapshot) => select(snapshot.workspace),
      ),
    );
  }
}