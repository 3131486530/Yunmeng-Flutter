import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/models/kakuyomu_models.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_api.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_contest_detail_page.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_contest_works_page.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_cover_image.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_text.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_user_events_page.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 小说赛事总览
///
/// 站点的赛事作品榜藏在 /contests 里：先选赛事，再按部門看参赛作品的排名。
/// 这块内容和作品搜索、排行榜都不相通——週間ランキング 只收全站前 100 名，
/// 赛事榜只收参加该赛事的作品，按部門分开排名，所以单独给一个入口。
class KakuyomuContestPage extends StatefulWidget {
  const KakuyomuContestPage({super.key});

  @override
  State<KakuyomuContestPage> createState() => _KakuyomuContestPageState();
}

class _KakuyomuContestPageState extends State<KakuyomuContestPage> {
  KakuyomuContestFeed? _feed;
  bool _loading = true;
  String? _error;

  /// 结果公布这栏单独取失败时记一句，别让整段悄无声息地消失
  String? _closedError;

  /// 结果公布赛事单独一页，取到的第 1 页与后续追加的页都放这里
  List<KakuyomuContestSummary> _closed = <KakuyomuContestSummary>[];
  int _closedPage = 1;
  /// 年份快捷筛选，0 表示全部
  int _closedYearFilter = 0;
  bool _hasMoreClosed = false;
  bool _loadingMoreClosed = false;
  /// 关键词在已加载的赛事里没命中，正在往下翻更早的页
  bool _searchLoadingClosed = false;
  final TextEditingController _searchController =
      TextEditingController();
  /// 关键词两栏共用：进行中的赛事名与已公布的结果文案一起筛
  String _keyword = '';
  /// 收起的年份：段头点一下折起来，一百多场里跳年不用一路滑
  final Set<int> _collapsedClosedYears = <int>{};
  final ScrollController _closedScrollController = ScrollController();
  /// 搜索防抖序号：只让最后一次输入触发自动翻页
  int _searchSeq = 0;
  bool _showBackToTop = false;

  /// 译文进度的合并器：赛事名与宣传语在后台一批批翻，400ms 合并刷新一次
  late final KakuTranslationThrottle _translationThrottle =
      KakuTranslationThrottle(() {
    if (mounted) setState(() {});
  });

  @override
  void initState() {
    super.initState();
    kakuyomuTranslationRevision.addListener(_handleTranslationUpdated);
    _load();
  }

  @override
  void dispose() {
    kakuyomuTranslationRevision.removeListener(_handleTranslationUpdated);
    _translationThrottle.dispose(); _searchController.dispose();
    _closedScrollController.dispose();
    super.dispose();
  }

  void _handleTranslationUpdated() {
    _translationThrottle.schedule();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    // 进行中与已结束两趟先一起发出去，别串成两段等
    final Future<KakuyomuContestFeed> openedFuture =
        KakuyomuApi.instance.fetchContests();
    KakuyomuContestFeed? feed;
    String? error;
    List<KakuyomuContestSummary> closed = <KakuyomuContestSummary>[];
    String? closedError;
    int closedPage = 1;
    bool hasMoreClosed = false;
    try {
      feed = await openedFuture;
    } on KakuyomuException catch (exception) {
      error = exception.message;
    }
    // 结果公布这一段取失败不该把进行中的赛事一起废掉，留空就行
    try {
      final KakuyomuContestClosedFeed first =
          await KakuyomuApi.instance.fetchClosedContests();
      closed = first.contests;
      closedPage = first.page;
      hasMoreClosed = first.hasNextPage;
      // 这一栏本来就长，首屏顺手再翻一页，少让用户点一次
      if (first.hasNextPage) {
        try {
          final KakuyomuContestClosedFeed second =
              await KakuyomuApi.instance.fetchClosedContests(
            page: first.page + 1,
          );
          final Set<String> seen =
              closed.map((KakuyomuContestSummary e) => e.slug).toSet();
          closed = <KakuyomuContestSummary>[
            ...closed,
            ...second.contests.where(
              (KakuyomuContestSummary e) => seen.add(e.slug),
            ),
          ];
          closedPage = second.page;
          hasMoreClosed = second.hasNextPage;
        } on KakuyomuException {
          // 第二页没取到就维持一页，底部还有继续加载可用
        }
      }
    } on KakuyomuException catch (exception) {
      closed = <KakuyomuContestSummary>[];
      closedError = exception.message;
    }
    if (!mounted) return;
    setState(() {
      _feed = feed;
      _closed = closed;
      _closedPage = closedPage;
      _hasMoreClosed = hasMoreClosed;
      _loading = false;
      _error = error;
      _closedError = closedError;
    });
  }

