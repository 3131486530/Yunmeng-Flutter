import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/models/kakuyomu_models.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_api.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_favorites.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_progress.dart';
import 'package:yunmeng/core/services/translation/translation_service.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_author_page.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_publication_detail_page.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_status_badge.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_text.dart';
import 'package:yunmeng/pages/workspace/reader/reading_mode_page.dart';

/// カクヨム作品详情页
///
/// 展示作品简介与完整章节目录，点任意一话直接用应用内的阅读模式打开。
class KakuyomuWorkPage extends StatefulWidget {
  const KakuyomuWorkPage({
    super.key,
    required this.workId,
    this.initialTitle = '',
    this.initialTranslatedTitle = '',
    this.initialRank,
  });

  /// 作品 ID，取自作品页地址
  final String workId;

  /// 进入页面时先展示的标题，详情加载完成后替换为站点返回的标题
  final String initialTitle;

  /// 列表页那份标题的译文（没译过就是原文）
  ///
  /// 详情接口的标题要等一次网络往返，站点返回的标题还可能和列表里的写法
  /// 略有差异，靠缓存键去撞不一定命中。把列表已经拿到的译文直接带进来，
  /// 进页面第一眼就是中文，也不必为同一个标题再排一次翻译。
  final String initialTranslatedTitle;

  /// 列表页带过来的榜单名次，null 表示不是从榜单点进来的
  final int? initialRank;

  @override
  State<KakuyomuWorkPage> createState() => _KakuyomuWorkPageState();
}

class _KakuyomuWorkPageState extends State<KakuyomuWorkPage> {
  KakuyomuWorkDetail? _detail;
  bool _loading = true;
  String? _error;

  /// 这部作品的书籍化出版物，作品页顶部那块「書籍化情報」
  ///
  /// 站点把这块只放在作品页 HTML 的缓存里，接口没有对应字段，所以详情到了
  /// 之后单独抓一次；没出过书就是空列表，界面上不出这一块。
  List<KakuyomuPublicationSummary> _publications =
      const <KakuyomuPublicationSummary>[];

  /// 本地记录的阅读进度，null 表示还没读过
  KakuyomuProgress? _progress;

  /// 译文进度的合并器：后台一批一批往前推，通知合并成 400ms 一次刷新
  late final KakuTranslationThrottle _translationThrottle =
      KakuTranslationThrottle(() {
    if (mounted) setState(() {});
  });

  /// 目录是否倒序（最新话在前）
  bool _descending = false;

  /// 简介是否展开：站点简介常有上千字，全铺开会把章节目录挤出屏幕
  bool _introExpanded = false;

  /// 目录筛选关键词，空串表示不筛选
  ///
  /// 长篇动辄上百话，靠滚动找某一话太费劲，直接在标题里筛更快。
  String _catalogQuery = '';

  /// 只看未读：读到大半的长篇再翻目录，前面几十话已读的纯属干扰
  ///
  /// 与关键词筛选叠加：两者都开时只留标题命中且未读的话。
  bool _unreadOnly = false;

  /// 目录筛选输入框，跟着页面一起建、一起销毁
  late final TextEditingController _catalogController = TextEditingController();

  /// 目录滚动控制器：进页面后用它把「上次读到」滚进视野
  final ScrollController _catalogScroll = ScrollController();

  /// 是否还要自动滚到上次读到那一话，滚过一次就不再打扰
  bool _pendingScrollToResume = true;

  /// 上次读到那一话在目录里的锚点，估算偏移之后靠它精确对齐
  final GlobalKey _resumeTileKey = GlobalKey();

  /// 正在预取的章节序号，避免同一章被并发拉两次正文
  final Set<int> _prefetching = <int>{};

  /// 阅读模式里当前正在看的话下标，-1 表示还没进过阅读模式
  ///
  /// 章标题按"用户现在看哪一话"决定优先级：当前话与前后各一话按优先翻，
  /// 远处标题走普通优先级。进阅读模式时按入口下标初始化，之后每加载一话都刷新。
  int _readerIndex = -1;

  /// 预取到手的正文，按最近使用排序，只留最近 [_prefetchedTextLimit] 话
  ///
  /// 翻到该话时直接拿来用，省掉一次站点请求；只留几话是为了不让整本正文
  /// 都堆在内存里。
  final Map<int, String> _prefetchedText = <int, String>{};

  /// 正文缓存保留几话：当前话 + 前后各一话，回翻也命中
  static const int _prefetchedTextLimit = 3;

  /// 预取门槛：队列里还压着这么多段就不再往队列里塞下一话
  ///
  /// 预取的段落与当前章同为普通优先级，只会追加到队尾，不会插当前章的队；
  /// 这个门槛挡的是极端积压（当前话很长、又赶上降级重发）——那种情况下再塞
  /// 一整话只会把额度摊薄。档位从 40 提到 200：一话正文通常三五十段，40 段
  /// 几乎等于"当前话没翻完就不许预取"，长篇里等于永远不预取，翻到下一话
  /// 标题和正文都还是日文。
  static const int _prefetchPendingLimit = 200;

  /// 目录滚动估算用的行高：只用来跳第一屏，误差由后续对齐修正
  static const double _introHeightEstimate = 320;
  static const double _chapterHeightEstimate = 42;
  static const double _episodeHeightEstimate = 66;

