import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yunmeng/core/models/kakuyomu_models.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_api.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_cover_cache.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_cover_image.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_publication_detail_page.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_text.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 书籍化作品列表
///
/// 对应站点的 /publication/category/{分类}：整页是带封面的书籍卡片，顶部按题材
/// 切分类，滚到底自动翻页。封面直接取站点 CDN 的图，按卡片宽度解码，不落盘。
/// 发售状态筛选
///
/// 站点按发售日倒序排，开头一整段是还没上架的预约新刊，后面才是已经能看的书；
/// 页面在本地把预约段按发售日由近及远重排，已发售段仍照站点的发售日倒序。
/// 只想看已经出的、或者只想惦记还没出的，得能分开；只改本地过滤，不重新拉接口。
enum _ReleaseFilter { all, released, upcoming }

class KakuyomuPublicationPage extends StatefulWidget {
  const KakuyomuPublicationPage({super.key, this.initialGenre});

  /// 从别处带着分类进来时用它，留空则从异世界幻想开始
  final KakuyomuPublicationGenre? initialGenre;

  @override
  State<KakuyomuPublicationPage> createState() => _KakuyomuPublicationPageState();
}

class _KakuyomuPublicationPageState extends State<KakuyomuPublicationPage> {
  final ScrollController _scrollController = ScrollController();
  final List<KakuyomuPublicationSummary> _publications =
      <KakuyomuPublicationSummary>[];
  late KakuyomuPublicationGenre _genre;

  /// 介质筛选，null 表示不过滤。站点接口没有按介质过滤的参数，
  /// 筛选只能作用在已经拉下来的条目上，切到某个介质时顺手把后面的页补一点。
  KakuyomuPublicationKind? _kindFilter;

  /// 书名 / 作者关键词，作用范围同样是已加载条目
  ///
  /// 站点这个分类页没有搜索接口，只能拉下来再本地匹配；书名原文是日文、
  /// 译文是中文，两种都参与匹配，输入哪一种都能命中。
  final TextEditingController _searchController = TextEditingController();
  String _keyword = '';

  /// 边打字边补页会把请求打乱，隔一小会儿没有新输入再补
  Timer? _searchThrottle;

  /// 搜索框聚焦时才把最近搜过的词铺出来，平时不占高度
  final FocusNode _searchFocus = FocusNode();

  /// 书籍化这边单独一套搜索历史，不和轻小说的混在一起：
  /// 书名、作者名两边几乎没有交集，混用只会互相挤掉位置
  List<String> _history = <String>[];

  /// 搜索历史的偏好键
  static const String _prefHistory = 'kakuyomu.publication.history';

  /// 上次看的分类、介质与关键词：从别处切回这一页时按上次的样子摆，
  /// 不用每次进来都从异世界幻想重新挑一遍
  static const String _prefGenre = 'kakuyomu.publication.genre';
  static const String _prefKind = 'kakuyomu.publication.kind';
  static const String _prefKeyword = 'kakuyomu.publication.keyword';

  /// 每个题材的已加载结果。九个分类来回切是常见操作，
  /// 切回看过的分类直接出旧内容，不必再空屏等一次接口。
  /// 快照按「题材 + 介质」存：两条轴都参与筛选，只按题材存会串内容
  final Map<String, _PublicationSnapshot> _snapshots = <String, _PublicationSnapshot>{};

  /// 分类栏每个 chip 的定位锚点，用来把当前分类滚进可见范围
  final Map<KakuyomuPublicationGenre, GlobalKey> _genreKeys =
      <KakuyomuPublicationGenre, GlobalKey>{};
  int _page = 1;
  int _totalCount = 0;

  /// 站点说还有下一页
  bool _hasNextPage = true;

  /// 翻页失败后不再自动重试，等用户点页脚的重试
  bool _loadMoreFailed = false;
  bool _loading = false;
  bool _loadingMore = false;

  /// 关键词 / 发售状态筛选时正在往后翻页找：本地只筛已加载的条目，
  /// 找的过程要在计数行里说一声，否则只看到转圈，分不清是在翻页还是没结果
  bool _scanning = false;
  String? _error;

  /// 一页四十件，滚过去再想换分类要划很久，滚深了给个回顶按钮
  bool _showBackToTop = false;

  /// 紧凑列表：网格按封面摆，一屏只放得下六七部，想看完整书名、作者和一句
  /// 话简介时列表更省事。选择和筛选条件一样存起来，下次进来还是上次那种。
  bool _compactView = false;

  /// 展示方式的偏好键
  static const String _prefViewMode = 'kakuyomu.publication.view';

  /// 发售状态筛选：站点按发售日从新到旧排，最前面全是预约中的新刊，
  /// 想找已经能看的书得先翻过一堆预约，想追还没出的又找不到一起看的地方。
  /// 默认都显示，筛选条件与别的条件一起记住。
  _ReleaseFilter _releaseFilter = _ReleaseFilter.all;

  /// 发售月份筛选：空串表示不按月筛
  ///
  /// 站点 GraphQL 没有按月查询的参数，月份只能从已加载的条目里取；挑中某个月
  /// 就只留那个月出的书，几百件里找当月新刊不必一路往下翻。
  String _monthFilter = '';

  /// 重排后的可见条目：每次重建都要拿它算计数、列表和底部文案，
  /// 几百件逐次排序太浪费，按「已加载件数 + 筛选条件」缓存一份
  List<KakuyomuPublicationSummary>? _visibleCache;
  String _visibleCacheKey = '';

  /// 发售状态筛选的偏好键
  static const String _prefRelease = 'kakuyomu.publication.release';

  /// 上个版本只有「只看已发售」一个布尔开关，读一次做迁移
  static const String _prefReleased = 'kakuyomu.publication.released';

  /// 发售月份筛选的偏好键
  static const String _prefMonth = 'kakuyomu.publication.month';

  /// 已经预热过的封面地址：滑动时把下面十来条的图提前取回来，
  /// 快速滑动时不会一屏接一屏都是灰底
  final Set<String> _prewarmedCovers = <String>{};

  /// 预热等滚动停下再跑，手指还在滑的时候不抢带宽
  Timer? _prewarmTimer;

  /// 译文是后台逐段回来的，合并成一次重建，避免整页反复刷
  Timer? _translationThrottle;

  /// 关键词与发售状态都要本地过滤；介质已由服务端筛，件数以站点 totalCount 为准
  bool get _filtered =>
      _keyword.isNotEmpty ||
      _releaseFilter != _ReleaseFilter.all ||
      _monthFilter.isNotEmpty;

  /// 当前筛选条件的简短描述，用在计数与空态文案里
  String get _filterTag {
    final List<String> parts = <String>[];
    final KakuyomuPublicationKind? kind = _kindFilter;
    if (kind != null) parts.add(kind.label);
    if (_releaseFilter == _ReleaseFilter.released) parts.add('已发售的作品');
    if (_releaseFilter == _ReleaseFilter.upcoming) parts.add('预约中的作品');
    // 月份文案本身带年月，不再追「的作品」这类尾巴
    if (_monthFilter.isNotEmpty) parts.add(_monthFilter);
    if (_keyword.isNotEmpty) parts.add('「$_keyword」');
    return parts.join('·');
  }

