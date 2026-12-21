import 'package:shared_preferences/shared_preferences.dart';

/// カクヨム 的阅读进度
///
/// 只记「读到哪一话」，不记页内滚动位置：站点正文是按话取回的，
/// 记住话序号再进阅读模式已经够用。
class KakuyomuProgress {
  const KakuyomuProgress({
    required this.episodeId,
    required this.index,
    required this.readAt,
  });

  /// 最近读到的话 ID
  final String episodeId;

  /// 该话在目录中的下标，从 0 开始
  final int index;

  /// 记录时间
  final DateTime readAt;
}

/// 阅读进度的本地存取
///
/// 用 shared_preferences 存一行「话ID|下标|时间」，键按作品 ID 区分，
/// 不新增依赖，也不参与云同步（不同作品在不同设备上读到的位置本来就不同）。
class KakuyomuProgressStore {
  KakuyomuProgressStore._();

  /// 全局单例
  static final KakuyomuProgressStore instance = KakuyomuProgressStore._();

  static const String _prefix = 'kakuyomu.progress.';
  static const String _sep = '|';

  Future<void> save(String workId, KakuyomuProgress progress) async {
    if (workId.isEmpty) return;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String value = <String>[
      progress.episodeId,
      '${progress.index}',
      progress.readAt.toIso8601String(),
    ].join(_sep);
    await prefs.setString('$_prefix$workId', value);
  }

  Future<KakuyomuProgress?> read(String workId) async {
    if (workId.isEmpty) return null;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String? raw = prefs.getString('$_prefix$workId');
    if (raw == null || raw.isEmpty) return null;
    final List<String> parts = raw.split(_sep);
    if (parts.length < 2) return null;
    final int? index = int.tryParse(parts[1]);
    if (index == null || index < 0) return null;
    final DateTime readAt =
        (parts.length > 2 ? DateTime.tryParse(parts[2]) : null) ?? DateTime.now();
    return KakuyomuProgress(episodeId: parts[0], index: index, readAt: readAt);
  }

  /// 所有留下过进度的作品 ID
  ///
  /// 列表页只想知道「哪些作品读过」，不必逐个作品读值，直接按前缀扫键。
  Future<Set<String>> readWorkIds() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final Set<String> ids = <String>{};
    for (final String key in prefs.getKeys()) {
      if (!key.startsWith(_prefix)) continue;
      final String id = key.substring(_prefix.length);
      if (id.isNotEmpty) ids.add(id);
    }
    return ids;
  }

  /// 清掉某部作品的进度
  Future<void> clear(String workId) async {
    if (workId.isEmpty) return;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_prefix$workId');
  }
}