  /// 结果公布赛事：/contests/closed 取到的排前面，总览页若还带旧式結果発表段就并上
  List<KakuyomuContestSummary> _closedContestsOf(KakuyomuContestFeed feed) {
    if (_closed.isEmpty) return feed.closed;
    if (feed.closed.isEmpty) return _closed;
    final Set<String> seen = _closed.map((KakuyomuContestSummary e) => e.slug).toSet();
    return <KakuyomuContestSummary>[
      ..._closed,
      ...feed.closed.where((KakuyomuContestSummary e) => seen.add(e.slug)),
    ];
  }

  /// 往下翻一页结果公布赛事
  Future<void> _loadMoreClosed() async {
    if (_loadingMoreClosed || !_hasMoreClosed) return;
    setState(() {
      _loadingMoreClosed = true;
    });
    try {
      final KakuyomuContestClosedFeed feed = await KakuyomuApi.instance
          .fetchClosedContests(page: _closedPage + 1);
      if (!mounted) return;
      final Set<String> seen =
          _closed.map((KakuyomuContestSummary e) => e.slug).toSet();
      setState(() {
        _closed = <KakuyomuContestSummary>[
          ..._closed,
          ...feed.contests.where((KakuyomuContestSummary e) => seen.add(e.slug)),
        ];
        _closedPage = feed.page;
        _hasMoreClosed = feed.hasNextPage;
        _loadingMoreClosed = false;
      });
    } on KakuyomuException {
      if (!mounted) return;
      setState(() {
        _loadingMoreClosed = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('没取到更多已结束赛事，稍后再点一次')),
      );
    }
  }

