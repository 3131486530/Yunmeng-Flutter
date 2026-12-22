import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/models/kakuyomu_models.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_api.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_favorites.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_progress.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_contest_page.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_favorites_page.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_publication_page.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_status_badge.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_text.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_work_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// カクヨム（kakuyomu.jp）入口页
///
/// 顶部关键词搜索，下方展示搜索结果；关键词为空时展示站点周榜。
/// 列表滚动到接近底部时自动加载下一页，支持下拉刷新。
class KakuyomuPage extends ConsumerStatefulWidget {
  const KakuyomuPage({super.key, this.initialKeyword = ''});

  /// 从详情页点标签回跳时带过来的关键词，优先于上次搜索的记忆
  final String initialKeyword;

  @override
  ConsumerState<KakuyomuPage> createState() => _KakuyomuPageState();
}

class _KakuyomuPageState extends ConsumerState<KakuyomuPage> {
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  /// 筛选条自己的滚动位置：题材排在最后，恢复出来的选中项可能在屏幕外
  final ScrollController _filterScrollController = ScrollController();

  /// 题材那一行自己一个滚动位置，和周期/篇幅那一行互不影响
  final ScrollController _genreScrollController = ScrollController();
  final Map<String, GlobalKey> _filterChipKeys = <String, GlobalKey>{};
  final List<KakuyomuWorkSummary> _works = <KakuyomuWorkSummary>[];

  String _keyword = '';
  int _page = 1;

  /// 排行榜与搜索的筛选条件：切到哪一项就用哪一项重新拉第一页
  KakuyomuRankingGenre _genre = KakuyomuRankingGenre.all;
  KakuyomuRankingPeriod _period = KakuyomuRankingPeriod.weekly;
  KakuyomuRankingLength _length = KakuyomuRankingLength.long;
  KakuyomuSearchOrder _order = KakuyomuSearchOrder.relevance;
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasNextPage = true;

  /// 只看没读过的：榜单翻到后面全是读过的时候用来过滤掉已读条目
  bool _hideRead = false;

  /// 首次进入时先恢复上次的搜索条件，这期间不闪空列表
  bool _restoring = true;
  String? _error;

  /// 本地留下过阅读进度的作品，用于列表「已读」角标
  Set<String> _readWorkIds = <String>{};

  /// 已经为哪些作品排过骨架文本的翻译
  ///
  /// 列表每 400ms 就可能因为译文进展重建一次，重建时 itemBuilder 会重跑，
  /// 记下 id 就不必对同一部作品反复算指纹、反复入队。
  final Set<String> _primedWorkIds = <String>{};

  /// 译文进度的合并器：后台一批一批往前推，通知合并成 400ms 一次刷新
  late final KakuTranslationThrottle _translationThrottle =
      KakuTranslationThrottle(() {
    if (mounted) setState(() {});
  });

  /// 上次的关键词与筛选条件，存 shared_preferences
  static const String _prefKeyword = 'kakuyomu.search.keyword';
  static const String _prefGenre = 'kakuyomu.search.genre';
  static const String _prefPeriod = 'kakuyomu.search.period';
  static const String _prefLength = 'kakuyomu.search.length';
  static const String _prefOrder = 'kakuyomu.search.order';
  static const String _prefHideRead = 'kakuyomu.search.hideRead';
  static const String _prefHistory = 'kakuyomu.search.history';

