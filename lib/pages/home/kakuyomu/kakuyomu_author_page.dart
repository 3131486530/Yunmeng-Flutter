import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/models/kakuyomu_models.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_api.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_publication_detail_page.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_status_badge.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_text.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_work_page.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 作者其它作品
///
/// 对应站点的 /users/{screenName}/works。轻小说作品页与书籍化详情页都能进到这里，
/// 进来时带上正在看的那部作品，清单里就不再重复列它，标题也才配得上「其它作品」。
/// 站点这一页是文字列表：没有封面，靠标题、宣传语、連載状態与话数字数撑起信息量。
class KakuyomuAuthorPage extends StatefulWidget {
  const KakuyomuAuthorPage({
    super.key,
    required this.screenName,
    this.authorName = '',
    this.currentWorkId = '',
  });

  /// 作者主页地址里的账号名
  final String screenName;

  /// 上一页已经拿到的作者名，列表返回前先顶着版面
  final String authorName;

  /// 从哪部作品点进来的，清单里过滤掉这一部
  final String currentWorkId;

  @override
  State<KakuyomuAuthorPage> createState() => _KakuyomuAuthorPageState();
}

class _KakuyomuAuthorPageState extends State<KakuyomuAuthorPage> {
  /// 进程内缓存：同一作者来回进出不重复等接口
  static final Map<String, KakuyomuAuthorWorks> _cache =
      <String, KakuyomuAuthorWorks>{};

  KakuyomuAuthorWorks? _works;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  Timer? _translationThrottle;

  @override
  void initState() {
    super.initState();
    kakuyomuTranslationRevision.addListener(_handleTranslationUpdated);
    final KakuyomuAuthorWorks? cached = _cache[widget.screenName];
    if (cached != null) {
      _works = cached;
      _loading = false;
    }
    _load(silent: cached != null);
  }

  @override
  void dispose() {
    _translationThrottle?.cancel();
    kakuyomuTranslationRevision.removeListener(_handleTranslationUpdated);
    super.dispose();
  }

  void _handleTranslationUpdated() {
    _translationThrottle?.cancel();
    _translationThrottle = Timer(const Duration(milliseconds: 400), () {
      if (mounted) setState(() {});
    });
  }