  /// 筛完一件不剩时把话说清楚：是还没到发售日，还是这个分类里真没有
  String get _emptyHint {
    if (_keyword.isNotEmpty || _monthFilter.isNotEmpty) {
      return '已加载的 ${_publications.length} 件里没有$_filterTag';
    }
    return switch (_releaseFilter) {
      _ReleaseFilter.all => '已加载的 ${_publications.length} 件里没有$_filterTag',
      _ReleaseFilter.released => '已加载的 ${_publications.length} 件都还没到发售日',
      _ReleaseFilter.upcoming => '已加载的 ${_publications.length} 件里没有预约中的书',
    };
  }

  List<KakuyomuPublicationSummary> get _visiblePublications {
    final String cacheKey = _publications.length.toString() +
        '|' +
        _keyword +
        '|' +
        _releaseFilter.name +
        '|' +
        (_kindFilter?.name ?? '') +
        '|' +
        _monthFilter;
    final List<KakuyomuPublicationSummary>? cached = _visibleCache;
    if (cached != null && _visibleCacheKey == cacheKey) return cached;
    final List<KakuyomuPublicationSummary> base = _filtered
        ? _publications
            .where((KakuyomuPublicationSummary item) => _matches(item))
            .toList()
        : List<KakuyomuPublicationSummary>.of(_publications);
    final List<KakuyomuPublicationSummary> ordered = _orderedByRelease(base);
    _visibleCache = ordered;
    _visibleCacheKey = cacheKey;
    return ordered;
  }

  /// 预约段按发售日由近及远排在前面，已发售段沿用站点的发售日倒序跟在后面：
  /// 站点把预约书一股脑堆在开头、日期还是从远到近，越早要出的反而翻得越靠下。
  /// 同一发售日保持站点原有先后，没有发售日的沉到各自段末。
  List<KakuyomuPublicationSummary> _orderedByRelease(
    List<KakuyomuPublicationSummary> items,
  ) {
    if (items.length < 2) return items;
    final List<DateTime?> dates = <DateTime?>[];
    for (final KakuyomuPublicationSummary item in items) {
      dates.add(item.releasedDate);
    }
    final List<int> order = List<int>.generate(
      items.length,
      (int index) => index,
    );
    order.sort((int a, int b) {
      final bool upcomingA = items[a].isUpcoming;
      final bool upcomingB = items[b].isUpcoming;
      // 预约中的整段在前，免得混在已发售里跳来跳去
      if (upcomingA != upcomingB) return upcomingA ? -1 : 1;
      final DateTime? dateA = dates[a];
      final DateTime? dateB = dates[b];
      if (dateA == null || dateB == null) {
        if (dateA != null) return -1;
        if (dateB != null) return 1;
        return a - b;
      }
      final int cmp =
          upcomingA ? dateA.compareTo(dateB) : dateB.compareTo(dateA);
      return cmp != 0 ? cmp : a - b;
    });
    final List<KakuyomuPublicationSummary> result =
        <KakuyomuPublicationSummary>[];
    for (final int index in order) {
      result.add(items[index]);
    }
    return result;
  }

  /// 只看预约时把最近一本的倒计时带到计数行：预约段已按由近及远排，
  /// 第一条就是最快上架的那本，顺手把还有几天说出来
  String _soonestUpcomingHint() {
    if (_releaseFilter != _ReleaseFilter.upcoming) return '';
    for (final KakuyomuPublicationSummary item in _visiblePublications) {
      if (!item.isUpcoming) break;
      final int? days = kakuyomuDaysUntilRelease(item.releasedDate);
      if (days == null) continue;
      if (days <= 0) return ' · 最近一本今天发售';
      if (days == 1) return ' · 最近一本明天发售';
      return ' · 最近一本还有 $days 天';
    }
    return '';
  }

  bool _matches(KakuyomuPublicationSummary item) {
    // 预约中的先挡掉：站点把它们排在已发售前面，本地筛掉比往后翻页划算
    if (_releaseFilter == _ReleaseFilter.released && item.isUpcoming) {
      return false;
    }
    if (_releaseFilter == _ReleaseFilter.upcoming && !item.isUpcoming) {
      return false;
    }
    if (_monthFilter.isNotEmpty && _monthLabelOf(item) != _monthFilter) {
      return false;
    }
    final String keyword = _keyword;
    if (keyword.isEmpty) return true;
    final String lower = keyword.toLowerCase();
    final List<String> fields = <String>[
      item.title,
      kakuCachedTranslation(item.title),
      item.authorsText,
      kakuCachedTranslation(item.authorsText),
      // 一句话简介也参与匹配：记得住那句宣传语却记不住书名的情形不少
      item.catchphrase,
      kakuCachedTranslation(item.catchphrase),
      // slug 就是 ISBN 一类的数字串，抄着书号来找也能命中
      item.slug,
    ];
    for (final String field in fields) {
      if (field.toLowerCase().contains(lower)) return true;
    }
    // 书号带不带连字符是同一个号，两边都去掉非数字字符再比一次
    final String digits = _digitsOf(keyword);
    if (digits.length >= 8 && _digitsOf(item.slug).contains(digits)) {
      return true;
    }
    return false;
  }

  /// 只留数字与校验位 X，用来比对带连字符的书号
  static String _digitsOf(String value) {
    return value.replaceAll(RegExp('[^0-9Xx]'), '').toLowerCase();
  }

  @override
  void initState() {
    super.initState();
    // 默认落在「全部题材」：站点有 78 件书籍化作品没归进任何题材，
    // 只按某个题材进来永远看不到它们
    _genre = widget.initialGenre ?? KakuyomuPublicationGenre.all;
    _scrollController.addListener(_handleScroll);
    // 译文缓存是异步读出来的，加载完再刷一次，译过的书名首屏就是中文
    warmUpKakuyomuTranslation().then((_) {
      if (mounted) setState(() {});
    });
    kakuyomuTranslationRevision.addListener(_handleTranslationUpdated);
    _searchFocus.addListener(_handleSearchFocus);
    _revealSelectedGenre();
    _restoreViewMode();
    _restoreHistory();
    // 筛选条件要先恢复到上次的样子再拉第一页，否则会先按默认分类拉一次
    unawaited(_restoreFilters().then((_) async {
      if (!mounted) return;
      await _loadFirstPage();
      if (mounted && _filtered) await _fillFilter();
    }));
  }

