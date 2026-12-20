import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/services/app_paths.dart';
import 'package:yunmeng/core/services/cache_services/misc_cache_service.dart';
import 'package:yunmeng/core/services/cloud_sync/cloud_sync_service.dart';

/// 敏感词词库与标红配置快照
///
/// 词库以 JSON 文件形式持久化到应用根目录，所有书籍共用，随应用文件参与云同步；
/// 标红开关与颜色持久化到杂项缓存，随云同步在其他设备保持一致。
@immutable
class SensitiveWordState {
  const SensitiveWordState({
    this.words = const <String>[],
    this.highlightEnabled = false,
    this.colorHex = '',
    this.revision = 0,
    this.initialized = false,
  });

  /// 当前词条列表（只读）
  final List<String> words;

  /// 正文是否开启敏感词标红
  final bool highlightEnabled;

  /// 正文敏感词标红颜色（空字符串表示使用默认标红 #CF1818）
  final String colorHex;

  /// 词库版本号
  ///
  /// 每次词库内容变化时递增，供正文编辑器的样式构建器判断是否需要重算缓存。
  final int revision;

  /// 是否已完成首次加载
  final bool initialized;

  SensitiveWordState copyWith({
    List<String>? words,
    bool? highlightEnabled,
    String? colorHex,
    int? revision,
    bool? initialized,
  }) {
    return SensitiveWordState(
      words: words ?? this.words,
      highlightEnabled: highlightEnabled ?? this.highlightEnabled,
      colorHex: colorHex ?? this.colorHex,
      revision: revision ?? this.revision,
      initialized: initialized ?? this.initialized,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is SensitiveWordState &&
        listEquals(other.words, words) &&
        other.highlightEnabled == highlightEnabled &&
        other.colorHex == colorHex &&
        other.revision == revision &&
        other.initialized == initialized;
  }

  @override
  int get hashCode => Object.hash(
    Object.hashAll(words),
    highlightEnabled,
    colorHex,
    revision,
    initialized,
  );
}

/// 敏感词词库与标红配置控制器
///
/// 取代原 [ChangeNotifier] 单例服务：状态以不可变快照对外发布，
/// 词库或开关变化后由监听该 provider 的编辑器自行重绘高亮。
class SensitiveWordController extends Notifier<SensitiveWordState> {
  @override
  SensitiveWordState build() => const SensitiveWordState();

  /// 从应用根目录加载全局词库与标红开关
  ///
  /// 词库文件不存在时使用空词库，待用户编辑保存后再写入文件。
  Future<void> initialize() async {
    if (state.initialized) return;
    // 先标记已加载，避免并发重复读取词库文件
    state = state.copyWith(initialized: true);

    // 标红开关为本机偏好，从杂项缓存恢复
    final bool highlightEnabled =
        MiscCacheService.instance.isSensitiveWordHighlightEnabled();
    // 标红颜色同样来自杂项缓存，随云同步在多设备间保持一致
    final String colorHex = MiscCacheService.instance.getSensitiveWordColorHex();

    List<String> words = const <String>[];
    try {
      final File file = File(AppPaths.instance.sensitiveWordFilePath);
      if (await file.exists()) {
        words = _parseWords(json.decode(await file.readAsString()));
      }
    } catch (e) {
      debugPrint('加载敏感词词库失败: $e，使用空词库');
      words = const <String>[];
    }

    state = state.copyWith(
      words: words,
      highlightEnabled: highlightEnabled,
      colorHex: colorHex,
      revision: state.revision + 1,
    );
  }

  /// 设置正文敏感词标红开关
  ///
  /// 开关状态写入杂项缓存，切换后状态变化立即触发编辑器重绘。
  Future<void> setHighlightEnabled(bool enabled) async {
    if (state.highlightEnabled == enabled) return;
    state = state.copyWith(highlightEnabled: enabled);
    await MiscCacheService.instance.saveSensitiveWordHighlightEnabled(enabled);
  }

  /// 设置正文敏感词标红颜色
  ///
  /// 传空字符串表示恢复默认标红；颜色写入杂项缓存并参与云同步，
  /// 变化后递增词库版本号，让编辑器的样式缓存立即失效重算。
  Future<void> setColorHex(String colorHex) async {
    final String normalized = colorHex.trim().toUpperCase();
    if (state.colorHex == normalized) return;
    state = state.copyWith(
      colorHex: normalized,
      revision: state.revision + 1,
    );
    await MiscCacheService.instance.saveSensitiveWordColorHex(normalized);
  }

  /// 批量替换全部词条
  ///
  /// 词条会自动去除首尾空白并去重；保存后按新词库重绘高亮。
  /// 落盘失败时回滚词库：否则编辑器会按未持久化的词库标红，
  /// 用户以为已生效，重启后词条全部丢失。
  Future<bool> replaceAll(List<String> words) async {
    final SensitiveWordState previousState = state;
    state = previousState.copyWith(
      words: _normalizeWords(words),
      revision: previousState.revision + 1,
    );
    final bool saved = await _save(state.words);
    if (!saved) {
      state = previousState;
    }
    return saved;
  }

  /// 保存词库到应用根目录
  Future<bool> _save(List<String> words) async {
    try {
      final File file = File(AppPaths.instance.sensitiveWordFilePath);
      // 确保应用根目录存在（通常已由启动流程创建，此处兜底）
      final Directory parentDir = file.parent;
      if (!await parentDir.exists()) {
        await parentDir.create(recursive: true);
      }
      final String content = const JsonEncoder.withIndent(
        '  ',
      ).convert(<String, dynamic>{'words': words});
      // 先写临时文件再重命名，避免写入中断把词库写坏
      final File tempFile = File('${file.path}.tmp');
      await tempFile.writeAsString(content, flush: true);
      await tempFile.rename(file.path);
      // 词库已落盘，交由云同步服务安排一次同步
      CloudSyncService.instance.notifyLocalChange();
      return true;
    } catch (e) {
      debugPrint('保存敏感词词库失败: $e');
      return false;
    }
  }

  /// 解析词库文件内容
  ///
  /// 兼容 `{"words": [...]}` 对象与纯数组两种格式，非法内容返回空列表。
  List<String> _parseWords(dynamic json) {
    if (json is Map<String, dynamic>) {
      final dynamic words = json['words'];
      if (words is List) {
        return _normalizeWords(words.map((e) => e.toString()).toList());
      }
    } else if (json is List) {
      return _normalizeWords(json.map((e) => e.toString()).toList());
    }
    return const <String>[];
  }

  /// 去除首尾空白、过滤空词并按首次出现顺序去重
  List<String> _normalizeWords(List<String> source) {
    final List<String> result = <String>[];
    for (final String word in source) {
      final String trimmed = word.trim();
      if (trimmed.isEmpty || result.contains(trimmed)) continue;
      result.add(trimmed);
    }
    return result;
  }
}

/// 敏感词词库与标红配置
final NotifierProvider<SensitiveWordController, SensitiveWordState>
sensitiveWordProvider =
    NotifierProvider<SensitiveWordController, SensitiveWordState>(
      SensitiveWordController.new,
    );