  @override
  void initState() {
    super.initState();
    _load();
    // 缓存读完再刷一次，已译过的标题与简介首屏就能显示为中文
    warmUpKakuyomuTranslation().then((_) {
      if (mounted) setState(() {});
    });
    // 后台译完一批就重建一次，正文与简介逐段换成中文
    kakuyomuTranslationRevision.addListener(_handleTranslationUpdated);
    // 收藏是跨页面共享的状态：别的入口取消收藏后，这里的星标也要跟着变
    KakuyomuFavorites.instance.addListener(_handleFavoritesChanged);
    KakuyomuFavorites.instance.ensureLoaded().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    KakuyomuFavorites.instance.removeListener(_handleFavoritesChanged);
    kakuyomuTranslationRevision.removeListener(_handleTranslationUpdated);
    _translationThrottle.dispose();
    _catalogController.dispose();
    _catalogScroll.dispose();
    flushKakuyomuTranslation();
    super.dispose();
  }

  /// 后台翻译有进展时刷新界面
  void _handleTranslationUpdated() {
    _translationThrottle.schedule();
  }

  /// 收藏夹变化时刷新顶栏星标
  void _handleFavoritesChanged() {
    if (mounted) setState(() {});
  }

  /// 顶栏收藏按钮：已收藏显示实心星，点一下取消
  Widget _buildFavoriteAction(BuildContext context) {
    final String workId = _detail?.id ?? widget.workId;
    final bool favorited = KakuyomuFavorites.instance.contains(workId);
    return IconButton(
      tooltip: favorited ? '取消收藏' : '收藏',
      icon: Icon(
        favorited ? Icons.star_rounded : Icons.star_border_rounded,
        color: favorited ? Theme.of(context).colorScheme.primary : null,
      ),
      onPressed: workId.isEmpty ? null : () => _toggleFavorite(workId),
    );
  }

