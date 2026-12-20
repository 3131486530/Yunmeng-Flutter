import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/models/kakuyomu_models.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_api.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_text.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_user_event_detail_page.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 自主企划（/user_events）
///
/// 站点上的「自主企划」是普通用户自己开的征集活动：主办方写一段规则，别人把自己的
/// 作品挂上去互相读。它和官方赛事不是一回事——没有奖金、没有评委、没有截稿选考，
/// 所以单开一页，不硬塞进赛事那两个栏位里。
class KakuyomuUserEventsPage extends StatefulWidget {
  const KakuyomuUserEventsPage({super.key});

  @override
  State<KakuyomuUserEventsPage> createState() => _KakuyomuUserEventsPageState();
}

class _KakuyomuUserEventsPageState extends State<KakuyomuUserEventsPage> {
  KakuyomuUserEventFeed? _feed;
  bool _loading = true;
  String? _error;

  final TextEditingController _searchController = TextEditingController();
  String _keyword = '';

  /// 五百多条企划每敲一个字就重排一遍会卡手，打字停下来再筛
  Timer? _searchTimer;
  int _searchSeq = 0;

  /// 開催中的企划一次给五百多条，快截止的混在中间看不出来，光排序不够，
  /// 还要能直接只看这几天内结束的；0 表示不限
  int _deadlineFilter = 0;

  /// 排法：0 按剩余天数、1 按开企划时间、2 按参加作品数
  int _sortMode = 0;

  final ScrollController _scrollController = ScrollController();
  bool _showBackTop = false;

  /// 全部已结束的企划，首页那一栏只给最近几条，其余的按页往站点取
  final List<KakuyomuUserEventSummary> _moreEnded =
      <KakuyomuUserEventSummary>[];
  int _endedPage = 1;
  bool _endedLoading = false;
  bool _endedHasMore = true;
  int _endedTotal = 0;
  String? _endedError;

  /// 已结束区按结束年份筛：null 表示不筛，0 表示站点没给日期那一批
  int? _endedYearFilter;

  late final KakuTranslationThrottle _translationThrottle =
      KakuTranslationThrottle(() {
    if (mounted) setState(() {});
  });

  @override
  void initState() {
    super.initState();
    kakuyomuTranslationRevision.addListener(_handleTranslationUpdated);
    _scrollController.addListener(_handleScroll);
    _load();
  }

