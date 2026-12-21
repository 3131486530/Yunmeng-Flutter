import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/models/custom_highlight.dart';
import 'package:yunmeng/core/services/workspace/custom_highlight_service.dart';

/// 自定义高亮状态快照（不可变）
///
/// [CustomHighlightService] 是「每本书一个实例」的工作区内部对象，不挂在
/// Provider 树上，因此这里把服务当前配置整体搬进快照：服务每次发出变更
/// 通知，控制器就重新生成快照，依赖方通过 `ref.watch/ref.listen` 订阅。
@immutable
class CustomHighlightState {
  const CustomHighlightState({
    this.service,
    this.revision = 0,
    this.enabled = false,
    this.groups = const <CustomHighlightGroup>[],
    this.items = const <CustomHighlightItem>[],
    this.lastSaveSucceeded = true,
  });

  /// 当前书籍的自定义高亮服务，未挂载（进入工作区载书前）时为 null
  final CustomHighlightService? service;

  /// 配置修订号：服务每次通知都会递增，用于触发依赖方重建
  final int revision;

  /// 是否启用自定义高亮
  final bool enabled;

  /// 分组列表（只读）
  final List<CustomHighlightGroup> groups;

  /// 展开后的词条列表（只读）
  final List<CustomHighlightItem> items;

  /// 最近一次写操作是否已成功落盘
  final bool lastSaveSucceeded;

  /// 是否已挂载服务实例
  bool get isAttached => service != null;

  /// 词条总数
  int get wordCount => items.length;

  /// 当前服务实例，未挂载时抛出明确错误，避免调用方拿到 null 后延迟崩溃
  CustomHighlightService get instance {
    final CustomHighlightService? current = service;
    if (current == null) {
      throw StateError('自定义高亮服务尚未就绪：需进入工作区并载入书籍后才能访问');
    }
    return current;
  }

  /// 由服务当前配置构造快照
  factory CustomHighlightState.fromService(CustomHighlightService? service) {
    if (service == null) {
      return const CustomHighlightState();
    }
    return CustomHighlightState(
      service: service,
      revision: service.revision,
      enabled: service.enabled,
      groups: service.groups,
      items: service.items,
      lastSaveSucceeded: service.lastSaveSucceeded,
    );
  }

  /// 相等判定只比服务实例与修订号
  ///
  /// 服务每次通知都会递增修订号，词条与分组内容必然随之更新，无需逐条深比较，
  /// 避免词库上千条时每次变更都做一遍全量比对。
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CustomHighlightState &&
          other.revision == revision &&
          other.enabled == enabled &&
          other.lastSaveSucceeded == lastSaveSucceeded &&
          identical(other.service, service);

  @override
  int get hashCode => Object.hash(
    identityHashCode(service),
    revision,
    enabled,
    lastSaveSucceeded,
  );
}

/// 自定义高亮控制器
///
/// 服务实例由 [WorkspaceController] 在 [WorkspaceController.attach] 时创建，
/// 这里只负责挂载其变更回调并把快照发布到 Riverpod，生命周期跟随工作区。
class CustomHighlightController extends Notifier<CustomHighlightState> {
  CustomHighlightService? _service;

  /// 容器释放后不再回写状态
  bool _containerDisposed = false;

  @override
  CustomHighlightState build() {
    ref.onDispose(() {
      _containerDisposed = true;
      _release();
    });
    return const CustomHighlightState();
  }

  /// 挂载某一本书的高亮服务（切换书籍时以新实例替换旧实例）
  void attach(CustomHighlightService service) {
    if (identical(_service, service)) {
      _publish();
      return;
    }
    _detachService();
    _service = service;
    service.onChanged = _handleServiceChanged;
    _publish();
  }

  /// 卸载当前服务（退出工作区时调用）
  void detach() => _release();

  void _handleServiceChanged() => _publish();

  void _publish() {
    if (_containerDisposed) return;
    state = CustomHighlightState.fromService(_service);
  }

  void _detachService() {
    final CustomHighlightService? current = _service;
    if (current == null) return;
    _service = null;
    if (current.onChanged == _handleServiceChanged) {
      current.onChanged = null;
    }
  }

  void _release() {
    _detachService();
    _publish();
  }
}

/// 自定义高亮全局 Provider（由根部 ProviderScope 提供）
final NotifierProvider<CustomHighlightController, CustomHighlightState>
customHighlightProvider =
    NotifierProvider<CustomHighlightController, CustomHighlightState>(
      CustomHighlightController.new,
    );