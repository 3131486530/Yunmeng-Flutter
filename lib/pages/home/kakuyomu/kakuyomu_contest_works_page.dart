import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yunmeng/core/models/kakuyomu_models.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_api.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_author_page.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_contest_detail_page.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_text.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_work_page.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 赛事作品榜
///
/// 对应 /contests/{slug}：顶部两个下拉，一个选部門，一个选排序（周间排名 /
/// 新着順），下面是参赛作品的名次表。名次是站点给的，跨页连续（第二页从
/// 101 名接着排），所以这里不重排行，只按页面顺序铺。
class KakuyomuContestWorksPage extends StatefulWidget {
  const KakuyomuContestWorksPage({
    super.key,
    required this.slug,
    this.initialTitle = '',
    this.initialTranslatedTitle = '',
    this.initialCategoryNumber = 0,
    this.initialCategoryLabel = '',
  });

  /// 赛事地址的最后一段，/contests/{slug}
  final String slug;

  /// 上一页带过来的赛事名，详情加载完成后用页面上的标题替换
  final String initialTitle;

  /// 上一页那份赛事名的译文，避免进页面先闪一下日文
  final String initialTranslatedTitle;

  /// 从要项页点部門进来时先按这个编号筛，0 表示総合
  final int initialCategoryNumber;

  /// 要项页那份部門名，用来核对编号有没有对错人；空表示不校验
  final String initialCategoryLabel;

  @override
  State<KakuyomuContestWorksPage> createState() =>
      _KakuyomuContestWorksPageState();
}

class _KakuyomuContestWorksPageState extends State<KakuyomuContestWorksPage> {
  /// 排序偏好：周间排名是站点默认，新着順按最新話更新时间排
  static const String _orderKey = 'kakuyomu.contest.order';

  final ScrollController _scrollController = ScrollController();
  final List<KakuyomuContestWork> _works = <KakuyomuContestWork>[];

  List<KakuyomuContestCategory> _categories = <KakuyomuContestCategory>[];
  KakuyomuContestCategory? _category;
  KakuyomuContestOrder _order = KakuyomuContestOrder.weekly;

  String _title = '';
  int _workCount = 0;
  int _page = 1;
  bool _hasNextPage = false;
  bool _loading = true;
  bool _loadingMore = false;
  bool _loadMoreFailed = false;
  String? _error;

  /// 这一页公开的是参赛名次榜、提名作品还是受賞作名单
  KakuyomuContestBoardKind _boardKind = KakuyomuContestBoardKind.applied;

  /// 榜单一页一百条，跨页加载后靠关键词在本机筛，别再往站点要一次
  final TextEditingController _searchController = TextEditingController();
  String _keyword = '';

  /// 滚过一屏才出回顶按钮，短榜单不占地方
  bool _showBackToTop = false;

  /// 切换部門 / 排序时可能连着点，旧响应回来得晚就丢掉，别把新榜覆盖掉
  int _requestId = 0;

  /// 从要项页带着部門编号进来时，第一页要按这个编号取；选项表回来后再对齐
  late int _pendingCategoryNumber = widget.initialCategoryNumber;

  /// 编号要配着部門名一起核对，站点调过顺序时才不会认错榜
  late String _pendingCategoryLabel = widget.initialCategoryLabel;

  /// 上次看的是哪个部門，下次进来接着看，不用每次从総合翻起
  static const String _categoryKey = 'kakuyomu.contest.category';

  /// 译文进度的合并器：一页上百条标题，翻完一批统一刷新一次
  late final KakuTranslationThrottle _translationThrottle =
      KakuTranslationThrottle(() {
    if (mounted) setState(() {});
  });

  @override
  void initState() {
    super.initState();
    _title = widget.initialTitle;
    _scrollController.addListener(_handleScroll);
    kakuyomuTranslationRevision.addListener(_handleTranslationUpdated);
    // 先读排序偏好再取第一页，省得先按周间排名取一遍、再按新着重取一遍
    _restoreOrder().then((_) {
      if (!mounted) return;
      _loadFirstPage();
    });
  }

