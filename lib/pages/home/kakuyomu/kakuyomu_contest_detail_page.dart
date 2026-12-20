import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/models/kakuyomu_models.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_api.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_contest_works_page.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_cover_image.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_text.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 赛事要项
///
/// 对应 /contests/{slug}/detail：作品榜只给名次，真正决定要不要参加的是这一页
/// ——応募数、截止时间、奖金、応募資格、選考方法都在这儿，页面顺序是站点排的，
/// 这里照搬，不另起结构。募集部門那一栏可以点进去看该部門的作品榜。
class KakuyomuContestDetailPage extends StatefulWidget {
  const KakuyomuContestDetailPage({
    super.key,
    required this.slug,
    this.initialTitle = '',
    this.initialTranslatedTitle = '',
  });

  /// 赛事地址的最后一段，/contests/{slug}
  final String slug;

  /// 上一页带过来的赛事名，取到要项后用页面上的标题替换
  final String initialTitle;

  /// 上一页那份赛事名的译文，避免进页面先闪一下日文
  final String initialTranslatedTitle;

  @override
  State<KakuyomuContestDetailPage> createState() =>
      _KakuyomuContestDetailPageState();
}

class _KakuyomuContestDetailPageState extends State<KakuyomuContestDetailPage> {
  KakuyomuContestDetail? _detail;
  bool _loading = true;
  String? _error;