  /// 搜过的关键词，最近的排前面，最多留 8 个
  List<String> _history = <String>[];

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_handleScroll);
    // 带着标签进来的关键词先落位，避免恢复上次搜索时把它覆盖掉
    final String pinned = widget.initialKeyword.trim();
    if (pinned.isNotEmpty) {
      _keyword = pinned;
      _searchController.text = pinned;
    }
    _restoreSearchState();
    // 译文缓存是异步读出来的，加载完再刷一次，已译过的句子首屏就是中文
    warmUpKakuyomuTranslation().then((_) {
      if (mounted) setState(() {});
    });
    // 收藏数量要显示在入口上，收藏夹一变就重建一次
    KakuyomuFavorites.instance.addListener(_handleFavoritesChanged);
    KakuyomuFavorites.instance.ensureLoaded().then((_) {
      if (mounted) setState(() {});
    });
    // 后台译完一批就重建一次，标题与正文逐段从日文换成中文
    kakuyomuTranslationRevision.addListener(_handleTranslationUpdated);
  }

  /// 后台翻译有进展时刷新界面
  ///
  /// 榜单一次几十部作品，每部都要算书名与简介的指纹，通知一次就整页重建
  /// 会明显掉帧，这里合并成 400ms 一次。
  void _handleTranslationUpdated() {
    _translationThrottle.schedule();
  }

  /// 恢复上次的关键词与筛选条件，然后拉第一页并同步已读作品
  Future<void> _restoreSearchState() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    if (widget.initialKeyword.trim().isEmpty) {
      final String keyword = prefs.getString(_prefKeyword) ?? '';
      _keyword = keyword;
      _searchController.text = keyword;
    }
    _history = prefs.getStringList(_prefHistory) ?? <String>[];
    _genre = _enumByName(
      KakuyomuRankingGenre.values,
      prefs.getString(_prefGenre),
      KakuyomuRankingGenre.all,
    );
    _period = _enumByName(
      KakuyomuRankingPeriod.values,
      prefs.getString(_prefPeriod),
      KakuyomuRankingPeriod.weekly,
    );
    _length = _enumByName(
      KakuyomuRankingLength.values,
      prefs.getString(_prefLength),
      KakuyomuRankingLength.long,
    );
    _order = _enumByName(
      KakuyomuSearchOrder.values,
      prefs.getString(_prefOrder),
      KakuyomuSearchOrder.relevance,
    );
    // 只看未读是纯本地开关，站点没有对应参数，读不到就当关着
    _hideRead = prefs.getBool(_prefHideRead) ?? false;
    setState(() => _restoring = false);
    await Future.wait(<Future<void>>[
      _loadFirstPage(saveState: false),
      _refreshReadIds(),
    ]);
  }

  /// 存档里的枚举名可能来自老版本，认不出来就退回默认值
  T _enumByName<T extends Enum>(List<T> values, String? name, T fallback) {
    if (name == null || name.isEmpty) return fallback;
    for (final T value in values) {
      if (value.name == name) return value;
    }
    return fallback;
  }

  Future<void> _saveSearchState() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefKeyword, _keyword);
    await prefs.setString(_prefGenre, _genre.name);
    await prefs.setString(_prefPeriod, _period.name);
    await prefs.setString(_prefLength, _length.name);
    await prefs.setString(_prefOrder, _order.name);
    await prefs.setBool(_prefHideRead, _hideRead);
  }

  /// 记住搜过的关键词：重复的提到最前，最多留 8 个
  Future<void> _rememberKeyword(String keyword) async {
    final String value = keyword.trim();
    if (value.isEmpty) return;
    final List<String> next = <String>[
      value,
      ..._history.where((String item) => item != value),
    ].take(8).toList();
    if (!mounted) return;
    setState(() => _history = next);
    await _saveHistory(next);
  }

  /// 从历史里删掉一条
  Future<void> _forgetKeyword(String keyword) async {
    final List<String> next =
        _history.where((String item) => item != keyword).toList();
    if (!mounted) return;
    setState(() => _history = next);
    await _saveHistory(next);
  }

  /// 清空历史
  Future<void> _clearHistory() async {
    if (!mounted) return;
    setState(() => _history = <String>[]);
    await _saveHistory(const <String>[]);
  }

  /// 历史只是便利功能，落盘失败不影响搜索，异常吞掉
  Future<void> _saveHistory(List<String> value) async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_prefHistory, value);
    } catch (_) {
      // 存不下就算了，历史丢了不影响搜索
    }
  }

  Future<void> _refreshReadIds() async {
    final Set<String> ids = await KakuyomuProgressStore.instance.readWorkIds();
    if (!mounted) return;
    setState(() => _readWorkIds = ids);
  }

  /// 列表实际展示的作品
  ///
  /// 开了「只看未读」就把本地留下过进度的条目挡掉：已读数据本来就是本地算的，
  /// 站点分页不受影响，翻页继续拉，过滤只在渲染这层做。
  List<KakuyomuWorkSummary> get _visibleWorks {
    if (!_hideRead) return _works;
    return _works
        .where((KakuyomuWorkSummary work) => !_readWorkIds.contains(work.id))
        .toList();
  }

  /// 切换「只看未读」：纯本地过滤，不重新请求站点，切换即时生效
  Future<void> _toggleHideRead() async {
    setState(() => _hideRead = !_hideRead);
    await _saveSearchState();
  }

  /// 每个筛选 chip 一个稳定的 key，用来把选中项滚进视野
  GlobalKey _filterChipKey(String label) =>
      _filterChipKeys.putIfAbsent(label, () => GlobalKey());

  /// 把当前选中的 chip 滚到筛选条中间
  ///
  /// 恢复上次条件后，选中的题材可能停在屏幕外，看起来像没选中任何一项；
  /// 等这一帧布局完成再滚，否则拿不到 chip 的渲染位置。
  void _revealFilterChip(String label) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final BuildContext? chipContext = _filterChipKeys[label]?.currentContext;
      if (chipContext == null) return;
      Scrollable.ensureVisible(
        chipContext,
        alignment: 0.5,
        duration: const Duration(milliseconds: 200),
      );
    });
  }

  @override
  void dispose() {
    _translationThrottle.dispose();
    _scrollController.removeListener(_handleScroll);
    _scrollController.dispose();
    _filterScrollController.dispose();
    _genreScrollController.dispose();
    _searchController.dispose();
    kakuyomuTranslationRevision.removeListener(_handleTranslationUpdated);
    KakuyomuFavorites.instance.removeListener(_handleFavoritesChanged);
    flushKakuyomuTranslation();
    super.dispose();
  }

  /// 收藏夹变化时刷新入口上的数量
  void _handleFavoritesChanged() {
    if (mounted) setState(() {});
  }

  void _handleScroll() {
    if (!_scrollController.hasClients) return;
    final double threshold = _scrollController.position.maxScrollExtent - 240;
    if (_scrollController.position.pixels < threshold) return;
    _loadNextPage();
  }

  Future<void> _loadFirstPage({bool showLoading = true, bool saveState = true}) async {
    // 换关键词或换筛选条件后回到顶部，避免沿用上一次的滚动位置
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    setState(() {
      if (showLoading) _loading = true;
      _error = null;
      _page = 1;
      _hasNextPage = true;
      // 换了条件就是另一批作品，预翻译记录一并清掉
      _primedWorkIds.clear();
    });
    // 换条件后把选中项滚进筛选条视野，免得选中状态停在屏幕外
    _revealFilterChip(
      _searchController.text.trim().isNotEmpty ? _order.label : _genre.label,
    );
    if (saveState) await _saveSearchState();
    try {
      final KakuyomuFeedPage feed = await KakuyomuApi.instance.fetchWorks(
        keyword: _keyword,
        page: 1,
        genre: _genre,
        period: _period,
        length: _length,
        order: _order,
      );
      if (!mounted) return;
      setState(() {
        _works
          ..clear()
          ..addAll(feed.works);
        _hasNextPage = feed.hasNextPage;
        _loading = false;
      });
      // 翻译不再整页入队：卡片真正被构建（滚进视口附近）时才预热，
      // 免得一个榜单几十部作品一次性堆进队列，当前看到的内容排在后面
    } on KakuyomuException catch (error) {
      if (!mounted) return;
      setState(() {
        _works.clear();
        _error = error.message;
        _loading = false;
        _hasNextPage = false;
      });
    }
  }

  Future<void> _loadNextPage() async {
    if (_loading || _loadingMore || !_hasNextPage) return;
    setState(() => _loadingMore = true);
    try {
      final KakuyomuFeedPage feed = await KakuyomuApi.instance.fetchWorks(
        keyword: _keyword,
        page: _page + 1,
        genre: _genre,
        period: _period,
        length: _length,
        order: _order,
      );
      if (!mounted) return;
      setState(() {
        _page += 1;
        _works.addAll(feed.works);
        _hasNextPage = feed.hasNextPage;
        _loadingMore = false;
      });
      // 新一页也只登记数据，等卡片滚进视口再按条目预热
    } on KakuyomuException {
      if (!mounted) return;
      setState(() {
        _hasNextPage = false;
        _loadingMore = false;
      });
    }
  }

  /// 提交搜索：关键词去掉首尾空白后再回填输入框，列表与输入框始终一致
  void _submitSearch(String value) {
    final String keyword = value.trim();
    if (_searchController.text != keyword) {
      _searchController.text = keyword;
    }
    _keyword = keyword;
    _rememberKeyword(keyword);
    _loadFirstPage();
  }

  /// 清空关键词：输入框、生效条件、持久化状态一起复位，退回榜单
  void _clearSearch() {
    FocusScope.of(context).unfocus();
    setState(() {
      _searchController.clear();
      _keyword = '';
      _order = KakuyomuSearchOrder.relevance;
    });
    _loadFirstPage();
  }

  /// 下拉刷新：重拉第一页并同步已读状态，不整屏转圈
  Future<void> _handleRefresh() async {
    await Future.wait(<Future<void>>[
      _loadFirstPage(showLoading: false),
      _refreshReadIds(),
    ]);
  }

  /// 从详情页返回：点了标签就按标签搜，否则只刷新已读角标
  Future<void> _openWork(KakuyomuWorkSummary work) async {
    final String? tag = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        builder: (BuildContext context) => KakuyomuWorkPage(
          workId: work.id,
          initialTitle: work.title,
          // 列表页已经把标题排进队列或译好了，详情页直接接过来显示，
          // 不用等详情接口回来再翻一次，也不会重复耗一次额度
          initialTranslatedTitle: kakuCachedTranslation(work.title),
          initialRank: work.rank,
        ),
      ),
    );
    if (!mounted) return;
    final String picked = (tag ?? '').trim();
    if (picked.isEmpty) {
      // 返回后按生效关键词回填输入框，标签搜索与清空后都不会错位
      if (_searchController.text.trim() != _keyword) {
        setState(() => _searchController.text = _keyword);
      }
      await _refreshReadIds();
      return;
    }
    _searchController.text = picked;
    _keyword = picked;
    _order = KakuyomuSearchOrder.relevance;
    await _rememberKeyword(picked);
    await _loadFirstPage();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _buildHeader(context),
        Expanded(child: _buildBody(context)),
      ],
    );
  }

  /// 最近搜索：点关键词再搜一次，右侧清空整段历史
  Widget _buildHistory(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Text(
              '最近搜索',
              style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
            ),
            const Spacer(),
            TextButton(
              onPressed: _clearHistory,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('清空'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: _history
              .map((String keyword) => _buildHistoryChip(context, keyword))
              .toList(),
        ),
      ],
    );
  }

  /// 单条历史关键词：点主体再搜一次，点右侧叉号从历史里移掉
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
            borderRadius: const BorderRadius.horizontal(left: Radius.circular(16)),
            onTap: () {
              _searchController.text = keyword;
              _submitSearch(keyword);
            },
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Text(
                  keyword,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ),
            ),
          ),
          InkWell(
            borderRadius: const BorderRadius.horizontal(right: Radius.circular(16)),
            onTap: () => _forgetKeyword(keyword),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(2, 6, 10, 6),
              child: Icon(
                Icons.close_rounded,
                size: 14,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          // 轻小说为底部导航根页面，不再需要返回入口；标题下不再放说明文案
          Text(
            '轻小说',
            style: context.headlineMedium?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 12),
          _buildPublicationEntry(context),
          const SizedBox(height: 8),
          _buildFavoriteEntry(context),
          const SizedBox(height: 8),
          _buildContestEntry(context),
          const SizedBox(height: 12),
          TextField(
            controller: _searchController,
            textInputAction: TextInputAction.search,
            onSubmitted: _submitSearch,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: '输入作品名或作者，留空看榜单',
              isDense: true,
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (_searchController.text.isNotEmpty)
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      tooltip: '清空关键词',
                      onPressed: _clearSearch,
                    ),
                  IconButton(
                    icon: const Icon(Icons.arrow_forward_rounded),
                    tooltip: '搜索',
                    onPressed: () => _submitSearch(_searchController.text),
                  ),
                ],
              ),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
          // 榜单模式下把搜过的关键词摆出来，点一下再搜一次
          if (_keyword.isEmpty &&
              _searchController.text.trim().isEmpty &&
              _history.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            _buildHistory(context),
          ],
          const SizedBox(height: 10),
          _buildFilterBar(context),
        ],
      ),
    );
  }

  /// 书籍化作品入口
  ///
  /// 站点的书籍化作品是独立目录（/publication/category/{分类}），作品搜索里搜不到，
  /// 单独给一行入口，免得看起来轻小说只有网络连载。
  Widget _buildPublicationEntry(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: _openPublications,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: colorScheme.secondaryContainer.withValues(alpha: 0.5),
        ),
        child: Row(
          children: <Widget>[
            Icon(
              Icons.menu_book_outlined,
              size: 20,
              color: colorScheme.onSecondaryContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '书籍化作品',
                    style: context.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colorScheme.onSecondaryContainer,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '带封面的出版书目，按题材浏览',
                    style: context.bodySmall?.copyWith(
                      color: colorScheme.onSecondaryContainer.withValues(alpha: 0.8),
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              color: colorScheme.onSecondaryContainer,
            ),
          ],
        ),
      ),
    );
  }

  /// 我的收藏入口：喜欢的小说收一本就在这里，不用每次重新搜
  Widget _buildFavoriteEntry(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final List<KakuyomuFavorite> items = KakuyomuFavorites.instance.items;
    final int count = items.length;
    // 入口副标题用「最近收藏」而不是当前排序的第一本：排序换成按标题时
    // 这里也不该跟着跳，最近收的是哪本始终是同一个答案
    KakuyomuFavorite? latest;
    for (final KakuyomuFavorite item in items) {
      if (latest == null || item.savedAt.isAfter(latest.savedAt)) {
        latest = item;
      }
    }
    final String subtitle = count == 0
        ? '还没收藏作品，作品页点星标即可收藏'
        : (latest == null
            ? '已收藏 $count 部作品'
            : '已收藏 $count 部 · 最近《${latest.displayTitle}》');
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: _openFavorites,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: colorScheme.secondaryContainer.withValues(alpha: 0.5),
        ),
        child: Row(
          children: <Widget>[
            Icon(
              Icons.star_rounded,
              size: 20,
              color: colorScheme.onSecondaryContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '我的收藏',
                    style: context.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colorScheme.onSecondaryContainer,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.bodySmall?.copyWith(
                      color:
                          colorScheme.onSecondaryContainer.withValues(alpha: 0.8),
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              color: colorScheme.onSecondaryContainer,
            ),
          ],
        ),
      ),
    );
  }

  void _openFavorites() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const KakuyomuFavoritesPage(),
      ),
    );
  }

  void _openPublications() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const KakuyomuPublicationPage(),
      ),
    );
  }

  /// 赛事入口
  ///
  /// 赛事作品榜在 /contests/{赛事} 里，按部門单独排名，作品搜索与排行榜都
  /// 到不了，所以和书籍化作品并排放一行入口。
  Widget _buildContestEntry(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: _openContests,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: colorScheme.tertiaryContainer.withValues(alpha: 0.45),
        ),
        child: Row(
          children: <Widget>[
            Icon(
              Icons.emoji_events_outlined,
              size: 20,
              color: colorScheme.onTertiaryContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '小说赛事',
                    style: context.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colorScheme.onTertiaryContainer,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '大赛参赛作品榜，按部門看周间排名',
                    style: context.bodySmall?.copyWith(
                      color: colorScheme.onTertiaryContainer.withValues(alpha: 0.8),
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              color: colorScheme.onTertiaryContainer,
            ),
          ],
        ),
      ),
    );
  }

  void _openContests() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const KakuyomuContestPage(),
      ),
    );
  }

  /// 筛选条：排行榜模式下列出题材 / 周期 / 篇幅，搜索模式下列出排序
  ///
  /// 站点的排行榜把题材写进路径，切换题材等于换一个页面。题材一共十三个，
  /// 和周期、篇幅挤在一行要横着滚很久才够得到周期，所以分两行：题材一行，
  /// 周期与篇幅一行，顺序都照站点导航。
  Widget _buildFilterBar(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final bool searching = _searchController.text.trim().isNotEmpty;
    if (searching) {
      final List<Widget> orderChips = <Widget>[];
      for (final KakuyomuSearchOrder order in KakuyomuSearchOrder.values) {
        orderChips.add(
          _buildFilterChip(
            context,
            label: order.label,
            selected: _order == order,
            onTap: () {
              if (_order == order) return;
              setState(() => _order = order);
              _loadFirstPage();
            },
          ),
        );
      }
      orderChips.add(_buildFilterSeparator(colorScheme));
      orderChips.add(
        _buildFilterChip(
          context,
          label: '只看未读',
          selected: _hideRead,
          onTap: _toggleHideRead,
          translate: false,
        ),
      );
      return SizedBox(
        height: 34,
        child: SingleChildScrollView(
          controller: _filterScrollController,
          scrollDirection: Axis.horizontal,
          child: Row(children: orderChips),
        ),
      );
    }
    final List<Widget> genreChips = <Widget>[];
    for (final KakuyomuRankingGenre genre in KakuyomuRankingGenre.values) {
      genreChips.add(
        _buildFilterChip(
          context,
          label: genre.label,
          selected: _genre == genre,
          onTap: () {
            if (_genre == genre) return;
            setState(() => _genre = genre);
            _loadFirstPage();
          },
        ),
      );
    }
    final List<Widget> scopeChips = <Widget>[];
    for (final KakuyomuRankingPeriod period in KakuyomuRankingPeriod.values) {
      scopeChips.add(
        _buildFilterChip(
          context,
          label: period.label,
          selected: _period == period,
          onTap: () {
            if (_period == period) return;
            setState(() => _period = period);
            _loadFirstPage();
          },
        ),
      );
    }
    scopeChips.add(_buildFilterSeparator(colorScheme));
    for (final KakuyomuRankingLength length in KakuyomuRankingLength.values) {
      scopeChips.add(
        _buildFilterChip(
          context,
          label: length.label,
          selected: _length == length,
          onTap: () {
            if (_length == length) return;
            setState(() => _length = length);
            _loadFirstPage();
          },
        ),
      );
    }
    // 只看未读：榜单与搜索结果共用，纯本地过滤，两种模式都挂在一条的最后
    scopeChips.add(_buildFilterSeparator(colorScheme));
    scopeChips.add(
      _buildFilterChip(
        context,
        label: '只看未读',
        selected: _hideRead,
        onTap: _toggleHideRead,
        translate: false,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SizedBox(
          height: 34,
          child: SingleChildScrollView(
            controller: _genreScrollController,
            scrollDirection: Axis.horizontal,
            child: Row(children: genreChips),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 34,
          child: SingleChildScrollView(
            controller: _filterScrollController,
            scrollDirection: Axis.horizontal,
            child: Row(children: scopeChips),
          ),
        ),
      ],
    );
  }

  Widget _buildFilterChip(
    BuildContext context, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
    bool translate = true,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      key: _filterChipKey(label),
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
            // 题材、周期、篇幅、排序的文案都是站点上的日文原词（総合、日間、
            // 長編、新着），统一交给在线翻译，命中缓存后不再花额度；[force]
            // 是因为这些词全汉字、无假名，走默认的假名判定永远进不了队列。
            // 本地开关（只看未读）本来就是中文，不能进队列，否则白花额度。
            translate ? kakuTranslate(label, priority: true, force: true) : label,
            style: context.bodySmall?.copyWith(
              color: selected ? colorScheme.onSecondaryContainer : colorScheme.onSurfaceVariant,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFilterSeparator(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Center(
        child: Container(
          width: 1,
          height: 16,
          color: colorScheme.outline.withValues(alpha: 0.3),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_restoring || _loading) {
      return const Center(child: CircularProgressIndicator());
    }
    return RefreshIndicator(
      onRefresh: _handleRefresh,
      child: _buildList(context),
    );
  }

  Widget _buildList(BuildContext context) {
    final String? error = _error;
    if (error != null) {
      return _fillViewport(context, _buildMessage(context, error, retryable: true));
    }
    final List<KakuyomuWorkSummary> visible = _visibleWorks;
    if (visible.isEmpty) {
      // 空榜、搜索无结果、只看未读把这一页全滤掉，三种情况文案分开说
      if (_works.isNotEmpty) {
        // 全被滤掉时列表不可滚动，触不到翻页，这里主动再拉一页，
        // 直到拉到没读过的条目或站点没有下一页为止
        if (_hasNextPage && !_loadingMore) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _loadNextPage());
        }
        return _fillViewport(
          context,
          _buildMessage(
            context,
            _hasNextPage
                ? '这一页都读过了，正在往后找没读过的作品'
                : '这一批作品都读过了，关掉「只看未读」就能看回它们',
            retryable: false,
          ),
        );
      }
      // 空榜和搜索无结果不是一回事，文案分开说
      final String emptyText = _keyword.isEmpty
          ? '榜单暂时没有作品，下拉可以刷新'
          : '没有找到作品，换个关键词试试';
      return _fillViewport(context, _buildMessage(context, emptyText, retryable: false));
    }
    return ListView.builder(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      itemCount: visible.length + 1,
      itemBuilder: (BuildContext context, int index) {
        if (index >= visible.length) return _buildFooter(context);
        final KakuyomuWorkSummary work = visible[index];
        // ListView 只构建视口与少量缓存范围内的条目，这里预热等于
        // 「滚到哪里译到哪里」，滚动再快也只多预热眼前这屏
        if (!_primedWorkIds.contains(work.id) && primeKakuyomuWork(work)) {
          _primedWorkIds.add(work.id);
        }
        return _buildWorkTile(context, work);
      },
    );
  }

  /// 空态和错误态也撑满一屏，保证仍可下拉刷新
  Widget _fillViewport(BuildContext context, Widget child) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) => ListView(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        children: <Widget>[
          SizedBox(height: constraints.maxHeight.isFinite ? constraints.maxHeight : 320, child: child),
        ],
      ),
    );
  }

  Widget _buildMessage(BuildContext context, String message, {required bool retryable}) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              message,
              textAlign: TextAlign.center,
              style: context.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant),
            ),
            if (retryable) ...<Widget>[
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: _loadFirstPage,
                child: const Text('重试'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFooter(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
      );
    }
    if (_hasNextPage) return const SizedBox(height: 16);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: Text(
          '没有更多了',
          style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
        ),
      ),
    );
  }

  /// 列表卡片里的最近更新时间，卡片空间有限只留月日
  String _updatedText(DateTime value) {
    final DateTime local = value.toLocal();
    return '更新 ${local.month}/${local.day}';
  }

  /// 本地有阅读进度就在标题旁标一个「已读」，点进去能接着读
  Widget _buildReadBadge(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        color: colorScheme.primaryContainer,
      ),
      child: Text(
        '已读',
        style: context.bodySmall?.copyWith(
          color: colorScheme.onPrimaryContainer,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  /// 榜单名次徽标，前三名用强调色区分，其余用中性色
  Widget _buildRankBadge(BuildContext context, int rank) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final bool top = rank <= 3;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        color: top ? colorScheme.tertiaryContainer : colorScheme.secondaryContainer,
      ),
      child: Text(
        '第$rank名',
        style: context.bodySmall?.copyWith(
          color: top ? colorScheme.onTertiaryContainer : colorScheme.onSecondaryContainer,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildWorkTile(BuildContext context, KakuyomuWorkSummary work) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    // 状态未知的条目不塞徽标，避免整列表都是灰标
    final bool hasStatus = work.serialStatusLabel.isNotEmpty && work.serialStatusLabel != '状態不明';
    final bool isRead = _readWorkIds.contains(work.id);
    final List<String> metas = <String>[
      // 作者名跨作品几乎不复用，只吃已有译文，不占列表页的额度
      kakuCachedTranslation(work.authorName),
      if (work.genreLabel.isNotEmpty)
        kakuTranslate(work.genreLabel, priority: true, force: true),
      '共${work.episodeCount}话',
      '${work.characterCount}字',
      if (work.updatedAt != null) _updatedText(work.updatedAt!),
    ];
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _openWork(work),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  // 榜单里名次是主要信息，放标题前面；搜索页没有名次就不占位
                  if (work.rank != null) ...<Widget>[
                    _buildRankBadge(context, work.rank!),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: Text(
                      kakuTranslate(work.title, priority: true),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  if (isRead) ...<Widget>[
                    const SizedBox(width: 8),
                    _buildReadBadge(context),
                  ],
                  if (hasStatus) ...<Widget>[
                    const SizedBox(width: 8),
                    KakuyomuStatusBadge(label: work.serialStatusLabel, compact: true),
                  ],
                ],
              ),
              const SizedBox(height: 6),
              Text(
                metas.join(' · '),
                style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
              ),
              if (work.introduction.isNotEmpty) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  // 简介不在列表页催翻译：详情页译过就复用中文，没点进去的
                  // 先显示日文摘录，省下的额度留给标题这类每屏都要看的文本
                  kakuIntroPreview(work.introduction),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: context.bodySmall,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