  @override
  void dispose() {
    _prewarmTimer?.cancel();
    _translationThrottle?.cancel();
    _searchThrottle?.cancel();
    _searchController.dispose();
    _searchFocus.removeListener(_handleSearchFocus);
    _searchFocus.dispose();
    kakuyomuTranslationRevision.removeListener(_handleTranslationUpdated);
    _scrollController.removeListener(_handleScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _handleTranslationUpdated() {
    _translationThrottle?.cancel();
    _translationThrottle = Timer(const Duration(milliseconds: 400), () {
      // 译文会改变关键词命中结果，排序缓存一并作废
      _visibleCache = null;
      if (mounted) setState(() {});
    });
  }

  /// 离底部不足一屏时预取下一页，滚到底不用等
  void _handleScroll() {
    if (!_scrollController.hasClients) return;
    final double offset = _scrollController.offset;
    final bool shouldShow = offset > 900;
    if (shouldShow != _showBackToTop) {
      setState(() => _showBackToTop = shouldShow);
    }
    final double remaining =
        _scrollController.position.maxScrollExtent - offset;
    if (remaining < 600) {
      _loadNextPage();
    }
    _schedulePrewarm(offset);
  }

  /// 滚动停下之后再补后面的封面
  ///
  /// 手指还在滑的时候不抢带宽，否则当前屏那几张要排在十几张预热后面，越滑
  /// 越空；停一下才把后面几条取回来。
  void _schedulePrewarm(double offset) {
    _prewarmTimer?.cancel();
    _prewarmTimer = Timer(const Duration(milliseconds: 260), () {
      _prewarmCovers(offset);
    });
  }

  /// 提前把当前视口后面十来条的封面取回来
  ///
  /// 取回来的字节放在组件用的那层缓存里，滑过去时首帧就能直接出图，不用再等
  /// 一次网络。
  void _prewarmCovers(double offset) {
    if (!mounted) return;
    final List<KakuyomuPublicationSummary> items = _visiblePublications;
    if (items.isEmpty) return;
    // 一行高度按 130 像素粗估，够把后面一两屏算进来
    final int cursor = offset ~/ 130;
    final int end = cursor + 12;
    for (int i = cursor; i < end && i < items.length; i++) {
      final String url = kakuyomuCoverThumbUrl(items[i].coverUrl);
      if (url.isEmpty || _prewarmedCovers.contains(url)) continue;
      // 翻得深了把记录清掉，别让集合一直涨；字节缓存本身另有上限
      if (_prewarmedCovers.length > 160) _prewarmedCovers.clear();
      _prewarmedCovers.add(url);
      KakuyomuCoverCache.instance.load(url).ignore();
    }
  }

  /// 回顶：切分类、改筛选之后都要从顶上重新看，滚动一步到位更省事
  void _scrollToTop() {
    if (!_scrollController.hasClients) return;
    _scrollController.animateTo(
      0,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  /// 读上次用的展示方式，读不出来就按封面墙
  Future<void> _restoreViewMode() async {
    bool compact;
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      compact = prefs.getBool(_prefViewMode) ?? false;
    } catch (_) {
      // 偏好读不出来不影响内容展示，用默认的封面墙
      return;
    }
    if (!mounted || compact == _compactView) return;
    setState(() => _compactView = compact);
  }

  /// 在封面墙与紧凑列表之间切换，顺手把选择存下来
  Future<void> _toggleViewMode() async {
    final bool next = !_compactView;
    setState(() => _compactView = next);
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefViewMode, next);
    } catch (_) {
      // 存不下只是下次回到默认视图，当前这次切换照常生效
    }
  }

  /// 读回上次的分类、介质与关键词
  ///
  /// 带 [KakuyomuPublicationPage.initialGenre] 进来时以调用方为准，
  /// 其余两项照旧恢复；偏好读不出来就按默认进来。
  Future<void> _restoreFilters() async {
    String genreName = '';
    String kindName = '';
    String keyword = '';
    String releaseName = '';
    String month = '';
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      genreName = prefs.getString(_prefGenre) ?? '';
      kindName = prefs.getString(_prefKind) ?? '';
      keyword = prefs.getString(_prefKeyword) ?? '';
      releaseName = prefs.getString(_prefRelease) ?? '';
      month = prefs.getString(_prefMonth) ?? '';
      if (releaseName.isEmpty && (prefs.getBool(_prefReleased) ?? false)) {
        releaseName = _ReleaseFilter.released.name;
      }
    } catch (_) {
      // 偏好读不出来不影响内容展示，按默认分类进来
      return;
    }
    if (!mounted) return;
    KakuyomuPublicationGenre? genre;
    if (widget.initialGenre == null) {
      for (final KakuyomuPublicationGenre item in KakuyomuPublicationGenre.values) {
        if (item.name == genreName) {
          genre = item;
          break;
        }
      }
    }
    KakuyomuPublicationKind? kind;
    for (final KakuyomuPublicationKind item in KakuyomuPublicationKind.values) {
      if (item.name == kindName) {
        kind = item;
        break;
      }
    }
    final String trimmed = keyword.trim();
    final _ReleaseFilter release = _releaseFilterOf(releaseName);
    if (genre == null &&
        kind == null &&
        trimmed.isEmpty &&
        release == _ReleaseFilter.all &&
        month.isEmpty) {
      return;
    }
    setState(() {
      if (genre != null) _genre = genre;
      _kindFilter = kind;
      _releaseFilter = release;
      _monthFilter = month;
      if (trimmed.isNotEmpty) {
        _keyword = trimmed;
        _searchController.text = trimmed;
        _searchController.selection = TextSelection.collapsed(offset: trimmed.length);
      }
    });
    if (genre != null) _revealSelectedGenre();
  }

