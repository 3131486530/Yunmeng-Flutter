import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:yunmeng/core/models/kakuyomu_models.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_parser.dart';

/// kakuyomu 站点访问入口
///
/// App 不内嵌浏览器，站点的浏览与阅读能力全部由这里取数据、由 Flutter 组件呈现：
/// - 列表页（搜索 / 周榜）走 SSR 页面里的 Apollo 缓存
/// - 作品详情与完整章节目录走站点的 GraphQL 端点
/// - 章节正文走章节页 HTML 的段落结构
class KakuyomuApi {
  KakuyomuApi({Dio? dio}) : _dio = dio ?? _createDio();

  /// 全局单例，页面层直接复用
  static final KakuyomuApi instance = KakuyomuApi();

  static const String _baseUrl = 'https://kakuyomu.jp';
  static const String _graphqlPath = '/graphql';

  /// 列表页每页条数（站点固定 20 条，用于判断是否还有下一页）
  static const int pageSize = 20;

  /// 排行榜每页条数（站点固定 100 个名次，第 2 页从 101 名接着排）
  static const int rankingPageSize = 100;

  /// 站点对非常规 UA 会拦，这里伪装成移动端 Chrome
  static const String _userAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

  final Dio _dio;

  static Dio _createDio() {
    return Dio(
      BaseOptions(
        baseUrl: _baseUrl,
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 20),
        responseType: ResponseType.plain,
        headers: <String, String>{
          'User-Agent': _userAgent,
          'Accept': 'text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8',
          'Accept-Language': 'ja,en;q=0.8',
          'Referer': '$_baseUrl/',
        },
      ),
    );
  }

  /// 读取列表页数据
  ///
  /// [keyword] 为空时走站点的排行榜，题材、周期与篇幅分别由 [genre]、[period]、
  /// [length] 决定；有关键词时走搜索结果，排序由 [order] 决定。
  /// 站点把题材和周期放在路径里（/rankings/{题材}/{周期}），不是查询参数。
  Future<KakuyomuFeedPage> fetchWorks({
    String keyword = '',
    int page = 1,
    KakuyomuRankingGenre genre = KakuyomuRankingGenre.all,
    KakuyomuRankingPeriod period = KakuyomuRankingPeriod.weekly,
    KakuyomuRankingLength length = KakuyomuRankingLength.long,
    KakuyomuSearchOrder order = KakuyomuSearchOrder.relevance,
  }) {
    return _guard<KakuyomuFeedPage>(() async {
      final Map<String, dynamic> query = <String, dynamic>{'page': page};
      final String trimmed = keyword.trim();
      final String path;
      if (trimmed.isEmpty) {
        path = '/rankings/' + genre.value + '/' + period.value;
        query['work_variation'] = length.value;
      } else {
        path = '/search';
        query['q'] = trimmed;
        if (order.value.isNotEmpty) {
          query['order'] = order.value;
        }
      }
      final String html = await _getText(path, query: query);
      // 空关键词走的是排行榜：站点在榜单页里还夹着推荐位等区块，按名次过滤后才干净
      final bool ranked = trimmed.isEmpty;
      final List<KakuyomuWorkSummary> works =
          KakuyomuParser.parseWorkList(html, ranked: ranked);
      if (works.isEmpty) {
        throw const KakuyomuException('没有取到作品列表，可能站点结构已调整');
      }
      // 排行榜每页固定 100 个名次，搜索结果每页 20 条，页尾不足即到底
      final int perPage = ranked ? rankingPageSize : pageSize;
      return KakuyomuFeedPage(
        works: works,
        page: page,
        hasNextPage: works.length >= perPage,
      );
    });
  }

  /// 作品详情查询：作品元数据 + 章节目录
  ///
  /// tableOfContents 是章节分组列表，本作没有分组时只有一组、分组标题为 null；
  /// 组内的 episodeUnions 既有章节也可能夹着其它联合类型，只收 Episode。
  static const String _workDetailQuery = 'query(\$id: ID!) {'
      ' work(id: \$id) {'
      ' id title catchphrase introduction genre serialStatus'
      ' publicEpisodeCount totalCharacterCount lastEpisodePublishedAt'
      ' author { id activityName name }'
      ' tagLabels'
      ' tableOfContents { chapter { title } episodeUnions { __typename ... on Episode { id title publishedAt } } }'
      ' } }';

  /// 读取作品详情与完整章节目录
  Future<KakuyomuWorkDetail> fetchWorkDetail(String workId) {
    return _guard<KakuyomuWorkDetail>(() async {
      final Map<String, dynamic> data =
          await _postGraphql(_workDetailQuery, <String, dynamic>{'id': workId});
      final Object? work = data['work'];
      if (work is! Map<String, dynamic>) {
        throw const KakuyomuException('作品不存在或已下架');
      }

      final Map<String, dynamic> author =
          work['author'] is Map<String, dynamic> ? work['author'] as Map<String, dynamic> : <String, dynamic>{};
      final List<KakuyomuChapterGroup> chapters = _chaptersOf(work['tableOfContents']);
      return KakuyomuWorkDetail(
        id: _text(work['id']) ?? workId,
        title: _text(work['title']) ?? '無題',
        authorName: _text(author['activityName']) ?? _text(author['name']) ?? '作者不明',
        // name 是账号名，能拼出作者主页；activityName 只是显示名
        authorScreenName: _text(author['name']) ?? '',
        catchphrase: _text(work['catchphrase']) ?? '',
        introduction: _text(work['introduction']) ?? '',
        genreLabel: kakuyomuGenreLabel(_text(work['genre'])),
        serialStatusLabel: kakuyomuSerialStatusLabel(_text(work['serialStatus'])),
        episodeCount: _number(work['publicEpisodeCount']),
        characterCount: _number(work['totalCharacterCount']),
        updatedAt: _date(work['lastEpisodePublishedAt']),
        episodes: <KakuyomuEpisode>[
          for (final KakuyomuChapterGroup group in chapters) ...group.episodes,
        ],
        chapters: chapters,
        tags: _labelsOf(work['tagLabels']),
      );
    });
  }

  /// 读取一话正文（纯文本，一段一行）
  Future<String> fetchEpisodeText({
    required String workId,
    required String episodeId,
  }) {
    return _guard<String>(() async {
      final String html = await _getText('/works/' + workId + '/episodes/' + episodeId);
      final String text = KakuyomuParser.parseEpisodeBody(html);
      if (text.isEmpty) {
        throw const KakuyomuException('这一话没有取到正文，可能是会员限定内容');
      }
      return text;
    });
  }

  /// 书籍化作品列表每页条数
  static const int publicationPageSize = 40;

  /// 读取书籍化作品列表
  ///
  /// 站点 /publication 下的列表页把题材和介质拆成两条路径（题材走
  /// /publication/category/{分类}，介质走 novel / comic / movie），每页固定 40 条，
  /// 只能整页解析 HTML；GraphQL 的 mediaFranchisedWorks 既能按题材又能按介质筛，
  /// 还直接给 totalCount，所以列表改走这里。游标是「偏移量」的 base64，
  /// 传 "0" 会被拒，必须从 40、80 这样实际翻页位置开始。
  Future<KakuyomuPublicationFeed> fetchPublications({
    KakuyomuPublicationGenre genre = KakuyomuPublicationGenre.all,
    KakuyomuPublicationKind? kind,
    int page = 1,
  }) {
    return _guard<KakuyomuPublicationFeed>(() async {
      final int safePage = page < 1 ? 1 : page;
      final String after = base64Encode(
        utf8.encode(((safePage - 1) * publicationPageSize).toString()),
      );
      final List<String> args = <String>[
        'first: ' + publicationPageSize.toString(),
        'after: "' + after + '"',
        if (genre.graphqlValue != null) 'genre: ' + genre.graphqlValue!,
        // 介质筛给服务端做，totalCount 才是这个介质的真实件数
        if (kind != null) 'kind: ' + kind.value,
      ];
      const String fields = ' totalCount pageInfo { hasNextPage }'
          ' nodes { slug kind title catchphrase releasedAt'
          ' thumbnail { src } authors { name } work { id } }';
      final Map<String, dynamic> data = await _postGraphql(
        'query { mediaFranchisedWorks(' + args.join(', ') + ') {' + fields + ' } }',
        <String, dynamic>{},
      );
      final Object? connection = data['mediaFranchisedWorks'];
      if (connection is! Map<String, dynamic>) {
        throw const KakuyomuException('没有取到书籍化作品，可能站点结构已调整');
      }
      final List<KakuyomuPublicationSummary> list =
          _publicationsOf(connection['nodes']);
      final Object? pageInfo = connection['pageInfo'];
      final bool hasNextPage = pageInfo is Map<String, dynamic> &&
          pageInfo['hasNextPage'] == true &&
          list.isNotEmpty;
      final int totalCount = _number(connection['totalCount']);
      // 空分类（比如创作论·评论现在 0 件）不报错，界面按 0 件展示
      return KakuyomuPublicationFeed(
        publications: list,
        page: safePage,
        totalCount: totalCount > 0 ? totalCount : list.length,
        hasNextPage: hasNextPage,
      );
    });
  }

  /// 把 GraphQL 的节点列表收成书籍化作品条目
  ///
  /// 站点这份数据里没有 id，slug（ISBN 一类的数字串）本身就是详情页路径，
  /// 直接拿来当条目标识。
  List<KakuyomuPublicationSummary> _publicationsOf(Object? nodes) {
    if (nodes is! List) return <KakuyomuPublicationSummary>[];
    final List<KakuyomuPublicationSummary> list = <KakuyomuPublicationSummary>[];
    for (final Object? node in nodes) {
      if (node is! Map<String, dynamic>) continue;
      final String slug = _text(node['slug']) ?? '';
      if (slug.isEmpty) continue;
      final List<KakuyomuPublicationAuthor> authors =
          <KakuyomuPublicationAuthor>[];
      final Object? rawAuthors = node['authors'];
      if (rawAuthors is List) {
        for (final Object? author in rawAuthors) {
          if (author is! Map<String, dynamic>) continue;
          final String name = _text(author['name']) ?? '';
          if (name.isEmpty) continue;
          authors.add(KakuyomuPublicationAuthor(name: name));
        }
      }
      final Object? thumbnail = node['thumbnail'];
      final String coverUrl = thumbnail is Map<String, dynamic>
          ? (_text(thumbnail['src']) ?? '')
          : '';
      list.add(
        KakuyomuPublicationSummary(
          id: slug,
          slug: slug,
          kind: kakuyomuPublicationKindOf(node['kind']),
          title: _text(node['title']) ?? '無題',
          catchphrase: _text(node['catchphrase']) ?? '',
          coverUrl: coverUrl,
          authors: authors,
          releasedAt: _text(node['releasedAt']) ?? '',
        ),
      );
    }
    return list;
  }

  /// 读取书籍化作品详情
  ///
  /// [slug] 是列表条目里的 slug（ISBN 一类的数字串），详情页路径为
  /// /publication/entry/{slug}。
  Future<KakuyomuPublicationDetail> fetchPublicationDetail(String slug) {
    return _guard<KakuyomuPublicationDetail>(() async {
      final String html = await _getText('/publication/entry/' + slug);
      final KakuyomuPublicationDetail? detail =
          KakuyomuParser.parsePublicationDetail(html);
      if (detail == null) {
        throw const KakuyomuException('没有取到这本书的信息，可能站点结构已调整');
      }
      return detail;
    });
  }

  /// 作品页的书籍化情报：站点只在作品页 HTML 的缓存里给这块，
  /// GraphQL 的 work 字段没有对应入口，所以单独抓一次页面。
  ///
  /// 同一部作品来回进出很常见，按作品 ID 记一份，避免每次都下一整页 HTML。
  final Map<String, List<KakuyomuPublicationSummary>> _workPublicationCache =
      <String, List<KakuyomuPublicationSummary>>{};

  /// 读取某部作品的书籍化出版物
  ///
  /// 没出过书的作品返回空列表，抓取失败也返回空列表——这块只是附加信息，
  /// 取不到不该影响目录与正文。
  Future<List<KakuyomuPublicationSummary>> fetchWorkPublications(
    String workId,
  ) async {
    final String key = workId.trim();
    if (key.isEmpty) return const <KakuyomuPublicationSummary>[];
    final List<KakuyomuPublicationSummary>? cached =
        _workPublicationCache[key];
    if (cached != null) return cached;
    try {
      final String html = await _getText('/works/' + key);
      final List<KakuyomuPublicationSummary> publications =
          KakuyomuParser.parseWorkPublications(html, workId: key);
      // 缓存只留最近几十部，别让长会话一直涨
      if (_workPublicationCache.length > 40) _workPublicationCache.clear();
      _workPublicationCache[key] = publications;
      return publications;
    } catch (_) {
      return const <KakuyomuPublicationSummary>[];
    }
  }

  /// 作者作品每页条数（站点固定 50 部，页尾不足即到底）
  static const int authorWorksPageSize = 50;

  /// 读取作者在站点上的作品列表
  ///
  /// [screenName] 是作者主页地址里的账号名（kakuyomu.jp/users/{screenName}）。
  /// 作品详情里的 author.name 与书籍化作者主页地址都能直接给到这个账号名。
  Future<KakuyomuAuthorWorks> fetchAuthorWorks({
    required String screenName,
    int page = 1,
  }) {
    return _guard<KakuyomuAuthorWorks>(() async {
      final String trimmed = screenName.trim();
      if (trimmed.isEmpty) {
        throw const KakuyomuException('没有取到这位作者的主页地址');
      }
      // 第 1 页用干净路径，带 page=1 站点也能认，只是没必要
      final String html = await _getText(
        '/users/' + trimmed + '/works',
        query: page > 1 ? <String, dynamic>{'page': page} : null,
      );
      final KakuyomuAuthorWorks? works =
          KakuyomuParser.parseAuthorWorks(html, page: page, fallbackScreenName: trimmed);
      if (works == null) {
        throw const KakuyomuException('没有取到作者的作品列表，可能站点结构已调整');
      }
      return works;
    });
  }

  Future<String> _getText(String path, {Map<String, dynamic>? query}) async {
    final Response<dynamic> response = await _dio.get<dynamic>(
      path,
      queryParameters: query,
      options: Options(responseType: ResponseType.plain),
    );
    return response.data?.toString() ?? '';
  }

  Future<Map<String, dynamic>> _postGraphql(
    String query,
    Map<String, dynamic> variables,
  ) async {
    final Map<String, dynamic> payload = <String, dynamic>{};
    payload['query'] = query;
    payload['variables'] = variables;
    final Response<dynamic> response = await _dio.post<dynamic>(
      _graphqlPath,
      data: payload,
    );
    final Object? decoded = jsonDecode(response.data?.toString() ?? '{}');
    if (decoded is! Map<String, dynamic>) {
      throw const KakuyomuException('站点返回了无法识别的内容');
    }
    final Object? data = decoded['data'];
    if (data is! Map<String, dynamic>) {
      throw const KakuyomuException('站点没有返回作品数据');
    }
    return data;
  }

  Future<T> _guard<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on KakuyomuException {
      rethrow;
    } on DioException catch (error) {
      if (error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.sendTimeout) {
        throw const KakuyomuException('连接超时，请检查网络后重试');
      }
      final int? status = error.response?.statusCode;
      if (status == 403) {
        throw const KakuyomuException('站点拒绝了这次访问，请稍后再试');
      }
      if (status == 404) {
        throw const KakuyomuException('内容不存在或已被删除');
      }
      throw const KakuyomuException('网络请求失败，请稍后重试');
    } catch (_) {
      throw const KakuyomuException('解析页面失败，站点结构可能已变更');
    }
  }

  String? _text(Object? value) {
    if (value == null) {
      return null;
    }
    final String text = value.toString().trim();
    return text.isEmpty ? null : text;
  }

  int _number(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.round();
    }
    return int.tryParse((value ?? '').toString()) ?? 0;
  }

  DateTime? _date(Object? value) {
    final String? text = _text(value);
    if (text == null) {
      return null;
    }
    return DateTime.tryParse(text)?.toLocal();
  }

  /// 标签数组：站点返回的标签是纯字符串列表，去空后按原顺序保留
  List<String> _labelsOf(Object? labels) {
    if (labels is! List) {
      return <String>[];
    }
    final List<String> result = <String>[];
    for (final Object? label in labels) {
      final String? text = _text(label);
      if (text != null) {
        result.add(text);
      }
    }
    return result;
  }

  /// 目录按章节分组：章节标题来自同组 chapter 节点，组内只收 Episode
  ///
  /// 站点把目录分成若干组，一组挂一章；没有分章的作品只有一组、chapter 为 null，
  /// 这时标题留空，目录按扁平列表展示。组内可能夹着其它联合类型，逐个按
  /// __typename 过滤；同一话在多个组里重复出现时只保留第一次，避免目录串行。
  List<KakuyomuChapterGroup> _chaptersOf(Object? tableOfContents) {
    final List<KakuyomuChapterGroup> chapters = <KakuyomuChapterGroup>[];
    final List<Object?> groups = tableOfContents is List
        ? tableOfContents
        : <Object?>[tableOfContents];
    final Set<String> seen = <String>{};
    for (final Object? group in groups) {
      if (group is! Map<String, dynamic>) {
        continue;
      }
      final Object? chapter = group['chapter'];
      final String? chapterTitle =
          chapter is Map<String, dynamic> ? _text(chapter['title']) : null;
      final List<KakuyomuEpisode> episodes = <KakuyomuEpisode>[];
      final Object? unions = group['episodeUnions'];
      if (unions is List) {
        for (final Object? entry in unions) {
          if (entry is! Map<String, dynamic>) {
            continue;
          }
          if (entry['__typename'] != 'Episode') {
            continue;
          }
          final String? id = _text(entry['id']);
          final String? title = _text(entry['title']);
          if (id == null || title == null) {
            continue;
          }
          if (!seen.add(id)) {
            continue;
          }
          episodes.add(
            KakuyomuEpisode(
              id: id,
              title: title,
              publishedAt: _date(entry['publishedAt']),
            ),
          );
        }
      }
      if (episodes.isEmpty) {
        continue;
      }
      chapters.add(KakuyomuChapterGroup(title: chapterTitle, episodes: episodes));
    }
    return chapters;
  }
  /// 赛事总览（/contests）
  ///
  /// 页面把赛事分成開催中与結果発表两段，没有翻页，一次就能取全。
  Future<KakuyomuContestFeed> fetchContests() {
    return _guard<KakuyomuContestFeed>(() async {
      final String html = await _getText('/contests');
      final KakuyomuContestFeed feed = KakuyomuParser.parseContestFeed(html);
      if (feed.isEmpty) {
        throw const KakuyomuException('没有取到赛事列表，可能站点结构已调整');
      }
      return feed;
    });
  }

  /// 已结束赛事列表（/contests/closed）
  ///
  /// 总览页只列还在跑的比赛，结果公布过的另开一页，按结果发表日期倒序排，
  /// 每页 40 场上下，传页码继续往下取。
  Future<KakuyomuContestClosedFeed> fetchClosedContests({int page = 1}) {
    return _guard<KakuyomuContestClosedFeed>(() async {
      final String html = await _getText(
        '/contests/closed',
        query: page > 1 ? <String, dynamic>{'page': page} : null,
      );
      final KakuyomuContestClosedFeed feed =
          KakuyomuParser.parseClosedContests(html, page: page);
      if (feed.isEmpty) {
        throw const KakuyomuException('没有取到已结束赛事，可能站点结构已调整');
      }
      return feed;
    });
  }

  /// 赛事作品榜每页条数（站点固定 100 个名次，第 2 页从 101 名接着排）
  static const int contestPageSize = 100;

  /// 读取赛事作品榜
  ///
  /// [slug] 是 /contests/{slug} 的最后一段；[categoryNumber] 为 0 表示总合，
  /// 传其它值等于筛某个部門；[order] 决定周间排名还是新着順。
  Future<KakuyomuContestWorkFeed> fetchContestWorks({
    required String slug,
    int categoryNumber = 0,
    KakuyomuContestOrder order = KakuyomuContestOrder.weekly,
    int page = 1,
  }) {
    return _guard<KakuyomuContestWorkFeed>(() async {
      final String trimmed = slug.trim();
      if (trimmed.isEmpty) {
        throw const KakuyomuException('没有取到赛事地址');
      }
      final Map<String, dynamic> query = <String, dynamic>{};
      if (categoryNumber > 0) {
        query['contest_category_number'] = categoryNumber;
      }
      if (order.value.isNotEmpty) {
        query['order'] = order.value;
      }
      if (page > 1) {
        query['page'] = page;
      }
      final String html = await _getText(
        '/contests/' + trimmed,
        query: query.isEmpty ? null : query,
      );
      final KakuyomuContestWorkFeed result = KakuyomuParser.parseContestWorks(
        html,
        slug: trimmed,
        page: page,
      );
      // 空榜不抛异常：选考中的赛事本来就只放提名作品，公布结果后放受賞作，
      // 解析器已经把这两种页面认下来了；真的一条都没有时交给界面空态说明，
      // 不该再用「站点结构已调整」这种把页面判死的话。
      return result;
    });
  }

  /// 读取赛事要项
  ///
  /// 要项挂在 /contests/{slug}/detail，是纯服务端渲染的 HTML 页，
  /// 一次就能取到页头数据、募集部門与全部章节。
  Future<KakuyomuContestDetail> fetchContestDetail({required String slug}) async {
    return _guard<KakuyomuContestDetail>(() async {
      final String trimmed = slug.trim();
      if (trimmed.isEmpty) {
        throw const KakuyomuException('没有取到赛事地址');
      }
      final String html = await _getText('/contests/' + trimmed + '/detail');
      final KakuyomuContestDetail detail = KakuyomuParser.parseContestDetail(
        html,
        slug: trimmed,
      );
      if (detail.isEmpty) {
        throw const KakuyomuException('没有取到赛事要项，可能站点结构已调整');
      }
      return detail;
    });
  }

  /// 自主企划总览（/user_events）
  ///
  /// 開催中几百条一次给全，終了段只带最近几条；想翻全部已结束的企划要走
  /// [fetchClosedUserEvents]。
  Future<KakuyomuUserEventFeed> fetchUserEvents() {
    return _guard<KakuyomuUserEventFeed>(() async {
      final String html = await _getText('/user_events');
      final KakuyomuUserEventFeed feed = KakuyomuParser.parseUserEvents(html);
      if (feed.isEmpty) {
        throw const KakuyomuException('没有取到自主企划，可能站点结构已调整');
      }
      return feed;
    });
  }

  /// 已结束的自主企划每页条数（站点固定 150 条一页）
  static const int userEventClosedPageSize = 150;

  /// 已结束的自主企划（/user_events/closed）
  ///
  /// 总览页的終了段只放最近几条，全部已结束的企划另开一页，按每页 150 条
  /// 往下翻，传页码继续取。
  Future<KakuyomuUserEventClosedFeed> fetchClosedUserEvents({int page = 1}) {
    return _guard<KakuyomuUserEventClosedFeed>(() async {
      final String html = await _getText(
        '/user_events/closed',
        query: page > 1 ? <String, dynamic>{'page': page} : null,
      );
      final KakuyomuUserEventClosedFeed feed =
          KakuyomuParser.parseClosedUserEvents(html, page: page);
      if (feed.isEmpty) {
        throw const KakuyomuException('没有取到已结束的自主企划，可能站点结构已调整');
      }
      return feed;
    });
  }

  /// 自主企划详情（/user_events/{id}）
  ///
  /// 征集规则、参加方法与参加作品一覧都在这一页，作品卡点进去就是作品页。
  Future<KakuyomuUserEventDetail> fetchUserEventDetail({
    required String id,
  }) async {
    return _guard<KakuyomuUserEventDetail>(() async {
      final String trimmed = id.trim();
      if (trimmed.isEmpty || !RegExp(r'^\d+$').hasMatch(trimmed)) {
        throw const KakuyomuException('没有取到企划地址');
      }
      final String html = await _getText('/user_events/' + trimmed);
      final KakuyomuUserEventDetail? detail = KakuyomuParser.parseUserEventDetail(
        html,
        id: trimmed,
      );
      if (detail == null || detail.isEmpty) {
        throw const KakuyomuException('没有取到企划内容，可能站点结构已调整');
      }
      return detail;
    });
  }
}
