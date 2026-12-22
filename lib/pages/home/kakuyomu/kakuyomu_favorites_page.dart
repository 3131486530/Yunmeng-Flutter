import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_favorites.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_progress.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_work_page.dart';

/// 轻小说收藏夹
///
/// 只列本机收藏过的作品快照，不联网：喜欢的小说不用每次重新搜一遍。
/// 点条目进作品页，收藏时的标题、作者、更新时间都直接带过去，
/// 进页面第一眼就是中文标题。
///
/// 收藏多了以后补了三件事：顶部搜索（原文/译文标题与作者都能搜）、
/// 排序切换（最近收藏 / 最近更新 / 按标题，偏好存在本地）、
/// 左滑取消收藏并可撤销。
class KakuyomuFavoritesPage extends StatefulWidget {
  const KakuyomuFavoritesPage({super.key});

  @override
  State<KakuyomuFavoritesPage> createState() => _KakuyomuFavoritesPageState();
}

class _KakuyomuFavoritesPageState extends State<KakuyomuFavoritesPage> {
  final TextEditingController _searchController = TextEditingController();

  /// 每部收藏作品读到哪一话：收藏夹只管书单，进度仍以阅读页写入的数据为准
  final Map<String, KakuyomuProgress> _progress = <String, KakuyomuProgress>{};

  String _query = '';
  /// 只看站点上更新过、本地还没读的作品
  bool _onlyUpdated = false;

  @override
  void initState() {
    super.initState();
    // 从别处直接打开这一页时也要能把本地收藏读出来，读完由监听刷新
    final KakuyomuFavorites favorites = KakuyomuFavorites.instance;
    favorites.addListener(_handleFavoritesChanged);
    // 「最近阅读」排序用页面已经读到的进度表，服务层不碰进度存储
    favorites.setReadAtResolver(_readAtOf);
    favorites.ensureLoaded().then((_) {
      if (mounted) _loadProgress();
    });
  }

  @override
  void dispose() {
    KakuyomuFavorites.instance.removeListener(_handleFavoritesChanged);
    // 页面走了就把闭包摘掉，别让单例拿着已卸载的 State
    KakuyomuFavorites.instance.setReadAtResolver(null);
    _searchController.dispose();
    super.dispose();
  }

  /// 某部收藏上次读到的时间，没读过返回 null
  DateTime? _readAtOf(String workId) => _progress[workId]?.readAt;

  void _handleFavoritesChanged() {
    if (!mounted) return;
    // 收藏清空后筛选开关要跟着关掉，否则下次再收藏会被「只看有更新」挡住
    if (_onlyUpdated && KakuyomuFavorites.instance.count == 0) {
      _onlyUpdated = false;
    }
    setState(() {});
    // 收藏增删后进度表要跟着补一遍：撤销收藏回来的书也该显示读到哪
    _loadProgress();
  }

  /// 进度表正在读盘，以及读盘期间又被要求刷新
  ///
  /// 收藏增删会连着触发几次监听，不合并就会为同一份列表反复读盘。
  bool _progressLoading = false;
  bool _progressQueued = false;

  Future<void> _loadProgress() async {
    if (_progressLoading) {
      _progressQueued = true;
      return;
    }
    _progressLoading = true;
    do {
      _progressQueued = false;
      final List<KakuyomuFavorite> items = KakuyomuFavorites.instance.items;
      final Map<String, KakuyomuProgress> loaded = <String, KakuyomuProgress>{};
      for (final KakuyomuFavorite favorite in items) {
        final KakuyomuProgress? progress =
            await KakuyomuProgressStore.instance.read(favorite.workId);
        if (progress != null) loaded[favorite.workId] = progress;
      }
      if (!mounted) break;
      setState(() {
        _progress
          ..clear()
          ..addAll(loaded);
      });
    } while (_progressQueued && mounted);
    _progressLoading = false;
  }

