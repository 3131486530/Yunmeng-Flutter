import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:yunmeng/core/models/kakuyomu_models.dart';

/// kakuyomu 页面解析
///
/// 站点是 Next.js 服务端渲染，列表数据在 `__NEXT_DATA__` 里的 Apollo 规范化
/// 缓存中；章节正文则是普通的 HTML 段落。这里全部做成纯函数，不依赖网络与
/// Flutter，便于单独校验解析结果。
class KakuyomuParser {
  KakuyomuParser._();

  /// 从页面 HTML 里取出 Apollo 规范化缓存
  ///
  /// 缓存是 `{"Work:123": {...}, "UserAccount:456": {...}}` 这种扁平表，
  /// 实体之间用 `{"__ref": "UserAccount:456"}` 互相引用。
  static Map<String, dynamic>? apolloStateOf(String html) {
    if (html.isEmpty) return null;
    final dom.Document document = html_parser.parse(html);
    final dom.Element? script = document.querySelector('script#__NEXT_DATA__');
    final String? raw = script?.text;
    if (raw == null || raw.isEmpty) return null;
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final Object? props = decoded['props'];
      if (props is! Map<String, dynamic>) return null;
      final Object? pageProps = props['pageProps'];
      if (pageProps is! Map<String, dynamic>) return null;
      final Object? state = pageProps['__APOLLO_STATE__'];
      if (state is! Map<String, dynamic>) return null;
      return state;
    } catch (_) {
      return null;
    }
  }

  /// 解析列表页（搜索结果、排行榜）里的作品条目
  ///
  /// 默认按缓存里的实体顺序输出，与页面展示顺序一致；同一作品重复出现时只保留第一个。
  /// [ranked] 为真时按页面上的排名数字排序并只留下榜作品：榜单页的缓存里除了
  /// 上榜作品，还夹着编辑推荐位等区块的作品，按缓存顺序输出会把没上榜的作品
  /// 也混进榜单。
  static List<KakuyomuWorkSummary> parseWorkList(String html, {bool ranked = false}) {
    final Map<String, dynamic>? state = apolloStateOf(html);
    if (state == null) return const <KakuyomuWorkSummary>[];
    final Map<String, int> ranks = ranked ? parseRankingOrder(html) : const <String, int>{};
    final List<KakuyomuWorkSummary> works = <KakuyomuWorkSummary>[];
    final Set<String> seen = <String>{};
    for (final MapEntry<String, dynamic> entry in state.entries) {
      if (!entry.key.startsWith('Work:')) continue;
      final Object? value = entry.value;
      if (value is! Map<String, dynamic>) continue;
      final String keyId = entry.key.substring('Work:'.length);
      final int? rank = ranks[keyId];
      if (ranks.isNotEmpty && rank == null) continue;
      final KakuyomuWorkSummary? work = _toWorkSummary(state, value, entry.key, rank: rank);
      if (work == null || !seen.add(work.id)) continue;
      works.add(work);
    }
    if (ranks.isNotEmpty) {
      works.sort((KakuyomuWorkSummary a, KakuyomuWorkSummary b) =>
          (a.rank ?? 1 << 30).compareTo(b.rank ?? 1 << 30));
    }
    return works;
  }

  /// 解析榜单页的名次：作品 ID → 名次
  ///
  /// 名次数字在每条榜单条目的 `RankingWorkBox_rank` 容器里，作品链接在同一
  /// 条目的兄弟容器里。页面上的作品链接还有导航、推荐位等来源，只能按
  /// 「名次容器 → 同条目内的作品链接」这样成对取，不能全局扫链接顺序。
  static Map<String, int> parseRankingOrder(String html) {
    final Map<String, int> ranks = <String, int>{};
    if (html.isEmpty) return ranks;
    final dom.Document document = html_parser.parse(html);
    final List<dom.Element> marks =
        document.querySelectorAll('[class*="RankingWorkBox_rank"]');
    for (final dom.Element mark in marks) {
      final int? rank = int.tryParse(mark.text.trim());
      if (rank == null) continue;
      final String? id = _rankedWorkIdOf(mark);
      if (id == null || ranks.containsKey(id)) continue;
      ranks[id] = rank;
    }
    return ranks;
  }

  /// 从名次容器往上找同一条榜单条目里的作品链接
  ///
  /// 条目内容容器开头是评论推荐位（`RankingWorkBox_reviews`），里面 EyeCatch
  /// 的链接指向评论者自己的作品，条目真正的作品在后面的 `RankingWorkBox_workCard`
  /// 里。取条目内第一个 /works/ 链接会把名次整体错配到推荐位上的那本书，
  /// 所以只在作品卡片里取。
  ///
  /// 名次容器与作品卡片是兄弟节点，往上翻几层就能覆盖：
  /// 名次与内容同层，或名次包在更内层的布局容器里。
  static String? _rankedWorkIdOf(dom.Element mark) {
    dom.Element? node = mark.parent;
    for (int depth = 0; depth < 4 && node != null; depth++) {
      // 只在「这一层恰好只有一张作品卡片」时取值：升到列表层会出现上百张，
      // 那时取第一个必然错配到榜首那本，继续往上翻即可
      final List<dom.Element> cards =
          node.querySelectorAll('[class*="RankingWorkBox_workCard"]');
      if (cards.length == 1) {
        final String? id = _workIdOf(
          cards.first.querySelector('a[href^="/works/"]')?.attributes['href'],
        );
        if (id != null) return id;
      }
      node = node.parent;
    }
    return null;
  }

  static String? _workIdOf(String? href) {
    if (href == null) return null;
    // 応募榜给相对路径 /works/…，受賞作区块给绝对地址 https://kakuyomu.jp/works/…，
    // 两种都要认，否则受賞作拿不到 id，点进去没反应
    final RegExpMatch? match = RegExp(r'/works/(\d+)').firstMatch(href);
    return match?.group(1);
  }

  /// 解析章节正文
  ///
  /// 站点把正文按段落放在 `.widget-episodeBody` 里，空段落用 `class="blank"` 标记，
  /// 读音标注放在 `<ruby>` 的 `<rt>` 里。阅读模式按行分段，所以这里一段一行，
  /// 空段落保留为空行。
  static String parseEpisodeBody(String html) {
    if (html.isEmpty) return '';
    final dom.Document document = html_parser.parse(html);
    final dom.Element? body = document.querySelector('.widget-episodeBody');
    if (body == null) return '';
    final List<String> lines = <String>[];
    final List<dom.Element> paragraphs = body.querySelectorAll('p');
    if (paragraphs.isEmpty) {
      final String text = _nodeText(body).trim();
      return text;
    }
    for (final dom.Element paragraph in paragraphs) {
      final String text = _nodeText(paragraph).replaceAll('\u00a0', ' ').trimRight();
      lines.add(text.trim());
    }
    // 去掉首尾多余的空行，中间的空行是作者的分段意图，原样保留
    while (lines.isNotEmpty && lines.first.isEmpty) {
      lines.removeAt(0);
    }
    while (lines.isNotEmpty && lines.last.isEmpty) {
      lines.removeLast();
    }
    return lines.join('\n');
  }

  /// 取实体引用指向的真实对象
  static Map<String, dynamic>? _deref(
    Map<String, dynamic> state,
    Object? value,
  ) {
    if (value is Map<String, dynamic>) {
      final Object? ref = value['__ref'];
      if (ref is String) {
        final Object? target = state[ref];
        return target is Map<String, dynamic> ? target : null;
      }
      return value;
    }
    return null;
  }

  static KakuyomuWorkSummary? _toWorkSummary(
    Map<String, dynamic> state,
    Map<String, dynamic> work,
    String key, {
    int? rank,
  }) {
    final String id = _asString(work['id']) ?? key.substring('Work:'.length);
    final String title = _asString(work['title']) ?? '';
    if (id.isEmpty || title.isEmpty) return null;
    final Map<String, dynamic>? author = _deref(state, work['author']);
    final String authorName = _asString(author?['activityName']) ??
        _asString(author?['name']) ??
        _asString(work['alternateAuthorName']) ??
        '作者不明';
    return KakuyomuWorkSummary(
      id: id,
      title: title,
      authorName: authorName,
      introduction: _asString(work['introduction']) ?? '',
      episodeCount: _asInt(work['publicEpisodeCount']),
      characterCount: _asInt(work['totalCharacterCount']),
      genreLabel: kakuyomuGenreLabel(_asString(work['genre'])),
      serialStatusLabel: kakuyomuSerialStatusLabel(_asString(work['serialStatus'])),
      updatedAt: _asDateTime(work['lastEpisodePublishedAt']),
      rank: rank,
    );
  }

  /// 把节点拼成纯文本
  ///
  /// `<rt>`/`<rp>` 是注音，读起来会重复，直接丢掉；`<br>` 视为换行。
  static String _nodeText(dom.Node node) {
    if (node is dom.Text) return node.text;
    if (node is! dom.Element) {
      final List<dom.Node> children = node.nodes;
      final StringBuffer buffer = StringBuffer();
      for (final dom.Node child in children) {
        buffer.write(_nodeText(child));
      }
      return buffer.toString();
    }
    final String? tag = node.localName;
    if (tag == 'rt' || tag == 'rp') return '';
    if (tag == 'br') return '\n';
    final StringBuffer buffer = StringBuffer();
    for (final dom.Node child in node.nodes) {
      buffer.write(_nodeText(child));
    }
    return buffer.toString();
  }

  static String? _asString(Object? value) {
    if (value is String && value.isNotEmpty) return value;
    return null;
  }

  static int _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? 0;
    return 0;
  }

  static DateTime? _asDateTime(Object? value) {
    if (value is! String || value.isEmpty) return null;
    return DateTime.tryParse(value)?.toLocal();
  }

  /// 页面 pageProps
  ///
  /// 书籍化作品挂在 props.pageProps 上，不在 Apollo 缓存里，这里单独取一层。
  static Map<String, dynamic>? pagePropsOf(String html) {
    if (html.isEmpty) return null;
    final dom.Document document = html_parser.parse(html);
    final dom.Element? script = document.querySelector('script#__NEXT_DATA__');
    final String? raw = script?.text;
    if (raw == null || raw.isEmpty) return null;
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final Object? props = decoded['props'];
      if (props is! Map<String, dynamic>) return null;
      final Object? pageProps = props['pageProps'];
      return pageProps is Map<String, dynamic> ? pageProps : null;
    } catch (_) {
      return null;
    }
  }

  /// 书籍化作品列表
  ///
  /// 站点把这一页的数据整块放在 pageProps.mediaFranchisedWorks 里，封面在
  /// thumbnail.src（webp / jpg 都在同一字段），分页信息在 pagerProps。
  static KakuyomuPublicationFeed parsePublicationList(String html, {int page = 1}) {
    final Map<String, dynamic>? pageProps = pagePropsOf(html);
    if (pageProps == null) {
      return KakuyomuPublicationFeed(
        publications: const <KakuyomuPublicationSummary>[],
        page: page,
        totalCount: 0,
        hasNextPage: false,
      );
    }
    final List<KakuyomuPublicationSummary> publications =
        <KakuyomuPublicationSummary>[];
    final Set<String> seen = <String>{};
    final Object? rawList = pageProps['mediaFranchisedWorks'];
    if (rawList is List) {
      for (final Object? entry in rawList) {
        final KakuyomuPublicationSummary? publication = _toPublication(entry);
        if (publication == null || !seen.add(publication.slug)) continue;
        publications.add(publication);
      }
    }
    int totalCount = publications.length;
    int currentPage = page;
    bool hasNextPage = false;
    final Object? pager = pageProps['pagerProps'];
    if (pager is Map<String, dynamic>) {
      totalCount = _asInt(pager['totalCount']);
      final int sitePage = _asInt(pager['currentPage']);
      if (sitePage > 0) currentPage = sitePage;
      final Object? info = pager['pageInfo'];
      if (info is Map<String, dynamic>) {
        hasNextPage = info['hasNextPage'] == true;
      }
    }
    return KakuyomuPublicationFeed(
      publications: publications,
      page: currentPage,
      totalCount: totalCount,
      hasNextPage: hasNextPage,
    );
  }

  /// 书籍化作品详情
  ///
  /// 同一份数据站点放了两个位置：详情页在 pageProps.query.mediaFranchisedWorkV2，
  /// 直接请求时也可能平铺在 pageProps 上，两处都认。
  static KakuyomuPublicationDetail? parsePublicationDetail(String html) {
    final Map<String, dynamic>? pageProps = pagePropsOf(html);
    if (pageProps == null) return null;
    Map<String, dynamic>? work;
    final Object? query = pageProps['query'];
    if (query is Map<String, dynamic>) {
      final Object? nested = query['mediaFranchisedWorkV2'];
      if (nested is Map<String, dynamic>) work = nested;
    }
    if (work == null) {
      final Object? flat = pageProps['mediaFranchisedWorkV2'];
      if (flat is Map<String, dynamic>) work = flat;
    }
    if (work == null) return null;

    final String id = _asString(work['id']) ?? '';
    final String slug = _asString(work['slug']) ?? '';
    final String title = _asString(work['title']) ?? '無題';
    if (id.isEmpty && slug.isEmpty) return null;

    // 原作：works 里带 title 的那一项就是 kakuyomu 上的连载作品，
    // 「単行本」这类条目只有 name 没有 title，跳过
    String sourceWorkId = '';
    String sourceWorkTitle = '';
    String sourceWorkAuthorName = '';
    int sourceWorkEpisodeCount = 0;
    final Object? works = work['works'];
    if (works is List) {
      for (final Object? entry in works) {
        if (entry is! Map<String, dynamic>) continue;
        final String? workId = _asString(entry['id']);
        final String? workTitle = _asString(entry['title']);
        if (workId == null || workTitle == null) continue;
        sourceWorkId = workId;
        sourceWorkTitle = workTitle;
        final Object? author = entry['author'];
        if (author is Map<String, dynamic>) {
          sourceWorkAuthorName =
              _asString(author['activityName']) ?? _asString(author['name']) ?? '';
        }
        sourceWorkEpisodeCount = _asInt(entry['publicEpisodeCount']);
        break;
      }
    }

    String coverUrl = '';
    final Object? thumbnail = work['thumbnail'];
    if (thumbnail is Map<String, dynamic>) {
      coverUrl = _asString(thumbnail['src']) ?? '';
    }

    // 相关书籍：结构与列表条目一致，去掉自己和重复项后留前 12 条
    final List<KakuyomuPublicationSummary> related =
        <KakuyomuPublicationSummary>[];
    final Object? relatedRaw = work['relatedMediaFranchisedWorksV2'];
    if (relatedRaw is List) {
      for (final Object? entry in relatedRaw) {
        final KakuyomuPublicationSummary? item = _toPublication(entry);
        if (item == null || item.slug == slug) continue;
        if (related.any(
          (KakuyomuPublicationSummary known) => known.slug == item.slug,
        )) {
          continue;
        }
        related.add(item);
        if (related.length >= 12) break;
      }
    }

    // 书目信息：出版社只给代码，レーベル 在 label.name 里
    String labelName = '';
    final Object? label = work['label'];
    if (label is Map<String, dynamic>) {
      labelName = _asString(label['name']) ?? '';
    }

    return KakuyomuPublicationDetail(
      id: id,
      slug: slug,
      kind: kakuyomuPublicationKindOf(work['kind']),
      title: title,
      catchphrase: _asString(work['catchphrase']) ?? '',
      introduction: _asString(work['introduction']) ?? '',
      coverUrl: coverUrl,
      coverBackgroundColor: _asString(work['coverBackgroundColor']) ?? '',
      authors: _publicationAuthorsOf(work['authors']),
      sourceWorkId: sourceWorkId,
      sourceWorkTitle: sourceWorkTitle,
      sourceWorkAuthorName: sourceWorkAuthorName,
      sourceWorkEpisodeCount: sourceWorkEpisodeCount,
      publisher: _asString(work['publisher']) ?? '',
      releasedAt: _asString(work['releasedAt']) ?? '',
      labelName: labelName,
      bookFormat: _asString(work['bookFormat']) ?? '',
      isbn: _asString(work['isbn']) ?? '',
      priceTag: _asString(work['priceTag']) ?? '',
      relatedPublications: related,
    );
  }

  /// 列表条目：slug 与标题缺一不可，封面缺了保留空串由界面兜底
  static KakuyomuPublicationSummary? _toPublication(Object? entry) {
    if (entry is! Map<String, dynamic>) return null;
    final String? slug = _asString(entry['slug']);
    final String? title = _asString(entry['title']);
    if (slug == null || title == null) return null;
    String coverUrl = '';
    final Object? thumbnail = entry['thumbnail'];
    if (thumbnail is Map<String, dynamic>) {
      coverUrl = _asString(thumbnail['src']) ?? '';
    }
    return KakuyomuPublicationSummary(
      id: _asString(entry['id']) ?? slug,
      slug: slug,
      kind: kakuyomuPublicationKindOf(entry['kind']),
      title: title,
      catchphrase: _asString(entry['catchphrase']) ?? '',
      coverUrl: coverUrl,
      authors: _publicationAuthorsOf(entry['authors']),
      releasedAt: _asString(entry['releasedAt']) ?? '',
    );
  }

  /// 作品页顶部那块「書籍化情報」
  ///
  /// 这块只出现在页面 HTML 的 Apollo 缓存里：Work 实体带 hasPublication 与
  /// publicMediaFranchisedWorks 的引用，实体本身的字段形状和书籍化列表一致，
  /// 直接复用 [_toPublication]。没出过书的作品返回空列表。
  static List<KakuyomuPublicationSummary> parseWorkPublications(
    String html, {
    String workId = '',
  }) {
    final Map<String, dynamic>? state = apolloStateOf(html);
    if (state == null) return const <KakuyomuPublicationSummary>[];
    Map<String, dynamic>? work;
    if (workId.isNotEmpty) {
      final Object? exact = state['Work:' + workId];
      if (exact is Map<String, dynamic>) work = exact;
    }
    if (work == null) {
      // 页面里只有一部作品时按类型兜底取
      for (final MapEntry<String, dynamic> entry in state.entries) {
        if (!entry.key.startsWith('Work:')) continue;
        final Object? value = entry.value;
        if (value is Map<String, dynamic> && value['hasPublication'] == true) {
          work = value;
          break;
        }
      }
    }
    if (work == null) return const <KakuyomuPublicationSummary>[];
    final Object? paged = work['publicMediaFranchisedWorks'];
    if (paged is! Map<String, dynamic>) {
      return const <KakuyomuPublicationSummary>[];
    }
    final Object? nodes = paged['nodes'];
    if (nodes is! List) return const <KakuyomuPublicationSummary>[];
    final List<KakuyomuPublicationSummary> publications =
        <KakuyomuPublicationSummary>[];
    final Set<String> seen = <String>{};
    for (final Object? node in nodes) {
      final Map<String, dynamic>? entity = _deref(state, node);
      final KakuyomuPublicationSummary? publication = _toPublication(entity);
      if (publication == null || !seen.add(publication.slug)) continue;
      publications.add(publication);
    }
    return publications;
  }

  /// 作者列表：列表页只有姓名，详情页多一个担当
  /// 作者作品每页条数（站点 /users/{screenName}/works 固定 50 部）
  static const int authorWorksPageSize = 50;

  /// 解析作者的作品列表页
  ///
  /// 页面把作者账号与作品都放进 Apollo 缓存，作品用 author 的 __ref 指回作者；
  /// 展示顺序另从页面的 /works/{id} 锚点取，缓存里的实体顺序不保证是站点顺序。
  /// 取不到作者账号时返回 null，交给界面走错误态。
  static KakuyomuAuthorWorks? parseAuthorWorks(
    String html, {
    int page = 1,
    String fallbackScreenName = '',
  }) {
    final Map<String, dynamic>? state = apolloStateOf(html);
    if (state == null) return null;

    // 页面顶部那位作者是缓存里唯一带 totalPublicWorks 的账号实体
    Map<String, dynamic>? profile;
    for (final Object? value in state.values) {
      if (value is! Map<String, dynamic>) continue;
      if (_asString(value['__typename']) != 'UserAccount') continue;
      if (_asInt(value['totalPublicWorks']) == null) continue;
      profile = value;
      break;
    }

    final String authorKey = _asString(profile?['id']) ?? '';
    final String screenName = _asString(profile?['name']) ?? fallbackScreenName;
    final String activityName =
        _asString(profile?['activityName']) ?? _asString(profile?['name']) ?? '';
    final int totalWorks = _asInt(profile?['totalPublicWorks']) ?? 0;

    final Map<String, Map<String, dynamic>> byId = <String, Map<String, dynamic>>{};
    for (final MapEntry<String, dynamic> entry in state.entries) {
      if (!entry.key.startsWith('Work:')) continue;
      final Object? value = entry.value;
      if (value is! Map<String, dynamic>) continue;
      if (authorKey.isNotEmpty) {
        final Object? author = value['author'];
        final String? ref =
            author is Map<String, dynamic> ? _asString(author['__ref']) : null;
        // 同一位作者的主页也可能夹着别人的作品（联动、选集），按 ref 过滤掉
        if (ref != 'UserAccount:' + authorKey) continue;
      }
      final String id = _asString(value['id']) ?? entry.key.replaceFirst('Work:', '');
      byId[id] = value;
    }
    if (byId.isEmpty) return null;

    final List<String> ordered = <String>[];
    final dom.Document document = html_parser.parse(html);
    for (final dom.Element anchor in document.querySelectorAll('a[href^="/works/"]')) {
      final String? id = _workIdOf(anchor.attributes['href']);
      if (id == null || !byId.containsKey(id) || ordered.contains(id)) continue;
      ordered.add(id);
    }
    for (final String id in byId.keys) {
      if (!ordered.contains(id)) ordered.add(id);
    }

    final List<KakuyomuAuthorWork> works = <KakuyomuAuthorWork>[];
    for (final String id in ordered) {
      final KakuyomuAuthorWork? work = _toAuthorWork(id, byId[id]!);
      if (work != null) works.add(work);
    }

    return KakuyomuAuthorWorks(
      screenName: screenName,
      activityName: activityName,
      totalWorks: totalWorks,
      works: works,
      page: page,
      hasNextPage: totalWorks > 0 && page * authorWorksPageSize < totalWorks,
    );
  }

  static KakuyomuAuthorWork? _toAuthorWork(String id, Map<String, dynamic> work) {
    final String title = (_asString(work['title']) ?? '').trim();
    if (title.isEmpty) return null;
    return KakuyomuAuthorWork(
      id: id,
      title: title,
      catchphrase: _asString(work['catchphrase']) ?? '',
      genreLabel: kakuyomuGenreLabel(_asString(work['genre'])),
      serialStatusLabel: kakuyomuSerialStatusLabel(_asString(work['serialStatus'])),
      episodeCount: _asInt(work['publicEpisodeCount']) ?? 0,
      characterCount: _asInt(work['totalCharacterCount']) ?? 0,
      publicationSlug: _publicationSlugOf(_asString(work['publicationEntryPath'])),
      updatedAt: _asDateTime(work['lastEpisodePublishedAt']),
    );
  }

  /// /publication/entry/{slug} 取最后一段，没有书籍化时为空
  static String _publicationSlugOf(String? path) {
    final String value = (path ?? '').trim();
    if (value.isEmpty) return '';
    final List<String> parts = value.split('/');
    return parts.isEmpty ? '' : parts.last.trim();
  }

  static List<KakuyomuPublicationAuthor> _publicationAuthorsOf(Object? authors) {
    if (authors is! List) return const <KakuyomuPublicationAuthor>[];
    final List<KakuyomuPublicationAuthor> result = <KakuyomuPublicationAuthor>[];
    for (final Object? entry in authors) {
      if (entry is! Map<String, dynamic>) continue;
      final String? name = _asString(entry['name']);
      if (name == null) continue;
      result.add(
        KakuyomuPublicationAuthor(
          name: name,
          role: _asString(entry['role']) ?? '',
          url: _asString(entry['url']) ?? '',
        ),
      );
    }
    return result;
  }
  /// 赛事总览（/contests）
  ///
  /// 页面把赛事分成两段：開催中在 #inSelectionContests，結果発表在
  /// #closedContestsList，两段卡片结构一样，只是已结束的多一行结果发表日期。
  /// 段内没有翻页。
  static KakuyomuContestFeed parseContestFeed(String html) {
    if (html.isEmpty) {
      return const KakuyomuContestFeed(
        opened: <KakuyomuContestSummary>[],
        closed: <KakuyomuContestSummary>[],
      );
    }
    final dom.Document document = html_parser.parse(html);
    return KakuyomuContestFeed(
      opened: _contestUnitsOf(
        document.querySelectorAll('#inSelectionContests .widget-contestUnit'),
        closed: false,
      ),
      closed: _contestUnitsOf(
        document.querySelectorAll('#closedContestsList .widget-contestUnit'),
        closed: true,
      ),
    );
  }

  /// 已结束赛事列表（/contests/closed）
  ///
  /// 这一页和 /contests 不是一套模板：站内改版后换成 CSS Modules 的卡片，
  /// 没有 widget-contestUnit 这类稳定类名，能靠的只有三件事——链接指向
  /// /contests/{slug}、卡片里有海报和 meta[itemprop=name]、下面一行写着
  /// 「2025年10月17日 結果発表！」。类名带 hash 会变，所以一律按结构认。
  /// 每页 40 场上下，页尾给 page=N 的翻页链接。
  static KakuyomuContestClosedFeed parseClosedContests(
    String html, {
    int page = 1,
  }) {
    if (html.isEmpty) {
      return KakuyomuContestClosedFeed(
        contests: const <KakuyomuContestSummary>[],
        page: page,
        hasNextPage: false,
      );
    }
    final dom.Document document = html_parser.parse(html);
    final List<KakuyomuContestSummary> contests = <KakuyomuContestSummary>[];
    final Set<String> seen = <String>{};
    for (final dom.Element anchor in document.querySelectorAll(
      'a[href*="/contests/"]',
    )) {
      final String slug = _contestSlugOf(anchor.attributes['href'] ?? '');
      // 翻页链接也指向 /contests/closed?page=N，slug 会解出 closed，不是赛事
      if (slug.isEmpty || slug == 'closed' || seen.contains(slug)) {
        continue;
      }
      final dom.Element? image = anchor.querySelector('img');
      final String title = _closedContestTitleOf(anchor, image);
      if (title.isEmpty) {
        // 既没有赛事名也没有海报的链接是版面里的其它入口，不是赛事卡片
        continue;
      }
      seen.add(slug);
      contests.add(
        KakuyomuContestSummary(
          slug: slug,
          title: title,
          catchphrase: '',
          description: _metaContentOf(anchor, 'description'),
          coverUrl: _imageSourceOf(image),
          workCount: 0,
          statusLabels: const <String>[],
          closedNote: _closedNoteOf(anchor),
          closed: true,
        ),
      );
    }
    return KakuyomuContestClosedFeed(
      contests: contests,
      page: page,
      hasNextPage: _hasClosedNextPage(document, page),
    );
  }

  /// 已结束赛事卡片的赛事名：先看 meta[itemprop=name]，没有就退回海报 alt
  static String _closedContestTitleOf(dom.Element card, dom.Element? image) {
    final String meta = _metaContentOf(card, 'name');
    if (meta.isNotEmpty) {
      return meta;
    }
    return image == null ? '' : _attributeOf(image, 'alt');
  }

  /// 卡片下那行「2025年10月17日 結果発表！」
  ///
  /// 取含結果発表且最短的一段文字，免得把整张卡片的文案都拖进来
  static String _closedNoteOf(dom.Element card) {
    String note = '';
    for (final dom.Element element in card.querySelectorAll('div')) {
      final String text = _elementText(element);
      if (!text.contains('結果発表')) {
        continue;
      }
      if (note.isEmpty || text.length < note.length) {
        note = text;
      }
    }
    return note;
  }

  /// 页尾是否有比当前页更大的 page 链接
  static bool _hasClosedNextPage(dom.Document document, int page) {
    for (final dom.Element anchor in document.querySelectorAll(
      'a[href*="/contests/closed"]',
    )) {
      final String href = anchor.attributes['href'] ?? '';
      final RegExpMatch? match = RegExp(r'[?&]page=(\d+)').firstMatch(href);
      if (match == null) {
        continue;
      }
      final int value = int.tryParse(match.group(1) ?? '') ?? 0;
      if (value > page) {
        return true;
      }
    }
    return false;
  }

  static List<KakuyomuContestSummary> _contestUnitsOf(
    List<dom.Element> units, {
    required bool closed,
  }) {
    final List<KakuyomuContestSummary> result = <KakuyomuContestSummary>[];
    final Set<String> seen = <String>{};
    for (final dom.Element unit in units) {
      final KakuyomuContestSummary? contest = _toContest(unit, closed: closed);
      if (contest == null || !seen.add(contest.slug)) {
        continue;
      }
      result.add(contest);
    }
    return result;
  }

  static KakuyomuContestSummary? _toContest(
    dom.Element unit, {
    required bool closed,
  }) {
    final String slug = _contestSlugOf(_metaContentOf(unit, 'location'));
    if (slug.isEmpty) {
      return null;
    }
    final String metaTitle = _metaContentOf(unit, 'name');
    final String title = metaTitle.isNotEmpty
        ? metaTitle
        : _elementText(unit.querySelector('.widget-contestUnit-title'));
    if (title.isEmpty) {
      return null;
    }
    final List<String> statusLabels = <String>[];
    final List<dom.Element> labelNodes = unit.querySelectorAll(
      '.widget-eventStatusLabel-inApplication, .widget-eventStatusLabel-inSelection',
    );
    for (final dom.Element label in labelNodes) {
      final String text = _elementText(label);
      if (text.isNotEmpty) {
        statusLabels.add(text);
      }
    }
    // 応募受付中的比赛同时挂着 応募受付中 与 選考中 两行，站点靠样式只显示
    // 前者，这里也只留第一条，别在卡片上并排挂两个状态
    if (statusLabels.length > 1) {
      statusLabels.removeRange(1, statusLabels.length);
    }
    return KakuyomuContestSummary(
      slug: slug,
      title: title,
      catchphrase:
          _elementText(unit.querySelector('.widget-contestUnit-message-catchphrase')),
      description: _metaContentOf(unit, 'description'),
      coverUrl: _imageSourceOf(unit.querySelector('img[itemprop="image"]')),
      workCount: _countOf(
        _elementText(unit.querySelector('.widget-contestUnit-appliedWorkCount-count')),
      ),
      statusLabels: statusLabels,
      closedNote: _elementText(unit.querySelector('.widget-contestUnit-closedAt')),
      closed: closed,
    );
  }

  /// 赛事作品榜
  ///
  /// 这一页不是 Next.js 的数据页，作品条目就是普通 HTML：名次在
  /// widget-workBox-rank，书名在标题链接的 title 属性里（页面文本会被省略号
  /// 截断），参赛宣传语在 widget-workBox-catchphrase。部門与排序是两个下拉，
  /// 每页固定 100 个名次。
  static KakuyomuContestWorkFeed parseContestWorks(
    String html, {
    String slug = '',
    int page = 1,
  }) {
    if (html.isEmpty) {
      return KakuyomuContestWorkFeed(
        slug: slug,
        title: '',
        categories: <KakuyomuContestCategory>[],
        works: <KakuyomuContestWork>[],
        page: page,
        hasNextPage: false,
      );
    }
    final dom.Document document = html_parser.parse(html);
    final List<KakuyomuContestWork> works = <KakuyomuContestWork>[];
    final Set<String> seen = <String>{};
    int lastRank = 0;
    // 名次表都挂在 #appliedWorksList 里，先按容器取，取不到再退回全页
    List<dom.Element> boxes =
        document.querySelectorAll('#appliedWorksList .widget-workBox');
    if (boxes.isEmpty) {
      boxes = document.querySelectorAll('.widget-workBox');
    }
    // 応募作品榜只有还在応募的赛事才有：选考中的赛事放的是ノミネート作品，
    // 公布结果后放的是受賞作名单，两种页面一个 widget-workBox 都没有。
    // 不认这两种结构，页面就整屏空白，只剩一句「站点结构已调整」。
    if (boxes.isEmpty) {
      return _nominatedOrAwardedFeed(document, slug: slug, page: page);
    }
    for (final dom.Element box in boxes) {
      final dom.Element? link =
          box.querySelector('.widget-workBox-work .widget-workBox-titleLabel');
      if (link == null) {
        continue;
      }
      final String? id = _workIdOf(link.attributes['href']);
      if (id == null || !seen.add(id)) {
        continue;
      }
      final String rawTitle = _attributeOf(link, 'title');
      final String title = rawTitle.isNotEmpty ? rawTitle : _elementText(link);
      if (title.isEmpty) {
        continue;
      }
      final int rank =
          int.tryParse(_elementText(box.querySelector('.widget-workBox-rank'))) ??
              (lastRank + 1);
      lastRank = rank;
      final dom.Element? authorLink =
          box.querySelector('.widget-workBox-authorLabel');
      // 「最新」角标挂在标题旁，提示原文放在 data-ui-tooltip-label
      final dom.Element? freshTag =
          box.querySelector('.widget-workIcons-update');
      works.add(
        KakuyomuContestWork(
          id: id,
          title: title,
          authorName: _elementText(authorLink),
          authorScreenName: _userScreenNameOf(authorLink?.attributes['href']),
          catchphrase:
              _elementText(box.querySelector('.widget-workBox-catchphrase-title')),
          reviewPoints: _elementText(box.querySelector('.widget-work-reviewPoints')),
          genreLabel: _elementText(box.querySelector('.widget-workBox-genre')),
          statusLabel: _elementText(box.querySelector('.widget-workBox-statusLabel')),
          episodeCount: _countOf(
            _elementText(box.querySelector('.widget-workBox-episodeCount')),
          ),
          rank: rank,
          updatedAt:
              _dateTimeOf(box.querySelector('time[itemprop="dateModified"]')),
          freshNote: freshTag == null
              ? ''
              : _attributeOf(freshTag, 'data-ui-tooltip-label'),
        ),
      );
    }
    return KakuyomuContestWorkFeed(
      slug: slug,
      title: _contestTitleOf(document),
      categories: _contestCategoriesOf(document),
      works: works,
      page: page,
      hasNextPage: document.querySelector('.widget-pagerNext') != null,
      workCount: _countOf(
        _elementText(document.querySelector('#contestHeader-appliedWorkCount-count')),
      ),
    );
  }

  /// 应募作品榜缺席时，按站点实际给的页面回退解析
  ///
  /// 选考中的赛事只放提名作品（#nominatedWorksList 里一列 widget-workCatchphrase），
  /// 公布结果的赛事放的是按奖项排的 .prize 区块。两种都没有名次，序号只代表
  /// 页面顺序，所以不能按名次榜那套文案展示。
  static KakuyomuContestWorkFeed _nominatedOrAwardedFeed(
    dom.Document document, {
    required String slug,
    required int page,
  }) {
    // 公布结果的赛事页往往还留着当初的提名列表，受賞作才是这一页的主角，
    // 所以先收受賞作，收不到再看提名作品
    List<KakuyomuContestWork> works = _awardedWorksOf(document);
    KakuyomuContestBoardKind kind = KakuyomuContestBoardKind.awarded;
    if (works.isEmpty) {
      works = _nominatedWorksOf(document);
      kind = KakuyomuContestBoardKind.nominated;
    }
    return KakuyomuContestWorkFeed(
      slug: slug,
      title: _contestTitleOf(document),
      categories: _contestCategoriesOf(document),
      works: works,
      page: page,
      hasNextPage: document.querySelector('.widget-pagerNext') != null,
      workCount: _countOf(
        _elementText(document.querySelector('#contestHeader-appliedWorkCount-count')),
      ),
      // 两种结构都没解析到时退回名次榜口径，交给界面走空态，别乱标类型
      boardKind: works.isEmpty ? KakuyomuContestBoardKind.applied : kind,
    );
  }

  /// ノミネート作品列表（选考中的赛事页）
  static List<KakuyomuContestWork> _nominatedWorksOf(dom.Document document) {
    List<dom.Element> boxes =
        document.querySelectorAll('#nominatedWorksList .widget-workCatchphrase');
    if (boxes.isEmpty) {
      boxes = document.querySelectorAll('.widget-workCatchphrase');
    }
    final List<KakuyomuContestWork> works = <KakuyomuContestWork>[];
    final Set<String> seen = <String>{};
    for (final dom.Element box in boxes) {
      final dom.Element? link =
          box.querySelector('.widget-workCatchphrase-titleLabel');
      if (link == null) {
        continue;
      }
      final String? id = _workIdOf(link.attributes['href']);
      if (id == null || !seen.add(id)) {
        continue;
      }
      // 书名前后带空白的情况不少，空标题不进列表
      final String title = _elementText(link).trim();
      if (title.isEmpty) {
        continue;
      }
      final dom.Element? authorLink =
          box.querySelector('.widget-workCatchphrase-authorLabel');
      works.add(
        KakuyomuContestWork(
          id: id,
          title: title,
          authorName: _elementText(authorLink),
          authorScreenName: _userScreenNameOf(authorLink?.attributes['href']),
          catchphrase:
              _elementText(box.querySelector('.widget-catchphrase-title')),
          reviewPoints: '',
          genreLabel: '',
          statusLabel: '',
          episodeCount: 0,
          // 站点写明「掲載の並びは応募順」，序号就按页面顺序给
          rank: works.length + 1,
          updatedAt: null,
          freshNote: '',
        ),
      );
    }
    return works;
  }

  /// 受賞作名单（公布结果的赛事页）
  static List<KakuyomuContestWork> _awardedWorksOf(dom.Document document) {
    // 受賞作区块要么在 #result 里，要么直接挂在 #contest-body 下，都试一遍
    final List<dom.Element?> scopes = <dom.Element?>[
      document.querySelector('#result'),
      document.querySelector('#contest-body'),
      document.body,
    ];
    for (final dom.Element? scope in scopes) {
      if (scope == null) {
        continue;
      }
      final List<KakuyomuContestWork> works = _prizeWorksOf(scope);
      if (works.isNotEmpty) return works;
    }
    return <KakuyomuContestWork>[];
  }

  /// 受賞作页面按文档顺序走一遍：h2/h3/h4 换奖名，.prize-bumon 换部門，
  /// 碰到 .prize 或 .block 就收一条，奖项与部門拼成条目上的标签
  ///
  /// 站点有两套受賞作排版，同一页里还会混着用：
  /// 新的把一个奖排成 section.prize，作品名挂 .prize-title，一条一区块；
  /// 旧的把奖名或部門名放在 h3，作品塞进 .block，一个 h3 底下连着好几部作品
  /// （作品名挂 h4.title，宣传语 .catch，作者 .author）。只认 .prize-title
  /// 会把旧排版整块漏掉——第10、11回カクヨムコンテスト的百来部受賞作就是
  /// 这么丢的，页面上只剩几条新排版条目。
  static List<KakuyomuContestWork> _prizeWorksOf(dom.Element scope) {
    final List<KakuyomuContestWork> works = <KakuyomuContestWork>[];
    final Set<String> seen = <String>{};
    String award = '';
    String bumon = '';
    // .prize 在页面上是 section，prize-bumon 是 div，block 是旧排版的条目，
    // 所以不限定标签；类选择器只认 class 里的完整 token
    final List<dom.Element> elements = scope.querySelectorAll(
      'h2, h3, h4, .prize-bumon, .block, .prize',
    );
    for (final dom.Element element in elements) {
      final String name = element.localName ?? '';
      if (name == 'h2' || name == 'h3' || name == 'h4') {
        // 作品标题本身也是 h4：新排版叫 prize-title，旧排版叫 title；
        // 「結果発表」这类版块标题带 result-txt，都不是奖名
        if (element.classes.contains('prize-title') ||
            element.classes.contains('title') ||
            element.classes.contains('result-txt')) {
          continue;
        }
        final String text = _elementText(element);
        if (text.isNotEmpty) {
          award = text;
          // 换奖名时部門跟着清掉，免得串到上一个奖的部門
          bumon = '';
        }
        continue;
      }
      if (element.classes.contains('prize-bumon')) {
        final String text = _elementText(element);
        if (text.isNotEmpty) bumon = text;
        continue;
      }
      if (element.classes.contains('block')) {
        final KakuyomuContestWork? work = _legacyPrizeWorkOf(
          element,
          award: award,
          bumon: bumon,
        );
        if (work == null || !seen.add(work.id.isEmpty ? work.title : work.id)) {
          continue;
        }
        works.add(
          KakuyomuContestWork(
            id: work.id,
            title: work.title,
            authorName: work.authorName,
            authorScreenName: work.authorScreenName,
            catchphrase: work.catchphrase,
            reviewPoints: '',
            genreLabel: '',
            statusLabel: '',
            episodeCount: 0,
            rank: works.length + 1,
            updatedAt: null,
            freshNote: '',
            awardLabel: work.awardLabel,
          ),
        );
        continue;
      }
      final String title = _elementText(element.querySelector('.prize-title'));
      if (title.isEmpty) {
        continue;
      }
      final dom.Element? link = _prizeWorkLinkOf(element);
      final String? id = _workIdOf(link?.attributes['href']);
      if (!seen.add(id ?? title)) {
        continue;
      }
      final dom.Element? authorLink = element.querySelector('.prize-author a');
      final List<String> labels = <String>[
        if (award.isNotEmpty) award,
        if (bumon.isNotEmpty) bumon,
      ];
      works.add(
        KakuyomuContestWork(
          id: id ?? '',
          title: title,
          authorName: _elementText(authorLink),
          authorScreenName: _userScreenNameOf(authorLink?.attributes['href']),
          catchphrase:
              _elementText(element.querySelector('.prize-catchphrase')),
          reviewPoints: '',
          genreLabel: '',
          statusLabel: '',
          episodeCount: 0,
          rank: works.length + 1,
          updatedAt: null,
          freshNote: '',
          awardLabel: labels.join(' · '),
        ),
      );
    }
    return works;
  }

  /// 旧排版的一块受賞作（`.prize .block`）
  ///
  /// 作品名在 h4.title，宣传语在 .catch，作者在 .author 且文本带「著者＝」
  /// 前缀，所以作者名只取链接本身。写着「該当なし」的区块没有作品标题，
  /// 返回 null 让调用方跳过，别在榜上留一条空作品。
  static KakuyomuContestWork? _legacyPrizeWorkOf(
    dom.Element block, {
    required String award,
    required String bumon,
  }) {
    final dom.Element? titleElement =
        block.querySelector('h4.title') ?? block.querySelector('.title');
    final String title = _elementText(titleElement);
    if (title.isEmpty) {
      return null;
    }
    final dom.Element? link = _firstWorkAnchor(titleElement) ??
        _firstWorkAnchor(block.querySelector('.catch')) ??
        _firstWorkAnchor(block.querySelector('.readButton')) ??
        _firstWorkAnchor(block);
    final dom.Element? authorLink = block.querySelector('.author a');
    final List<String> labels = <String>[
      if (award.isNotEmpty) award,
      if (bumon.isNotEmpty) bumon,
    ];
    return KakuyomuContestWork(
      id: _workIdOf(link?.attributes['href']) ?? '',
      title: title,
      authorName: _elementText(authorLink),
      authorScreenName: _userScreenNameOf(authorLink?.attributes['href']),
      catchphrase: _elementText(block.querySelector('.catch')),
      reviewPoints: '',
      genreLabel: '',
      statusLabel: '',
      episodeCount: 0,
      rank: 0,
      updatedAt: null,
      freshNote: '',
      awardLabel: labels.join(' · '),
    );
  }

  /// 区块里第一个能解出作品 id 的链接
  ///
  /// 宣传语、作品名、阅读按钮都指向同一部作品，但旧排版的宣传语常被注释掉，
  /// 得逐个回退着找
  static dom.Element? _firstWorkAnchor(dom.Element? scope) {
    if (scope == null) {
      return null;
    }
    if ((scope.localName ?? '') == 'a' &&
        _workIdOf(scope.attributes['href']) != null) {
      return scope;
    }
    for (final dom.Element anchor in scope.querySelectorAll('a')) {
      if (_workIdOf(anchor.attributes['href']) != null) {
        return anchor;
      }
    }
    return null;
  }

  /// 受賞作里指的到作品页的链接
  ///
  /// 宣传语、作品名、阅读按钮通常都指向同一部作品，但不同赛事只给其中一两处，
  /// 按顺序取第一个能解出作品 id 的，避免拿到 /users/ 这类非作品链接
  static dom.Element? _prizeWorkLinkOf(dom.Element element) {
    const List<String> selectors = <String>[
      '.prize-catchphrase a',
      '.prize-title a',
      '.prize-readButton a',
      '.prize-workInfo a',
    ];
    for (final String selector in selectors) {
      for (final dom.Element anchor in element.querySelectorAll(selector)) {
        if (_workIdOf(anchor.attributes['href']) != null) {
          return anchor;
        }
      }
    }
    return element.querySelector('.prize-catchphrase a') ??
        element.querySelector('.prize-title a');
  }

  /// 赛事要项（/contests/{slug}/detail）
  ///
  /// 这一页是完整的応募要項，不再是列表页：页头有応募数、受付期間与状态标签，
  /// 正文先给募集部門的表，再按 h3 一段段排章节（賞・賞金等、スケジュール…）。
  /// 章节既没有固定顺序也没有固定数量，只能照页面给的顺序搬。
  static KakuyomuContestDetail parseContestDetail(
    String html, {
    String slug = '',
  }) {
    if (html.isEmpty) {
      return KakuyomuContestDetail.empty(slug: slug);
    }
    final dom.Document document = html_parser.parse(html);
    final String title = _elementText(
      document.querySelector('#contestHeader-title'),
    );

    final List<String> statusLabels = <String>[];
    for (final dom.Element label in document.querySelectorAll(
      '.widget-eventStatusLabel-inApplication, .widget-eventStatusLabel-inSelection',
    )) {
      final String text = _elementText(label);
      if (text.isNotEmpty && !statusLabels.contains(text)) {
        statusLabels.add(text);
      }
    }
    if (statusLabels.length > 1) {
      statusLabels.removeRange(1, statusLabels.length);
    }

    final List<KakuyomuContestMeta> metas = <KakuyomuContestMeta>[];
    for (final dom.Element row in document.querySelectorAll(
      '#contestHeader-data > div',
    )) {
      final String label = _elementText(row.querySelector('dt'));
      final String value = _spacedChildTextOf(row.querySelector('dd'));
      if (label.isEmpty || value.isEmpty) {
        continue;
      }
      final dom.Element? tooltip = row.querySelector(
        'dd b[data-ui-tooltip-label]',
      );
      metas.add(
        KakuyomuContestMeta(
          label: label,
          value: value,
          // 受付期間正文写「44日後 終了」，绝对截止时间挂在悬停提示里
          note: tooltip == null
              ? ''
              : (tooltip.attributes['data-ui-tooltip-label'] ?? '').trim(),
        ),
      );
    }

    // 正文都包在 #contest-body 里，#contestMain-inner 只是外层，章节要按内层切
    final dom.Element? main =
        document.querySelector('#contest-body') ??
        document.querySelector('#contestMain-inner');
    final String headline = _elementText(
      document.querySelector('#contestMain-inner h2'),
    ).replaceAll('\n', ' ');

    final List<String> intro = <String>[];
    for (final dom.Element paragraph
        in document.querySelectorAll('#contestMain-inner p.lead-message')) {
      final String text = _blockTextOf(paragraph);
      if (text.isNotEmpty) {
        intro.add(text);
      }
    }

    final List<KakuyomuContestDepartment> departments =
        <KakuyomuContestDepartment>[];
    int departmentIndex = 0;
    for (final dom.Element item
        in document.querySelectorAll('#recruitmentDepartment-list dl')) {
      final String name = _elementText(item.querySelector('dt'));
      if (name.isEmpty) {
        continue;
      }
      departmentIndex += 1;
      departments.add(
        KakuyomuContestDepartment(
          name: name,
          description: _blockTextOf(item.querySelector('dd')),
          // 部門顺序就是作品榜下拉里 contest_category_number 的顺序（総合记 0），
          // 页面上没有直接写出编号，只能按顺序对
          categoryNumber: departmentIndex,
        ),
      );
    }

    // 章节按 h3 切，h4 与段落、列表、表格都算本章正文；
    // 第一个 h3 之前的募集部門、合作方链接这些块不计入章节
    final List<KakuyomuContestSection> sections = <KakuyomuContestSection>[];
    String sectionTitle = '';
    List<String> sectionLines = <String>[];
    if (main != null) {
      for (final dom.Element child in main.children) {
        final String tag = child.localName ?? '';
        if (tag == 'h3') {
          if (sectionTitle.isNotEmpty) {
            sections.add(
              KakuyomuContestSection(title: sectionTitle, lines: sectionLines),
            );
          }
          sectionTitle = _elementText(child);
          sectionLines = <String>[];
          continue;
        }
        if (sectionTitle.isEmpty) {
          continue;
        }
        sectionLines.addAll(_blockLinesOf(child));
      }
      if (sectionTitle.isNotEmpty) {
        sections.add(
          KakuyomuContestSection(title: sectionTitle, lines: sectionLines),
        );
      }
    }

    return KakuyomuContestDetail(
      slug: slug,
      title: title,
      headline: headline,
      coverUrl: _imageSourceOf(
        document.querySelector('#contestHeader-mainImage img'),
      ),
      intro: intro,
      statusLabels: statusLabels,
      metas: metas,
      departments: departments,
      sections: sections,
    );
  }

  /// 要项正文的一个块压成若干行
  ///
  /// 列表一项一行并加「・」，表格一行一条、单元格用「：」连起来，
  /// 其余按段落走；这样界面里一行行排下去不用再猜结构。
  static List<String> _blockLinesOf(dom.Element element) {
    final String tag = element.localName ?? '';
    final List<String> lines = <String>[];
    if (tag == 'ul' || tag == 'ol') {
      for (final dom.Element item in element.querySelectorAll('li')) {
        final String text = _blockTextOf(item);
        if (text.isNotEmpty) {
          lines.add('・' + text.replaceAll('\n', ' '));
        }
      }
      return lines;
    }
    if (tag == 'table') {
      for (final dom.Element row in element.querySelectorAll('tr')) {
        final List<String> cells = <String>[];
        for (final dom.Element cell in row.querySelectorAll('th, td')) {
          final String text = _blockTextOf(cell).replaceAll('\n', ' ').trim();
          if (text.isNotEmpty) {
            cells.add(text);
          }
        }
        if (cells.isNotEmpty) {
          lines.add(cells.join('：'));
        }
      }
      return lines;
    }
    final String text = _blockTextOf(element);
    if (text.isNotEmpty) {
      lines.add(text);
    }
    return lines;
  }

  /// 把节点按块级标签切成多行文本
  ///
  /// 和 _nodeText 的区别是这里 p、div、li 这些块级元素前后都断开，
  /// 否则整段要项会挤成一行。
  static String _blockTextOf(dom.Element? element) {
    if (element == null) {
      return '';
    }
    final StringBuffer buffer = StringBuffer();
    _writeBlockText(element, buffer);
    final List<String> lines = <String>[];
    for (final String raw in buffer.toString().split('\n')) {
      final String line = raw
          .replaceAll(RegExp(r'[\t\u3000 ]+'), ' ')
          .replaceAll('\u00a0', ' ')
          .trim();
      if (line.isNotEmpty) {
        lines.add(line);
      }
    }
    return lines.join('\n');
  }

  static void _writeBlockText(dom.Node node, StringBuffer buffer) {
    if (node is dom.Text) {
      buffer.write(node.text);
      return;
    }
    if (node is! dom.Element) {
      for (final dom.Node child in node.nodes) {
        _writeBlockText(child, buffer);
      }
      return;
    }
    final String tag = node.localName ?? '';
    // 注音与脚本读起来是重复或噪声，直接丢
    if (tag == 'rt' || tag == 'rp' || tag == 'script' || tag == 'style') {
      return;
    }
    if (tag == 'br') {
      buffer.write('\n');
      return;
    }
    final bool block = _blockTags.contains(tag);
    if (block) {
      buffer.write('\n');
    }
    for (final dom.Node child in node.nodes) {
      _writeBlockText(child, buffer);
    }
    if (block) {
      buffer.write('\n');
    }
  }

  static const Set<String> _blockTags = <String>{
    'p',
    'div',
    'li',
    'dt',
    'dd',
    'tr',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'ul',
    'ol',
    'dl',
    'table',
    'section',
    'blockquote',
    'aside',
  };

  /// 子节点文本按空格拼起来
  ///
  /// 页头数据是「12,231<span>作品</span>」这种拆开的写法，直接取整段文本会粘成
  /// 「12,231作品」，按子节点拼一下更像话。
  static String _spacedChildTextOf(dom.Element? element) {
    if (element == null) {
      return '';
    }
    final List<String> parts = <String>[];
    for (final dom.Node node in element.nodes) {
      final String raw;
      if (node is dom.Text) {
        raw = node.text;
      } else if (node is dom.Element) {
        raw = _elementText(node);
      } else {
        raw = '';
      }
      final String text = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (text.isNotEmpty) {
        parts.add(text);
      }
    }
    if (parts.isEmpty) {
      return _elementText(element);
    }
    return parts.join(' ');
  }

  /// 部門选项
  ///
  /// 站点现在把部門做成下拉：#filter-categories 里是 select > option，地址带
  /// contest_category_number=N 挂在 value 上，総合 那一项不带参数记成 0；
  /// 老版本是一串 li > a 页签，两种都认。顺序就是编号顺序。
  static List<KakuyomuContestCategory> _contestCategoriesOf(dom.Document document) {
    final List<KakuyomuContestCategory> categories = <KakuyomuContestCategory>[];
    // 部門现在是 select 下拉，文案在 option 里、地址在 value 上；老版本是
    // ul > li > a 页签。两套都认，否则改版后只剩一个総合。
    final List<dom.Element> options = <dom.Element>[
      ...document.querySelectorAll('#filter-categories select option'),
      ...document.querySelectorAll('#filter-categories ul li a'),
    ];
    for (final dom.Element anchor in options) {
      final String label = _elementText(anchor);
      if (label.isEmpty) {
        continue;
      }
      final String href = _attributeOf(anchor, 'href');
      final int number = _categoryNumberOf(
        href.isNotEmpty ? href : _attributeOf(anchor, 'value'),
      );
      bool duplicated = false;
      for (final KakuyomuContestCategory existing in categories) {
        if (existing.number == number) {
          duplicated = true;
          break;
        }
      }
      if (duplicated) {
        continue;
      }
      categories.add(KakuyomuContestCategory(number: number, label: label));
    }
    if (categories.isEmpty) {
      categories.add(const KakuyomuContestCategory(number: 0, label: '総合'));
    }
    categories.sort(
      (KakuyomuContestCategory a, KakuyomuContestCategory b) =>
          a.number.compareTo(b.number),
    );
    return categories;
  }

  static int _categoryNumberOf(String value) {
    if (value.isEmpty) {
      return 0;
    }
    const String key = 'contest_category_number=';
    final int index = value.indexOf(key);
    if (index < 0) {
      return 0;
    }
    final String rest = value.substring(index + key.length);
    final RegExpMatch? match = RegExp(r'^\d+').firstMatch(rest);
    if (match == null) {
      return 0;
    }
    return int.tryParse(match.group(0) ?? '') ?? 0;
  }

  static String _contestTitleOf(dom.Document document) {
    final String header = _elementText(document.querySelector('#contestHeader-title'));
    if (header.isNotEmpty) {
      return header;
    }
    String title = _elementText(document.querySelector('title'));
    if (title.isEmpty) {
      return '';
    }
    // 页面标题形如「カクヨムコンテスト12 週間ランキング - カクヨム」，只留赛事名
    final int dash = title.lastIndexOf(' - ');
    if (dash > 0) {
      title = title.substring(0, dash);
    }
    for (final String suffix in <String>[' 週間ランキング', ' 新着順']) {
      if (title.endsWith(suffix)) {
        title = title.substring(0, title.length - suffix.length);
      }
    }
    return title.trim();
  }

  static String _elementText(dom.Element? element) {
    if (element == null) {
      return '';
    }
    return _nodeText(element).replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String _attributeOf(dom.Element element, String name) {
    return (element.attributes[name] ?? '').trim();
  }

  static String _metaContentOf(dom.Element scope, String property) {
    final dom.Element? meta = scope.querySelector('meta[itemprop="$property"]');
    if (meta == null) {
      return '';
    }
    return (meta.attributes['content'] ?? '').trim();
  }

  static String _imageSourceOf(dom.Element? image) {
    if (image == null) {
      return '';
    }
    final String src = (image.attributes['src'] ?? '').trim();
    if (src.isNotEmpty) {
      return _absoluteImageUrl(src);
    }
    return _absoluteImageUrl((image.attributes['data-original'] ?? '').trim());
  }

  /// 老赛事的海报挂在站内，给的是 `/images/contests/xxx/main.jpg` 这种相对地
  /// 址；直接当网络地址用会因为缺主机名取不到字节，界面上只剩一块灰和点按重
  /// 试。这里统一补成绝对地址，取图逻辑不用再猜原始页面。
  static String _absoluteImageUrl(String url) {
    if (url.isEmpty) {
      return '';
    }
    if (url.startsWith('//')) {
      return 'https:$url';
    }
    if (url.startsWith('/')) {
      return 'https://kakuyomu.jp$url';
    }
    return url;
  }

  static int _countOf(String text) {
    if (text.isEmpty) {
      return 0;
    }
    return int.tryParse(text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
  }

  static String _contestSlugOf(String url) {
    if (url.isEmpty) {
      return '';
    }
    const String key = '/contests/';
    final int index = url.indexOf(key);
    if (index < 0) {
      return '';
    }
    String rest = url.substring(index + key.length);
    final int query = rest.indexOf('?');
    if (query >= 0) {
      rest = rest.substring(0, query);
    }
    final int slash = rest.indexOf('/');
    if (slash >= 0) {
      rest = rest.substring(0, slash);
    }
    return rest.trim();
  }

  static String _userScreenNameOf(String? href) {
    if (href == null || href.isEmpty) {
      return '';
    }
    const String key = '/users/';
    final int index = href.indexOf(key);
    if (index < 0) {
      return '';
    }
    String rest = href.substring(index + key.length).trim();
    // 绝对地址或带查询串时只留账号名本身
    final RegExpMatch? cut = RegExp(r'[/?#]').firstMatch(rest);
    if (cut != null) {
      rest = rest.substring(0, cut.start);
    }
    return rest;
  }

  static DateTime? _dateTimeOf(dom.Element? element) {
    if (element == null) {
      return null;
    }
    final String raw = (element.attributes['datetime'] ?? '').trim();
    if (raw.isEmpty) {
      return null;
    }
    return DateTime.tryParse(raw)?.toLocal();
  }

  /// 自主企划总览（/user_events）
  ///
  /// 页面分两段：`#userEvents-inProgress` 是開催中，一次给全几百条；
  /// `#userEvents-ended` 在首页只放最近的几条，全部已结束的企划要走
  /// /user_events/closed。两段卡片结构一样，只有状态标签和截止行不同。
  static KakuyomuUserEventFeed parseUserEvents(String html) {
    if (html.isEmpty) {
      return const KakuyomuUserEventFeed(
        opened: <KakuyomuUserEventSummary>[],
        ended: <KakuyomuUserEventSummary>[],
      );
    }
    final dom.Document document = html_parser.parse(html);
    return KakuyomuUserEventFeed(
      opened: _userEventUnitsOf(
        document.querySelector('#userEvents-inProgress'),
        ended: false,
      ),
      ended: _userEventUnitsOf(
        document.querySelector('#userEvents-ended'),
        ended: true,
      ),
    );
  }

  /// 已结束的自主企划（/user_events/closed?page=N）
  ///
  /// 站点每页 150 条，页头写全部已结束企划的总数，页尾给 page=N 的链接。
  static KakuyomuUserEventClosedFeed parseClosedUserEvents(
    String html, {
    int page = 1,
  }) {
    if (html.isEmpty) {
      return KakuyomuUserEventClosedFeed(
        items: const <KakuyomuUserEventSummary>[],
        page: page,
        total: 0,
        hasMore: false,
      );
    }
    final dom.Document document = html_parser.parse(html);
    return KakuyomuUserEventClosedFeed(
      items: _userEventUnitsOf(
        document.querySelector('#userEvents-ended'),
        ended: true,
      ),
      page: page,
      total: _userEventTotalOf(document),
      hasMore: _hasNextUserEventPage(document, page),
    );
  }

  /// 自主企划详情（/user_events/{id}）
  ///
  /// 页头给企划名、主办者与参加数，`#userEvent-description` 是主办方写的征集
  /// 规则（原文用 br 断行，这里按块保留换行），`#enteredWorks` 下面挂参加作品
  /// 卡片。规则与参加方法都照原文搬，不做改写。
  static KakuyomuUserEventDetail? parseUserEventDetail(
    String html, {
    required String id,
  }) {
    if (html.isEmpty) {
      return null;
    }
    final dom.Document document = html_parser.parse(html);
    final String title = _elementText(document.querySelector('#userEvent-title'));
    if (title.isEmpty) {
      return null;
    }
    final dom.Element? organizer =
        document.querySelector('#userEvent-meta a[itemprop="organizer"]') ??
        document.querySelector('#userEvent-meta a[href^="/users/"]');
    final String organizerName = _elementText(organizer);
    final String organizerScreenName = _userScreenNameOf(
      organizer?.attributes['href'],
    );
    final dom.Element? summary = document.querySelector('#userEvent-summary');
    final dom.Element? body = document.querySelector('#userEvent-body');
    final dom.Element? countElement = document.querySelector(
      '[data-entered-work-count]',
    );
    final String rawCount = countElement == null
        ? ''
        : _attributeOf(countElement, 'data-entered-work-count');
    final int workCount = rawCount.isNotEmpty
        ? _countOf(rawCount)
        : _countOf(
            _elementText(summary?.querySelector('.js-entered-works-count')),
          );
    final String statusLabel = _elementText(
      summary?.querySelector('.widget-eventStatusLabel span'),
    );
    // 结束与否先看状态标签的类名，退回文案判断：站点给结束的企划换成 closed 那套标签
    final bool ended = summary?.querySelector('.widget-eventStatusLabel-closed') !=
            null ||
        statusLabel.trim() == '終了';
    final String deadlineNote = _userEventDeadlineNoteOf(
      summary?.querySelector('.widget-userEvents-unit-dateClosed'),
    );
    final DateTime? deadlineAt = _endDateOf(document.documentElement);
    final DateTime? startedAt = _startDateOf(document.documentElement);
    final String createdNote = _userEventCreatedNoteOf(document);
    final dom.Element? header = document.querySelector('#userEvent-mainHeader');
    final String metaDescription = header == null
        ? ''
        : _metaContentOf(header, 'description');
    // 企划内容只在 itemprop=description 那个 p 里，section 还带着「企画内容」
    // 这个小标题，取 section 会把标题算进正文
    final dom.Element? descriptionBody = document.querySelector(
      '#userEvent-description [itemprop="description"]',
    );
    final String description = descriptionBody == null
        ? ''
        : _blockTextOf(descriptionBody);
    final dom.Element? howToApplyBody = document.querySelector(
      '#howToApplication p',
    );
    final String howToApply = howToApplyBody == null
        ? ''
        : _blockTextOf(howToApplyBody);
    final List<String> notices = <String>[];
    for (final dom.Element item in document.querySelectorAll(
      '#messageFromAdmin li',
    )) {
      final String text = _elementText(item);
      if (text.isNotEmpty) {
        notices.add(text);
      }
    }
    return KakuyomuUserEventDetail(
      event: KakuyomuUserEventSummary(
        id: id,
        title: title,
        description: metaDescription,
        workCount: workCount,
        statusLabel: statusLabel,
        deadlineNote: deadlineNote,
        deadlineAt: deadlineAt,
        startedAt: startedAt,
        ended: ended,
      ),
      organizerName: organizerName,
      organizerScreenName: organizerScreenName,
      createdNote: createdNote,
      description: description,
      howToApply: howToApply,
      notices: notices,
      works: _userEventWorksOf(document),
    );
  }

  /// 列表里的一段企划卡片
  static List<KakuyomuUserEventSummary> _userEventUnitsOf(
    dom.Element? scope, {
    required bool ended,
  }) {
    if (scope == null) {
      return const <KakuyomuUserEventSummary>[];
    }
    final List<KakuyomuUserEventSummary> items = <KakuyomuUserEventSummary>[];
    final Set<String> seen = <String>{};
    for (final dom.Element unit in scope.querySelectorAll(
      'section.widget-userEvents-unit',
    )) {
      final KakuyomuUserEventSummary? item = _toUserEvent(unit, ended: ended);
      if (item == null || seen.contains(item.id)) {
        continue;
      }
      seen.add(item.id);
      items.add(item);
    }
    return items;
  }

  static KakuyomuUserEventSummary? _toUserEvent(
    dom.Element unit, {
    required bool ended,
  }) {
    final dom.Element? link =
        unit.querySelector('a[itemprop="url"]') ??
        unit.querySelector('a[href^="/user_events/"]');
    final String id = _userEventIdOf(link?.attributes['href']);
    if (id.isEmpty) {
      return null;
    }
    final String metaDescription = _metaContentOf(unit, 'description');
    final String description = metaDescription.isNotEmpty
        ? metaDescription
        : _elementText(unit.querySelector('.widget-userEvents-unit-description'));
    // 截止行拆两截：粗体是「11日後終了」这类倒计时，后面的 span 是准确时间
    final String deadlineNote = _userEventDeadlineNoteOf(
      unit.querySelector('.widget-userEvents-unit-dateClosed'),
    );
    final bool isClosed =
        unit.querySelector('.widget-eventStatusLabel-closed') != null;
    return KakuyomuUserEventSummary(
      id: id,
      title: _elementText(unit.querySelector('.widget-userEvents-unit-title')),
      description: description,
      workCount: _countOf(
        _elementText(
          unit.querySelector('.widget-userEvents-unit-header-entryCount-count'),
        ),
      ),
      statusLabel: _elementText(
        unit.querySelector('.widget-eventStatusLabel span'),
      ),
      deadlineNote: deadlineNote,
      deadlineAt: _endDateOf(unit),
      startedAt: _startDateOf(unit),
      ended: isClosed || ended,
    );
  }

  /// 详情页参加作品一覧
  ///
  /// 站点把作品卡片包在 `#enterdWorksList`（站点自己的拼写，少了个 e）里的
  /// `div.enterdWork` 中，改版后这块也可能直接换成 `#enteredWorks` 的直系
  /// 子节点，两个位置都认。
  static List<KakuyomuUserEventWork> _userEventWorksOf(
    dom.Document document,
  ) {
    final dom.Element? scope =
        document.querySelector('#enterdWorksList') ??
        document.querySelector('#enteredWorks');
    if (scope == null) {
      return const <KakuyomuUserEventWork>[];
    }
    final List<KakuyomuUserEventWork> works = <KakuyomuUserEventWork>[];
    final Set<String> seen = <String>{};
    for (final dom.Element card in scope.querySelectorAll('.widget-work')) {
      final dom.Element? titleAnchor =
          card.querySelector('.widget-workCard-titleLabel') ??
          card.querySelector('a[itemprop="name"]');
      final String? id = _workIdOf(titleAnchor?.attributes['href']);
      if (id == null || id.isEmpty || seen.contains(id)) {
        continue;
      }
      seen.add(id);
      works.add(
        KakuyomuUserEventWork(
          id: id,
          title: _elementText(titleAnchor),
          authorName: _elementText(
            card.querySelector('.widget-workCard-authorLabel'),
          ),
          catchphrase: _elementText(card.querySelector('.widget-catchphrase-title')),
          introduction: _elementText(
            card.querySelector('.widget-workCard-introduction'),
          ),
          genreLabel: _elementText(card.querySelector('.widget-workCard-genre')),
          statusLabel: _elementText(
            card.querySelector('.widget-workCard-statusLabel'),
          ),
          episodeCount: _countOf(
            _elementText(card.querySelector('.widget-workCard-episodeCount')),
          ),
          characterCount: _countOf(
            _elementText(card.querySelector('.widget-workCard-characterCount')),
          ),
          reviewPoints: _elementText(
            card.querySelector('.widget-workCard-reviewPoints'),
          ),
          updatedAt: _dateTimeOf(card.querySelector('[itemprop="dateModified"]')),
        ),
      );
    }
    return works;
  }

  /// 企划地址里最后一段的数字 id
  ///
  /// /user_events/closed、/user_events/new 这些是列表与新建入口，不是企划，
  /// 只有全数字的最后一段才算。
  static String _userEventIdOf(String? href) {
    if (href == null || href.isEmpty) {
      return '';
    }
    final String path = href.split('?').first.split('#').first;
    final List<String> parts = path
        .split('/')
        .where((String part) => part.trim().isNotEmpty)
        .toList();
    if (parts.length < 2) {
      return '';
    }
    final String last = parts.last;
    return RegExp(r'^\d+$').hasMatch(last) ? last : '';
  }

  /// 已结束段头那句「37078イベント」里的总数
  ///
  /// 只认 #userEvents-ended 段头：整页第一个数字是開催中的条数（571），
  /// 拿全页去匹配会把開催中的数当成已结束的总数。
  static int _userEventTotalOf(dom.Document document) {
    final dom.Element? ended = document.querySelector('#userEvents-ended');
    if (ended == null) {
      return 0;
    }
    for (final dom.Element paragraph in ended.querySelectorAll('p')) {
      final RegExpMatch? match = RegExp(
        r'([\d,]+)\s*イベント',
      ).firstMatch(_elementText(paragraph));
      if (match != null) {
        return _countOf(match.group(1) ?? '');
      }
    }
    return 0;
  }

  /// 页尾有没有下一页（翻页链接写成 /user_events/closed?page=N）
  static bool _hasNextUserEventPage(dom.Document document, int page) {
    final String needle = 'page=' + (page + 1).toString();
    for (final dom.Element anchor in document.querySelectorAll(
      'a[href*="/user_events/closed"]',
    )) {
      final String href = anchor.attributes['href'] ?? '';
      if (href.contains(needle)) {
        return true;
      }
    }
    return false;
  }

  /// 截止行那串准确时间
  ///
  /// 列表页写成「<b>11日後終了</b><span>2026年12月31日（木） 23:59まで</span>」，
  /// 详情页没有 span 那段、倒计时和准确时间挤在同一个 li 里，所以先取 span，
  /// 没有再按「YYYY年…まで」从整段里截。
  static String _userEventDeadlineNoteOf(dom.Element? dateClosed) {
    if (dateClosed == null) {
      return '';
    }
    final String spanText = _elementText(dateClosed.querySelector('span'));
    if (spanText.isNotEmpty) {
      return spanText;
    }
    final String all = _elementText(dateClosed);
    final RegExpMatch? match = RegExp(r'\d{4}年.*?まで').firstMatch(all);
    return match == null ? all : (match.group(0) ?? all);
  }

  /// 企划卡片上的结束时间（meta itemprop=endDate）
  static DateTime? _endDateOf(dom.Element? scope) {
    if (scope == null) {
      return null;
    }
    final String raw = _metaContentOf(scope, 'endDate');
    if (raw.isEmpty) {
      return null;
    }
    return DateTime.tryParse(raw)?.toLocal();
  }

  /// 企划卡片上的开始时间（meta itemprop=startDate）
  static DateTime? _startDateOf(dom.Element? scope) {
    if (scope == null) {
      return null;
    }
    final String raw = _metaContentOf(scope, 'startDate');
    if (raw.isEmpty) {
      return null;
    }
    return DateTime.tryParse(raw)?.toLocal();
  }

  /// 详情页那行「2026年12月20日 01:27 作成」
  static String _userEventCreatedNoteOf(dom.Document document) {
    for (final dom.Element item in document.querySelectorAll(
      '#userEvent-meta li',
    )) {
      final String text = _elementText(item);
      if (text.contains('作成')) {
        return text;
      }
    }
    return '';
  }
}