  /// 收藏 / 取消收藏当前作品
  ///
  /// 收藏夹只存展示用的快照（标题、作者、更新时间）：没有网络也能把
  /// 收过哪些书列出来，点进作品页时再按需拉最新详情。
  Future<void> _toggleFavorite(String workId) async {
    final KakuyomuWorkDetail? detail = _detail;
    final String rawTitle = detail?.title ?? widget.initialTitle;
    final String translated = _titleText(detail);
    final KakuyomuFavorite favorite = KakuyomuFavorite(
      workId: workId,
      title: rawTitle,
      // 标题与原文一致说明还没译出来，先用列表页带过来的那份译文占位
      translatedTitle:
          translated == rawTitle ? widget.initialTranslatedTitle : translated,
      authorName: detail?.authorName ?? '',
      updatedAt: detail?.updatedAt,
      savedAt: DateTime.now(),
    );
    final KakuyomuFavorites favorites = KakuyomuFavorites.instance;
    // 取消收藏后要能撤销：取回原快照，撤销时收藏时间还是当初那一次
    final KakuyomuFavorite? existing = favorites.find(workId);
    final bool favorited = await favorites.toggle(favorite);
    if (!mounted) return;
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    if (favorited) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('已收藏，可在「我的收藏」里找到'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    messenger.showSnackBar(
      SnackBar(
        content: const Text('已取消收藏'),
        duration: const Duration(seconds: 4),
        action: SnackBarAction(
          label: '撤销',
          onPressed: () => favorites.restore(existing ?? favorite),
        ),
      ),
    );
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final KakuyomuWorkDetail detail =
          await KakuyomuApi.instance.fetchWorkDetail(widget.workId);
      KakuyomuProgress? progress;
      try {
        progress = await KakuyomuProgressStore.instance.read(widget.workId);
      } catch (_) {
        // 本地进度只是锦上添花，读不出来不影响目录与正文
        progress = null;
      }
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _progress = progress;
        _loading = false;
      });
      unawaited(_loadPublications());
    } on KakuyomuException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    }
  }

  /// 书籍化情报：失败就当这部没出过书，不打扰目录
  Future<void> _loadPublications() async {
    final List<KakuyomuPublicationSummary> publications =
        await KakuyomuApi.instance.fetchWorkPublications(widget.workId);
    if (!mounted || publications.isEmpty) return;
    final List<KakuyomuPublicationSummary> ordered =
        List<KakuyomuPublicationSummary>.of(publications);
    // 站点默认发售日倒序，这里改成正序：旧作在上，最新那一本压在最下面
    ordered.sort(_comparePublicationRelease);
    setState(() => _publications = ordered);
  }

  /// 发售日升序；取不到发售日的排到最后，不让脏数据顶掉正常顺序
  static int _comparePublicationRelease(KakuyomuPublicationSummary a, KakuyomuPublicationSummary b) {
    final DateTime? left = a.releasedDate;
    final DateTime? right = b.releasedDate;
    if (left == null && right == null) return 0;
    if (left == null) return 1;
    if (right == null) return -1;
    return left.compareTo(right);
  }

  /// 打开书籍化详情页
  Future<void> _openPublication(KakuyomuPublicationSummary publication) async {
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

  /// 书籍化作品：站点在作品页顶部横排这几本，这里改成竖排卡片，
  /// 点进去就是书籍化详情页
  Widget _buildPublications(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Text(
              '书籍化作品',
              style: context.titleMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 8),
            Text(
              '共 ${_publications.length} 本',
              style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ..._publications.map(
          (KakuyomuPublicationSummary item) => Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => _openPublication(item),
              child: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colorScheme.outlineVariant),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    SizedBox(
                      width: 52,
                      child: AspectRatio(
                        aspectRatio: 0.703,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: item.coverUrl.isEmpty
                              ? Container(color: colorScheme.surfaceContainerHighest)
                              : Image.network(
                                  item.coverUrl,
                                  fit: BoxFit.cover,
                                  errorBuilder: (BuildContext context, Object error,
                                          StackTrace? stackTrace) =>
                                      Container(color: colorScheme.surfaceContainerHighest),
                                ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            kakuTranslate(item.title, priority: true),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: context.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            <String>[
                              item.kind.label,
                              // 预约中的书在日期后标出来，别让人以为已经上架
                              if (item.releaseStateLabel.isNotEmpty)
                                item.releaseStateLabel,
                            ].join(' · '),
                            style: context.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(Icons.chevron_right, size: 20, color: colorScheme.onSurfaceVariant),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 用阅读模式打开指定话
  Future<void> _openReader(KakuyomuWorkDetail detail, int index) async {
    if (index < 0 || index >= detail.episodes.length) return;
    // 点进去先记一次，保证即使正文取回失败也能从这一话接着读
    await _saveProgress(detail.id, detail.episodes[index], index);
    if (!mounted) return Future<void>.value();
    _readerIndex = index;
    // 入口这一话和前后各一话的标题先按优先翻：读者一进来抬头看到的就是它们
    for (int offset = -1; offset <= 1; offset++) {
      final int near = index + offset;
      if (near < 0 || near >= detail.episodes.length) continue;
      kakuTranslate(detail.episodes[near].title, priority: true);
    }
    // 正文按话懒加载，loadContent 被调用时就落一次进度，
    // 这样在阅读模式里往后翻也能被记住，退出后详情页直接续读最新那一话
    final List<ReaderChapter> chapters = <ReaderChapter>[];
    for (int i = 0; i < detail.episodes.length; i++) {
      final KakuyomuEpisode episode = detail.episodes[i];
      final int episodeIndex = i;
      chapters.add(
        ReaderChapter(
          // 原文只作兜底，真正的标题由 localizeTitle 每次重建时现取译文。
          // 以前在这里一次性 kakuTranslate 出结果：整本上百话的标题当场全部
          // 入队，既白花额度，又把标题锁成打开那一刻的快照，译文到了也不回填。
          title: episode.title,
          localizeTitle: () => kakuTranslate(
            episode.title,
            // 当前话与前后各一话按优先翻，远处标题排在正文之后慢慢补
            priority: _readerIndex >= 0 &&
                (episodeIndex - _readerIndex).abs() <= 1,
          ),
          loadContent: () async {
            // 翻到这一话就把它记成当前话，标题优先级跟着换到这一话
            _readerIndex = episodeIndex;
            await _saveProgress(detail.id, episode, episodeIndex);
            // 先把本地译文缓存读出来：命中缓存的段落直接是中文，
            // 没命中的先显示原文，再交给后台按段翻译
            await warmUpKakuyomuTranslation();
            // 这里只取原始正文，逐段换译文交给 localize：
            // 阅读页在译文就绪时会对同一份原文重新加工，不必再联网取一次
            // 预取过就直接用，省掉一次站点请求
            // 预取的正文可能是空串（站点改版、会员限定、解析不到正文），
            // 空串不能当有效正文用：否则正式打开这一话既不报错也不重试，
            // 界面上只剩一句「本章暂无正文」
            final String? prefetched = _prefetchedText[episodeIndex];
            String raw = prefetched != null && prefetched.trim().isNotEmpty
                ? prefetched
                : '';
            if (raw.isEmpty) {
              // 空串命中过缓存时先摘掉，避免下次又吃到同一个空
              _prefetchedText.remove(episodeIndex);
              raw = await KakuyomuApi.instance.fetchEpisodeText(
                workId: detail.id,
                episodeId: episode.id,
              );
              // 重抓仍是空串就明确报错，交给阅读页显示「点按重试」与原因，
              // 不要静默当成「这一章本来没内容」
              if (raw.trim().isEmpty) {
                throw KakuyomuException('这一话没有取到正文，可能是会员限定内容');
              }
            }
            // 当前话正文已到手，顺手把前后几话拉下来预热：下一话连译文一起排，
            // 再往后一话和前一话只缓存正文——正文请求几乎不花额度，
            // 翻译额度留给正在读的这一话和下一话
            _prefetchEpisode(detail, episodeIndex + 1);
            _prefetchEpisode(detail, episodeIndex + 2, translate: false);
            _prefetchEpisode(detail, episodeIndex - 1, translate: false);
            _rememberPrefetchedText(episodeIndex, raw);
            return raw;
          },
          // 正在读的这一话按优先翻：上一话没译完的尾巴不该挡在前面，
          // 翻页后整章正文直接插到队列头部，不用等前面的积压
          localize: (String text) =>
              _translateBody(text, priority: episodeIndex == _readerIndex),
        ),
      );
    }
    final Future<void> closed = showReadingMode(
      context,
      bookTitle: _titleText(detail),
      // 顶栏书名同样按译文刷新：作品标题也可能进阅读模式之后才译出来
      localizeBookTitle: () => _titleText(detail),
      chapters: chapters,
      initialChapterIndex: index,
      // 停在本页时译文陆续就绪：阅读页据此就地换成中文并重排，
      // 不用退出重进才看到翻译
      contentRevision: kakuyomuTranslationRevision,
      // 顶栏据此显示「翻译中」：日文不是翻不出来，只是还没轮到
      // 放弃的段落不在队列里，但正文会一直停在日文：一并算进状态，
      // 让顶栏说清楚是「还在排队」还是「真翻不出来」
      isTranslating: () =>
          TranslationService.instance.pendingCount > 0 ||
          TranslationService.instance.abandonedCount > 0,
      // 光写「翻译中」看不出要等几秒还是几分钟，把队列与额度摆出来
      translateStatus: _readerTranslateStatus,
    );
    // 退出阅读模式后正文不再有人看：把还没发出去的待译段落撤出队列，
    // 额度留给真正要读的内容
    return closed.whenComplete(_releaseReaderTranslation);
  }

  /// 退出阅读模式后撤掉正文的待译段落
  ///
  /// 只处理手上还留着的正文缓存（当前话与预取的前后话）：这些是刚在读或
  /// 马上要被读的内容，退出后没人看还继续翻，等于白烧每分钟那 9 次请求。
  /// 别的书的队列与骨架文本（书名、目录标题）不动。
  void _releaseReaderTranslation() {
    _readerIndex = -1;
    final List<String> sources = <String>[];
    for (final String raw in _prefetchedText.values) {
      for (final String line in raw.split(RegExp(r'\n+'))) {
        final String trimmed = line.trim();
        if (trimmed.isEmpty) continue;
        sources.add(trimmed);
      }
    }
    if (sources.isEmpty) return;
    TranslationService.instance.dropPendingSources(sources);
  }

  /// 阅读页顶栏的翻译状态：待译段数、下一批的额度等待与剩余额度
  ///
  /// 翻译额度按时间窗口计，队列又可能积压几十段；读者需要判断的是「现在该不该
  /// 先读原文」，只有把还有多少段、下一批要等多久、这轮额度剩几次摆出来才答得上
  String _readerTranslateStatus() {
    final TranslationService service = TranslationService.instance;
    final int pending = service.pendingCount;
    if (pending <= 0) {
      // 队列空但正文还有日文：那是译了几轮仍译不出来的段落，
      // 顶栏不能一直写「翻译中」，否则读者会以为再等一会儿就好
      final int abandoned = service.abandonedCount;
      if (abandoned <= 0) return '翻译中';
      return '有 $abandoned 段译不出 · 设置页可立刻重试';
    }

    final List<String> parts = <String>['待译 $pending 段'];
    if (!service.enabled) {
      // 关闭状态下队列不会真的推进，说清楚比让读者一直等更好
      parts.add('翻译已关闭');
      return parts.join(' · ');
    }
    if (!service.available) {
      parts.add('未填访问串');
      return parts.join(' · ');
    }
    final int wait = service.quotaWaitSeconds;
    parts.add(wait > 0 ? '$wait 秒后可发' : '可立即发送');
    final int left = service.quotaLimit - service.quotaUsed;
    parts.add('额度剩 ${left > 0 ? left : 0}/${service.quotaLimit}');
    return parts.join(' · ');
  }

  /// 正文逐段翻译
  ///
  /// 每段先查本地译文缓存，命中就直接是中文；
  /// 没命中的先返回日文原文并排进后台队列，译完由监听重建换成中文。
  String _translateBody(String text, {bool priority = false}) {
    final List<String> lines = text.split(RegExp(r'\n+'));
    final List<String> translated = <String>[];
    for (final String line in lines) {
      final String trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      translated.add(kakuTranslate(trimmed, priority: priority));
    }
    return translated.join('\n\n');
  }

  /// 预取下一话：取正文，并把标题与每段排进翻译队列
  ///
  /// 只在当前话正文到手后触发一次，且只预取紧邻的一话，不递归、不预排整本：
  /// 一次点开就把整本的额度占掉，当前话反而翻得慢。
  /// 正文无论队列多长都先缓存下来，翻过去时不必再等一次站点请求；
  /// 翻译则只在队列没有极端积压时追加——以前队列一超 40 段就整轮放弃，
  /// 长篇里几乎永远命中，结果翻到下一话标题和正文都还是日文。
  void _prefetchEpisode(
    KakuyomuWorkDetail detail,
    int index, {
    bool translate = true,
  }) {
    if (index < 0 || index >= detail.episodes.length) return;
    if (_prefetchedText.containsKey(index)) return;
    if (!_prefetching.add(index)) return;
    final KakuyomuEpisode episode = detail.episodes[index];
    unawaited(() async {
      try {
        final String raw = await KakuyomuApi.instance.fetchEpisodeText(
          workId: detail.id,
          episodeId: episode.id,
        );
        // 空正文不进缓存：站点改版、会员限定或解析不到正文时抓回来就是空串，
        // 一旦缓存住，正式打开这一话会直接吃空串，既不报错也不重试，
        // 界面上只剩一句「本章暂无正文」
        if (raw.trim().isNotEmpty) _rememberPrefetchedText(index, raw);
        if (!translate) return;
        if (TranslationService.instance.pendingCount > _prefetchPendingLimit) {
          return;
        }
        kakuTranslate(episode.title);
        for (final String line in raw.split(RegExp(r'\n+'))) {
          final String trimmed = line.trim();
          if (trimmed.isEmpty) continue;
          kakuTranslate(trimmed);
        }
      } catch (_) {
        // 预取失败不影响正常阅读：翻过去时 loadContent 还会再取一次
      } finally {
        _prefetching.remove(index);
      }
    }());
  }

  /// 记下预取到手的正文，超出上限时淘汰最久没用到的那一话
  void _rememberPrefetchedText(int index, String raw) {
    _prefetchedText.remove(index);
    _prefetchedText[index] = raw;
    while (_prefetchedText.length > _prefetchedTextLimit) {
      _prefetchedText.remove(_prefetchedText.keys.first);
    }
  }

  /// 记一次阅读进度，失败只当没记
  Future<void> _saveProgress(String workId, KakuyomuEpisode episode, int index) async {
    final KakuyomuProgress progress = KakuyomuProgress(
      episodeId: episode.id,
      index: index,
      readAt: DateTime.now(),
    );
    try {
      await KakuyomuProgressStore.instance.save(workId, progress);
      if (mounted) {
        setState(() => _progress = progress);
      }
    } catch (_) {
      // 进度存不下不影响阅读
    }
  }

  /// 目录的展示顺序，倒序时最新话在前
  List<int> _orderedIndices(int count) {
    return _descending
        ? List<int>.generate(count, (int i) => count - 1 - i)
        : List<int>.generate(count, (int i) => i);
  }

  /// 作者作品页：站点的作者主页里列着这位作者的全部作品
  void _openAuthorPage(KakuyomuWorkDetail detail) {
    final String screenName = detail.authorScreenName.trim();
    if (screenName.isEmpty) return;
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => KakuyomuAuthorPage(
          screenName: screenName,
          authorName: detail.authorName,
          currentWorkId: detail.id,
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

  /// 详情页标题：优先站点标题的译文，还没有译文就先顶列表页那份
  ///
  /// 详情标题进队列翻译（命中缓存则不排队），译出来之前用列表页带过来的
  /// 译文占位，避免同一部作品的标题在列表是中文、点进去变回日文。
  String _titleText(KakuyomuWorkDetail? detail) {
    if (detail == null) {
      if (widget.initialTranslatedTitle.isNotEmpty) {
        return widget.initialTranslatedTitle;
      }
      if (widget.initialTitle.isEmpty) return '作品详情';
      return kakuTranslate(widget.initialTitle, priority: true);
    }
    final String translated = kakuTranslate(detail.title, priority: true);
    if (translated != detail.title) return translated;
    // 详情标题还没译出来（或本来就是纯中文不用译）：沿用列表页那份译文
    return widget.initialTranslatedTitle.isNotEmpty
        ? widget.initialTranslatedTitle
        : translated;
  }

  @override
  Widget build(BuildContext context) {
    final KakuyomuWorkDetail? detail = _detail;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _titleText(detail),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: <Widget>[_buildFavoriteAction(context)],
      ),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final String? error = _error;
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(error, textAlign: TextAlign.center, style: context.bodyMedium),
              const SizedBox(height: 12),
              FilledButton.tonal(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    final KakuyomuWorkDetail? detail = _detail;
    if (detail == null) {
      return const SizedBox.shrink();
    }
    final List<_CatalogEntry> entries = _catalogEntries(detail);
    final int? resumeIndex = _resumeIndex(detail);
    // 目录拉起来就把上次读到那一话滚进视野，长篇不必手动往下翻
    _scheduleScrollToResume(entries, resumeIndex);
    return ListView.builder(
      controller: _catalogScroll,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      itemCount: entries.length + 1,
      itemBuilder: (BuildContext context, int index) {
        if (index == 0) return _buildIntro(context, detail);
        final _CatalogEntry entry = entries[index - 1];
        final String? chapterTitle = entry.chapterTitle;
        if (chapterTitle != null) {
          return _buildChapterHeader(context, chapterTitle);
        }
        final int episodeIndex = entry.episodeIndex ?? 0;
        final Widget tile = _buildEpisodeTile(context, detail, episodeIndex);
        // 目标行挂上锚点，懒构建的列表也能在它出现后对齐
        if (episodeIndex == resumeIndex) {
          return KeyedSubtree(key: _resumeTileKey, child: tile);
        }
        return tile;
      },
    );
  }

  /// 目录条目：把章节标题插到该章第一话前面
  ///
  /// [order] 已经是按展示方向排好的话序号，章节标题顺着它插入即可：
  /// 正序时标题在该章第一话之前，倒序时标题出现在该章最后一话之前，
  /// 两种情况读起来都是「章节标题 + 该章的话」。
  List<_CatalogEntry> _catalogEntries(KakuyomuWorkDetail detail) {
    final Map<int, String> chapterOf = <int, String>{};
    int cursor = 0;
    for (final KakuyomuChapterGroup group in detail.chapters) {
      final String? title = group.title;
      for (int i = 0; i < group.episodes.length; i++) {
        if (title != null) {
          final String resolved = title;
          chapterOf.putIfAbsent(cursor, () => resolved);
        }
        cursor++;
      }
    }
    final Set<int>? hits = _catalogHits(detail);
    final List<_CatalogEntry> entries = <_CatalogEntry>[];
    // 筛选时同一章的命中话可能被中间的非命中话隔开，用集合保证每章标题只出现一次
    final Set<String> emittedChapters = <String>{};
    String? lastTitle;
    for (final int index in _orderedIndices(detail.episodes.length)) {
      if (hits != null && !hits.contains(index)) {
        continue;
      }
      final String? title = chapterOf[index];
      bool showHeader = false;
      if (title != null) {
        showHeader = hits == null ? title != lastTitle : emittedChapters.add(title);
      }
      if (showHeader && title != null) {
        entries.add(_CatalogEntry.chapter(title));
        lastTitle = title;
      }
      entries.add(_CatalogEntry.episode(index));
    }
    return entries;
  }

  /// 目录筛选命中的话下标；关键词与「只看未读」都没开时返回 null
  ///
  /// 只在话标题里找，标题是日文原文，所以用原文匹配，不做翻译后的模糊比对，
  /// 命中结果与目录里显示的中文标题可能对不上字面，但位置是对的。开了只看
  /// 未读时，命中集合先砍掉上次读到之前的话，两个条件同时生效。
  Set<int>? _catalogHits(KakuyomuWorkDetail detail) {
    final String query = _catalogQuery.trim().toLowerCase();
    final bool unreadOnly = _unreadOnly;
    if (query.isEmpty && !unreadOnly) {
      return null;
    }
    final int total = detail.episodes.length;
    final int readUntil = _readUntil(detail);
    final Set<int> hits = <int>{};
    for (int i = 0; i < total; i++) {
      // 上次读到那一话仍算未读：那一话多半没看完，下次还要接着读
      if (unreadOnly && i < readUntil) continue;
      if (query.isNotEmpty &&
          !detail.episodes[i].title.toLowerCase().contains(query)) {
        continue;
      }
      hits.add(i);
    }
    return hits;
  }

  /// 已读话数：上次读到那一话之前的都算读过
  ///
  /// 进度里存的是扁平话序号，站点删减话数后可能越界，越界时按读完全书算，
  /// 免得进度条画到一半就停住。
  int _readUntil(KakuyomuWorkDetail detail) {
    final KakuyomuProgress? progress = _progress;
    if (progress == null) return 0;
    final int total = detail.episodes.length;
    if (progress.index <= 0) return 0;
    if (progress.index >= total) return total;
    return progress.index;
  }

  /// 上次读到那一话的下标；没读过或进度越界时返回 null
  ///
  /// 进度里存的是扁平话序号，站点删减话数后可能越界，越界就不滚动，
  /// 免得拿一个不存在的行当锚点。
  int? _resumeIndex(KakuyomuWorkDetail detail) {
    final KakuyomuProgress? progress = _progress;
    if (progress == null) return null;
    if (progress.index <= 0) return null;
    if (progress.index >= detail.episodes.length) return null;
    return progress.index;
  }

  /// 进页面后把目录滚到上次读到那一话
  ///
  /// ListView 是懒构建的，目标行多半还没建出来，所以先按估算高度跳一段，
  /// 等那一行进入缓存区再用 [Scrollable.ensureVisible] 对齐。筛选状态下
  /// 不滚动：此刻用户要找的是标题，不是上次读到哪。
  void _scheduleScrollToResume(List<_CatalogEntry> entries, int? resumeIndex) {
    if (!_pendingScrollToResume) return;
    if (resumeIndex == null) return;
    if (_catalogQuery.trim().isNotEmpty) return;
    _pendingScrollToResume = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_catalogScroll.hasClients) return;
      final double offset = _estimateCatalogOffset(entries, resumeIndex);
      if (offset > 0) {
        final double max = _catalogScroll.position.maxScrollExtent;
        _catalogScroll.jumpTo(offset < max ? offset : max);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) => _revealResumeTile());
    });
  }

  /// 目标行建出来后把它对齐到靠上位置，估算误差在这一步抹平
  void _revealResumeTile() {
    if (!mounted) return;
    final BuildContext? target = _resumeTileKey.currentContext;
    if (target == null) return;
    Scrollable.ensureVisible(
      target,
      alignment: 0.2,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }

  /// 估算目标行在目录里的滚动偏移；找不到目标行时返回 0 表示不滚
  double _estimateCatalogOffset(List<_CatalogEntry> entries, int resumeIndex) {
    double offset = _introHeightEstimate;
    for (final _CatalogEntry entry in entries) {
      if (entry.chapterTitle != null) {
        offset += _chapterHeightEstimate;
        continue;
      }
      if (entry.episodeIndex == resumeIndex) return offset;
      offset += _episodeHeightEstimate;
    }
    return 0;
  }

  /// 目录概览文案：分章的作品带上章数，不分章只写话数
  String _catalogCountText(KakuyomuWorkDetail detail) {
    final int chapterCount = detail.chapters
        .where((KakuyomuChapterGroup group) => group.title != null)
        .length;
    if (chapterCount > 1) {
      return '共$chapterCount章 · ${detail.episodes.length}话';
    }
    return '共${detail.episodes.length}话';
  }

  /// 目录计数文案：筛选时改成命中数，让人知道还剩几条
  String _catalogFilterText(KakuyomuWorkDetail detail) {
    final Set<int>? hits = _catalogHits(detail);
    if (hits == null) {
      return _catalogCountText(detail);
    }
    final int total = detail.episodes.length;
    if (_catalogQuery.trim().isEmpty) {
      return '未读${hits.length} / 共$total话';
    }
    return '命中${hits.length} / 共$total话';
  }

  /// 清掉目录上的所有筛选（关键词与只看未读），顺带把输入框清空
  void _clearCatalogFilters() {
    _catalogController.clear();
    setState(() {
      _catalogQuery = '';
      _unreadOnly = false;
    });
  }

  /// 目录筛选框：话数够多才出现，短篇没必要占位置
  Widget _buildCatalogFilter(BuildContext context, KakuyomuWorkDetail detail) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final Set<int>? hits = _catalogHits(detail);
    final bool noHit = hits != null && hits.isEmpty;
    final int readUntil = _readUntil(detail);
    final int unreadCount = detail.episodes.length - readUntil;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          TextField(
            controller: _catalogController,
            textInputAction: TextInputAction.search,
            style: context.bodyMedium,
            onChanged: (String value) => setState(() => _catalogQuery = value),
            decoration: InputDecoration(
              isDense: true,
              hintText: '在 ${detail.episodes.length} 话里找标题',
              hintStyle:
                  context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
              prefixIcon:
                  Icon(Icons.search_rounded, size: 18, color: colorScheme.onSurfaceVariant),
              prefixIconConstraints: const BoxConstraints(minWidth: 34),
              suffixIcon: _catalogQuery.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      tooltip: '清空筛选',
                      onPressed: () {
                        _catalogController.clear();
                        setState(() => _catalogQuery = '');
                      },
                    ),
              filled: true,
              fillColor: colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
              contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          if (readUntil > 0 || noHit) ...<Widget>[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                // 读到一半再翻目录，已读那一大段没必要占屏
                if (readUntil > 0)
                  _buildFilterChip(
                    context,
                    label: '只看未读（$unreadCount）',
                    selected: _unreadOnly,
                    onTap: () => setState(() => _unreadOnly = !_unreadOnly),
                  ),
                if (hits != null)
                  _buildFilterChip(
                    context,
                    label: '清除筛选',
                    selected: false,
                    onTap: _clearCatalogFilters,
                  ),
              ],
            ),
          ],
          if (noHit)
            Padding(
              padding: const EdgeInsets.only(left: 4, top: 6),
              child: Text(
                _catalogQuery.trim().isEmpty
                    ? '没有未读的话了，读完了'
                    : (_unreadOnly ? '未读里没有标题命中的话' : '没有标题命中的话，换个词试试'),
                style: context.bodySmall?.copyWith(color: colorScheme.error),
              ),
            ),
        ],
      ),
    );
  }

  /// 目录筛选用的自绘 chip，与列表页筛选条同一套观感
  Widget _buildFilterChip(
    BuildContext context, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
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
    );
  }

  /// 简介：超长时折成几行，点开再铺满
  ///
  /// 站点简介常有上千字，整段铺开会把章节目录推到屏幕外，而进详情页的多半
  /// 是要点「继续阅读」或翻目录。阈值按译文长度算——译文通常比原文长，按
  /// 原文判断会出现折叠后只剩两三行的情况。
  List<Widget> _buildIntroduction(
    BuildContext context,
    KakuyomuWorkDetail detail,
  ) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String text = kakuTranslate(detail.introduction, priority: true);
    final bool foldable = text.length > 240;
    final bool folded = foldable && !_introExpanded;
    return <Widget>[
      Text(
        text,
        maxLines: folded ? 8 : null,
        overflow: folded ? TextOverflow.ellipsis : TextOverflow.clip,
        style: context.bodyMedium?.copyWith(height: 1.7),
      ),
      if (foldable)
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: () => setState(() => _introExpanded = !_introExpanded),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              foregroundColor: colorScheme.primary,
            ),
            icon: Icon(
              _introExpanded
                  ? Icons.expand_less_rounded
                  : Icons.expand_more_rounded,
              size: 18,
            ),
            label: Text(_introExpanded ? '收起' : '展开全文'),
          ),
        ),
    ];
  }

  Widget _buildChapterHeader(BuildContext context, String title) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 4, left: 2),
      child: Row(
        children: <Widget>[
          Container(
            width: 3,
            height: 14,
            decoration: BoxDecoration(
              color: colorScheme.primary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              kakuTranslate(title, priority: true),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.titleMedium?.copyWith(
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 标题下方的元信息行：作者名做成链接，点了看这位作者的其它作品
  Widget _buildMetaLine(BuildContext context, KakuyomuWorkDetail detail) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextStyle? style =
        context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant);
    final String screenName = detail.authorScreenName.trim();
    final List<Widget> children = <Widget>[];

    void addText(String text) {
      if (text.isEmpty) return;
      if (children.isNotEmpty) children.add(Text('·', style: style));
      children.add(Text(text, style: style));
    }

    // 从榜单点进来的带上名次，进详情页仍能看到这本书排在什么位置
    if (widget.initialRank != null) addText('榜单第${widget.initialRank}名');
    if (screenName.isEmpty) {
      addText(kakuTranslate(detail.authorName, priority: true));
    } else {
      if (children.isNotEmpty) children.add(Text('·', style: style));
      children.add(
        InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => _openAuthorPage(detail),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Flexible(
                child: Text(
                  kakuTranslate(detail.authorName, priority: true),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style?.copyWith(
                    color: colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 15,
                color: colorScheme.primary,
              ),
            ],
          ),
        ),
      );
    }
    addText(kakuTranslate(detail.genreLabel, priority: true, force: true));
    addText('共${detail.episodeCount}话');
    addText('${detail.characterCount}字');
    if (children.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: 6,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: children,
    );
  }

  Widget _buildIntro(BuildContext context, KakuyomuWorkDetail detail) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String updatedAt = _formatDate(detail.updatedAt);
    final bool hasStatus = detail.serialStatusLabel.isNotEmpty && detail.serialStatusLabel != '状態不明';
    // 进度下标可能因为站点目录变化而越界，越界就退回第一话
    final KakuyomuProgress? progress = _progress;
    final int resumeIndex =
        (progress != null && progress.index < detail.episodes.length) ? progress.index : 0;
    final bool hasProgress =
        progress != null && progress.index < detail.episodes.length;
    final int readUntil = _readUntil(detail);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (detail.catchphrase.isNotEmpty) ...<Widget>[
            Text(
              kakuTranslate(detail.catchphrase, priority: true),
              style: context.titleMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
          ],
          _buildMetaLine(context, detail),
          // 连载状态与最近更新单独占一行并放大加粗，进详情页第一眼就能看到
          if (hasStatus || updatedAt.isNotEmpty) ...<Widget>[
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                if (hasStatus) KakuyomuStatusBadge(label: detail.serialStatusLabel),
                if (updatedAt.isNotEmpty)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(Icons.schedule_rounded, size: 15, color: colorScheme.primary),
                      const SizedBox(width: 4),
                      Text(
                        '最近更新 $updatedAt',
                        style: context.bodyMedium?.copyWith(
                          fontSize: 15,
                          color: colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ],
          // 阅读入口放在简介之前：读过就接着上次那话，没读过就从第一话开始
          if (detail.episodes.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                if (hasProgress && resumeIndex > 0)
                  OutlinedButton(
                    onPressed: () => _openReader(detail, 0),
                    child: const Text('从头开始'),
                  ),
                FilledButton.icon(
                  onPressed: () => _openReader(detail, resumeIndex),
                  icon: const Icon(Icons.play_arrow_rounded, size: 20),
                  label: Text(
                    hasProgress ? '继续阅读 · 第${resumeIndex + 1}话' : '开始阅读',
                  ),
                ),
              ],
            ),
          ],
          if (detail.introduction.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            ..._buildIntroduction(context, detail),
          ],
          if (detail.tags.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: detail.tags
                  .map(
                    (String tag) => InkWell(
                      borderRadius: BorderRadius.circular(10),
                      // 把标签交回列表页，由列表页按这个标签搜索
                      onTap: () => Navigator.of(context).pop<String>(tag),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          color: colorScheme.secondaryContainer,
                        ),
                        child: Text(
                          kakuTranslate(tag, priority: true),
                          style: context.bodySmall?.copyWith(color: colorScheme.onSecondaryContainer),
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],
          if (_publications.isNotEmpty) ...<Widget>[
            const SizedBox(height: 16),
            _buildPublications(context),
          ],
          const SizedBox(height: 16),
          Row(
            children: <Widget>[
              Text(
                '章节目录',
                style: context.titleMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(width: 8),
              Text(
                _catalogFilterText(detail),
                style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
              ),
              const Spacer(),
              if (detail.episodes.length > 1)
                TextButton.icon(
                  onPressed: () => setState(() => _descending = !_descending),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: Icon(
                    _descending ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded,
                    size: 16,
                  ),
                  label: Text(_descending ? '最新在前' : '最早在前'),
                ),
            ],
          ),
          // 进度条摆在目录上方：读到哪、还剩多少一眼可见
          if (hasProgress && detail.episodes.length > 1) ...<Widget>[
            const SizedBox(height: 6),
            Row(
              children: <Widget>[
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      value: readUntil / detail.episodes.length,
                      minHeight: 4,
                      backgroundColor: colorScheme.surfaceContainerHighest,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '已读 $readUntil / 共 ${detail.episodes.length} 话',
                  style: context.bodySmall
                      ?.copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ],
          // 长篇目录直接给个筛选框，不用一路滚到底找某一话
          if (detail.episodes.length > 12) _buildCatalogFilter(context, detail),
        ],
      ),
    );
  }

  Widget _buildEpisodeTile(BuildContext context, KakuyomuWorkDetail detail, int index) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final KakuyomuEpisode episode = detail.episodes[index];
    final String publishedAt = _formatDate(episode.publishedAt);
    final KakuyomuProgress? progress = _progress;
    final bool isResume = progress != null && progress.episodeId == episode.id;
    // 上次读到那话之前都算读过：标题压暗并在前面打勾，一眼能看出读到哪
    final int? resumeIndex = progress?.index;
    final bool isRead = resumeIndex != null &&
        resumeIndex < detail.episodes.length &&
        index < resumeIndex;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => _openReader(detail, index),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        child: Row(
          children: <Widget>[
            if (isRead) ...<Widget>[
              Icon(Icons.check_rounded, size: 15, color: colorScheme.outline),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    kakuTranslate(episode.title, priority: true),
                    style: context.bodyMedium?.copyWith(
                      color: isRead ? colorScheme.onSurfaceVariant : null,
                    ),
                  ),
                  if (publishedAt.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 2),
                    Text(
                      publishedAt,
                      style: context.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                  ],
                ],
              ),
            ),
            if (isResume) ...<Widget>[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '上次读到',
                  style: context.bodySmall?.copyWith(color: colorScheme.onPrimaryContainer),
                ),
              ),
              const SizedBox(width: 4),
            ],
            Icon(
              Icons.chevron_right_rounded,
              size: 20,
              color: colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

/// 目录里的一行：章节标题行，或一话的条目行
///
/// 目录改成按章节分组后行数不再等于话数，列表只能按这个条目渲染：
/// 标题行只需要文案，话行需要话在扁平目录里的下标（阅读进度用它）。
class _CatalogEntry {
  const _CatalogEntry.chapter(String title)
      : chapterTitle = title,
        episodeIndex = null;

  const _CatalogEntry.episode(int index)
      : chapterTitle = null,
        episodeIndex = index;

  final String? chapterTitle;
  final int? episodeIndex;
}