  /// 译文进度的合并器：整页要项几十段，翻完一批统一刷新一次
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
    _translationThrottle.dispose();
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
      final KakuyomuContestDetail detail =
          await KakuyomuApi.instance.fetchContestDetail(slug: widget.slug);
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _loading = false;
      });
    } on KakuyomuException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  void _openWorks(KakuyomuContestDepartment department) {
    if (department.categoryNumber <= 0) {
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => KakuyomuContestWorksPage(
          slug: widget.slug,
          initialTitle: _detail?.title ?? widget.initialTitle,
          initialTranslatedTitle: _detail?.title == null
              ? widget.initialTranslatedTitle
              : kakuCachedTranslation(_detail!.title),
          initialCategoryNumber: department.categoryNumber,
          initialCategoryLabel: department.name,
        ),
      ),
    );
  }

  String _displayTitle() {
    final String title = _detail?.title ?? widget.initialTitle;
    if (title.isEmpty) {
      return '赛事要项';
    }
    if (_detail == null &&
        widget.initialTranslatedTitle.isNotEmpty &&
        title == widget.initialTitle) {
      return widget.initialTranslatedTitle;
    }
    return kakuTranslate(title, priority: true);
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _displayTitle(),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: <Widget>[
          IconButton(
            icon: const Icon(Icons.emoji_events_outlined),
            tooltip: '参赛作品榜',
            onPressed: _openOverallWorks,
          ),
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: '刷新要项',
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: _buildBody(context, colorScheme),
    );
  }

  void _openOverallWorks() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => KakuyomuContestWorksPage(
          slug: widget.slug,
          initialTitle: _detail?.title ?? widget.initialTitle,
          initialTranslatedTitle: _detail == null
              ? widget.initialTranslatedTitle
              : kakuCachedTranslation(_detail!.title),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, ColorScheme colorScheme) {
    if (_loading && _detail == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final String? error = _error;
    final KakuyomuContestDetail? detail = _detail;
    if (error != null && detail == null) {
      return _buildError(context, colorScheme, error);
    }
    if (detail == null) {
      return _buildError(context, colorScheme, '没有取到赛事要项');
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 28),
        children: <Widget>[
          if (detail.coverUrl.isNotEmpty) _buildCover(context, detail),
          _buildHeader(context, colorScheme, detail),
          if (detail.hasHeadline || detail.hasIntro)
            _buildIntro(context, colorScheme, detail),
          if (detail.departments.isNotEmpty)
            _buildDepartments(context, colorScheme, detail),
        ],
      ),
    );
  }

  Widget _buildCover(BuildContext context, KakuyomuContestDetail detail) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(0),
      child: AspectRatio(
        // 站点海报都是横幅图，按 16:9 裁，别撑坏版面
        aspectRatio: 16 / 9,
        child: KakuyomuCoverImage(
          url: kakuyomuCoverThumbUrl(detail.coverUrl),
          decodeWidth: 1080,
        ),
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    ColorScheme colorScheme,
    KakuyomuContestDetail detail,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            kakuTranslate(detail.title, priority: true),
            style: context.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          if (detail.statusLabels.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: <Widget>[
                for (final String label in detail.statusLabels)
                  _buildStatusLabel(context, colorScheme, label),
              ],
            ),
          ],
          if (detail.metas.isNotEmpty) ...<Widget>[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final KakuyomuContestMeta meta in detail.metas)
                  _buildMetaBox(context, colorScheme, meta),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMetaBox(
    BuildContext context,
    ColorScheme colorScheme,
    KakuyomuContestMeta meta,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: colorScheme.secondaryContainer.withValues(alpha: 0.35),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            // 页头标签是全漢字，不 force 就不会进翻译队列
            kakuTranslate(meta.label, priority: true, force: true),
            style: context.labelSmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            kakuTranslate(meta.value, priority: true),
            style: context.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
          if (meta.hasNote) ...<Widget>[
            const SizedBox(height: 2),
            Text(
              '至 ${meta.note}',
              style: context.labelSmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStatusLabel(
    BuildContext context,
    ColorScheme colorScheme,
    String label,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        color: colorScheme.primaryContainer.withValues(alpha: 0.6),
      ),
      child: Text(
        kakuTranslate(label, priority: true, force: true),
        style: context.labelSmall?.copyWith(
          color: colorScheme.onPrimaryContainer,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildIntro(
    BuildContext context,
    ColorScheme colorScheme,
    KakuyomuContestDetail detail,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (detail.hasHeadline) ...<Widget>[
            Text(
              kakuTranslate(detail.headline, priority: true),
              style: context.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 8),
          ],
          for (final String paragraph in detail.intro)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                // 引言有两段，翻出来能让整页一眼看懂，给它排队
                kakuTranslate(paragraph, priority: true),
                style: context.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  height: 1.6,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildDepartments(
    BuildContext context,
    ColorScheme colorScheme,
    KakuyomuContestDetail detail,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _buildSectionHeader(context, colorScheme, '募集部門', detail.departments.length),
        for (int i = 0; i < detail.departments.length; i += 1)
          _buildDepartmentTile(
            context,
            colorScheme,
            detail.departments[i],
            // 部门名不长，前几个先入队
            priority: i < 3,
          ),
      ],
    );
  }

  Widget _buildDepartmentTile(
    BuildContext context,
    ColorScheme colorScheme,
    KakuyomuContestDepartment department, {
    required bool priority,
  }) {
    final bool canOpen = department.categoryNumber > 0;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: canOpen ? () => _openWorks(department) : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      kakuTranslate(department.name, priority: priority),
                      style: context.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (department.hasDescription) ...<Widget>[
                      const SizedBox(height: 4),
                      Text(
                        // 部门介绍也要翻成中文并整段展开，长文按片排队免占满预算
                        kakuTranslateLongText(
                          department.description,
                          priority: priority,
                          priorityLimit: 2,
                        ),
                        style: context.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          height: 1.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (canOpen) ...<Widget>[
                const SizedBox(width: 6),
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '作品榜',
                        style: context.labelSmall?.copyWith(
                          color: colorScheme.primary,
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: colorScheme.primary,
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSectionHeader(
    BuildContext context,
    ColorScheme colorScheme,
    String title,
    int count,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
      child: Row(
        children: <Widget>[
          Text(
            title,
            style: context.titleSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(width: 6),
          Text(
            '$count',
            style: context.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildError(
    BuildContext context,
    ColorScheme colorScheme,
    String message,
  ) {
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
