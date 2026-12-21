import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 收藏的一部作品
///
/// 只存列表页与详情页已经拿到的展示字段：收藏夹本身不联网，
/// 打开时先按本地快照列出，点进作品页再拉最新详情，
/// 没网也能看到自己收过哪些书。
class KakuyomuFavorite {
  const KakuyomuFavorite({
    required this.workId,
    required this.title,
    required this.authorName,
    this.translatedTitle = '',
    this.updatedAt,
    required this.savedAt,
  });

  /// 作品 ID（站点地址里的那一段）
  final String workId;

  /// 站点原标题（日文原文）
  final String title;

  /// 收藏时已经拿到的译文标题，空串表示还没译
  final String translatedTitle;

  /// 作者名（站点原文）
  final String authorName;

  /// 作品最后更新时间，站点没给则为 null
  final DateTime? updatedAt;

  /// 收藏时间，收藏夹按它倒序排
  final DateTime savedAt;

  /// 列表上显示的标题：有译文先用译文，没译文就用原文
  String get displayTitle =>
      translatedTitle.trim().isNotEmpty ? translatedTitle : title;

  /// 换成同一部作品的最新快照，收藏时间保持不变
  KakuyomuFavorite merge(KakuyomuFavorite other) {
    return KakuyomuFavorite(
      workId: workId,
      title: other.title.trim().isEmpty ? title : other.title,
      authorName: other.authorName.trim().isEmpty ? authorName : other.authorName,
      translatedTitle: other.translatedTitle.trim().isEmpty
          ? translatedTitle
          : other.translatedTitle,
      updatedAt: other.updatedAt ?? updatedAt,
      savedAt: savedAt,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'workId': workId,
      'title': title,
      'translatedTitle': translatedTitle,
      'authorName': authorName,
      'updatedAt': updatedAt?.toIso8601String(),
      'savedAt': savedAt.toIso8601String(),
    };
  }

  static KakuyomuFavorite? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? workId = raw['workId'];
    if (workId is! String || workId.isEmpty) return null;
    final Object? title = raw['title'];
    final Object? translated = raw['translatedTitle'];
    final Object? author = raw['authorName'];
    final Object? updated = raw['updatedAt'];
    final Object? saved = raw['savedAt'];
    return KakuyomuFavorite(
      workId: workId,
      title: title is String ? title : '',
      translatedTitle: translated is String ? translated : '',
      authorName: author is String ? author : '',
      updatedAt: updated is String ? DateTime.tryParse(updated) : null,
      savedAt: (saved is String ? DateTime.tryParse(saved) : null) ??
          DateTime.now(),
    );
  }
}

/// 轻小说收藏夹的本地存取
///
/// 用 shared_preferences 存一份 JSON 数组，键不按作品分开：
/// 收藏夹要一次性列出全部条目，按作品分键反而要多扫一遍键名。
/// 与阅读进度一样不参与云同步——收藏是这台设备上的私人书单。
class KakuyomuFavorites extends ChangeNotifier {
  KakuyomuFavorites._();

  /// 全局单例
  static final KakuyomuFavorites instance = KakuyomuFavorites._();

  static const String _key = 'kakuyomu.favorites';

  final List<KakuyomuFavorite> _items = <KakuyomuFavorite>[];

  bool _loaded = false;
  Future<void>? _loading;

  /// 是否已经从本地读过一次
  bool get isLoaded => _loaded;

  /// 已收藏的作品，最近收藏的排在前面
  List<KakuyomuFavorite> get items => List<KakuyomuFavorite>.unmodifiable(_items);

  /// 收藏数量
  int get count => _items.length;

  /// 读一次本地收藏：重复调用不会重复读盘
  Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    final Future<void>? running = _loading;
    if (running != null) return running;
    final Future<void> task = _load();
    _loading = task;
    return task;
  }

  Future<void> _load() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final String? raw = prefs.getString(_key);
      final List<KakuyomuFavorite> loaded = <KakuyomuFavorite>[];
      if (raw != null && raw.isNotEmpty) {
        final Object? decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final Object? entry in decoded) {
            final KakuyomuFavorite? favorite = KakuyomuFavorite.fromJson(entry);
            if (favorite != null) loaded.add(favorite);
          }
        }
      }
      loaded.sort((KakuyomuFavorite a, KakuyomuFavorite b) =>
          b.savedAt.compareTo(a.savedAt));
      _items
        ..clear()
        ..addAll(loaded);
    } catch (_) {
      // 本地数据坏了不该让收藏夹整页崩掉：按空收藏夹打开，
      // 用户重新点收藏时会把内容重新写回去
      _items.clear();
    } finally {
      _loaded = true;
      _loading = null;
      notifyListeners();
    }
  }

  /// 这部作品是否已收藏
  bool contains(String workId) {
    if (workId.isEmpty) return false;
    for (final KakuyomuFavorite favorite in _items) {
      if (favorite.workId == workId) return true;
    }
    return false;
  }

  /// 收藏 / 取消收藏，返回 true 表示操作后处于「已收藏」
  Future<bool> toggle(KakuyomuFavorite favorite) async {
    await ensureLoaded();
    if (contains(favorite.workId)) {
      await remove(favorite.workId);
      return false;
    }
    await add(favorite);
    return true;
  }

  /// 收藏一部作品：已经收藏过则只刷新展示字段，收藏时间不动
  Future<void> add(KakuyomuFavorite favorite) async {
    await ensureLoaded();
    if (favorite.workId.isEmpty) return;
    final int index = _items.indexWhere(
        (KakuyomuFavorite item) => item.workId == favorite.workId);
    if (index >= 0) {
      _items[index] = _items[index].merge(favorite);
    } else {
      _items.insert(0, favorite);
    }
    _items.sort((KakuyomuFavorite a, KakuyomuFavorite b) =>
        b.savedAt.compareTo(a.savedAt));
    notifyListeners();
    await _persist();
  }

  /// 取消收藏
  Future<void> remove(String workId) async {
    await ensureLoaded();
    final int before = _items.length;
    _items.removeWhere((KakuyomuFavorite item) => item.workId == workId);
    if (_items.length == before) return;
    notifyListeners();
    await _persist();
  }

  Future<void> _persist() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final String value = jsonEncode(
        _items.map((KakuyomuFavorite item) => item.toJson()).toList(),
      );
      await prefs.setString(_key, value);
    } catch (_) {
      // 写盘失败只影响下次启动的列表，当前会话里的收藏状态仍然有效
    }
  }
}