  /// [silent] 为真时保留当前内容、不切加载态，用于下拉刷新和缓存命中后的静默更新
  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final KakuyomuAuthorWorks works =
          await KakuyomuApi.instance.fetchAuthorWorks(screenName: widget.screenName);
      if (!mounted) return;
      _cache[widget.screenName] = works;
      setState(() {
        _works = works;
        _loading = false;
        _error = null;
      });
    } on KakuyomuException catch (error) {
      if (!mounted) return;
      // 手上已有内容就不把整页打回错误态
      if (_works != null) {
        setState(() => _loading = false);
        return;
      }
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  Future<void> _refresh() => _load(silent: true);

  /// 作品超过一页时接着取下一页，取到的追加到现有清单后面
  Future<void> _loadMore() async {
    final KakuyomuAuthorWorks? current = _works;
    if (current == null || _loadingMore || !current.hasNextPage) return;
    setState(() => _loadingMore = true);
    try {
      final KakuyomuAuthorWorks next = await KakuyomuApi.instance.fetchAuthorWorks(
        screenName: widget.screenName,
        page: current.page + 1,
      );
      if (!mounted) return;
      final KakuyomuAuthorWorks merged = current.merge(next);
      _cache[widget.screenName] = merged;
      setState(() {
        _works = merged;
        _loadingMore = false;
      });
    } on KakuyomuException {
      // 加载更多失败只停在当前页，重试按钮还在原地
      if (!mounted) return;
      setState(() => _loadingMore = false);
    }
  }

  /// 站点给的清单里剔掉正在看的那一部
  List<KakuyomuAuthorWork> get _visibleWorks {
    final List<KakuyomuAuthorWork> all =
        _works?.works ?? const <KakuyomuAuthorWork>[];
    final String skip = widget.currentWorkId.trim();
    if (skip.isEmpty) return all;
    return all.where((KakuyomuAuthorWork work) => work.id != skip).toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _appBarTitle(),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: _buildBody(context),
    );
  }

  String _appBarTitle() {
    final String fromSite = (_works?.activityName ?? '').trim();
    if (fromSite.isNotEmpty) return fromSite;
    final String passed = widget.authorName.trim();
    return passed.isNotEmpty ? passed : '作者其它作品';
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text('正在取这位作者的作品…'),
        ),
      );
    }
    final String? error = _error;
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(error, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton.tonal(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    final List<KakuyomuAuthorWork> visible = _visibleWorks;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 24),
        // 头部说明一行，中间作品，尾部「加载更多」一行
        itemCount: 1 + visible.length + 1,
        itemBuilder: (BuildContext context, int index) {
          if (index == 0) return _buildHeader(context);
          if (index > visible.length) return _buildFooter(context);
          return _buildWorkTile(context, visible[index - 1], index - 1);
        },
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final KakuyomuAuthorWorks? works = _works;
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '作者其它作品',
            style: context.titleMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            _summaryText(works?.totalWorks ?? 0, works?.works.length ?? 0),
            style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  String _summaryText(int totalWorks, int loadedWorks) {
    final List<String> parts = <String>[];
    if (totalWorks > 0) parts.add('站点共$totalWorks部');
    if (loadedWorks > 0) parts.add('已载入$loadedWorks部');
    if (widget.currentWorkId.trim().isNotEmpty) parts.add('已隐去正在看的这一部');
    return parts.isEmpty ? '站点没给出作品数量' : parts.join(' · ');
  }

  Widget _buildFooter(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final KakuyomuAuthorWorks? works = _works;
    if (works == null) return const SizedBox.shrink();
    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (works.hasNextPage) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: Center(
          child: OutlinedButton(
            onPressed: _loadMore,
            child: const Text('加载更多作品'),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Center(
        child: Text(
          '没有更多作品了',
          style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
        ),
      ),
    );
  }

  Widget _buildWorkTile(
    BuildContext context,
    KakuyomuAuthorWork work,
    int index,
  ) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String updatedAt = _formatDate(work.updatedAt);
    final List<String> metas = <String>[
      if (work.episodeCount > 0) '共${work.episodeCount}话',
      if (work.characterCount > 0) '${work.characterCount}字',
      if (updatedAt.isNotEmpty) '更新 $updatedAt',
    ];
    return InkWell(
      onTap: () => _openWork(work),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: Text(
                    // 一屏放不下几十部作品，只让首屏这些标题优先入队，
                    // 剩下的等滑到附近或复用已有译文，翻译额度先给看得见的
                    kakuTranslate(work.title, priority: index < 12),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: context.iconTintOr(colorScheme.onSurfaceVariant),
                ),
              ],
            ),
            if (work.catchphrase.isNotEmpty) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                // 宣传语只用已缓存译文，不单独排队，避免把首屏标题挤到后面
                kakuCachedTranslation(work.catchphrase),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
              ),
            ],
            if (work.serialStatusLabel.isNotEmpty ||
                work.genreLabel.isNotEmpty ||
                metas.isNotEmpty ||
                work.hasPublication) ...<Widget>[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  if (work.serialStatusLabel.isNotEmpty)
                    KakuyomuStatusBadge(label: work.serialStatusLabel, compact: true),
                  if (work.genreLabel.isNotEmpty)
                    Text(
                      work.genreLabel,
                      style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                  if (metas.isNotEmpty)
                    Text(
                      metas.join(' · '),
                      style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                  if (work.hasPublication) _buildPublicationBadge(context, work),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 书籍化徽标：这部作品站点上也出过书，点徽标直接进书籍化详情
  Widget _buildPublicationBadge(BuildContext context, KakuyomuAuthorWork work) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => _openPublication(work),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: colorScheme.primary.withValues(alpha: 0.5)),
        ),
        child: Text(
          '书籍化 ›',
          style: context.bodySmall?.copyWith(
            color: colorScheme.primary,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  String _formatDate(DateTime? value) {
    if (value == null) return '';
    final DateTime local = value.toLocal();
    final String month = local.month.toString().padLeft(2, '0');
    final String day = local.day.toString().padLeft(2, '0');
    return '${local.year}/$month/$day';
  }

  void _openWork(KakuyomuAuthorWork work) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => KakuyomuWorkPage(
          workId: work.id,
          initialTitle: work.title,
          initialTranslatedTitle: kakuCachedTranslation(work.title),
        ),
      ),
    );
  }

  void _openPublication(KakuyomuAuthorWork work) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => KakuyomuPublicationDetailPage(
          slug: work.publicationSlug,
          initialTitle: work.title,
        ),
      ),
    );
  }
}