  /// 结果公布这栏滑到接近底部就自己接着取更早的一页，不用再点按钮
  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    final bool farEnough = notification.metrics.pixels > 600;
    if (farEnough != _showBackToTop) {
      setState(() {
        _showBackToTop = farEnough;
      });
    }
    if (_loading || _loadingMoreClosed || _searchLoadingClosed) return false;
    if (!_hasMoreClosed) return false;
    if (notification.metrics.axis != Axis.vertical) return false;
    if (notification.metrics.extentAfter > 480) return false;
    _loadMoreClosed();
    return false;
  }

  /// 关键词输入后隔一小段再自动翻页找
  ///
  /// 每敲一个字都直接跑 [_autoSearchClosed]，一次连打会串出好几轮翻页请求，
  /// 既费流量又容易和手输的关键词打架；这里只认最后一次输入
  void _scheduleAutoSearchClosed() {
    final int seq = ++_searchSeq;
    Future<void>.delayed(const Duration(milliseconds: 320), () {
      if (!mounted || seq != _searchSeq) return;
      _autoSearchClosed();
    });
  }

  /// 关键词在已加载的赛事里没命中时，自己往下翻，翻到命中或者取到底为止
  Future<void> _autoSearchClosed() async {
    if (_searchLoadingClosed || _loadingMoreClosed || _loading) return;
    if (_keyword.trim().isEmpty) return;
    final KakuyomuContestFeed? feed = _feed;
    if (feed == null || !_hasMoreClosed) return;
    if (_visibleClosedOf(_closedContestsOf(feed)).isNotEmpty) return;
    setState(() {
      _searchLoadingClosed = true;
    });
    // 站点这栏一共就几页，但别让一个关键词把整份列表全卷进来
    int guard = 0;
    while (mounted && guard < 8 && _hasMoreClosed) {
      final int before = _closed.length;
      await _loadMoreClosed();
      guard += 1;
      if (!mounted) break;
      final KakuyomuContestFeed? latest = _feed;
      if (latest == null) break;
      if (_visibleClosedOf(_closedContestsOf(latest)).isNotEmpty) break;
      // 这一页没带来新赛事（取失败或者全是重复），别再空转
      if (_closed.length == before) break;
    }
    if (!mounted) return;
    setState(() {
      _searchLoadingClosed = false;
    });
  }

  /// 段头点一下收起该年，再点展开
  void _toggleClosedYear(int year) {
    setState(() {
      if (!_collapsedClosedYears.remove(year)) {
        _collapsedClosedYears.add(year);
      }
    });
  }

  Future<void> _scrollClosedToTop() async {
    if (!_closedScrollController.hasClients) return;
    await _closedScrollController.animateTo(
      0,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  void _openUserEvents() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const KakuyomuUserEventsPage(),
      ),
    );
  }

  void _openContest(KakuyomuContestSummary contest) {
    _primeContestIntro(contest);
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => KakuyomuContestWorksPage(
          slug: contest.slug,
          initialTitle: contest.title,
          initialTranslatedTitle: kakuTranslate(contest.title, priority: true),
        ),
      ),
    );
  }

  /// 列表卡片那句介绍与要项页正文不是同一段文本，点进去之前先单独排一次队
  ///
  /// 用户点开哪个赛事就说明关心哪条，额度优先给这一条；已缓存时 kakuTranslate
  /// 直接返回译文，不会重复请求。
  void _primeContestIntro(KakuyomuContestSummary contest) {
    final String note = contest.closed
        ? contest.closedNote
        : (contest.hasCatchphrase ? contest.catchphrase : contest.description);
    if (note.trim().isEmpty) return;
    kakuTranslate(note, priority: true);
  }

  void _openDetail(KakuyomuContestSummary contest) {
    _primeContestIntro(contest);
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => KakuyomuContestDetailPage(
          slug: contest.slug,
          initialTitle: contest.title,
          initialTranslatedTitle: kakuTranslate(contest.title, priority: true),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('小说赛事'),
        actions: <Widget>[
          // 自主企划和官方赛事都是征集活动，放在同一个入口下面，省得再占一个首页按钮
          IconButton(
            icon: const Icon(Icons.groups_outlined),
            tooltip: '自主企划',
            onPressed: _openUserEvents,
          ),
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: '刷新赛事',
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: _buildBody(context),
      floatingActionButton: _showBackToTop
          ? FloatingActionButton.small(
              onPressed: _scrollClosedToTop,
              tooltip: '回到顶部',
              child: const Icon(Icons.arrow_upward_rounded, size: 18),
            )
          : null,
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading && _feed == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final String? error = _error;
    final KakuyomuContestFeed? feed = _feed;
    if (error != null && feed == null) {
      return _buildError(context, error);
    }
    if (feed == null) {
      return _buildError(context, '没有取到赛事列表');
    }
    final List<KakuyomuContestSummary> opened = feed.opened;
    final List<KakuyomuContestSummary> visibleOpened = _visibleOpenedOf(opened);
    final List<KakuyomuContestSummary> closed = _closedContestsOf(feed);
    final List<KakuyomuContestSummary> visible = _visibleClosedOf(closed);
    final List<_ClosedYearGroup> yearGroups = _closedYearGroupsOf(visible);
    // 刷新后原来选的年份可能已经不在列表里，这时按全部算
    final int activeYear =
        _closedYearFilter == 0 ||
            !yearGroups.any(
              (_ClosedYearGroup group) => group.year == _closedYearFilter,
            )
        ? 0
        : _closedYearFilter;
    final List<_ClosedYearGroup> shownGroups = activeYear == 0
        ? yearGroups
        : yearGroups
            .where((_ClosedYearGroup group) => group.year == activeYear)
            .toList(growable: false);
    final String? closedError = _closedError;
    return RefreshIndicator(
      onRefresh: _load,
      child: NotificationListener<ScrollNotification>(
        onNotification: _handleScrollNotification,
        child: CustomScrollView(
          controller: _closedScrollController,
          slivers: <Widget>[
            SliverToBoxAdapter(
              child: _buildIntro(context, feed, closed.length),
            ),
            if (opened.isNotEmpty || closed.isNotEmpty)
              SliverToBoxAdapter(
                child: _buildSearchBar(context, closed.length, opened.length),
              ),
            if (opened.isNotEmpty) ...<Widget>[
              SliverToBoxAdapter(
                child: _buildSectionHeader(
                  context,
                  '进行中',
                  visibleOpened.length,
                  total: opened.length,
                ),
              ),
              if (visibleOpened.isEmpty)
                SliverToBoxAdapter(
                  child: _buildNoMatchHint(context, '进行中', opened.length),
                )
              else
                SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (BuildContext context, int index) =>
                        _buildTicket(
                          context,
                          visibleOpened[index],
                          hot: index < 6,
                        ),
                    childCount: visibleOpened.length,
                  ),
                ),
            ],
            if (closed.isEmpty && closedError != null)
              SliverToBoxAdapter(
                child: _buildClosedError(context, closedError),
              ),
            if (closed.isNotEmpty) ...<Widget>[
              SliverToBoxAdapter(
                child: _buildSectionHeader(
                  context,
                  '结果公布',
                  visible.length,
                  total: closed.length,
                ),
              ),
              if (visible.isEmpty)
              SliverToBoxAdapter(child: _buildClosedEmpty(context))
            else ...<Widget>[
              if (yearGroups.length > 1)
                SliverPersistentHeader(
                  pinned: true,
                  delegate: _ClosedYearFilterDelegate(
                    // 年份集合、当前筛选与折叠状态一变就重建，其余滚动帧不重建
                    rebuildKey: '${yearGroups.length}|$activeYear|'
                        '${_collapsedClosedYears.length}|$_keyword',
                    child: _buildClosedYearFilterBar(
                      context,
                      yearGroups,
                      activeYear,
                    ),
                  ),
                ),
              for (final _ClosedYearGroup group in shownGroups)
                ...<Widget>[
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: _ClosedYearHeaderDelegate(
                      label: '${group.year}年',
                      count: group.contests.length,
                      collapsed: _collapsedClosedYears.contains(
                        group.year,
                      ),
                      onToggle: () => _toggleClosedYear(group.year),
                    ),
                  ),
                  SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (BuildContext context, int index) =>
                          _buildTicket(
                            context,
                            group.contests[index],
                            hot: index < 6,
                          ),
                      childCount: _collapsedClosedYears.contains(group.year)
                          ? 0
                          : group.contests.length,
                    ),
                  ),
                ],
            ],
            SliverToBoxAdapter(child: _buildClosedFooter(context)),
            ],
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ],
        ),
      ),
    );
  }

  /// 关键词只在本机已加载的赛事里找，两栏共用同一套命中规则
  List<KakuyomuContestSummary> _visibleClosedOf(
    List<KakuyomuContestSummary> closed,
  ) {
    final String keyword = _keyword.trim().toLowerCase();
    if (keyword.isEmpty) {
      return closed;
    }
    return closed
        .where(
          (KakuyomuContestSummary contest) => _matchesKeyword(contest, keyword),
        )
        .toList(growable: false);
  }

  /// 关键词命中：赛事名、宣传语、结果文案、已译名与 slug 都算，两栏共用
  bool _matchesKeyword(KakuyomuContestSummary contest, String keyword) {
    if (contest.title.toLowerCase().contains(keyword)) return true;
    if (contest.slug.toLowerCase().contains(keyword)) return true;
    if (contest.catchphrase.toLowerCase().contains(keyword)) return true;
    if (contest.closedNote.toLowerCase().contains(keyword)) return true;
    final String translated =
        kakuCachedTranslation(contest.title).toLowerCase();
    return translated.contains(keyword);
  }

  /// 进行中赛事同样按关键词筛，还能报名的排前面，选考中的靠后
  List<KakuyomuContestSummary> _visibleOpenedOf(
    List<KakuyomuContestSummary> opened,
  ) {
    final String keyword = _keyword.trim().toLowerCase();
    final List<KakuyomuContestSummary> matched = keyword.isEmpty
        ? opened
        : opened
            .where(
              (KakuyomuContestSummary contest) =>
                  _matchesKeyword(contest, keyword),
            )
            .toList(growable: false);
    final Map<String, int> order = <String, int>{
      for (int i = 0; i < matched.length; i += 1) matched[i].slug: i,
    };
    final List<KakuyomuContestSummary> sorted =
        List<KakuyomuContestSummary>.of(matched)
          ..sort((KakuyomuContestSummary a, KakuyomuContestSummary b) {
            final int byRank = _openedRank(a).compareTo(_openedRank(b));
            if (byRank != 0) return byRank;
            return (order[a.slug] ?? 0).compareTo(order[b.slug] ?? 0);
          });
    return sorted;
  }

  /// 还能报名的排前面，其次是选考中的，没状态标签的垫底
  static int _openedRank(KakuyomuContestSummary contest) {
    for (final String label in contest.statusLabels) {
      if (label.contains('応募受付中') || label.contains('募集中')) return 0;
    }
    return contest.statusLabels.isEmpty ? 2 : 1;
  }

  /// 结果公布这一栏按年份分段，段头吸顶，一百多场滑下来才知道自己在哪一年
  List<_ClosedYearGroup> _closedYearGroupsOf(
    List<KakuyomuContestSummary> closed,
  ) {
    final List<_ClosedYearGroup> groups = <_ClosedYearGroup>[];
    final DateTime now = DateTime.now();
    // 近一两年的结果文案常常省掉年份，只写「12月18日 結果発表！」；
    // 列表是按发表日期倒序的，缺年份就按当前年份判断，月份比现在还大算上一年
    int fallback = now.year;
    for (final KakuyomuContestSummary contest in closed) {
      final String note = contest.closedNote;
      final int? explicitYear = _yearOfClosedNote(note);
      final int month = _monthOfClosedNote(note);
      int year = explicitYear ?? fallback;
      if (explicitYear == null) {
        // 月份比现在还大，说明是去年年底那批，站点连年份一起省了
        year = month > now.month ? now.year - 1 : fallback;
      }
      fallback = year;
      if (groups.isEmpty || groups.last.year != year) {
        groups.add(_ClosedYearGroup(year, <KakuyomuContestSummary>[contest]));
        continue;
      }
      groups.last.contests.add(contest);
    }
    return groups;
  }

  static int? _yearOfClosedNote(String note) {
    final RegExpMatch? match = RegExp(r'(20\d{2})\s*年').firstMatch(note);
    if (match == null) {
      return null;
    }
    return int.tryParse(match.group(1) ?? '');
  }

  static int _monthOfClosedNote(String note) {
    final RegExpMatch? match = RegExp(r'(\d{1,2})\s*月').firstMatch(note);
    if (match == null) {
      return 0;
    }
    return int.tryParse(match.group(1) ?? '') ?? 0;
  }

  /// 一键清空关键词：栏头、无命中提示与搜索框右侧都用它，
  /// 顺带把「已收起年份」摊开，避免清空后仍只看到半份列表
  void _clearKeyword() {
    _searchController.clear();
    FocusScope.of(context).unfocus();
    setState(() {
      _keyword = '';
      _collapsedClosedYears.clear();
    });
    _autoSearchClosed();
  }

  /// 搜索框放在两栏之前：进行中的赛事与已公布结果的赛事一起筛
  Widget _buildSearchBar(
    BuildContext context,
    int closedTotal,
    int openedTotal,
  ) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: TextField(
        controller: _searchController,
        textInputAction: TextInputAction.search,
        // 手机上敲完回车就收键盘，别让键盘常驻挡掉半屏赛事
        onSubmitted: (String value) => FocusScope.of(context).unfocus(),
        onChanged: (String value) {
          setState(() {
            _keyword = value;
            _collapsedClosedYears.clear();
          });
          _scheduleAutoSearchClosed();
        },
        decoration: InputDecoration(
          isDense: true,
          hintText: '搜赛事名或宣传语'
              '（进行中 $openedTotal · 结果公布 $closedTotal）',
          prefixIcon: const Icon(Icons.search_rounded, size: 20),
          suffixIcon: _keyword.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.close_rounded, size: 18),
                  tooltip: '清除关键词',
                  onPressed: _clearKeyword,
                ),
          filled: true,
          fillColor: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none,
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        ),
        style: context.bodyMedium,
      ),
    );
  }

  Widget _buildClosedYearChip(
    BuildContext context,
    String label,
    bool selected,
    VoidCallback onTap,
  ) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: selected
              ? colorScheme.secondaryContainer
              : colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
          border: Border.all(
            color: selected
                ? colorScheme.secondary
                : colorScheme.outlineVariant.withValues(alpha: 0.5),
          ),
        ),
        child: Text(
          label,
          style: context.labelSmall?.copyWith(
            color: selected
                ? colorScheme.onSecondaryContainer
                : colorScheme.onSurfaceVariant,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }

  /// 年份快捷筛选：一百多场里只想看某一年，横着点一下就收窄
  Widget _buildClosedYearFilterBar(
    BuildContext context,
    List<_ClosedYearGroup> groups,
    int activeYear,
  ) {
    int total = 0;
    for (final _ClosedYearGroup group in groups) {
      total += group.contests.length;
    }
    return SizedBox(
      height: 38,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
        itemCount: groups.length + 2,
        separatorBuilder: (BuildContext context, int index) =>
            const SizedBox(width: 8),
        itemBuilder: (BuildContext context, int index) {
          if (index == 0) {
            return _buildClosedYearChip(
              context,
              '全部 · $total',
              activeYear == 0,
              () => setState(() {
                _closedYearFilter = 0;
                _collapsedClosedYears.clear();
              }),
            );
          }
          if (index == groups.length + 1) {
            // 一百多场全收起来后想一次摊开，或反过来一次收起跳年份
            final bool allCollapsed = groups.every(
              (_ClosedYearGroup group) =>
                  _collapsedClosedYears.contains(group.year),
            );
            return _buildClosedYearChip(
              context,
              allCollapsed ? '全部展开' : '全部收起',
              false,
              () => setState(() {
                if (allCollapsed) {
                  _collapsedClosedYears.clear();
                } else {
                  _collapsedClosedYears
                    ..clear()
                    ..addAll(
                      groups.map((_ClosedYearGroup group) => group.year),
                    );
                }
              }),
            );
          }
          final _ClosedYearGroup group = groups[index - 1];
          return _buildClosedYearChip(
            context,
            '${group.year} · ${group.contests.length}',
            activeYear == group.year,
            () => setState(() {
              _closedYearFilter = group.year;
              _collapsedClosedYears.clear();
            }),
          );
        },
      ),
    );
  }

  /// 结果公布整段取失败时给一句原因与重试，别只留一个空栏
  Widget _buildClosedError(BuildContext context, String message) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '已公布结果的赛事没取到：$message',
            style: context.bodySmall?.copyWith(color: colorScheme.error),
          ),
          const SizedBox(height: 8),
          FilledButton.tonal(
            onPressed: _loading ? null : _load,
            child: Text(_loading ? '正在重试…' : '重新取一次'),
          ),
        ],
      ),
    );
  }

  Widget _buildClosedEmpty(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            _searchLoadingClosed
                ? '正在更早的赛事里找「$_keyword」…'
                : '已加载的赛事里没有匹配「$_keyword」的',
            style: context.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          if (_searchLoadingClosed) ...<Widget>[
            const SizedBox(height: 10),
            const LinearProgressIndicator(minHeight: 2),
          ] else if (_hasMoreClosed) ...<Widget>[
            const SizedBox(height: 8),
            FilledButton.tonal(
              onPressed: _loadingMoreClosed ? null : _loadMoreClosed,
              child: Text(
                _loadingMoreClosed
                    ? '正在加载…'
                    : '继续加载更早的赛事再搜（已加载 ${_closed.length} 场）',
              ),
            ),
          ] else ...<Widget>[
            const SizedBox(height: 6),
            TextButton(
              onPressed: _clearKeyword,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('全部赛事都翻过了，清空关键词看全部'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildIntro(
    BuildContext context,
    KakuyomuContestFeed feed,
    int closedCount,
  ) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final int opened = feed.opened.length;
    final int closed = closedCount;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: colorScheme.secondaryContainer.withValues(alpha: 0.35),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '赛事作品榜',
            style: context.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            '共 $opened 场进行中、$closed 场已公布结果'
            '${_hasMoreClosed ? '（滑到列表底部会自动加载更早的）' : ''}。'
            '进行中的赛事点进去按部門看参赛作品的周间排名，名次是赛事内的位置，'
            '和全站週間ランキング不是同一份榜；已公布结果的赛事换成一列受賞作，'
            '条目上标着拿的是哪个奖。',
            style: context.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  /// 结果公布列表底部：还有下一页就给按钮，取全了就说一句已到底
  Widget _buildClosedFooter(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    if (_loadingMoreClosed) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: Row(
          children: <Widget>[
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 8),
            Text(
              '正在加载更早的赛事…',
              style: context.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }
    if (!_hasMoreClosed) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
        child: Text(
          '已加载全部 ${_closed.length} 场已公布结果的赛事',
          style: context.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Align(
        alignment: Alignment.centerLeft,
        child: FilledButton.tonal(
          onPressed: _loadingMoreClosed ? null : _loadMoreClosed,
          child: Text(
            _loadingMoreClosed
                ? '正在加载…'
                : '继续加载更早的赛事（已加载 ${_closed.length} 场）',
          ),
        ),
      ),
    );
  }

  /// 关键词把某一栏筛空时给一句说明，别让整栏凭空消失
  Widget _buildNoMatchHint(BuildContext context, String title, int total) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              '$title这栏共 $total 场，没有命中关键词的',
              style: context.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          TextButton(
            onPressed: _clearKeyword,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
            ),
            child: const Text('清空关键词'),
          ),
        ],
      ),
    );
  }

  /// 栏头计数：有关键词时显示「命中 / 总数」，让用户知道筛掉了多少
  Widget _buildSectionHeader(
    BuildContext context,
    String title,
    int count, {
    int? total,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final int overall = total ?? count;
    final String countLabel = overall == count ? '$count' : '$count / $overall';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      child: Row(
        children: <Widget>[
          Text(
            title,
            style: context.titleSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(width: 6),
          Text(
            countLabel,
            style: context.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTicket(
    BuildContext context,
    KakuyomuContestSummary contest, {
    bool hot = false,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String note = contest.closed
        ? contest.closedNote
        : (contest.hasCatchphrase ? contest.catchphrase : contest.description);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Material(
        color: colorScheme.secondaryContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openContest(contest),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (contest.hasCover) ...<Widget>[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: AspectRatio(
                      // 站点海报都是横幅图，按 16:9 裁；缺失时留一块底色，别撑坏版面
                      aspectRatio: 16 / 9,
                      child: KakuyomuCoverImage(
                        url: kakuyomuCoverThumbUrl(contest.coverUrl),
                        decodeWidth: 720,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        kakuTranslate(contest.title, priority: true),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: context.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 20,
                      color: context.iconTintOr(colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
                if (note.trim().isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    // 与要项页正文不是同一段文本：先查整段，再按段落拼已译部分，
                    // 首屏几条仍没命中才自己排队，避免整列赛事介绍都摊薄额度
                    kakuCachedOrParagraphs(note, enqueue: hot, priority: hot),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      height: 1.45,
                    ),
                  ),
                ],
                if (contest.hasStatus || contest.workCount > 0) ...<Widget>[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      for (final String label in contest.statusLabels)
                        _buildStatusLabel(context, label),
                      if (contest.workCount > 0)
                        Text(
                          '${_thousandsOf(contest.workCount)} 部参赛',
                          style: context.labelSmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ],
                // 结果公布的赛事同样给要项入口，别只在报名期才出现
                const SizedBox(height: 2),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () => _openDetail(contest),
                    icon: const Icon(Icons.article_outlined, size: 16),
                    label: const Text('赛事要项'),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStatusLabel(BuildContext context, String label) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    // 状态分三档着色，一眼分得清还能不能报名：
    // 受付中 / 募集中 用强调色，选考中这类等待态用中性色，其余用主色
    final bool open = label.contains('受付中') || label.contains('募集中');
    final bool waiting = !open && label.contains('選考');
    final Color background = open
        ? colorScheme.tertiaryContainer
        : waiting
            ? colorScheme.surfaceContainerHighest
            : colorScheme.primaryContainer.withValues(alpha: 0.7);
    final Color foreground = open
        ? colorScheme.onTertiaryContainer
        : waiting
            ? colorScheme.onSurfaceVariant
            : colorScheme.onPrimaryContainer;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: background,
        border: open
            ? Border.all(color: colorScheme.tertiary.withValues(alpha: 0.5))
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (open) ...<Widget>[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: colorScheme.tertiary,
              ),
            ),
            const SizedBox(width: 4),
          ],
          Text(
            kakuTranslate(label, priority: true, force: true),
            style: context.labelSmall?.copyWith(
              color: foreground,
              fontWeight: open ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildError(BuildContext context, String message) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.cloud_off_rounded,
              size: 40,
              color: context.iconTintOr(colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: context.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.tonal(
              onPressed: _load,
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 给作品数加千分位：12211 → 12,211
String _thousandsOf(int value) {
  final String text = value.toString();
  final StringBuffer buffer = StringBuffer();
  for (int i = 0; i < text.length; i += 1) {
    if (i > 0 && (text.length - i) % 3 == 0) {
      buffer.write(',');
    }
    buffer.write(text[i]);
  }
  return buffer.toString();
}

/// 结果公布列表按年份分的段
class _ClosedYearGroup {
  _ClosedYearGroup(this.year, this.contests);

  final int year;
  final List<KakuyomuContestSummary> contests;
}

/// 年份快捷筛选条：滑到列表中部也钉在栏头下面，随时能换年份
class _ClosedYearFilterDelegate extends SliverPersistentHeaderDelegate {
  _ClosedYearFilterDelegate({required this.child, required this.rebuildKey});

  final Widget child;
  final String rebuildKey;
  static const double _extent = 38;
  @override
  double get minExtent => _extent;
  @override
  double get maxExtent => _extent;
  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: child,
    );
  }
  @override
  bool shouldRebuild(covariant _ClosedYearFilterDelegate oldDelegate) =>
      oldDelegate.rebuildKey != rebuildKey;
}

/// 年份段头：滑到哪一年就钉住哪一年的标题
class _ClosedYearHeaderDelegate extends SliverPersistentHeaderDelegate {
  _ClosedYearHeaderDelegate({
    required this.label,
    required this.count,
    required this.collapsed,
    required this.onToggle,
  });
  final String label;
  final int count;
  final bool collapsed;
  final VoidCallback onToggle;
  static const double _extent = 34;
  @override
  double get minExtent => _extent;
  @override
  double get maxExtent => _extent;
  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onToggle,
        child: Container(
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: <Widget>[
              Text(label, style: context.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(width: 6),
              Text('$count 场', style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant)),
              const Spacer(),
              Icon(
                collapsed ? Icons.expand_more_rounded : Icons.expand_less_rounded,
                size: 18,
                color: context.iconTintOr(colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
  @override
  bool shouldRebuild(covariant _ClosedYearHeaderDelegate oldDelegate) =>
      oldDelegate.label != label ||
      oldDelegate.count != count ||
      oldDelegate.collapsed != collapsed;
}