  @override
  void dispose() {
    kakuyomuTranslationRevision.removeListener(_handleTranslationUpdated);
    _translationThrottle.dispose();
    _scrollController.removeListener(_handleScroll);
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _handleTranslationUpdated() {
    _translationThrottle.schedule();
  }

  void _handleScroll() {
    if (!_scrollController.hasClients) return;
    final ScrollPosition position = _scrollController.position;
    final bool shouldShow = position.pixels > 420;
    if (shouldShow != _showBackToTop) {
      setState(() => _showBackToTop = shouldShow);
    }
    if (position.maxScrollExtent - position.pixels < 600) {
      _loadNextPage();
    }
  }

  Future<void> _restoreOrder() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final String raw = prefs.getString(_orderKey) ?? '';
      for (final KakuyomuContestOrder order in KakuyomuContestOrder.values) {
        if (order.name == raw) {
          if (!mounted) return;
          setState(() => _order = order);
          break;
        }
      }
      _restoreCategory(prefs);
    } catch (_) {
      // 读失败就用站点默认的周间排名，不影响内容
    }
  }

  /// 只有上一页没指定部門时才接上次的选择，从要项页点进来的部門优先
  void _restoreCategory(SharedPreferences prefs) {
    if (widget.initialCategoryNumber > 0) return;
    final String raw = prefs.getString(_categoryKey) ?? '';
    final int split = raw.indexOf('|');
    if (split <= 0) return;
    final int? number = int.tryParse(raw.substring(0, split));
    if (number == null || number < 0) return;
    _pendingCategoryNumber = number;
    final String label = raw.substring(split + 1);
    // 站点改过部門顺序时这条记录就对不上了，交给名字核对挡掉
    if (label.isNotEmpty) _pendingCategoryLabel = label;
  }

  Future<void> _saveCategory(KakuyomuContestCategory category) async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _categoryKey,
        '${category.number}|${category.label}',
      );
    } catch (_) {
      // 写失败只影响下次进页面时的默认部門
    }
  }

  Future<void> _saveOrder() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setString(_orderKey, _order.name);
    } catch (_) {
      // 写失败只影响下次进页面时的默认排序
    }
  }

  Future<void> _loadFirstPage() async {
    final int requestId = ++_requestId;
    bool reloadAsOverall = false;
    setState(() {
      _loading = true;
      _error = null;
      _loadMoreFailed = false;
    });
    try {
      final KakuyomuContestWorkFeed feed =
          await KakuyomuApi.instance.fetchContestWorks(
        slug: widget.slug,
        categoryNumber: _category?.number ?? _pendingCategoryNumber,
        order: _order,
        page: 1,
      );
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _works
          ..clear()
          ..addAll(feed.works);
        _categories = feed.categories;
        if (_category == null && feed.categories.isNotEmpty) {
          final String wanted = _normalizeContestLabel(_pendingCategoryLabel);
          KakuyomuContestCategory? matched;
          if (wanted.isEmpty) {
            for (final KakuyomuContestCategory category in feed.categories) {
              if (category.number == _pendingCategoryNumber) {
                matched = category;
                break;
              }
            }
          } else {
            // 部門名对得上才认这个编号，站点加了不上页签的部門时会错位
            for (final KakuyomuContestCategory category in feed.categories) {
              if (category.number == _pendingCategoryNumber &&
                  _normalizeContestLabel(category.label) == wanted) {
                matched = category;
                break;
              }
            }
          }
          _category = matched ?? feed.categories.first;
          // 要项页按部门顺序给编号，站点若改过顺序就对不上，退回総合重取一次
          if (matched == null && _pendingCategoryNumber > 0) {
            _pendingCategoryNumber = 0;
            reloadAsOverall = true;
          }
        } else if (_category != null) {
          // 换过部門后返回的选项表不变，仍按编号找到自己那一项，别引用旧对象
          for (final KakuyomuContestCategory category in feed.categories) {
            if (category.number == _category!.number) {
              _category = category;
              break;
            }
          }
        }
        if (feed.title.isNotEmpty) {
          _title = feed.title;
        }
        _boardKind = feed.boardKind;
        _workCount = feed.workCount;
        _page = 1;
        _hasNextPage = feed.hasNextPage;
        _loading = false;
      });
      final KakuyomuContestCategory? applied = _category;
      // 站点没给出这个编号时不记，免得把不存在的榜写进偏好
      if (applied != null && applied.number == _pendingCategoryNumber) {
        _saveCategory(applied);
      }
      if (reloadAsOverall && mounted) {
        await _loadFirstPage();
      }
    } on KakuyomuException catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  Future<void> _loadNextPage() async {
    if (_loading || _loadingMore || !_hasNextPage) return;
    final int requestId = _requestId;
    setState(() {
      _loadingMore = true;
      _loadMoreFailed = false;
    });
    try {
      final KakuyomuContestWorkFeed feed =
          await KakuyomuApi.instance.fetchContestWorks(
        slug: widget.slug,
        categoryNumber: _category?.number ?? 0,
        order: _order,
        page: _page + 1,
      );
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _works.addAll(feed.works);
        _page = feed.page;
        _hasNextPage = feed.hasNextPage;
        _loadingMore = false;
      });
    } on KakuyomuException {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _loadingMore = false;
        _loadMoreFailed = true;
      });
    }
  }

  void _selectCategory(KakuyomuContestCategory category) {
    if ((_category?.number ?? 0) == category.number) return;
    setState(() => _category = category);
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    _loadFirstPage();
  }

  void _selectOrder(KakuyomuContestOrder order) {
    if (_order == order) return;
    setState(() => _order = order);
    _saveOrder();
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    _loadFirstPage();
  }

  void _openDetail() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => KakuyomuContestDetailPage(
          slug: widget.slug,
          initialTitle: _title,
          initialTranslatedTitle: _title.isNotEmpty && _title == widget.initialTitle
              ? widget.initialTranslatedTitle
              : kakuCachedTranslation(_title),
        ),
      ),
    );
  }

  void _openWork(KakuyomuContestWork work) {
    // 受賞作里有一部分条目站点没给作品页（只有书名与作者）：不跳空页，也不能点了没动静
    if (work.id.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('站点没给这部作品的可读页面，暂时打不开')),
      );
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => KakuyomuWorkPage(
          workId: work.id,
          initialTitle: work.title,
          initialTranslatedTitle: kakuCachedTranslation(work.title),
          initialRank: work.rank,
        ),
      ),
    );
  }

  void _openAuthor(KakuyomuContestWork work) {
    if (!work.hasAuthorPage) return;
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => KakuyomuAuthorPage(
          screenName: work.authorScreenName,
          authorName: work.authorName,
          // 作者清单里滤掉刚点进来这一部，不用用户自己找
          currentWorkId: work.id,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String subtitle = _appBarSubtitle();
    return Scaffold(
      appBar: AppBar(
        // 赛事名普遍很长，一行只会剩个括号，副标题在时再抬一点高度
        toolbarHeight: subtitle.isEmpty ? 64 : 78,
        title: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              _displayTitle(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.titleMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
            if (subtitle.isNotEmpty)
              Text(
                // 参赛数是赛事全部部門的总数，筛了部門也不变，别写成当前榜的数量
                subtitle,
                style: context.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
        actions: <Widget>[
          // 要项入口走总览卡片与空态按钮，顶部不再重复放图标
          if (_categories.isNotEmpty) _buildCategoryMenu(context),
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: '刷新榜单',
            onPressed: _loading ? null : _loadFirstPage,
          ),
        ],
      ),
      body: _buildBody(context),
    );
  }

  List<KakuyomuContestWork> get _visibleWorks {
    final String keyword = _keyword.toLowerCase();
    if (keyword.isEmpty) return _works;
    final List<KakuyomuContestWork> hits = <KakuyomuContestWork>[];
    for (final KakuyomuContestWork work in _works) {
      bool matched = work.title.toLowerCase().contains(keyword) ||
          work.authorName.toLowerCase().contains(keyword) ||
          work.authorScreenName.toLowerCase().contains(keyword) ||
          work.catchphrase.toLowerCase().contains(keyword);
      if (!matched) {
        // 译名与译好的宣传语也参与匹配，中文输入时不用切回日文原字
        matched = kakuCachedTranslation(work.title).toLowerCase().contains(
                  keyword,
                ) ||
            kakuCachedTranslation(work.catchphrase).toLowerCase().contains(
                  keyword,
                );
      }
      if (matched) hits.add(work);
    }
    return hits;
  }

  String _filterNote() =>
      _keyword.isEmpty ? '' : ' · 关键词筛出 ${_visibleWorks.length} 条';

  void _applyKeyword(String value) {
    final String keyword = value.trim();
    if (keyword == _keyword) return;
    setState(() => _keyword = keyword);
  }

  void _clearKeyword() {
    _searchController.clear();
    if (_keyword.isEmpty) return;
    setState(() => _keyword = '');
  }

  void _scrollToTop() {
    if (!_scrollController.hasClients) return;
    _scrollController.animateTo(
      0,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  Widget _buildSearchBar(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: SizedBox(
        height: 40,
        child: TextField(
          controller: _searchController,
          onChanged: _applyKeyword,
          textInputAction: TextInputAction.search,
          style: context.bodyMedium,
          decoration: InputDecoration(
            isDense: true,
            hintText: '搜书名、作者或参赛宣传语',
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
                    icon: const Icon(Icons.close_rounded, size: 16),
                    tooltip: '清除关键词',
                    onPressed: _clearKeyword,
                    visualDensity: VisualDensity.compact,
                  ),
            filled: true,
            fillColor: colorScheme.surfaceContainerHighest.withValues(
              alpha: 0.5,
            ),
            contentPadding: const EdgeInsets.symmetric(vertical: 8),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(20),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ),
    );
  }

  /// 空态文案分两种：本机筛不出命中，还是站点这页确实没给作品名单
  String _emptyFilterText() {
    if (_keyword.isNotEmpty) {
      return '已加载的 ${_works.length} 条里没有匹配「$_keyword」的作品';
    }
    if (_boardKind == KakuyomuContestBoardKind.applied) {
      return '这个部門暂时没有作品';
    }
    return '站点这个赛事页上没有解析到作品名单，可以先去赛事要项看募集部門与日程。';
  }

  Widget _buildEmptyFilter(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 36, 16, 24),
      child: Column(
        children: <Widget>[
          Icon(
            Icons.search_off_rounded,
            size: 26,
            color: context.iconTintOr(colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 8),
          Text(
            _emptyFilterText(),
            textAlign: TextAlign.center,
            style: context.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          if (_keyword.isEmpty) ...<Widget>[
            const SizedBox(height: 4),
            FilledButton.tonal(
              onPressed: _openDetail,
              child: const Text('查看赛事要项'),
            ),
          ],
          if (_keyword.isNotEmpty) ...<Widget>[
            // 名单一页一百条，没命中时别让用户以为全榜没有，直接给后续名次
            if (_hasNextPage)
              FilledButton.tonal(
                onPressed: _loadingMore ? null : _loadNextPage,
                child: Text(
                  _loadingMore
                      ? '正在加载下一页…'
                      : '已搜到第 ${_loadedRankRange()}，继续加载再搜',
                ),
              ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: _clearKeyword,
              child: const Text('清除关键词'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBackToTop(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Positioned(
      right: 16,
      bottom: 24,
      child: IgnorePointer(
        ignoring: !_showBackToTop,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 180),
          opacity: _showBackToTop ? 1 : 0,
          child: FloatingActionButton.small(
            heroTag: null,
            onPressed: _scrollToTop,
            tooltip: '回到顶部',
            backgroundColor: colorScheme.secondaryContainer,
            foregroundColor: colorScheme.onSecondaryContainer,
            child: const Icon(Icons.vertical_align_top_rounded, size: 20),
          ),
        ),
      ),
    );
  }

  Widget _buildFreshBadge(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        color: colorScheme.tertiaryContainer,
      ),
      child: Text(
        '最新',
        style: context.labelSmall?.copyWith(
          color: colorScheme.onTertiaryContainer,
          fontSize: 10,
          height: 1.3,
        ),
      ),
    );
  }

  /// 副标题带上当前部門名，翻到一百名以后也能知道在看哪个榜
  String _appBarSubtitle() {
    final KakuyomuContestCategory? category = _category;
    final String name = category == null
        ? ''
        : kakuTranslate(category.label, priority: true, force: true);
    final String count =
        _workCount > 0 ? '赛事共 ${_groupedCount(_workCount)} 部' : '';
    if (name.isEmpty) return count;
    if (count.isEmpty) return name;
    return '$name · $count';
  }

  /// 新着順下按更新时间分段，段名吸顶，翻着看能知道这批是哪天更的
  bool get _groupByUpdate =>
      _boardKind == KakuyomuContestBoardKind.applied &&
      _order == KakuyomuContestOrder.latest &&
      _keyword.isEmpty;

  String _updateBucketLabel(DateTime? time) {
    if (time == null) return '更新时间未知';
    final DateTime now = DateTime.now();
    final Duration diff = DateTime(now.year, now.month, now.day)
        .difference(DateTime(time.year, time.month, time.day));
    final int days = diff.inDays;
    if (days <= 0) return '今天更新';
    if (days == 1) return '昨天更新';
    if (days <= 3) return '三天内更新';
    if (days <= 7) return '一周内更新';
    if (days <= 30) return '一个月内更新';
    return '更早更新';
  }

  List<_ContestWorkGroup> _visibleGroups(List<KakuyomuContestWork> works) {
    final List<_ContestWorkGroup> groups = <_ContestWorkGroup>[];
    for (int i = 0; i < works.length; i += 1) {
      final String label = _updateBucketLabel(works[i].updatedAt);
      if (groups.isEmpty || groups.last.label != label) {
        groups.add(_ContestWorkGroup(label: label, start: i));
      } else {
        groups.last.count += 1;
      }
    }
    return groups;
  }

  /// 已加载名次的区间，空态提示与页脚共用一套数字
  String _loadedRankRange() {
    if (_works.isEmpty) return '0';
    final int first = _works.first.rank;
    final int last = _works.last.rank;
    if (first == last) return '$first';
    return '$first–$last';
  }

  String _rankRangeNote() {
    if (_works.isEmpty) return '';
    // 提名与受賞作页面没有名次，序号只是页面顺序，这里只说已列出多少条
    if (_boardKind != KakuyomuContestBoardKind.applied) {
      return ' · 已列出 ${_works.length} 项';
    }
    final int first = _works.first.rank;
    final int last = _works.last.rank;
    if (first == last) return ' · 第 $first 名';
    return ' · 第 $first–$last 名';
  }

  List<Widget> _buildWorkSlivers(
    BuildContext context,
    List<KakuyomuContestWork> works,
  ) {
    if (!_groupByUpdate) {
      return <Widget>[
        _buildWorkList(context, works, start: 0, count: works.length),
      ];
    }
    final List<Widget> slivers = <Widget>[];
    for (final _ContestWorkGroup group in _visibleGroups(works)) {
      slivers.add(
        SliverPersistentHeader(
          pinned: true,
          delegate: _ContestFilterHeaderDelegate(
            extent: 30,
            builder: (BuildContext context) =>
                _buildGroupHeader(context, works, group),
          ),
        ),
      );
      slivers.add(
        _buildWorkList(
          context,
          works,
          start: group.start,
          count: group.count,
        ),
      );
    }
    return slivers;
  }

  Widget _buildWorkList(
    BuildContext context,
    List<KakuyomuContestWork> works, {
    required int start,
    required int count,
  }) {
    return SliverList(
      delegate: SliverChildBuilderDelegate(
        (BuildContext context, int index) {
          final int workIndex = start + index;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (workIndex > 0)
                Divider(
                  height: 1,
                  thickness: 0.5,
                  indent: 58,
                  color: Theme.of(context)
                      .colorScheme
                      .outline
                      .withValues(alpha: 0.25),
                ),
              _buildWorkTile(context, works[workIndex]),
            ],
          );
        },
        childCount: count,
      ),
    );
  }

  Widget _buildGroupHeader(
    BuildContext context,
    List<KakuyomuContestWork> works,
    _ContestWorkGroup group,
  ) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    // 段头顺带标出这一段覆盖的名次，滚到中间也能对上位置
    final int first = works[group.start].rank;
    final int last = works[group.start + group.count - 1].rank;
    final String range = first == last ? '第 $first 名' : '第 $first–$last 名';
    return Container(
      height: 30,
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Text(
        '${group.label} · ${group.count} 部 · $range',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: context.labelSmall?.copyWith(
          color: colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildCategoryMenu(BuildContext context) {
    final int current = _category?.number ?? 0;
    return PopupMenuButton<int>(
      icon: const Icon(Icons.tune_rounded),
      tooltip: '切换部門',
      onSelected: (int number) {
        for (final KakuyomuContestCategory category in _categories) {
          if (category.number == number) {
            _selectCategory(category);
            return;
          }
        }
      },
      itemBuilder: (BuildContext context) => <PopupMenuEntry<int>>[
        for (final KakuyomuContestCategory category in _categories)
          PopupMenuItem<int>(
            value: category.number,
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    kakuTranslate(category.label, priority: true, force: true),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (category.number == current)
                  const Padding(
                    padding: EdgeInsets.only(left: 8),
                    child: Icon(Icons.check_rounded, size: 16),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  String _displayTitle() {
    if (_title.isEmpty) return '赛事作品榜';
    if (widget.initialTranslatedTitle.isNotEmpty &&
        _title == widget.initialTitle) {
      return widget.initialTranslatedTitle;
    }
    return kakuTranslate(_title, priority: true);
  }

  Widget _buildBody(BuildContext context) {
    if (_loading && _works.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    final String? error = _error;
    if (error != null && _works.isEmpty) {
      return _buildError(context, error);
    }
    final List<KakuyomuContestWork> visible = _visibleWorks;
    return Stack(
      children: <Widget>[
        RefreshIndicator(
          onRefresh: _loadFirstPage,
          child: CustomScrollView(
            controller: _scrollController,
            slivers: <Widget>[
              SliverToBoxAdapter(child: _buildSearchBar(context)),
              SliverPersistentHeader(
                pinned: true,
                delegate: _ContestFilterHeaderDelegate(
                  // 部門行 34 + 间隔 8 + 排序行 34 + 顶部 10，高度要卡准
                  extent: _boardKind != KakuyomuContestBoardKind.applied
                    ? 0
                    : (_categories.isEmpty ? 52 : 86),
                  builder: (BuildContext context) =>
                      _buildFilterBar(context),
                ),
              ),
              SliverToBoxAdapter(child: _buildHint(context)),
              if (visible.isEmpty)
                SliverToBoxAdapter(child: _buildEmptyFilter(context))
              else
                ..._buildWorkSlivers(context, visible),
              SliverToBoxAdapter(child: _buildFooter(context)),
            ],
          ),
        ),
        _buildBackToTop(context),
      ],
    );
  }

  Widget _buildFilterBar(BuildContext context) {
    // 提名与受賞作页面没有排序参数，站点也不认，别拿无效按钮骗点击
    final bool showOrder = _boardKind == KakuyomuContestBoardKind.applied;
    final List<Widget> categoryChips = <Widget>[];
    for (final KakuyomuContestCategory category in _categories) {
      categoryChips.add(
        _buildFilterChip(
          context,
          label: category.label,
          selected: (_category?.number ?? 0) == category.number,
          onTap: () => _selectCategory(category),
        ),
      );
    }
    final List<Widget> orderChips = <Widget>[];
    for (final KakuyomuContestOrder order in KakuyomuContestOrder.values) {
      orderChips.add(
        _buildFilterChip(
          context,
          label: order.label,
          selected: _order == order,
          onTap: () => _selectOrder(order),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (categoryChips.isNotEmpty)
            SizedBox(
              height: 34,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: categoryChips),
              ),
            ),
          if (categoryChips.isNotEmpty && showOrder) const SizedBox(height: 8),
          if (showOrder)
            SizedBox(
              height: 34,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: orderChips),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildFilterChip(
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
            // 部門名与排序都是站点上的日文原词，全汉字无假名的也照样要翻，
            // 所以这里统一 force
            kakuTranslate(label, priority: true, force: true),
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

  /// 榜单口径随页面类型变：提名与受賞作页面没有名次，别再讲周间排名
  String _hintText() {
    if (_boardKind == KakuyomuContestBoardKind.nominated) {
      return '这个赛事没有名次榜，站点放出的是选考阶段的作品名单，按応募順排列，序号只是页面顺序。';
    }
    if (_boardKind == KakuyomuContestBoardKind.awarded) {
      return '这个赛事已公布结果，这里按奖项列出受賞作，序号只是页面顺序。';
    }
    return _order == KakuyomuContestOrder.weekly
        ? '周间排名是赛事内的位置，与全站週間ランキング不是同一份榜。'
        : '新着順按各作品最新話的更新时间排。';
  }

  Widget _buildHint(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      child: Text(
        _hintText(),
        style: context.labelSmall?.copyWith(
          color: colorScheme.onSurfaceVariant,
          height: 1.5,
        ),
      ),
    );
  }

  Widget _buildWorkTile(BuildContext context, KakuyomuContestWork work) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final bool leading = work.rank <= 3;
    final String meta = _metaLineOf(work);
    return InkWell(
      onTap: () => _openWork(work),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SizedBox(
              // 名次跨页连续往上排，四位数也要放得下，别挤成两行
              width: 44,
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '${work.rank}',
                  textAlign: TextAlign.center,
                  style: context.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: leading
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    // 一页一百条，只让首屏前几行先翻，其余滚进来再入队
                    kakuTranslate(work.title, priority: work.rank <= 12),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                  if (work.authorName.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 4),
                    // 名单里点作者名直接看这位作者的参赛作，不必先进作品页
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: work.hasAuthorPage
                          ? () => _openAuthor(work)
                          : null,
                      child: Text(
                        work.authorName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.bodySmall?.copyWith(
                          color: work.hasAuthorPage
                              ? colorScheme.primary
                              : colorScheme.onSurfaceVariant,
                          decoration: work.hasAuthorPage
                              ? TextDecoration.underline
                              : null,
                          decorationColor:
                              colorScheme.primary.withValues(alpha: 0.4),
                        ),
                      ),
                    ),
                  ],
                  if (work.hasCatchphrase) ...<Widget>[
                    const SizedBox(height: 4),
                    Text(
                      // 参赛宣传语数量多，只用已有译文，不单独排队
                      kakuCachedTranslation(work.catchphrase),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        height: 1.45,
                      ),
                    ),
                  ],
                  if (meta.isNotEmpty || work.hasFresh) ...<Widget>[
                    const SizedBox(height: 6),
                    Row(
                      children: <Widget>[
                        if (work.hasFresh) ...<Widget>[
                          _buildFreshBadge(context),
                          const SizedBox(width: 6),
                        ],
                        if (meta.isNotEmpty)
                          Expanded(
                            child: Text(
                              meta,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: context.labelSmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            // 没有作品页的条目点不进详情，别留个箭头让人以为能点
            if (work.id.isNotEmpty) ...<Widget>[
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: context.iconTintOr(colorScheme.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _metaLineOf(KakuyomuContestWork work) {
    final List<String> parts = <String>[];
    // 受賞作页面把奖项与部門放最前，比题材更能说明这条为什么在这
    if (work.hasAwardLabel) {
      parts.add(kakuTranslate(work.awardLabel, priority: true));
    }
    if (work.genreLabel.isNotEmpty) {
      parts.add(kakuTranslate(work.genreLabel, priority: true, force: true));
    }
    if (work.statusLabel.isNotEmpty) {
      parts.add(kakuTranslate(work.statusLabel, priority: true, force: true));
    }
    if (work.episodeLabel.isNotEmpty) {
      parts.add(work.episodeLabel);
    }
    if (work.hasReviewPoints) {
      parts.add(work.reviewPoints);
    }
    final String updated = _updatedLabelOf(work.updatedAt);
    if (updated.isNotEmpty) {
      parts.add(updated);
    }
    return parts.join(' · ');
  }

  String _updatedLabelOf(DateTime? time) {
    if (time == null) return '';
    final Duration diff = DateTime.now().difference(time);
    if (diff.inMinutes < 60) {
      final int minutes = diff.inMinutes < 1 ? 1 : diff.inMinutes;
      return '$minutes 分钟前更新';
    }
    if (diff.inHours < 24) return '${diff.inHours} 小时前更新';
    if (diff.inDays < 30) return '${diff.inDays} 天前更新';
    return '${time.year}/${time.month}/${time.day} 更新';
  }

  Widget _buildFooter(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String range = _rankRangeNote();
    String text;
    if (_loadingMore) {
      text = '正在加载下一页…$range';
    } else if (_loadMoreFailed) {
      text = '加载失败，点这里重试$range';
    } else if (!_hasNextPage) {
      text = '已经到底了 · 共 ${_works.length} 部$range';
    } else {
      text = '继续下拉加载更多$range';
    }
    if (_keyword.isNotEmpty && _hasNextPage) {
      text = '$text · 还有未加载名次';
    }
    return InkWell(
      onTap: _hasNextPage ? _loadNextPage : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: Text(
            text + _filterNote(),
            style: context.bodySmall?.copyWith(
              color: _loadMoreFailed
                  ? colorScheme.error
                  : colorScheme.onSurfaceVariant,
            ),
          ),
        ),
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
              onPressed: _loadFirstPage,
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 给作品数加千分位：12211 → 12,211
String _groupedCount(int value) {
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

/// 部門名比对用：去掉空白与末尾的「部門」，页签与要项页的写法不完全一致
String _normalizeContestLabel(String text) {
  String value = text.replaceAll(RegExp(r'\s+'), '').trim();
  if (value.endsWith('部門') && value.length > 2) {
    value = value.substring(0, value.length - 2);
  }
  return value;
}

/// 部門与排序的筛选条吸顶：往下翻一百条名次时也能直接换部門
class _ContestFilterHeaderDelegate extends SliverPersistentHeaderDelegate {
  _ContestFilterHeaderDelegate({required this.extent, required this.builder});

  final double extent;
  final WidgetBuilder builder;

  @override
  double get minExtent => extent;

  @override
  double get maxExtent => extent;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    // 吸顶后底层列表会透上来，得用页面底色铺一层
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: builder(context),
    );
  }

  @override
  bool shouldRebuild(covariant _ContestFilterHeaderDelegate oldDelegate) {
    return oldDelegate.extent != extent || oldDelegate.builder != builder;
  }
}

/// 新着順下按更新时间切出来的连续段
class _ContestWorkGroup {
  _ContestWorkGroup({required this.label, required this.start});

  final String label;
  final int start;
  int count = 1;
}
