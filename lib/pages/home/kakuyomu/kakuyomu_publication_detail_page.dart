import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/models/kakuyomu_models.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_api.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_author_page.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_cover_image.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_text.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_work_page.dart';

/// 书籍化作品详情
///
/// 对应站点的 /publication/entry/{slug}。上半部分是封面与书目信息，下半部分是简介，
/// 站点给出原作连载时额外给一个直接进阅读模式的入口。
class KakuyomuPublicationDetailPage extends StatefulWidget {
  const KakuyomuPublicationDetailPage({
    super.key,
    required this.slug,
    this.initialTitle = '',
    this.initialCoverUrl = '',
    this.initialKind,
  });

  /// 详情页路径里的编号
  final String slug;

  /// 列表页已经拿到的标题，详情返回前先顶住版面
  final String initialTitle;

  /// 列表页已经拿到的封面，进页面第一眼就有图
  final String initialCoverUrl;

  final KakuyomuPublicationKind? initialKind;

  @override
  State<KakuyomuPublicationDetailPage> createState() =>
      _KakuyomuPublicationDetailPageState();
}

class _KakuyomuPublicationDetailPageState
    extends State<KakuyomuPublicationDetailPage> {
  /// 进程内详情缓存：相关书籍之间来回进出同一本时不重复等接口
  static final Map<String, KakuyomuPublicationDetail> _cache =
      <String, KakuyomuPublicationDetail>{};

  KakuyomuPublicationDetail? _detail;
  bool _loading = true;
  String? _error;
  Timer? _translationThrottle;

  /// 简介超长时默认折起来，避免书目信息之后要滑很久才看到原作卡片
  bool _introExpanded = false;

  @override
  void initState() {
    super.initState();
    kakuyomuTranslationRevision.addListener(_handleTranslationUpdated);
    final KakuyomuPublicationDetail? cached = _cache[widget.slug];
    if (cached != null) {
      _detail = cached;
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
      final KakuyomuPublicationDetail detail =
          await KakuyomuApi.instance.fetchPublicationDetail(widget.slug);
      if (!mounted) return;
      _cache[widget.slug] = detail;
      setState(() {
        _detail = detail;
        _loading = false;
        _error = null;
      });
    } on KakuyomuException catch (error) {
      if (!mounted) return;
      // 手上已有内容就不把整页打回错误态，只保留旧数据
      if (_detail != null) {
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

  void _openSourceWork(KakuyomuPublicationDetail detail) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => KakuyomuWorkPage(
          workId: detail.sourceWorkId,
          initialTitle: detail.sourceWorkTitle,
          initialTranslatedTitle: kakuCachedTranslation(detail.sourceWorkTitle),
        ),
      ),
    );
  }

  /// 站点给的是 #rrggbb，认不出就退回主题色
  Color? _parseHexColor(String value) {
    final String hex = value.trim().replaceFirst('#', '');
    if (hex.length != 6) return null;
    final int? rgb = int.tryParse(hex, radix: 16);
    if (rgb == null) return null;
    return Color(0xFF000000 | rgb);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // 顶上直接挂书名，滚下去也知道自己在看哪本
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
    final String raw = _detail?.title ?? widget.initialTitle;
    if (raw.trim().isEmpty) return '书籍化作品';
    return kakuTranslate(raw, priority: true);
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return _buildLoadingBody(context);
    }
    final KakuyomuPublicationDetail? detail = _detail;
    if (detail == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(_error ?? '没有取到这本书的信息', textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    // 简介按译文长度判断是否折起来：站点简介常常几百字，全展开会把原作卡片顶下去
    final String introduction = detail.introduction.isEmpty
        ? ''
        : kakuTranslate(detail.introduction, priority: true);
    final bool introCollapsible = introduction.length > 240;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        // 内容不满一屏时也要能下拉刷新
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: <Widget>[
        _buildHeader(context, detail),
        if (detail.authors.isNotEmpty) ...<Widget>[
          const SizedBox(height: 14),
          for (final KakuyomuPublicationAuthor author in detail.authors)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: <Widget>[
                  if (author.role.isNotEmpty) ...<Widget>[
                    _buildRoleBadge(context, author.role),
                    const SizedBox(width: 8),
                  ],
                  Expanded(child: _buildAuthorName(context, author)),
                ],
              ),
            ),
        ],
        if (detail.hasProductInfo) ...<Widget>[
          const SizedBox(height: 14),
          _buildProductInfoCard(context, detail),
        ],
        const SizedBox(height: 12),
        Divider(color: colorScheme.outline.withValues(alpha: 0.3)),
        const SizedBox(height: 8),
        Text(
          '简介',
          style: context.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        if (introduction.isEmpty)
          Text(
            '站点没有提供简介',
            style:
                context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
          )
        else ...<Widget>[
          SelectableText(
            introduction,
            maxLines: introCollapsible && !_introExpanded ? 9 : null,
            style: context.bodyMedium?.copyWith(height: 1.7),
          ),
          if (introCollapsible)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () =>
                    setState(() => _introExpanded = !_introExpanded),
                child: Text(_introExpanded ? '收起' : '展开全文'),
              ),
            ),
        ],
        if (detail.hasSourceWork) ...<Widget>[
          const SizedBox(height: 20),
          _buildSourceWorkCard(context, detail),
        ],
        if (detail.hasRelated) ...<Widget>[
          const SizedBox(height: 20),
          _buildRelatedSection(context, detail),
        ],
        ],
      ),
    );
  }

  /// 详情还没回来时，先按列表页给的信息把封面和书名摆好，
  /// 只让书目信息那一栏显示在取，避免整屏空白转圈
  /// 作者名：站点给了作者主页就点得进去，看这位作者的其它作品
  Widget _buildAuthorName(BuildContext context, KakuyomuPublicationAuthor author) {
    // 详情页只这一两位作者，按普通优先级排进队列就够：
    // 列表页几十部作品各带作者，那边继续只查缓存不入队，
    // 额度还是先给标题。译完由 revision 通知重建。
    final TextStyle? style = context.bodyMedium;
    final String screenName = author.screenName.trim();
    if (screenName.isEmpty) {
      return Text(kakuTranslate(author.name), style: style);
    }
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => _openAuthorPage(screenName, author.name),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Flexible(
              child: Text(
                kakuTranslate(author.name),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style?.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 2),
            Icon(
              Icons.chevron_right_rounded,
              size: 16,
              color: colorScheme.primary,
            ),
          ],
        ),
      ),
    );
  }

  /// 作者作品页：站点作者主页里列着这位作者的全部作品
  void _openAuthorPage(String screenName, String authorName) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => KakuyomuAuthorPage(
          screenName: screenName,
          authorName: authorName,
        ),
      ),
    );
  }

  Widget _buildLoadingBody(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final KakuyomuPublicationKind? kind = widget.initialKind;
    final String title = widget.initialTitle.isEmpty
        ? '正在取书目信息'
        : kakuTranslate(widget.initialTitle, priority: true);
    return ListView(
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: <Widget>[
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            color: colorScheme.surfaceContainerHighest,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SizedBox(
                width: 108,
                child: AspectRatio(
                  aspectRatio: 0.703,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: _buildCover(widget.initialCoverUrl),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    if (kind != null) ...<Widget>[
                      _buildKindBadge(context, kind),
                      const SizedBox(height: 8),
                    ],
                    Text(
                      title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: context.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: <Widget>[
                        const SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '正在取书目信息',
                          style: context.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildHeader(
    BuildContext context,
    KakuyomuPublicationDetail detail,
  ) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final Color? accent = _parseHexColor(detail.coverBackgroundColor);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        // 站点给封面配了主色，用它做一层淡淡的背景，比纯灰底更贴原作
        gradient: accent == null
            ? null
            : LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: <Color>[
                  accent.withValues(alpha: 0.22),
                  accent.withValues(alpha: 0.02),
                ],
              ),
        color: accent == null ? colorScheme.surfaceContainerHighest : null,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 116,
            child: AspectRatio(
              aspectRatio: 0.703,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: _buildCover(detail.coverUrl),
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                _buildKindBadge(context, detail.kind),
                const SizedBox(height: 8),
                Text(
                  kakuTranslate(detail.title, priority: true),
                  style: context.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                  ),
                ),
                if (detail.catchphrase.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 8),
                  Text(
                    kakuTranslate(detail.catchphrase, priority: true),
                    style: context.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      height: 1.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 相关书籍横排，封面沿用详情页的 703x1000 比例
  Widget _buildRelatedSection(
    BuildContext context,
    KakuyomuPublicationDetail detail,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: <Widget>[
            Text(
              '相关书籍',
              style: context.titleMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 8),
            // 横排会挡住部分条目，先把总数摆出来，免得以为只有眼前这几本
            Text(
              '共 ${detail.relatedPublications.length} 本',
              style: context.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        SizedBox(
          // 封面 + 两行书名 + 一行发售状态，比只放书名时高一些
          height: 214,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: detail.relatedPublications.length,
            separatorBuilder: (BuildContext context, int index) =>
                const SizedBox(width: 10),
            itemBuilder: (BuildContext context, int index) =>
                _buildRelatedTile(
              context,
              detail.relatedPublications[index],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildRelatedTile(
    BuildContext context,
    KakuyomuPublicationSummary publication,
  ) {
    return SizedBox(
      width: 96,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _openPublication(publication),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            AspectRatio(
              aspectRatio: 0.703,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: _buildCover(publication.coverUrl),
                  ),
                  // 相关书籍里小说和漫画混排，封面上标出介质省得点进去才知道
                  Positioned(
                    left: 4,
                    top: 4,
                    child: _buildKindBadge(context, publication.kind),
                  ),
                  // 相关书籍里也混着还没发售的，右上角标出来，
                  // 省得点进去才发现这本还买不到
                  if (publication.isUpcoming)
                    Positioned(
                      right: 4,
                      top: 4,
                      child: _buildUpcomingBadge(context),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              // 相关书籍一次十几条，跟着当前这本书一起插队会把额度挤掉
              kakuTranslate(publication.title),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.bodySmall?.copyWith(height: 1.3),
            ),
            // 相关书籍里同系列前后卷的发售日差着几个月，横排里只有书名
            // 分不出哪本是新出的、哪本还没上架，补一行发售状态
            if (publication.releaseStateLabel.isNotEmpty) ...<Widget>[
              const SizedBox(height: 2),
              Text(
                publication.releaseStateLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.labelSmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _openPublication(KakuyomuPublicationSummary publication) {
    Navigator.of(context).push(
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

  /// 封面：与列表页同一套取图方式，走统一的字节缓存，带超时和重试
  ///
  /// 站点给的是 cover_1000，详情页这张显示得也不算宽，换成 500 宽规格就够，
  /// 体积只剩三分之一。
  Widget _buildCover(String coverUrl) {
    return KakuyomuCoverImage(
      url: kakuyomuCoverThumbUrl(coverUrl),
      decodeWidth: 360,
    );
  }

  /// 相关书籍右上角的「预约」，和列表页封面角标同一套说法
  Widget _buildUpcomingBadge(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: colorScheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        '预约',
        style: context.labelSmall?.copyWith(
          color: colorScheme.onTertiaryContainer,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildKindBadge(BuildContext context, KakuyomuPublicationKind kind) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        kind.label,
        style: context.labelSmall?.copyWith(
          color: colorScheme.onSecondaryContainer,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildProductInfoCard(
    BuildContext context,
    KakuyomuPublicationDetail detail,
  ) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final List<Widget> rows = <Widget>[];
    void addRow(String label, String value) {
      final String text = value.trim();
      if (text.isEmpty) return;
      if (rows.isNotEmpty) rows.add(const SizedBox(height: 6));
      rows.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SizedBox(
              width: 64,
              child: Text(
                label,
                style: context.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            Expanded(child: Text(text, style: context.bodyMedium)),
          ],
        ),
      );
    }

    // 预约中的那批要标出来，光看日期分不清出没出；再补一句还有几天，
    // 免得为了算日期去翻日历
    final int? daysUntilRelease =
        kakuyomuDaysUntilRelease(kakuyomuReleaseDateOf(detail.releasedAt));
    String releaseCountdown = '';
    if (daysUntilRelease != null) {
      if (daysUntilRelease > 0) {
        releaseCountdown = '（还有$daysUntilRelease天）';
      } else if (daysUntilRelease == 0) {
        releaseCountdown = '（今天发售）';
      } else {
        releaseCountdown = '（${-daysUntilRelease}天前发售）';
      }
    }
    addRow(
      detail.isUpcoming ? '发售日（预约中）' : '发售日',
      detail.releaseStateLabel + releaseCountdown,
    );
    addRow('出版社', detail.publisherLabel);
    addRow('书系', detail.labelName);
    addRow('判型', detail.bookFormat);
    addRow('ISBN', detail.isbn);
    addRow('定价', detail.priceTag);
    if (rows.isEmpty) return const SizedBox.shrink();
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '出版信息',
              style: context.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            ...rows,
          ],
        ),
      ),
    );
  }

  Widget _buildRoleBadge(BuildContext context, String role) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: colorScheme.outline.withValues(alpha: 0.4)),
      ),
      child: Text(
        // 担当只有「著者」「イラスト」「原作」几种取值，几十部作品共用同一批
        // 译文，命中缓存等于不花额度；不翻的话这一小格永远是日文。
        kakuTranslate(role),
        style:
            context.labelSmall?.copyWith(color: colorScheme.onSurfaceVariant),
      ),
    );
  }

  Widget _buildSourceWorkCard(
    BuildContext context,
    KakuyomuPublicationDetail detail,
  ) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '原作',
              style: context.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              kakuTranslate(detail.sourceWorkTitle, priority: true),
              style: context.titleSmall?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              <String>[
                if (detail.sourceWorkAuthorName.isNotEmpty)
                  kakuCachedTranslation(detail.sourceWorkAuthorName),
                if (detail.sourceWorkEpisodeCount > 0)
                  '共${detail.sourceWorkEpisodeCount}话',
              ].join(' · '),
              style: context.bodySmall
                  ?.copyWith(color: colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: () => _openSourceWork(detail),
                icon: const Icon(Icons.auto_stories_outlined, size: 18),
                label: const Text('阅读原作'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}