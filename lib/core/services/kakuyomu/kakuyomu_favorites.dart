import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 收藏列表的排列方式
///
/// 收藏多了以后「最近收藏」不再是唯一有用的顺序：追更的人想先看站点上
/// 刚更新的，找老书的人想按标题找。三种顺序都只排展示列表，
/// 底层条目始终按收藏时间存放，换顺序不会改写任何一条的收藏时间。
enum KakuyomuFavoritesSort {
  /// 最近收藏的排前面
  savedDesc,

  /// 站点上最近更新的排前面（没有更新时间的排后面）
  updatedDesc,

  /// 按标题排序（有译文用译文）
  titleAsc,

  /// 最近读过的排前面（没读过的按收藏时间排在后面）
  ///
  /// 收藏数据里没有阅读时间，这个顺序用的时间由收藏页把阅读进度注进来
  /// （见 [KakuyomuFavorites.setReadAtResolver]）：服务层只负责排，
  /// 不直接依赖进度存储。
  readDesc;

  /// 菜单上显示的名字
  String get label {
    switch (this) {
      case KakuyomuFavoritesSort.savedDesc:
        return '最近收藏';
      case KakuyomuFavoritesSort.updatedDesc:
        return '最近更新';
      case KakuyomuFavoritesSort.titleAsc:
        return '按标题';
      case KakuyomuFavoritesSort.readDesc:
        return '最近阅读';
    }
  }
}

/// 「最近阅读」排序用的阅读时间来源，由收藏页注入
typedef KakuyomuFavoriteReadAtResolver = DateTime? Function(String workId);