  @override
  Widget build(BuildContext context) {
    final KakuyomuFavorites favorites = KakuyomuFavorites.instance;
    return Scaffold(
      appBar: AppBar(
        title: const Text('我的收藏'),
        actions: <Widget>[
          ListenableBuilder(
            listenable: favorites,
            builder: (BuildContext context, Widget? child) {
              if (favorites.count == 0) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(right: 4),
                child: Center(
                  child: Text(
                    '${favorites.count} 部',
                    style: context.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              );
            },
          ),
          ListenableBuilder(
            listenable: favorites,
            builder: (BuildContext context, Widget? child) {
              if (favorites.count == 0) return const SizedBox.shrink();
              return PopupMenuButton<String>(
                tooltip: '排序与整理',
                icon: const Icon(Icons.tune_rounded),
                onSelected: _handleMenu,
                itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
                  for (final KakuyomuFavoritesSort sort
                      in KakuyomuFavoritesSort.values)
                    CheckedPopupMenuItem<String>(
                      value: 'sort:${sort.name}',
                      checked: favorites.sortMode == sort,
                      child: Text(sort.label),
                    ),
                  const PopupMenuDivider(),
                  CheckedPopupMenuItem<String>(
                    value: 'filter:updated',
                    checked: _onlyUpdated,
                    child: const Text('只看有更新'),
                  ),
                  const PopupMenuItem<String>(
                    value: 'clear',
                    child: Text('清空收藏'),
                  ),
                ],
              );
            },
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: ListenableBuilder(
        listenable: favorites,
        builder: (BuildContext context, Widget? child) {
          if (!favorites.isLoaded) {
            return const Center(child: CircularProgressIndicator());
          }
          final List<KakuyomuFavorite> items = favorites.items;
          if (items.isEmpty) return _buildEmpty(context);
          final List<KakuyomuFavorite> visible = <KakuyomuFavorite>[
            for (final KakuyomuFavorite item in items)
              if (_matches(item)) item,
          ];
          return Column(
            children: <Widget>[
              _buildSearchField(context),
              _buildSummary(context),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: _loadProgress,
                  child: visible.isEmpty
                      ? (_onlyUpdated
                          ? _buildFilteredEmpty(context)
                          : _buildNoResult(context))
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                          physics: const AlwaysScrollableScrollPhysics(),
                          itemCount: visible.length,
                          separatorBuilder: (BuildContext context, int index) =>
                              const SizedBox(height: 8),
                          itemBuilder: (BuildContext context, int index) =>
                              _buildItem(context, visible[index]),
                        ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// 搜索框：收藏条数少的时候没必要占地方
  Widget _buildSearchField(BuildContext context) {
    if (KakuyomuFavorites.instance.count < 4) return const SizedBox.shrink();
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: TextField(
        controller: _searchController,
        textInputAction: TextInputAction.search,
        style: context.bodyMedium,
        decoration: InputDecoration(
          isDense: true,
          hintText: '搜索标题或作者',
          prefixIcon: const Icon(Icons.search_rounded, size: 20),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  tooltip: '清除',
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: () {
                    _searchController.clear();
                    setState(() => _query = '');
                  },
                ),
          filled: true,
          fillColor: colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide.none,
          ),
        ),
        onChanged: (String value) => setState(() => _query = value.trim()),
      ),
    );
  }

  /// 搜索框只在收藏够多时出现，条数掉下去以后按旧的搜索词过滤会让列表莫名变空
  String get _effectiveQuery =>
      KakuyomuFavorites.instance.count >= 4 ? _query : '';

  /// 原文标题、译文标题、作者名与作品 ID 都能命中
  bool _matches(KakuyomuFavorite favorite) {
    if (_effectiveQuery.isNotEmpty) {
      final String query = _effectiveQuery.toLowerCase();
      final bool hit = favorite.title.toLowerCase().contains(query) ||
          favorite.translatedTitle.toLowerCase().contains(query) ||
          favorite.authorName.toLowerCase().contains(query) ||
          favorite.workId.contains(query);
      if (!hit) return false;
    }
    if (_onlyUpdated && !_hasUpdate(favorite)) return false;
    return true;
  }

  /// 站点上更新过、本地还没读到的作品
  ///
  /// 更新时间晚于最近一次阅读时间就算有更新；收藏后一次都没读过时，
  /// 把收藏时间当作上次阅读时间，避免刚收藏的书一上来就标成有更新。
  bool _hasUpdate(KakuyomuFavorite favorite) {
    final DateTime? updated = favorite.updatedAt;
    if (updated == null) return false;
    final KakuyomuProgress? progress = _progress[favorite.workId];
    final DateTime baseline = progress?.readAt ?? favorite.savedAt;
    return updated.isAfter(baseline);
  }

  /// 只看有更新却没结果：给一条回到全部收藏的路
  Widget _buildFilteredEmpty(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 48, 24, 0),
          child: Column(
            children: <Widget>[
              Icon(
                Icons.check_circle_outline_rounded,
                size: 40,
                color: colorScheme.outline,
              ),
              const SizedBox(height: 10),
              Text(
                '收藏的作品都读过了',
                style: context.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '站点上有新章节时会在这里出现',
                textAlign: TextAlign.center,
                style: context.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: () => setState(() => _onlyUpdated = false),
                child: const Text('看全部收藏'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 顶部统计：共几部收藏、其中几部在站点上更新过
  Widget _buildSummary(BuildContext context) {
    final List<KakuyomuFavorite> items = KakuyomuFavorites.instance.items;
    if (items.isEmpty) return const SizedBox.shrink();
    final int updates = items.where(_hasUpdate).length;
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
      child: Row(
        children: <Widget>[
          Text(
            '共 ${items.length} 部',
            style: context.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          if (updates > 0) ...<Widget>[
            const SizedBox(width: 8),
            GestureDetector(
              onTap: () => setState(() => _onlyUpdated = !_onlyUpdated),
              child: Text(
                '$updates 部有更新',
                style: context.bodySmall?.copyWith(
                  color: colorScheme.error,
                  fontWeight: FontWeight.w600,
                  decoration: TextDecoration.underline,
                  decorationColor: colorScheme.error,
                ),
              ),
            ),
          ],
          if (_onlyUpdated) ...<Widget>[
            const SizedBox(width: 8),
            Text(
              '· 只看有更新',
              style: context.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEmpty(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.star_border_rounded,
              size: 44,
              color: colorScheme.outline,
            ),
            const SizedBox(height: 12),
            Text(
              '还没有收藏的作品',
              style: context.titleSmall?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Text(
              '在作品页点右上角的星标即可收藏，之后在这里就能直接打开',
              textAlign: TextAlign.center,
              style: context.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNoResult(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.search_off_rounded,
              size: 40,
              color: colorScheme.outline,
            ),
            const SizedBox(height: 10),
            Text(
              '没有匹配「$_effectiveQuery」的作品',
              textAlign: TextAlign.center,
              style: context.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildItem(BuildContext context, KakuyomuFavorite favorite) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final KakuyomuProgress? progress = _progress[favorite.workId];
    final bool hasUpdate = _hasUpdate(favorite);
    final String subtitle = <String>[
      if (favorite.authorName.trim().isNotEmpty) favorite.authorName.trim(),
      if (favorite.updatedAt != null) '更新于 ${_formatDate(favorite.updatedAt!)}',
      if (hasUpdate) '有更新',
      '收藏于 ${_formatDate(favorite.savedAt)}',
    ].join(' · ');
    return Dismissible(
      key: ValueKey<String>('kakuyomu-favorite-${favorite.workId}'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 18),
        decoration: BoxDecoration(
          color: colorScheme.errorContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(
          Icons.delete_outline_rounded,
          color: colorScheme.onErrorContainer,
        ),
      ),
      onDismissed: (DismissDirection direction) => _remove(favorite),
      child: Material(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openWork(context, favorite),
          // 左滑是单向操作，长按给一条不依赖手势方向的入口
          onLongPress: () => _showEntryActions(context, favorite),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        favorite.displayTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: context.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (progress != null) ...<Widget>[
                        const SizedBox(height: 4),
                        Row(
                          children: <Widget>[
                            Icon(
                              Icons.bookmark_added_outlined,
                              size: 13,
                              color: colorScheme.primary,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '读到第 ${progress.index + 1} 话 · ${_formatReadAt(progress.readAt)}',
                              style: context.bodySmall?.copyWith(
                                color: colorScheme.primary,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                if (hasUpdate)
                  Container(
                    width: 8,
                    height: 8,
                    margin: const EdgeInsets.only(right: 4),
                    decoration: BoxDecoration(
                      color: colorScheme.error,
                      shape: BoxShape.circle,
                    ),
                  ),
                IconButton(
                  tooltip: '取消收藏',
                  icon: Icon(Icons.star_rounded, color: colorScheme.primary),
                  onPressed: () => _remove(favorite),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 长按条目：给一个不依赖左滑方向的入口，误滑之后不用重新搜一遍再加回来
  Future<void> _showEntryActions(
    BuildContext context,
    KakuyomuFavorite favorite,
  ) async {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String? action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ListTile(
                leading: const Icon(Icons.menu_book_outlined),
                title: const Text('打开作品页'),
                subtitle: Text(
                  favorite.displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => Navigator.of(sheetContext).pop('open'),
              ),
              ListTile(
                leading: Icon(Icons.star_rounded, color: colorScheme.primary),
                title: const Text('取消收藏'),
                onTap: () => Navigator.of(sheetContext).pop('remove'),
              ),
            ],
          ),
        );
      },
    );
    if (!mounted || action == null) return;
    if (action == 'open') {
      _openWork(context, favorite);
      return;
    }
    if (action == 'remove') {
      await _remove(favorite);
    }
  }

  void _openWork(BuildContext context, KakuyomuFavorite favorite) {
    Navigator.of(context)
        .push<void>(
          MaterialPageRoute<void>(
            builder: (BuildContext context) => KakuyomuWorkPage(
              workId: favorite.workId,
              initialTitle: favorite.title,
              initialTranslatedTitle: favorite.displayTitle,
            ),
          ),
        )
        // 从作品页回来时进度可能刚更新过，重新读一遍再显示
        .then((_) {
      if (mounted) _loadProgress();
    });
  }

  /// 取消收藏并给一次撤销：滑错了不用重新搜一遍再加回来
  Future<void> _remove(KakuyomuFavorite favorite) async {
    final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(context);
    await KakuyomuFavorites.instance.remove(favorite.workId);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('已取消收藏《${favorite.displayTitle}》'),
          duration: const Duration(seconds: 4),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () => KakuyomuFavorites.instance.restore(favorite),
          ),
        ),
      );
  }

  Future<void> _handleMenu(String value) async {
    if (value == 'filter:updated') {
      setState(() => _onlyUpdated = !_onlyUpdated);
      return;
    }
    if (value == 'clear') {
      await _confirmClear();
      return;
    }
    if (!value.startsWith('sort:')) return;
    final KakuyomuFavorites favorites = KakuyomuFavorites.instance;
    await favorites.setSortMode(kakuyomuFavoritesSortFromName(value.substring(5)));
    // 「最近阅读」在没有阅读记录时退回收藏时间，说一句免得以为没生效
    if (!mounted) return;
    if (favorites.sortMode == KakuyomuFavoritesSort.readDesc &&
        _progress.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text('还没有阅读记录，先按收藏时间排列'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  /// 清空是不可撤销的批量操作，先问一次再动
  Future<void> _confirmClear() async {
    final int count = KakuyomuFavorites.instance.count;
    if (count == 0) return;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('清空收藏'),
        content: Text('将取消全部 $count 部作品的收藏，清空后需要重新在作品页收藏。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final int removed = await KakuyomuFavorites.instance.clear();
    if (!mounted) return;
    final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('已清空 $removed 部收藏')));
  }

  /// 阅读时间用相对说法：追更时更关心「刚读完」还是「很久没碰」
  String _formatReadAt(DateTime time) {
    final DateTime local = time.toLocal();
    final DateTime now = DateTime.now();
    final DateTime today = DateTime(now.year, now.month, now.day);
    final DateTime readDay = DateTime(local.year, local.month, local.day);
    final int days = today.difference(readDay).inDays;
    if (days <= 0) return '今天';
    if (days == 1) return '昨天';
    if (days < 7) return '$days 天前';
    return _formatDate(local);
  }

  String _formatDate(DateTime time) {
    final DateTime local = time.toLocal();
    final String month = local.month.toString().padLeft(2, '0');
    final String day = local.day.toString().padLeft(2, '0');
    return '${local.year}-$month-$day';
  }
}