  @override
  void dispose() {
    kakuyomuTranslationRevision.removeListener(_handleTranslationUpdated);
    _translationThrottle.dispose();
    _searchTimer?.cancel();
    _searchController.dispose();
    _scrollController.dispose();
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
    try {
      final KakuyomuUserEventFeed feed = await KakuyomuApi.instance
          .fetchUserEvents();
      if (!mounted) return;
      setState(() {
        _feed = feed;
        _loading = false;
        _moreEnded.clear();
        _endedPage = 1;
        _endedHasMore = feed.ended.isNotEmpty;
        _endedError = null;
      });
    } on KakuyomuException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  Future<void> _loadMoreEnded() async {
    if (_endedLoading || !_endedHasMore) {
      return;
    }
    setState(() {
      _endedLoading = true;
      _endedError = null;
    });
    try {
      final KakuyomuUserEventClosedFeed feed = await KakuyomuApi.instance
          .fetchClosedUserEvents(page: _endedPage);
      if (!mounted) return;
      // 首页那几条和 closed 第一页是同一批，按 id 去掉重复
      final Set<String> seen = <String>{};
      for (final KakuyomuUserEventSummary item
          in _feed?.ended ?? const <KakuyomuUserEventSummary>[]) {
        seen.add(item.id);
      }
      for (final KakuyomuUserEventSummary item in _moreEnded) {
        seen.add(item.id);
      }
      final List<KakuyomuUserEventSummary> fresh =
          <KakuyomuUserEventSummary>[];
      for (final KakuyomuUserEventSummary item in feed.items) {
        if (seen.add(item.id)) {
          fresh.add(item);
        }
      }
      setState(() {
        _moreEnded.addAll(fresh);
        _endedLoading = false;
        _endedTotal = feed.total;
        _endedHasMore = feed.hasMore;
        if (feed.hasMore) {
          _endedPage = feed.page + 1;
        }
      });
    } on KakuyomuException catch (error) {
      if (!mounted) return;
      setState(() {
        _endedLoading = false;
        _endedError = error.message;
      });
    }
  }

  void _handleScroll() {
    if (!_scrollController.hasClients) {
      return;
    }
    final ScrollPosition position = _scrollController.position;
    final bool show = position.pixels > 600;
    if (show != _showBackTop) {
      setState(() {
        _showBackTop = show;
      });
    }
    // 快到底了就把下一页已结束企划顺手取回来，不用每次自己找按钮点
    if (position.pixels >= position.maxScrollExtent - 320) {
      unawaited(_loadMoreEnded());
    }
  }

  Future<void> _backToTop() async {
    if (!_scrollController.hasClients) {
      return;
    }
    await _scrollController.animateTo(
      0,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  /// 搜索框每敲一个字就重排五百多条企划并重建整张列表，打字明显卡手；
  /// 停下来 320ms 再筛，序号用来丢掉已经过期的回调
  void _scheduleSearch(String value) {
    _searchTimer?.cancel();
    final int seq = ++_searchSeq;
    _searchTimer = Timer(const Duration(milliseconds: 320), () {
      if (!mounted || seq != _searchSeq) {
        return;
      }
      setState(() {
        _keyword = value;
      });
    });
  }

  void _clearSearch() {
    _searchTimer?.cancel();
    _searchSeq += 1;
    _searchController.clear();
    setState(() {
      _keyword = '';
    });
  }

  bool _matchesDeadline(KakuyomuUserEventSummary item) {
    if (_deadlineFilter <= 0) {
      return true;
    }
    final int? left = item.daysLeft;
    if (left == null) {
      return false;
    }
    return left <= _deadlineFilter;
  }

  int _countWithin(List<KakuyomuUserEventSummary> items, int days) {
    int count = 0;
    for (final KakuyomuUserEventSummary item in items) {
      final int? left = item.daysLeft;
      if (left != null && left <= days) {
        count += 1;
      }
    }
    return count;
  }

  bool _matches(KakuyomuUserEventSummary item) {
    final String key = _keyword.trim().toLowerCase();
    if (key.isEmpty) {
      return true;
    }
    if (item.title.toLowerCase().contains(key) ||
        item.briefDescription.toLowerCase().contains(key)) {
      return true;
    }
    // 日文原文搜不到时，用已经译好的中文再对一遍，中日文两种输入都能命中
    return kakuCachedTranslation(item.title).toLowerCase().contains(key);
  }

  List<KakuyomuUserEventSummary> _openedOf({bool applyDeadline = true}) {
    final List<KakuyomuUserEventSummary> items = <KakuyomuUserEventSummary>[];
    for (final KakuyomuUserEventSummary item
        in _feed?.opened ?? const <KakuyomuUserEventSummary>[]) {
      if (!_matches(item)) {
        continue;
      }
      if (applyDeadline && !_matchesDeadline(item)) {
        continue;
      }
      items.add(item);
    }
    // 站点按开企划的时间排，快到期的混在中间看不出来；默认按剩余天数往前提，
    // 想看刚开的或者人多的可以换一种排法
    if (_sortMode == 1) {
      items.sort((KakuyomuUserEventSummary a, KakuyomuUserEventSummary b) {
        final DateTime? left = a.startedAt;
        final DateTime? right = b.startedAt;
        if (left == null && right == null) {
          return 0;
        }
        if (left == null) {
          return 1;
        }
        if (right == null) {
          return -1;
        }
        return right.compareTo(left);
      });
      return items;
    }
    if (_sortMode == 2) {
      items.sort((KakuyomuUserEventSummary a, KakuyomuUserEventSummary b) {
        return b.workCount.compareTo(a.workCount);
      });
      return items;
    }
    items.sort((KakuyomuUserEventSummary a, KakuyomuUserEventSummary b) {
      final int? left = a.daysLeft;
      final int? right = b.daysLeft;
      if (left == null && right == null) {
        return 0;
      }
      if (left == null) {
        return 1;
      }
      if (right == null) {
        return -1;
      }
      return left.compareTo(right);
    });
    return items;
  }

  /// 过滤、排序和分组结果缓存
  ///
  /// 已结束的企划能翻到上千条，而译文每消化一批就会重建一次列表；每次都把
  /// 上千条重新匹配一遍关键词并不划算。条件没变就直接拿上一轮的结果。
  String _itemsCacheKey = '\u0000';
  List<KakuyomuUserEventSummary>? _openedAnyCache;
  List<KakuyomuUserEventSummary>? _openedFilteredCache;
  List<KakuyomuUserEventSummary>? _endedCache;
  List<_YearGroup>? _yearGroupCache;

  void _ensureItemsCache() {
    // 译文也算过滤依据（中文关键词能命中已译标题），译文进度变了就得重算
    final String key = '$_keyword|$_sortMode|$_deadlineFilter|$_endedYearFilter|'
        '${_feed?.opened.length}|${_feed?.ended.length}|${_moreEnded.length}|'
        '${kakuyomuTranslationVersion()}';
    if (key == _itemsCacheKey) {
      return;
    }
    _itemsCacheKey = key;
    _openedAnyCache = _openedOf(applyDeadline: false);
    _openedFilteredCache = _openedOf();
    _endedCache = _endedOf();
    _yearGroupCache = _yearGroupsOf(_endedCache!);
  }

  List<KakuyomuUserEventSummary> _openedItems({bool applyDeadline = true}) {
    _ensureItemsCache();
    if (applyDeadline) {
      return _openedFilteredCache ?? const <KakuyomuUserEventSummary>[];
    }
    return _openedAnyCache ?? const <KakuyomuUserEventSummary>[];
  }

  List<KakuyomuUserEventSummary> _endedItems() {
    _ensureItemsCache();
    return _endedCache ?? const <KakuyomuUserEventSummary>[];
  }

  List<_YearGroup> _yearGroups() {
    _ensureItemsCache();
    return _yearGroupCache ?? const <_YearGroup>[];
  }

  /// 已结束的企划在站点上按结束时间倒序给，首页那几条和翻页结果接起来顺序仍然
  /// 连续，所以在换年份的位置断一个组就够了，不必重新排序
  ///
  /// 每组自带一段列表，段头才能单独钉在顶部；早先做成一个扁平列表再插段头行，
  /// 段头只能跟着滚走，翻到几十条之后就看不出这是哪一年了。
  List<_YearGroup> _yearGroupsOf(List<KakuyomuUserEventSummary> items) {
    final List<_YearGroup> groups = <_YearGroup>[];
    int i = 0;
    while (i < items.length) {
      final int year = _endedYearOf(items[i]);
      int j = i + 1;
      while (j < items.length && _endedYearOf(items[j]) == year) {
        j += 1;
      }
      groups.add(_YearGroup(year, items.sublist(i, j)));
      i = j;
    }
    return groups;
  }

  /// 0 表示站点没给日期，段头显示为「日期不明」
  int _endedYearOf(KakuyomuUserEventSummary item) {
    final DateTime? at = item.deadlineAt ?? item.startedAt;
    return at == null ? 0 : at.toLocal().year;
  }

  String _endedDateText(KakuyomuUserEventSummary item) {
    final DateTime? at = item.deadlineAt ?? item.startedAt;
    if (at == null) {
      return '已结束';
    }
    final DateTime local = at.toLocal();
    return '${local.year}年${local.month}月${local.day}日 结束';
  }

  List<KakuyomuUserEventSummary> _endedOf() {
    final List<KakuyomuUserEventSummary> items = <KakuyomuUserEventSummary>[];
    for (final KakuyomuUserEventSummary item
        in _feed?.ended ?? const <KakuyomuUserEventSummary>[]) {
      if (_matches(item) && _matchesYear(item)) {
        items.add(item);
      }
    }
    for (final KakuyomuUserEventSummary item in _moreEnded) {
      if (_matches(item) && _matchesYear(item)) {
        items.add(item);
      }
    }
    return items;
  }

  bool _matchesYear(KakuyomuUserEventSummary item) {
    final int? year = _endedYearFilter;
    if (year == null) return true;
    return _endedYearOf(item) == year;
  }

  /// 年份下拉的选项：只列已取到的那批企划里出现过的年份，取不到的不给选
  List<int> _endedYears() {
    final Set<int> years = <int>{};
    for (final KakuyomuUserEventSummary item
        in _feed?.ended ?? const <KakuyomuUserEventSummary>[]) {
      years.add(_endedYearOf(item));
    }
    for (final KakuyomuUserEventSummary item in _moreEnded) {
      years.add(_endedYearOf(item));
    }
    final List<int> sorted = years.toList()
      ..sort((int left, int right) {
        if (left == right) return 0;
        // 没日期的排最后
        if (left == 0) return 1;
        if (right == 0) return -1;
        return right.compareTo(left);
      });
    return sorted;
  }

  /// 已经取到本地的已结束企划条数，搜索和年份筛选都只在这批里生效
  int _endedLoadedCount() =>
      (_feed?.ended.length ?? 0) + _moreEnded.length;

  void _openDetail(KakuyomuUserEventSummary item) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => KakuyomuUserEventDetailPage(
          id: item.id,
          initialTitle: item.title,
          initialTranslatedTitle: kakuCachedTranslation(item.title),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('自主企划'),
        actions: <Widget>[
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: '刷新企划',
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: _buildBody(context),
      floatingActionButton: _showBackTop
          ? FloatingActionButton.small(
              onPressed: _backToTop,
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
    final KakuyomuUserEventFeed? feed = _feed;
    if (error != null && feed == null) {
      return _buildError(context, error);
    }
    if (feed == null) {
      return _buildError(context, '没有取到自主企划');
    }
    final List<KakuyomuUserEventSummary> opened = _openedItems();
    final List<KakuyomuUserEventSummary> ended = _endedItems();
    final List<_YearGroup> yearGroups = _yearGroups();
    return RefreshIndicator(
      onRefresh: _load,
      child: CustomScrollView(
        controller: _scrollController,
        slivers: <Widget>[
          SliverToBoxAdapter(child: _buildIntro(context, feed)),
          SliverToBoxAdapter(child: _buildSearch(context)),
          SliverToBoxAdapter(child: _buildFilterBar(context)),
          SliverToBoxAdapter(
            child: _buildSectionHeader(
              context,
              '開催中',
              opened.length,
              opened: true,
            ),
          ),
          if (opened.isEmpty)
            SliverToBoxAdapter(
              child: _buildEmpty(
                context,
                _keyword.trim().isEmpty
                    ? (_deadlineFilter == 0
                        ? '现在没有開催中的企划'
                        : '这 $_deadlineFilter 天内没有要结束的企划')
                    : (_deadlineFilter == 0
                        ? '没有匹配的进行中企划'
                        : '没有匹配的、$_deadlineFilter 天内结束的企划'),
                actions: _keyword.trim().isEmpty
                    ? null
                    : <Widget>[_emptyButton('清空搜索', _clearSearch)],
              ),
            )
          else
            SliverList(
              delegate: SliverChildBuilderDelegate(
                (BuildContext context, int index) => _buildCard(
                  context,
                  opened[index],
                  opened: true,
                ),
                childCount: opened.length,
              ),
            ),
          SliverToBoxAdapter(
            child: _buildSectionHeader(
              context,
              '終了',
              ended.length,
              opened: false,
              trailing: _buildYearFilter(context),
            ),
          ),
          if (ended.isEmpty)
            SliverToBoxAdapter(child: _buildEndedEmpty(context))
          else
            ..._buildEndedSlivers(context, yearGroups),
          SliverToBoxAdapter(child: _buildMoreEnded(context)),
          const SliverToBoxAdapter(child: SizedBox(height: 28)),
        ],
      ),
    );
  }

  Widget _buildIntro(
    BuildContext context,
    KakuyomuUserEventFeed feed,
  ) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: colorScheme.secondaryContainer.withValues(alpha: 0.35),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '自主企划',
              style: context.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              '站点上由用户自己开的征集活动：主办方定规则，参加的人把作品挂上去互相读。'
              '没有奖金与评委，和官方赛事分开看。',
              style: context.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                height: 1.55,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '開催中 ${feed.opened.length} 项 · 首页列出最近结束的 ${feed.ended.length} 项'
              '${_endedTotal > 0 ? ' · 已结束共 $_endedTotal 项' : ''}',
              style: context.labelSmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearch(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
      child: TextField(
        controller: _searchController,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          isDense: true,
          hintText: '搜企划名或征集内容',
          prefixIcon: const Icon(Icons.search, size: 20),
          suffixIcon: _keyword.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  tooltip: '清空',
                  onPressed: _clearSearch,
                ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
        onChanged: _scheduleSearch,
      ),
    );
  }

  Widget _buildFilterBar(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    // 徽标按「只过关键词」的条数算，避免选了截止条件后各档数字互相吃掉
    final List<KakuyomuUserEventSummary> keyed =
        _openedItems(applyDeadline: false);
    final List<int> windows = <int>[0, 3, 7, 30];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: <Widget>[
            _buildChip(
              context,
              label: '截止最近',
              selected: _sortMode == 0,
              onTap: () {
                setState(() {
                  _sortMode = 0;
                });
              },
            ),
            const SizedBox(width: 6),
            _buildChip(
              context,
              label: '最新开企划',
              selected: _sortMode == 1,
              onTap: () {
                setState(() {
                  _sortMode = 1;
                });
              },
            ),
            const SizedBox(width: 6),
            _buildChip(
              context,
              label: '作品最多',
              selected: _sortMode == 2,
              onTap: () {
                setState(() {
                  _sortMode = 2;
                });
              },
            ),
            const SizedBox(width: 12),
            Container(width: 1, height: 16, color: colorScheme.outlineVariant),
            const SizedBox(width: 12),
            for (final int days in windows) ...<Widget>[
              _buildChip(
                context,
                label: days == 0
                    ? '不限截止'
                    : (days == 3 ? '3 天内' : (days == 7 ? '7 天内' : '30 天内')),
                badge: days == 0 ? keyed.length : _countWithin(keyed, days),
                selected: _deadlineFilter == days,
                onTap: () {
                  setState(() {
                    _deadlineFilter = days;
                  });
                },
              ),
              if (days != windows.last) const SizedBox(width: 6),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildChip(
    BuildContext context, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
    int? badge,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String text = badge == null ? label : '$label $badge';
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          color: selected
              ? colorScheme.secondaryContainer
              : colorScheme.surfaceContainerHighest.withValues(alpha: 0.25),
          border: Border.all(
            color: selected ? colorScheme.secondary : colorScheme.outlineVariant,
          ),
        ),
        child: Text(
          text,
          style: context.labelSmall?.copyWith(
            color: selected
                ? colorScheme.onSecondaryContainer
                : colorScheme.onSurfaceVariant,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Widget _buildSectionHeader(
    BuildContext context,
    String title,
    int count, {
    required bool opened,
    Widget? trailing,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      child: Row(
        children: <Widget>[
          Container(
            width: 4,
            height: 16,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(2),
              color: opened
                  ? colorScheme.primary
                  : colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            title,
            style: context.titleSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(width: 8),
          Text(
            '$count 项',
            style: context.labelSmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          if (trailing != null) ...<Widget>[
            const Spacer(),
            trailing,
          ],
        ],
      ),
    );
  }

  /// 已结束区的年份筛选
  ///
  /// 已结束的企划有三万多条，本地只按页取到一部分；年份选项只列已取到过的，
  /// 让读者能在已加载的范围内锁定某一年，配合吸顶段头看更清楚。
  Widget _buildYearFilter(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final List<int> years = _endedYears();
    if (years.length < 2) {
      return const SizedBox.shrink();
    }
    final int? current = _endedYearFilter;
    return PopupMenuButton<int>(
      tooltip: '按结束年份筛选',
      padding: EdgeInsets.zero,
      onSelected: (int value) {
        setState(() {
          _endedYearFilter = value < 0 ? null : value;
        });
      },
      itemBuilder: (BuildContext context) => <PopupMenuEntry<int>>[
        const PopupMenuItem<int>(value: -1, child: Text('全部年份')),
        for (final int year in years)
          PopupMenuItem<int>(
            value: year,
            child: Text(year == 0 ? '日期不明' : '$year 年'),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          color: current == null
              ? colorScheme.surfaceContainerHighest.withValues(alpha: 0.25)
              : colorScheme.secondaryContainer,
          border: Border.all(
            color: current == null
                ? colorScheme.outlineVariant
                : colorScheme.secondary,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              current == null
                  ? '全部年份'
                  : (current == 0 ? '日期不明' : '$current 年'),
              style: context.labelSmall?.copyWith(
                color: current == null
                    ? colorScheme.onSurfaceVariant
                    : colorScheme.onSecondaryContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
            Icon(
              Icons.arrow_drop_down,
              size: 16,
              color: current == null
                  ? colorScheme.onSurfaceVariant
                  : colorScheme.onSecondaryContainer,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCard(
    BuildContext context,
    KakuyomuUserEventSummary item, {
    required bool opened,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    // 卡片滚进视口才排翻译：五百多条整页入队会把队列拉到上千段，当下看着的
    // 这几条反而排在最后；队列积压时先显示原文，消化后重建时补上译文
    final String title = kakuTranslateWhenQueueFree(item.title);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Material(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openDetail(item),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: context.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          height: 1.4,
                        ),
                      ),
                    ),
                    if (item.workCountLabel.isNotEmpty) ...<Widget>[
                      const SizedBox(width: 8),
                      Text(
                        item.workCountLabel,
                        style: context.labelSmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    _buildStatusLabel(context, item),
                    if (item.hasDeadline)
                      Text(
                        item.deadlineNote,
                        style: context.labelSmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      )
                    else
                      Text(
                        item.ended ? _endedDateText(item) : '',
                        style: context.labelSmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    if (opened && item.daysLeft != null)
                      Text(
                        '还有 ${item.daysLeft} 天',
                        style: context.labelSmall?.copyWith(
                          color: colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
                if (item.hasDescription) ...<Widget>[
                  const SizedBox(height: 8),
                  Text(
                    kakuTranslateIntroExcerpt(item.briefDescription),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      height: 1.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStatusLabel(
    BuildContext context,
    KakuyomuUserEventSummary item,
  ) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final bool opened = !item.ended;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        color: opened
            ? colorScheme.tertiaryContainer
            : colorScheme.surfaceContainerHighest,
      ),
      child: Text(
        kakuTranslate(item.statusLabel, priority: true, force: true),
        style: context.labelSmall?.copyWith(
          color: opened
              ? colorScheme.onTertiaryContainer
              : colorScheme.onSurfaceVariant,
          fontWeight: opened ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
    );
  }

  /// 每年一段列表，段头钉在顶部
  List<Widget> _buildEndedSlivers(
    BuildContext context,
    List<_YearGroup> groups,
  ) {
    final List<Widget> slivers = <Widget>[];
    for (final _YearGroup group in groups) {
      slivers.add(
        SliverPersistentHeader(
          pinned: true,
          delegate: _YearHeaderDelegate(
            year: group.year,
            count: group.items.length,
          ),
        ),
      );
      slivers.add(
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (BuildContext context, int index) => _buildCard(
              context,
              group.items[index],
              opened: false,
            ),
            childCount: group.items.length,
          ),
        ),
      );
    }
    return slivers;
  }

  /// 已结束区没有结果时，把「只搜了已加载的那部分」讲明白，并给继续加载的入口
  Widget _buildEndedEmpty(BuildContext context) {
    final bool hasKeyword = _keyword.trim().isNotEmpty;
    final int? year = _endedYearFilter;
    final String message;
    if (hasKeyword && year != null) {
      message = year == 0
          ? '日期不明的那批里没有匹配的已结束企划'
          : '$year 年没有匹配的已结束企划';
    } else if (hasKeyword) {
      message = '没有匹配的已结束企划';
    } else if (year != null) {
      message = year == 0
          ? '已加载的企划里没有日期不明的那批'
          : '已加载的企划里没有 $year 年结束的';
    } else {
      message = '还没有取到已结束企划';
    }
    final List<Widget> actions = <Widget>[
      if (hasKeyword) _emptyButton('清空搜索', _clearSearch),
      if (year != null)
        _emptyButton('看全部年份', () {
          setState(() {
            _endedYearFilter = null;
          });
        }),
      if (_endedHasMore)
        _emptyButton(
          _endedLoading ? '正在加载…' : '继续加载更早的企划',
          _endedLoading ? null : _loadMoreEnded,
        ),
    ];
    return _buildEmpty(
      context,
      message,
      hint: _endedHasMore && (hasKeyword || year != null)
          ? '搜索与年份筛选只在已加载的 ${_endedLoadedCount()} 项里生效'
          : null,
      actions: actions.isEmpty ? null : actions,
    );
  }

  Widget _buildMoreEnded(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String? error = _endedError;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (error != null) ...<Widget>[
            Text(
              error,
              style: context.labelSmall?.copyWith(color: colorScheme.error),
            ),
            const SizedBox(height: 6),
          ],
          if (_endedHasMore)
            OutlinedButton.icon(
              onPressed: _endedLoading ? null : _loadMoreEnded,
              icon: _endedLoading
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.expand_more, size: 18),
              label: Text(
                _endedLoading
                    ? '正在取已结束企划…'
                    : _endedTotal > 0
                        ? '加载更多已结束企划（共 $_endedTotal 项）'
                        : '加载更多已结束企划',
              ),
            )
          else
            Text(
              _endedTotal > 0 ? '已结束企划共 $_endedTotal 项，已取完' : '已结束企划已取完',
              textAlign: TextAlign.center,
              style: context.labelSmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEmpty(
    BuildContext context,
    String message, {
    String? hint,
    List<Widget>? actions,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            message,
            style: context.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          if (hint != null) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              hint,
              style: context.labelSmall?.copyWith(
                color: colorScheme.onSurfaceVariant.withValues(alpha: 0.75),
              ),
            ),
          ],
          if (actions != null)
            Wrap(
              spacing: 4,
              children: actions,
            ),
        ],
      ),
    );
  }

  Widget _emptyButton(String label, VoidCallback? onPressed) {
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Text(label),
    );
  }

  Widget _buildError(BuildContext context, String message) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.groups_outlined,
              size: 40,
              color: context.iconTintOr(colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            Text(
              message,
              textAlign: TextAlign.center,
              style: context.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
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

/// 已结束企划的一年：段头加该年的企划
class _YearGroup {
  const _YearGroup(this.year, this.items);

  /// 0 表示站点没给日期
  final int year;

  final List<KakuyomuUserEventSummary> items;
}

/// 已结束企划的年份段头
///
/// 已结束能翻到上千条，段头跟着滚走之后就看不出翻到哪一年了；改成钉在顶部，
/// 背景用页面底色盖住下面滚上来的卡片。
class _YearHeaderDelegate extends SliverPersistentHeaderDelegate {
  const _YearHeaderDelegate({required this.year, required this.count});

  final int year;
  final int count;

  static const double _extent = 38;

  @override
  double get minExtent => _extent;

  @override
  double get maxExtent => _extent;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Container(
      height: _extent,
      color: Theme.of(context).scaffoldBackgroundColor,
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 7),
      alignment: Alignment.bottomLeft,
      child: Row(
        children: <Widget>[
          Container(
            width: 3,
            height: 12,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(2),
              color: colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            year == 0 ? '日期不明' : '$year 年',
            style: context.labelMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '$count 项',
            style: context.labelSmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  @override
  bool shouldRebuild(_YearHeaderDelegate oldDelegate) =>
      oldDelegate.year != year || oldDelegate.count != count;
}