/// 把存盘里的字符串还原成排列方式，认不出来就用默认顺序
KakuyomuFavoritesSort kakuyomuFavoritesSortFromName(String? raw) {
  if (raw == null || raw.isEmpty) return KakuyomuFavoritesSort.savedDesc;
  for (final KakuyomuFavoritesSort sort in KakuyomuFavoritesSort.values) {
    if (sort.name == raw) return sort;
  }
  return KakuyomuFavoritesSort.savedDesc;
}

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

  /// 排列方式的偏好键，和收藏条数分开存：清空收藏不该把顺序也忘掉
  static const String _sortKey = 'kakuyomu.favorites.sort';

  final List<KakuyomuFavorite> _items = <KakuyomuFavorite>[];

  KakuyomuFavoritesSort _sort = KakuyomuFavoritesSort.savedDesc;

  bool _loaded = false;
  Future<void>? _loading;

  /// 是否已经从本地读过一次
  bool get isLoaded => _loaded;

  /// 当前的排列方式
  KakuyomuFavoritesSort get sortMode => _sort;

  /// 「最近阅读」排序时的时间来源
  ///
  /// 收藏夹只管书单，读到哪一话由阅读页写盘、由收藏页读出来交过来；
  /// 没有注入时这个排序退回按收藏时间排。
  KakuyomuFavoriteReadAtResolver? _readAtResolver;

  /// 注入（或置空）阅读时间来源：换页面时旧闭包要跟着清掉
  void setReadAtResolver(KakuyomuFavoriteReadAtResolver? resolver) {
    _readAtResolver = resolver;
    // 顺序依赖这份数据，换了来源要让监听者重排一次
    if (_sort == KakuyomuFavoritesSort.readDesc) notifyListeners();
  }

  DateTime? _readAt(String workId) {
    final KakuyomuFavoriteReadAtResolver? resolver = _readAtResolver;
    if (resolver == null) return null;
    try {
      return resolver(workId);
    } catch (_) {
      // 单条进度读不出来不该让整页排序失败，当作没读过
      return null;
    }
  }

  /// 已收藏的作品，按当前排列方式排好
  ///
  /// 底层 _items 始终按收藏时间倒序维护，这里只复制一份再按需排序，
  /// 所以换排列方式不需要重写磁盘上的数据。
  List<KakuyomuFavorite> get items {
    final List<KakuyomuFavorite> copy = List<KakuyomuFavorite>.of(_items);
    final Comparator<KakuyomuFavorite> comparator = switch (_sort) {
      KakuyomuFavoritesSort.savedDesc =>
        (KakuyomuFavorite a, KakuyomuFavorite b) => b.savedAt.compareTo(a.savedAt),
      KakuyomuFavoritesSort.updatedDesc =>
        (KakuyomuFavorite a, KakuyomuFavorite b) {
          final DateTime? left = a.updatedAt;
          final DateTime? right = b.updatedAt;
          // 没有更新时间的排到后面，同一天再按收藏时间分先后
          if (left == null && right == null) {
            return b.savedAt.compareTo(a.savedAt);
          }
          if (left == null) return 1;
          if (right == null) return -1;
          final int byUpdated = right.compareTo(left);
          return byUpdated != 0 ? byUpdated : b.savedAt.compareTo(a.savedAt);
        },
      KakuyomuFavoritesSort.titleAsc =>
        (KakuyomuFavorite a, KakuyomuFavorite b) {
          final int byTitle = a.displayTitle
              .toLowerCase()
              .compareTo(b.displayTitle.toLowerCase());
          return byTitle != 0 ? byTitle : b.savedAt.compareTo(a.savedAt);
        },
      KakuyomuFavoritesSort.readDesc =>
        (KakuyomuFavorite a, KakuyomuFavorite b) {
          final DateTime? left = _readAt(a.workId);
          final DateTime? right = _readAt(b.workId);
          // 没读过的排到后面，读的时间一样再按收藏时间分先后
          if (left == null && right == null) {
            return b.savedAt.compareTo(a.savedAt);
          }
          if (left == null) return 1;
          if (right == null) return -1;
          final int byRead = right.compareTo(left);
          return byRead != 0 ? byRead : b.savedAt.compareTo(a.savedAt);
        },
    };
    copy.sort(comparator);
    return List<KakuyomuFavorite>.unmodifiable(copy);
  }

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
      _sort = kakuyomuFavoritesSortFromName(prefs.getString(_sortKey));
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

  /// 换一种排列方式：先刷新界面，再异步写回偏好
  Future<void> setSortMode(KakuyomuFavoritesSort sort) async {
    if (_sort == sort) return;
    _sort = sort;
    notifyListeners();
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setString(_sortKey, sort.name);
    } catch (_) {
      // 写盘失败只影响下次进入时的默认顺序，当前列表照样排好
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

  /// 取收藏快照，没收藏过返回 null
  ///
  /// 取消收藏后想再撤销时要拿回原来的收藏时间，不能把操作时间存成收藏时间。
  KakuyomuFavorite? find(String workId) {
    for (final KakuyomuFavorite favorite in _items) {
      if (favorite.workId == workId) return favorite;
    }
    return null;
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

  /// 撤销删除：把快照按原收藏时间放回去
  ///
  /// 滑动删掉一本书再点撤销时，顺序不该跳到最前面，
  /// 所以这里不经过 add 的「插到第 0 位」，统一按收藏时间重新落位。
  Future<void> restore(KakuyomuFavorite favorite) async {
    await ensureLoaded();
    if (favorite.workId.isEmpty) return;
    final int index = _items.indexWhere(
        (KakuyomuFavorite item) => item.workId == favorite.workId);
    if (index >= 0) {
      // 已经在收藏里就只补展示字段，避免出现两条同样的作品
      _items[index] = _items[index].merge(favorite);
    } else {
      _items.add(favorite);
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

  /// 清空收藏夹，返回删掉的条数
  ///
  /// 排序偏好不清：下次再收藏时用户多半还想按原来的顺序看。
  Future<int> clear() async {
    await ensureLoaded();
    final int removed = _items.length;
    if (removed == 0) return 0;
    _items.clear();
    notifyListeners();
    await _persist();
    return removed;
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