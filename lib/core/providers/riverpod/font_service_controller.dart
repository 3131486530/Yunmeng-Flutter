import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/services/font_service.dart';
import 'package:yunmeng/core/utils/font_parser.dart';

/// 字体状态快照
///
/// [FontService] 引擎负责读取系统字体与导入字体文件，
/// 本状态持有它对外暴露的可观察部分（字体列表），
/// 由 Riverpod 负责通知，替代引擎原先的 ChangeNotifier 广播。
class FontState {
  const FontState({
    this.systemFonts = const <FontInfo>[],
    this.userFonts = const <FontInfo>[],
    this.isLoading = false,
    this.revision = 0,
  });

  /// 从引擎当前内存态构造快照
  factory FontState.fromEngine(FontService engine, int revision) {
    return FontState(
      systemFonts: engine.systemFonts,
      userFonts: engine.userFonts,
      isLoading: engine.isLoading,
      revision: revision,
    );
  }

  /// 系统字体（字体选择器中作为完整候选集）
  final List<FontInfo> systemFonts;

  /// 用户导入或下载到本机的字体
  final List<FontInfo> userFonts;

  /// 是否正在加载字体
  final bool isLoading;

  /// 变更代次，每次引擎状态变化自增
  final int revision;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is FontState &&
          listEquals(other.systemFonts, systemFonts) &&
          listEquals(other.userFonts, userFonts) &&
          other.isLoading == isLoading &&
          other.revision == revision);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(systemFonts),
    Object.hashAll(userFonts),
    isLoading,
    revision,
  );
}

/// 字体状态控制器
///
/// 引擎的变更回调统一转发为 Riverpod 状态更新，
/// 导入、下载、删除字体都经此处调用，确保状态快照与引擎内存态始终一致。
class FontController extends Notifier<FontState> {
  FontService get _engine => FontService();

  @override
  FontState build() {
    final FontService engine = FontService();
    engine.onChanged = _syncFromEngine;
    ref.onDispose(() => engine.onChanged = null);
    return FontState.fromEngine(engine, 0);
  }

  /// 引擎状态变化后刷新快照
  void _syncFromEngine() {
    state = FontState.fromEngine(_engine, state.revision + 1);
  }

  /// 首次加载系统字体与本地已导入字体
  Future<void> initialize() async {
    await _engine.initialize();
    _syncFromEngine();
  }

  /// 导入字体文件，返回解析结果（失败或文件不存在时为 null）
  Future<FontInfo?> importFontFile(String sourcePath) async {
    final FontInfo? info = await _engine.importFontFile(sourcePath);
    _syncFromEngine();
    return info;
  }

  /// 删除用户字体，返回是否删除成功
  Future<bool> deleteUserFont(String fontFamily) async {
    final bool deleted = await _engine.deleteUserFont(fontFamily);
    _syncFromEngine();
    return deleted;
  }
}

/// 字体状态
final NotifierProvider<FontController, FontState> fontProvider =
    NotifierProvider<FontController, FontState>(FontController.new);