  /// 记下当前的分类、介质与关键词
  Future<void> _saveFilters() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefGenre, _genre.name);
      await prefs.setString(_prefKind, _kindFilter?.name ?? '');
      await prefs.setString(_prefKeyword, _keyword);
      await prefs.setString(_prefRelease, _releaseFilter.name);
      await prefs.setString(_prefMonth, _monthFilter);
      // 顺手写旧键，回退到上个版本时还能认出「只看已发售」
      await prefs.setBool(
        _prefReleased,
        _releaseFilter == _ReleaseFilter.released,
      );
    } catch (_) {
      // 存不下只是下次回到默认筛选，当前这次照常
    }
  }

  /// 搜索框聚焦状态变了要重绘，历史区块跟着聚焦出现与收起
  void _handleSearchFocus() {
    if (mounted) setState(() {});
  }

  /// 读回上次留下的书籍化搜索历史
  Future<void> _restoreHistory() async {
    List<String> history;
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      history = prefs.getStringList(_prefHistory) ?? <String>[];
    } catch (_) {
      // 读不出来只是少了个快捷入口，不影响搜索本身
      return;
    }
    if (!mounted || history.isEmpty) return;
    setState(() => _history = history);
  }

  Future<void> _saveHistory(List<String> value) async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_prefHistory, value);
    } catch (_) {
      // 存不下只是下次进来没有历史，当前这次搜索照常可用
    }
  }

  /// 记一条搜索历史：同一个词只留最近一次，最多留八个
  Future<void> _rememberKeyword(String value) async {
    if (value.isEmpty) return;
    final List<String> next = <String>[
      value,
      ..._history.where((String item) => item != value),
    ].take(8).toList();
    if (!mounted) return;
    setState(() => _history = next);
    await _saveHistory(next);
  }

  /// 从历史里移掉一条
  Future<void> _forgetKeyword(String keyword) async {
    final List<String> next =
        _history.where((String item) => item != keyword).toList();
    if (!mounted) return;
    setState(() => _history = next);
    await _saveHistory(next);
  }

  /// 清空整段历史
  Future<void> _clearHistory() async {
    if (!mounted) return;
    setState(() => _history = <String>[]);
    await _saveHistory(const <String>[]);
  }

  /// 点历史或按键盘搜索键提交：先落库、收起键盘，再立刻补页
  void _submitKeyword(String value) {
    final String next = value.trim();
    _searchController.text = next;
    _searchController.selection = TextSelection.collapsed(offset: next.length);
    _searchFocus.unfocus();
    if (next.isEmpty) {
      _clearKeyword();
      return;
    }
    _rememberKeyword(next);
    if (next == _keyword) {
      _fillFilter();
      return;
    }
    setState(() => _keyword = next);
    _searchThrottle?.cancel();
    _fillFilter();
  }

  Future<void> _loadFirstPage({bool showLoading = true}) async {
    if (showLoading) {
      setState(() {
        _loading = true;
        _error = null;
        _loadMoreFailed = false;
      });
    }
    try {
      final KakuyomuPublicationFeed feed = await KakuyomuApi.instance
          .fetchPublications(genre: _genre, kind: _kindFilter, page: 1);
      if (!mounted) return;
      setState(() {
        _publications
          ..clear()
          ..addAll(feed.publications);
        _page = feed.page;
        _totalCount = feed.totalCount;
        _hasNextPage = feed.hasNextPage;
        _loading = false;
        _error = null;
        _loadMoreFailed = false;
      });
      _rememberSnapshot();
    } on KakuyomuException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  Future<void> _loadNextPage() async {
    if (_loading || _loadingMore || _loadMoreFailed || !_hasNextPage) return;
    setState(() => _loadingMore = true);
    try {
      final KakuyomuPublicationFeed feed = await KakuyomuApi.instance
          .fetchPublications(genre: _genre, kind: _kindFilter, page: _page + 1);
      if (!mounted) return;
      setState(() {
        // 站点翻页偶尔会重复返回上一页尾部，按 slug 去重
        final Set<String> seen = _publications
            .map((KakuyomuPublicationSummary item) => item.slug)
            .toSet();
        for (final KakuyomuPublicationSummary item in feed.publications) {
          if (seen.add(item.slug)) _publications.add(item);
        }
        _page = feed.page;
        _totalCount = feed.totalCount;
        _hasNextPage = feed.hasNextPage;
        _loadingMore = false;
      });
      _rememberSnapshot();
    } on KakuyomuException {
      if (!mounted) return;
      // 已有列表照常看，失败只落在页脚
      setState(() {
        _loadingMore = false;
        _loadMoreFailed = true;
      });
    }
  }

  void _rememberSnapshot() {
    if (_publications.isEmpty) return;
    _snapshots[_snapshotKeyOf(_genre, _kindFilter)] = _PublicationSnapshot(
      publications: List<KakuyomuPublicationSummary>.of(_publications),
      page: _page,
      totalCount: _totalCount,
      hasNextPage: _hasNextPage,
      offset: _scrollController.hasClients ? _scrollController.offset : 0,
    );
  }

  /// 把当前分类的 chip 滚到分类栏中间，窄屏上尤其必要：
  /// 从别处带着分类进来时，选中的那一项很可能在屏幕外
  void _revealSelectedGenre() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final BuildContext? chip = _genreKeys[_genre]?.currentContext;
      if (chip == null) return;
      Scrollable.ensureVisible(
        chip,
        alignment: 0.5,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _selectGenre(KakuyomuPublicationGenre genre) async {
    if (genre == _genre) return;
    _rememberSnapshot();
    final _PublicationSnapshot? cached =
        _snapshots[_snapshotKeyOf(genre, _kindFilter)];
    setState(() {
      _genre = genre;
      _publications.clear();
      _page = 1;
      _totalCount = 0;
      _hasNextPage = true;
      _loadMoreFailed = false;
      _error = null;
      if (cached != null) {
        _publications.addAll(cached.publications);
        _page = cached.page;
        _totalCount = cached.totalCount;
        _hasNextPage = cached.hasNextPage;
      }
    });
    unawaited(_saveFilters());
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    _revealSelectedGenre();
    if (cached != null) {
      // 本次会话看过这个分类，直接出旧内容并回到原来的位置；
      // 想要新的就下拉刷新
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollController.hasClients) return;
        double target = cached.offset;
        final double max = _scrollController.position.maxScrollExtent;
        if (target > max) target = max;
        if (target < 0) target = 0;
        _scrollController.jumpTo(target);
      });
      if (_filtered) await _fillFilter();
      return;
    }
    await _loadFirstPage();
    if (_filtered) {
      await _fillFilter();
    }
  }

  /// 快照键：题材与介质两条轴都要带上，否则切了介质会拿回别的题材的旧内容
  String _snapshotKeyOf(
    KakuyomuPublicationGenre genre,
    KakuyomuPublicationKind? kind,
  ) {
    return genre.value + '|' + (kind?.value ?? '');
  }

  /// 切换介质筛选
  ///
  /// 站点 GraphQL 直接支持 kind，切完重新拉第一页：这样底部件数就是这个介质的
  /// 真实件数（漫画 1259、影像 19），而不是本地从已加载条目里筛出来的残缺结果。
  Future<void> _selectKind(KakuyomuPublicationKind? kind) async {
    if (kind == _kindFilter) return;
    _rememberSnapshot();
    final _PublicationSnapshot? cached =
        _snapshots[_snapshotKeyOf(_genre, kind)];
    setState(() {
      _kindFilter = kind;
      _publications.clear();
      _page = 1;
      _totalCount = 0;
      _hasNextPage = true;
      _loadMoreFailed = false;
      _error = null;
      if (cached != null) {
        _publications.addAll(cached.publications);
        _page = cached.page;
        _totalCount = cached.totalCount;
        _hasNextPage = cached.hasNextPage;
      }
    });
    unawaited(_saveFilters());
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    if (cached != null) {
      if (_filtered) await _fillFilter();
      return;
    }
    await _loadFirstPage();
    if (_filtered) {
      await _fillFilter();
    }
  }

  /// 关键词变化：先按已加载条目立即筛，停手一会儿再往后补页
  void _applyKeyword(String value) {
    final String next = value.trim();
    if (next == _keyword) return;
    setState(() => _keyword = next);
    unawaited(_saveFilters());
    _searchThrottle?.cancel();
    if (next.isEmpty) return;
    _searchThrottle = Timer(const Duration(milliseconds: 400), () {
      if (mounted) _fillFilter();
    });
  }

  void _clearKeyword() {
    _searchThrottle?.cancel();
    if (_searchController.text.isNotEmpty) _searchController.clear();
    if (_keyword.isEmpty) return;
    setState(() => _keyword = '');
    unawaited(_saveFilters());
  }

  /// 一键回到全部介质、全部关键词、全部发售状态
  ///
  /// 介质交给服务端筛，清掉之后要重新拉一页，不能只改本地状态
  void _clearAllFilters() {
    _clearKeyword();
    _selectMonthFilter('');
    _selectReleaseFilter(_ReleaseFilter.all);
    if (_kindFilter != null) {
      unawaited(_selectKind(null));
    }
  }

  /// 发售月份筛选：同样只改本地过滤
  ///
  /// 挑中某个月之后，已加载的条目往往摆不满一屏，往后补几页；可选月份本身
  /// 也是从已加载条目里取的，补页之后能选的月份会一起变多。
  void _selectMonthFilter(String value) {
    if (value == _monthFilter) return;
    setState(() => _monthFilter = value);
    unawaited(_saveFilters());
    if (value.isNotEmpty) unawaited(_fillFilter());
  }

  /// 已加载条目里出现过的发售月份，按日期由近及远排，「发售日未定」沉到末尾
  List<String> _availableMonths() {
    final Map<String, DateTime?> seen = <String, DateTime?>{};
    for (final KakuyomuPublicationSummary item in _publications) {
      final String label = _monthLabelOf(item);
      if (!seen.containsKey(label)) seen[label] = item.releasedDate;
    }
    final List<String> labels = seen.keys.toList();
    labels.sort((String a, String b) {
      final DateTime? dateA = seen[a];
      final DateTime? dateB = seen[b];
      if (dateA == null || dateB == null) {
        if (dateA != null) return -1;
        if (dateB != null) return 1;
        return 0;
      }
      return dateB.compareTo(dateA);
    });
    return labels;
  }

  /// 发售状态筛选：只改本地过滤，不用重新拉接口
  ///
  /// 站点按发售日从新到旧排，前几十条里预约中的新刊占了不少，
  /// 筛成哪一边，列表立刻只留那边的书。
  void _selectReleaseFilter(_ReleaseFilter value) {
    if (value == _releaseFilter) return;
    setState(() => _releaseFilter = value);
    unawaited(_saveFilters());
    // 筛下去之后要确认当前已加载的条目够摆一屏，不够就往后补页
    if (value != _ReleaseFilter.all) unawaited(_fillFilter());
  }

  /// 偏好里存的是枚举名，认不出来就当没筛过
  static _ReleaseFilter _releaseFilterOf(String name) {
    for (final _ReleaseFilter item in _ReleaseFilter.values) {
      if (item.name == name) return item;
    }
    return _ReleaseFilter.all;
  }

  /// 命中的条目太少时继续往后翻，最多补 8 页，避免一次筛出个空页面
  ///
  /// 关键词搜索同样走这里：本地匹配只能看到已加载的条目，搜不到就往后翻，
  /// 否则用户会以为分类里根本没有这本书。
  Future<void> _fillFilter() async {
    const int target = 24;
    int guard = 0;
    _setScanning(true);
    try {
      while (mounted && _filtered && guard < 8) {
        if (_visiblePublications.length >= target || !_hasNextPage) break;
        if (_loading || _loadingMore || _loadMoreFailed) break;
        guard++;
        setState(() => _loadingMore = true);
        try {
          final KakuyomuPublicationFeed feed = await KakuyomuApi.instance
              .fetchPublications(
                  genre: _genre, kind: _kindFilter, page: _page + 1);
          if (!mounted) return;
          setState(() {
            final Set<String> seen = _publications
                .map((KakuyomuPublicationSummary item) => item.slug)
                .toSet();
            for (final KakuyomuPublicationSummary item in feed.publications) {
              if (seen.add(item.slug)) _publications.add(item);
            }
            _page = feed.page;
            _totalCount = feed.totalCount;
            _hasNextPage = feed.hasNextPage;
            _loadingMore = false;
          });
          _rememberSnapshot();
        } on KakuyomuException {
          if (!mounted) return;
          setState(() {
            _loadingMore = false;
            _loadMoreFailed = true;
          });
          break;
        }
      }
    } finally {
      _setScanning(false);
    }
  }

  /// 扫描标记只在状态真的变了才重建，翻页循环里会反复调用
  void _setScanning(bool value) {
    if (!mounted || _scanning == value) return;
    setState(() => _scanning = value);
  }

  Future<void> _refresh() async {
    await _loadFirstPage(showLoading: false);
    if (_filtered) {
      await _fillFilter();
    }
  }

  Future<void> _openDetail(KakuyomuPublicationSummary publication) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => KakuyomuPublicationDetailPage(
          slug: publication.slug,
          initialTitle: publication.title,
          initialCoverUrl: publication.coverUrl,
          initialKind: publication.kind,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('书籍化作品')),
      floatingActionButton: _showBackToTop
          ? FloatingActionButton.small(
              onPressed: _scrollToTop,
              tooltip: '回到顶部',
              child: const Icon(Icons.vertical_align_top_rounded),
            )
          : null,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _buildGenreBar(context),
          _buildKindBar(context),
          _buildSearchBar(context),
          if (_history.isNotEmpty && _keyword.isEmpty && _searchFocus.hasFocus)
            _buildHistory(context),
          _buildSummaryRow(context),
          Expanded(child: _buildBody(context)),
        ],
      ),
    );
  }

  Widget _buildGenreBar(BuildContext context) {
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        children: <Widget>[
          for (final KakuyomuPublicationGenre genre
              in KakuyomuPublicationGenre.values)
            KeyedSubtree(
              key: _genreKeys.putIfAbsent(genre, () => GlobalKey()),
              child: _buildGenreChip(
                context,
                label: genre.label,
                selected: genre == _genre,
                onTap: () => _selectGenre(genre),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildKindBar(BuildContext context) {
    // 站点只认 NOVEL / COMIC / MOVIE 三种介质，枚举里那个 OTHER 是解析未知值
    // 时的兜底，不能拿来当筛选条件，传上去服务端会直接报枚举不存在
    const List<KakuyomuPublicationKind?> kinds = <KakuyomuPublicationKind?>[
      null,
      KakuyomuPublicationKind.novel,
      KakuyomuPublicationKind.comic,
      KakuyomuPublicationKind.movie,
    ];
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
        children: <Widget>[
          for (final KakuyomuPublicationKind? kind in kinds)
            _buildGenreChip(
              context,
              label: kind == null ? '全部介质' : kind.label,
              selected: kind == _kindFilter,
              onTap: () => _selectKind(kind),
            ),
          // 站点把预约中的新刊排在已发售前面，两种书各给一个开关；
          // 这一栏本来就横向滚动，塞这里比占摘要行的地方合适
          _buildGenreChip(
            context,
            label: '只看已发售',
            selected: _releaseFilter == _ReleaseFilter.released,
            onTap: () => _selectReleaseFilter(
              _releaseFilter == _ReleaseFilter.released
                  ? _ReleaseFilter.all
                  : _ReleaseFilter.released,
            ),
          ),
          _buildGenreChip(
            context,
            label: '只看预约',
            selected: _releaseFilter == _ReleaseFilter.upcoming,
            onTap: () => _selectReleaseFilter(
              _releaseFilter == _ReleaseFilter.upcoming
                  ? _ReleaseFilter.all
                  : _ReleaseFilter.upcoming,
            ),
          ),
        ],
      ),
    );
  }

  /// 最近搜过的书名与作者：点一下再搜一次，右侧一键清空
  ///
  /// 只露最近四条，多了会把下面的列表顶走；完整历史仍在本地存着，
  /// 被挤下去的词下次搜索时会被重新提到第一位。
  Widget _buildHistory(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                '最近搜索',
                style:
                    context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
              ),
              const Spacer(),
              TextButton(
                onPressed: _clearHistory,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
                child: Text('清空', style: context.bodySmall),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: _history
                .take(4)
                .map((String keyword) => _buildHistoryChip(context, keyword))
                .toList(),
          ),
        ],
      ),
    );
  }

  /// 单条历史：点主体回填并立刻搜，点右侧叉号从历史里移掉
  Widget _buildHistoryChip(BuildContext context, String keyword) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colorScheme.outline.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          InkWell(
            borderRadius:
                const BorderRadius.horizontal(left: Radius.circular(16)),
            onTap: () => _submitKeyword(keyword),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 140),
                child: Text(
                  keyword,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.bodySmall,
                ),
              ),
            ),
          ),
          InkWell(
            borderRadius:
                const BorderRadius.horizontal(right: Radius.circular(16)),
            onTap: () => _forgetKeyword(keyword),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(2, 6, 8, 6),
              child: Icon(
                Icons.close_rounded,
                size: 14,
                color: context.iconTintOr(colorScheme.onSurfaceVariant),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchBar(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
      child: SizedBox(
        height: 38,
        child: TextField(
          controller: _searchController,
          focusNode: _searchFocus,
          textInputAction: TextInputAction.search,
          onChanged: _applyKeyword,
          onSubmitted: _submitKeyword,
          style: context.bodySmall,
          decoration: InputDecoration(
            isDense: true,
            filled: true,
            fillColor:
                colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
            hintText: '搜书名或作者，中日文都行',
            hintStyle: context.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
            prefixIconConstraints: const BoxConstraints(
              minWidth: 34,
              minHeight: 34,
            ),
            suffixIcon: _keyword.isEmpty
                ? null
                : IconButton(
                    iconSize: 16,
                    onPressed: _clearKeyword,
                    tooltip: '清空搜索',
                    icon: const Icon(Icons.close_rounded),
                  ),
            suffixIconConstraints: const BoxConstraints(
              minWidth: 34,
              minHeight: 34,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(19),
              borderSide: BorderSide.none,
            ),
            contentPadding: const EdgeInsets.symmetric(vertical: 8),
          ),
        ),
      ),
    );
  }

  Widget _buildGenreChip(
    BuildContext context, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            color: selected ? colorScheme.secondaryContainer : null,
            border: Border.all(
              color: selected
                  ? colorScheme.secondaryContainer
                  : colorScheme.outline.withValues(alpha: 0.4),
            ),
          ),
          child: Text(
            label,
            style: context.bodySmall?.copyWith(
              color: selected
                  ? colorScheme.onSecondaryContainer
                  : colorScheme.onSurfaceVariant,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSummaryRow(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    // 件数一律用站点给的 totalCount：本地只加载了几十件，不能拿来当分类总数
    final String scope =
        _genre == KakuyomuPublicationGenre.all ? '全部题材' : _genre.label;
    final String kindLabel = _kindFilter == null ? '' : '·' + _kindFilter!.label;
    final String loaded = _totalCount > 0
        ? scope +
            kindLabel +
            '：共 ' +
            _totalCount.toString() +
            ' 件 · 已加载 ' +
            _publications.length.toString() +
            ' 件 · 预约近的在前'
        : scope + kindLabel + '：站点还没有作品';
    // 关键词与「只看已发售」都在已加载的条目里筛，所以把本类总数一并写出来，
    // 免得让人以为整个分类只有这么几本
    final String tag = _filterTag;
    final String upcomingHint = _soonestUpcomingHint();
    final String base = _filtered
        ? '$tag 筛出 ${_visiblePublications.length} 件 · 本类共 $_totalCount 件' +
            upcomingHint
        : loaded + upcomingHint;
    // 往后翻页找的时候把动作写出来，和「已加载」区分开
    final String count = _scanning ? '正在往后翻找…' + base : base;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              count,
              style:
                  context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
            ),
          ),
          // 月份只能在已加载的条目里挑：站点没有按月查询，翻得越多可选月份越多
          PopupMenuButton<String>(
            tooltip: '按发售月份筛选',
            padding: EdgeInsets.zero,
            iconSize: 20,
            onSelected: _selectMonthFilter,
            icon: Icon(
              Icons.calendar_month_rounded,
              color: _monthFilter.isEmpty ? null : colorScheme.primary,
            ),
            itemBuilder: (BuildContext context) {
              return <PopupMenuEntry<String>>[
                CheckedPopupMenuItem<String>(
                  value: '',
                  checked: _monthFilter.isEmpty,
                  child: const Text('全部月份'),
                ),
                const PopupMenuDivider(),
                for (final String month in _availableMonths())
                  CheckedPopupMenuItem<String>(
                    value: month,
                    checked: _monthFilter == month,
                    child: Text(month),
                  ),
              ];
            },
          ),
          // 筛选生效时给个一键复原：介质与关键词分别在两行，逐个点回去太绕
          if (_filtered)
            TextButton(
              onPressed: _clearAllFilters,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text('清除筛选', style: context.bodySmall),
            ),
          IconButton(
            onPressed: _toggleViewMode,
            tooltip: _compactView ? '切换封面墙' : '切换紧凑列表',
            visualDensity: VisualDensity.compact,
            iconSize: 20,
            icon: Icon(
              _compactView ? Icons.grid_view_rounded : Icons.view_list_rounded,
            ),
          ),
          if (_loading)
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
        ],
      ),
    );
  }

  /// 首屏骨架：封面墙铺一片格子、紧凑列表铺几行，形状和真内容一致，
  /// 数据回来时版面不跳。占位块只用主题色，不画具体形状。
  Widget _buildSkeleton(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final Color block = colorScheme.surfaceContainerHighest;
    if (_compactView) {
      return ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
        itemCount: 8,
        itemBuilder: (BuildContext context, int index) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Container(
                  width: 52,
                  height: 74,
                  decoration: BoxDecoration(
                    color: block,
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      _buildSkeletonBar(block, 0.72, 14),
                      const SizedBox(height: 7),
                      _buildSkeletonBar(block, 0.45, 12),
                      const SizedBox(height: 7),
                      _buildSkeletonBar(block, 0.9, 12),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 120,
        mainAxisSpacing: 14,
        crossAxisSpacing: 12,
        childAspectRatio: 0.52,
      ),
      itemCount: 12,
      itemBuilder: (BuildContext context, int index) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  color: block,
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
            const SizedBox(height: 7),
            _buildSkeletonBar(block, 0.92, 12),
            const SizedBox(height: 5),
            _buildSkeletonBar(block, 0.58, 12),
          ],
        );
      },
    );
  }

  Widget _buildSkeletonBar(Color color, double widthFactor, double height) {
    return FractionallySizedBox(
      alignment: Alignment.centerLeft,
      widthFactor: widthFactor,
      child: Container(
        height: height,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(4),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading && _publications.isEmpty) {
      // 首屏别只放一个转圈：先按当前展示方式把格子铺出来，图回来了直接填进去
      return _buildSkeleton(context);
    }
    final String? error = _error;
    if (error != null && _publications.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(error, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => _loadFirstPage(),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    final List<KakuyomuPublicationSummary> visible = _visiblePublications;
    if (_publications.isEmpty) {
      // 创作论·评论在站点上确实是 0 件，这里照实说，不要提示成加载失败
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('这个分类下还没有书籍化作品', textAlign: TextAlign.center),
        ),
      );
    }
    if (visible.isEmpty && _filtered) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                // 筛成一边时把原因说清楚：是还没到发售日，还是这批里没有预约的，
                // 不是没搜到，往后翻或者点回全部就有
                _emptyHint,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                _hasNextPage ? '这个分类还有没加载完的条目' : '这个分类已经到底了',
                textAlign: TextAlign.center,
                style: context.bodySmall,
              ),
              const SizedBox(height: 12),
              if (_hasNextPage)
                TextButton(
                  onPressed: _fillFilter,
                  child: const Text('再往后找找'),
                ),
              TextButton(
                onPressed: _clearAllFilters,
                child: const Text('清除筛选'),
              ),
            ],
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _refresh,
      // 固定的 childAspectRatio 在不同列宽下留白差很多：
      // 按实际列宽推算格子高度，封面比例不变，下方文字也不挤
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          const double spacing = 12;
          const double maxExtent = 240;
          double gridWidth = constraints.maxWidth - 32;
          if (gridWidth < 1) gridWidth = 1;
          int columns = (gridWidth / (maxExtent + spacing)).ceil();
          if (columns < 1) columns = 1;
          if (columns > 6) columns = 6;
          final double tileWidth =
              (gridWidth - (columns - 1) * spacing) / columns;
          // 两种视图都按月分段：封面墙靠段头认月份，紧凑列表靠段头分隔行
          final List<_CompactGroup> groups = _compactGroups(visible);
          return CustomScrollView(
            controller: _scrollController,
            slivers: <Widget>[
              if (_compactView)
                // 分组头吸顶：四百多件一路翻下去，当前落在哪个月、哪一段
                // 得一直摆在顶上，不然每次都得滑回去认
                for (final _CompactGroup group in groups) ...<Widget>[
                  SliverToBoxAdapter(
                    child: SizedBox(height: group.start == 0 ? 4 : 12),
                  ),
                  SliverToBoxAdapter(
                    child: _buildMonthHeader(
                      context,
                      group.label,
                      group.count,
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (BuildContext context, int index) {
                          final int itemIndex = group.start + index;
                          // 分组之后的第一条不再画线：分组头自己就把两段分开了
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              if (index > 0)
                                const Divider(height: 1, thickness: 0.6),
                              _buildCompactTile(
                                context,
                                visible[itemIndex],
                                itemIndex,
                              ),
                            ],
                          );
                        },
                        childCount: group.count,
                      ),
                    ),
                  ),
                ]
              else
                // 预约段与已发售段方向相反，交界处插一条说明，
                // 免得封面墙滑到一半忽然从未来跳回过去
                ..._buildGridSections(
                  context,
                  visible,
                  groups: groups,
                  maxExtent: maxExtent,
                  spacing: spacing,
                  tileWidth: tileWidth,
                ),
              if (_compactView)
                const SliverToBoxAdapter(child: SizedBox(height: 8)),
              SliverToBoxAdapter(child: _buildFooter(context)),
            ],
          );
        },
      ),
    );
  }

  /// 搜索命中处标出来：筛完只剩几行，光看缩略图还得自己逐字找是哪几个字对上了
  ///
  /// 匹配不区分大小写，显示仍用原文；标题是译文，译文里没命中就照原样整段显示，
  /// 不会因为原文命中而把标题涂花。
  Widget _highlightedText(
    BuildContext context,
    String text,
    TextStyle? style, {
    int? maxLines,
  }) {
    final TextOverflow overflow =
        maxLines == null ? TextOverflow.clip : TextOverflow.ellipsis;
    final String keyword = _keyword.trim().toLowerCase();
    if (keyword.isEmpty || text.isEmpty) {
      return Text(text, maxLines: maxLines, overflow: overflow, style: style);
    }
    final String lower = text.toLowerCase();
    if (!lower.contains(keyword)) {
      return Text(text, maxLines: maxLines, overflow: overflow, style: style);
    }
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextStyle hit = TextStyle(
      backgroundColor: colorScheme.primaryContainer,
      color: colorScheme.onPrimaryContainer,
      fontWeight: FontWeight.w600,
    );
    final List<TextSpan> spans = <TextSpan>[];
    int start = 0;
    while (start < text.length) {
      final int at = lower.indexOf(keyword, start);
      if (at < 0) {
        spans.add(TextSpan(text: text.substring(start)));
        break;
      }
      if (at > start) {
        spans.add(TextSpan(text: text.substring(start, at)));
      }
      spans.add(
        TextSpan(text: text.substring(at, at + keyword.length), style: hit),
      );
      start = at + keyword.length;
    }
    return Text.rich(
      TextSpan(children: spans),
      maxLines: maxLines,
      overflow: overflow,
      style: style,
    );
  }

  /// 作者行顺带带上发售状态：书籍化列表里除了书名，最想知道的就是什么时候出，
  /// 预约中的那批要在日期后面标出来，否则光看日期分不清出没出
  ///
  /// 作者名走缓存译文，不额外排队；站点没给发售日时只显示作者。
  String _authorLine(KakuyomuPublicationSummary publication) {
    final String authors = kakuCachedTranslation(publication.authorsText);
    final String date = publication.releaseStateLabel;
    if (date.isEmpty) return authors;
    if (authors.isEmpty) return date;
    return authors + ' · ' + date;
  }

  Widget _buildTile(
    BuildContext context,
    KakuyomuPublicationSummary publication,
    int index,
  ) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String releaseBadge = kakuyomuReleaseBadgeOf(publication.releasedAt);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _openDetail(publication),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          AspectRatio(
            // 站点封面是 703x1000，按这个比例留位，图还没到时版面也不跳
            aspectRatio: 0.703,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  KakuyomuCoverImage(
                    url: kakuyomuCoverThumbUrl(publication.coverUrl),
                    decodeWidth: 480,
                  ),
                  Positioned(
                    left: 6,
                    top: 6,
                    child: _buildKindBadge(context, publication.kind),
                  ),
                  if (releaseBadge.isNotEmpty)
                    Positioned(
                      right: 6,
                      top: 6,
                      child: _buildReleaseBadge(
                        context,
                        releaseBadge,
                        upcoming: publication.isUpcoming,
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          _highlightedText(
            context,
            // 只有首屏这些插队翻：整页几十上百部作品都按优先排的话，
            // 队列每次重建都被搅一遍，反而谁都译不出来
            kakuTranslate(publication.title, priority: index < 12),
            context.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
              height: 1.25,
            ),
            maxLines: 2,
          ),
          const SizedBox(height: 2),
          _highlightedText(
            context,
            _authorLine(publication),
            context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
            maxLines: 1,
          ),
        ],
      ),
    );
  }

  /// 紧凑列表按月分组的连续段
  ///
  /// 按发售月份插分组头，把月份边界画出来，不用再靠作者行末尾那串日期
  /// 一行行认。预约段与已发售段的方向相反，同一个月可能两头各出现一次，
  /// 所以标签前面带上预约/已发售，避免看见两个一模一样的月份头。
  /// 返回连续段而不是扁平行表：吸顶头要按组各切一个 Sliver。
  List<_CompactGroup> _compactGroups(
    List<KakuyomuPublicationSummary> visible,
  ) {
    final List<_CompactGroup> groups = <_CompactGroup>[];
    if (visible.isEmpty) return groups;
    String current = _groupLabelOf(visible.first);
    int start = 0;
    for (int index = 1; index < visible.length; index++) {
      final String label = _groupLabelOf(visible[index]);
      if (label == current) continue;
      groups.add(
        _CompactGroup(label: current, start: start, count: index - start),
      );
      current = label;
      start = index;
    }
    groups.add(
      _CompactGroup(
        label: current,
        start: start,
        count: visible.length - start,
      ),
    );
    return groups;
  }

  /// 分组标签：全部题材下把预约/已发售写进标签，
  /// 已经按状态筛过就只剩一种，只留月份免得每行都重复一遍
  String _groupLabelOf(KakuyomuPublicationSummary publication) {
    final String month = _monthLabelOf(publication);
    if (_releaseFilter != _ReleaseFilter.all) return month;
    return (publication.isUpcoming ? '预约 · ' : '已发售 · ') + month;
  }

  /// 分组用的月份文案
  String _monthLabelOf(KakuyomuPublicationSummary publication) {
    final DateTime? date = publication.releasedDate;
    if (date == null) return '发售日未定';
    return date.year.toString() + '年' + date.month.toString() + '月';
  }

  /// 分组头：月份 + 这个月出了几本
  ///
  /// 高度跟着字号走，不写死：写死了系统字体一放大，字就被挤出边界半截，
  /// 又被紧跟着的内容压住，看着就是日期缺了一块。
  /// 这一条也不再吸顶——吸顶的那条会一直悬在列表上方，滚到哪儿都挡掉一截内容。
  Widget _buildMonthHeader(BuildContext context, String label, int count) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Row(
        children: <Widget>[
          Container(
            width: 3,
            height: 13,
            decoration: BoxDecoration(
              color: colorScheme.primary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.labelLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            count.toString() + ' 件',
            style: context.labelSmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  /// 封面墙按月分段，段头吸顶
  ///
  /// 站点一页 40 件、整类近四千件，光靠格子里的发售角标分不清自己翻到哪个月；
  /// 段头留在顶上，一路往下才认得出当前落在哪年哪月。
  List<Widget> _buildGridSections(
    BuildContext context,
    List<KakuyomuPublicationSummary> visible, {
    required List<_CompactGroup> groups,
    required double maxExtent,
    required double spacing,
    required double tileWidth,
  }) {
    Widget gridSlice(_CompactGroup group) {
      return SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        sliver: SliverGrid(
          gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: maxExtent,
            mainAxisSpacing: 14,
            crossAxisSpacing: spacing,
            // 封面按 0.703 占高，再留 72 给两行书名和一行作者
            mainAxisExtent: tileWidth / 0.703 + 72,
          ),
          delegate: SliverChildBuilderDelegate(
            (BuildContext context, int index) => _buildTile(
              context,
              visible[group.start + index],
              group.start + index,
            ),
            childCount: group.count,
          ),
        ),
      );
    }

    if (groups.isEmpty) {
      return <Widget>[
        gridSlice(_CompactGroup(label: '', start: 0, count: visible.length)),
      ];
    }
    final List<Widget> slivers = <Widget>[];
    for (final _CompactGroup group in groups) {
      slivers.add(
        SliverToBoxAdapter(
          child: SizedBox(height: group.start == 0 ? 4 : 12),
        ),
      );
      slivers.add(
        SliverToBoxAdapter(
          child: _buildMonthHeader(context, group.label, group.count),
        ),
      );
      slivers.add(gridSlice(group));
    }
    return slivers;
  }

  /// 紧凑列表的一行：小封面 + 书名 + 作者 + 一句话简介
  ///
  /// 站点列表条目本来就带 catchphrase，网格里放不下，列表视图正好给它一行
  /// 位置。简介只用已缓存的译文，几十行全去排队会把额度摊薄到译不出东西。
  Widget _buildCompactTile(
    BuildContext context,
    KakuyomuPublicationSummary publication,
    int index,
  ) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String catchphrase = kakuCachedTranslation(publication.catchphrase);
    final String releaseBadge = kakuyomuReleaseBadgeOf(publication.releasedAt);
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => _openDetail(publication),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SizedBox(
              width: 52,
              child: AspectRatio(
                // 封面仍是 703x1000，缩小后版面与详情页一致
                aspectRatio: 0.703,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      KakuyomuCoverImage(
                        url: kakuyomuCoverThumbUrl(publication.coverUrl),
                        decodeWidth: 160,
                      ),
                      Positioned(
                        left: 3,
                        top: 3,
                        child: _buildKindBadge(context, publication.kind),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: _highlightedText(
                          context,
                          kakuTranslate(publication.title, priority: index < 12),
                          context.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            height: 1.25,
                          ),
                          maxLines: 2,
                        ),
                      ),
                      // 封面墙上有角标，列表视图也摆一个，
                      // 免得切过来还得靠作者行末尾那串日期分辨
                      if (releaseBadge.isNotEmpty) ...<Widget>[
                        const SizedBox(width: 6),
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: _buildReleaseBadge(
                            context,
                            releaseBadge,
                            upcoming: publication.isUpcoming,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  _highlightedText(
                    context,
                    _authorLine(publication),
                    context.bodySmall
                        ?.copyWith(color: colorScheme.onSurfaceVariant),
                    maxLines: 1,
                  ),
                  if (catchphrase.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 3),
                    _highlightedText(
                      context,
                      catchphrase,
                      context.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant
                            .withValues(alpha: 0.85),
                      ),
                      maxLines: 2,
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 4),
            Padding(
              padding: const EdgeInsets.only(top: 18),
              child: Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: context.iconTintOr(colorScheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 封面右上角的发售角标：预约段整段排在前面，一屏看下去几乎都是还没出的书，
  /// 光看作者行末尾那串日期容易看漏，预约中的直接把还剩几天写出来；
  /// 刚上架不到一个月的标「新刊」，跟已经放了一两年的旧作区分开。
  Widget _buildReleaseBadge(
    BuildContext context,
    String text, {
    required bool upcoming,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: (upcoming
                ? colorScheme.tertiaryContainer
                : colorScheme.primaryContainer)
            .withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: context.bodySmall?.copyWith(
          fontSize: 9,
          height: 1.1,
          fontWeight: FontWeight.w600,
          color: upcoming
              ? colorScheme.onTertiaryContainer
              : colorScheme.onPrimaryContainer,
        ),
      ),
    );
  }

  Widget _buildKindBadge(BuildContext context, KakuyomuPublicationKind kind) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xCC000000),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        kind.label,
        style: context.labelSmall?.copyWith(color: const Color(0xFFFFFFFF)),
      ),
    );
  }

  Widget _buildFooter(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final Widget child;
    if (_loadingMore) {
      child = const SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    } else if (_loadMoreFailed) {
      child = TextButton(
        onPressed: () {
          setState(() => _loadMoreFailed = false);
          _loadNextPage();
        },
        child: const Text('加载失败，点击重试'),
      );
    } else if (_hasNextPage) {
      child = Text(
        '继续上滑加载更多',
        style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
      );
    } else {
      // 站点 totalCount 偶尔比能翻到的多一两条（影像 19 件只列出 18 件），
      // 到底时把两个数都写出来，不留下对不上的空格
      final int shown = _publications.length;
      final String tail = _totalCount > shown && !_filtered
          ? '站点共 $_totalCount 件，可浏览 $shown 件，已到底'
          : '共 $shown 件，已到底';
      child = Text(
        _filtered
            ? '$_filterTag 筛出 ${_visiblePublications.length} 件，已到底'
            : tail,
        style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      child: Center(child: child),
    );
  }
}

/// 紧凑列表的一组：一个分组头 + 组内作品
class _CompactGroup {
  const _CompactGroup({
    required this.label,
    required this.start,
    required this.count,
  });

  /// 分组头文案，全部题材下带预约/已发售前缀
  final String label;

  /// 组内第一件在可见列表里的下标
  final int start;

  /// 组内有几件
  final int count;
}

/// 单个题材的加载结果快照
class _PublicationSnapshot {
  _PublicationSnapshot({
    required this.publications,
    required this.page,
    required this.totalCount,
    required this.hasNextPage,
    required this.offset,
  });

  final List<KakuyomuPublicationSummary> publications;
  final int page;
  final int totalCount;
  final bool hasNextPage;
  final double offset;
}
