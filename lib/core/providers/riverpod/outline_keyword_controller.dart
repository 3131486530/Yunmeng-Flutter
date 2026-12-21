import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/models/outline_keyword.dart';
import 'package:yunmeng/core/services/workspace/outline_keyword_service.dart';

/// 大纲关键词索引快照（不可变）
///
/// [OutlineKeywordService] 是「每本书一个实例」的工作区内部对象，不挂在
/// Provider 树上，因此这里把当前索引整体搬进快照：服务每次重建索引后发出
/// 变更通知，控制器重新生成快照，依赖方通过 `ref.watch/ref.listen` 订阅。
@immutable
class OutlineKeywordState {
  const OutlineKeywordState({
    this.service,
    this.revision = 0,
    this.entries = const <OutlineKeywordEntry>[],
    this.keywords = const <String>[],
  });

  /// 当前书籍的大纲关键词服务，未挂载（进入工作区载书前）时为 null
  final OutlineKeywordService? service;

  /// 索引版本号：每次索引重建都会递增，用于触发依赖方重算高亮
  final int revision;

  /// 索引项列表（只读，按设定项顺序排列）
  final List<OutlineKeywordEntry> entries;

  /// 书籍内全部已绑定的关键词（只读）
  final List<String> keywords;

  /// 是否已挂载服务实例
  bool get isAttached => service != null;

  /// 已绑定的关键词总数
  int get keywordCount => keywords.length;

  /// 当前服务实例，未挂载时抛出明确错误，避免调用方拿到 null 后延迟崩溃
  OutlineKeywordService get instance {
    final OutlineKeywordService? current = service;
    if (current == null) {
      throw StateError('大纲关键词服务尚未就绪：需进入工作区并载入书籍后才能访问');
    }
    return current;
  }

  /// 由服务当前索引构造快照
  factory OutlineKeywordState.fromService(OutlineKeywordService? service) {
    if (service == null) {
      return const OutlineKeywordState();
    }
    return OutlineKeywordState(
      service: service,
      revision: service.revision,
      entries: service.entries,
      keywords: List<String>.unmodifiable(service.keywords),
    );
  }

  /// 相等判定只比服务实例与修订号
  ///
  /// 服务每次重建索引都会递增修订号，索引内容必然随之更新，无需逐条深比较，
  /// 避免关键词数量多时每次变更都做一遍全量比对。
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OutlineKeywordState &&
          other.revision == revision &&
          identical(other.service, service);

  @override
  int get hashCode => Object.hash(identityHashCode(service), revision);
}

/// 大纲关键词控制器
///
/// 服务实例由 [WorkspaceController] 在 [WorkspaceController.attach] 时创建，
/// 这里只负责挂载其变更回调并把快照发布到 Riverpod，生命周期跟随工作区。
class OutlineKeywordController extends Notifier<OutlineKeywordState> {
  OutlineKeywordService? _service;

  /// 容器释放后不再回写状态
  bool _containerDisposed = false;

  @override
  OutlineKeywordState build() {
    ref.onDispose(() {
      _containerDisposed = true;
      _release();
    });
    return const OutlineKeywordState();
  }

  /// 挂载某一本书的关键词服务（切换书籍时以新实例替换旧实例）
  void attach(OutlineKeywordService service) {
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
    state = OutlineKeywordState.fromService(_service);
  }

  void _detachService() {
    final OutlineKeywordService? current = _service;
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

/// 大纲关键词全局 Provider（由根部 ProviderScope 提供）
final NotifierProvider<OutlineKeywordController, OutlineKeywordState>
outlineKeywordProvider =
    NotifierProvider<OutlineKeywordController, OutlineKeywordState>(
      OutlineKeywordController.new,
    );