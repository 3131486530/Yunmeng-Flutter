// kakuyomu 小说站的数据模型
//
// 站点的 SSR 页面把数据以 Apollo 规范化缓存（__APOLLO_STATE__）内联在
// `__NEXT_DATA__` 里，作品详情与章节目录则取自站点的 GraphQL 端点。
// 这里只保留阅读流程真正用得到的字段。

/// 作品题材的显示文案
///
/// 站点返回的是大写下划线的枚举值，未知值原样展示，避免新题材被吞掉。
String kakuyomuGenreLabel(String? genre) {
  if (genre == null || genre.isEmpty) return '未分类';
  switch (genre) {
    case 'FANTASY':
      return 'ファンタジー';
    case 'ROMANCE':
      return '恋愛';
    case 'DRAMA':
      return 'ドラマ';
    case 'MYSTERY':
      return 'ミステリー';
    case 'HORROR':
      return 'ホラー';
    case 'SF':
      return 'SF';
    case 'ACTION':
      return 'アクション';
    case 'COMEDY':
      return 'コメディ';
    case 'HISTORICAL':
      return '歴史・時代';
    case 'NONFICTION':
      return 'ノンフィクション';
    case 'ESSAY':
      return 'エッセイ';
    case 'POETRY':
      return '詩';
    case 'LOVE_STORY':
      return '恋愛';
    case 'CRITICISM':
      return '創作論・評論';
    case 'HISTORY':
      return '歴史・時代・伝奇';
    case 'OTHERS':
      return '詩・童話・その他';
    case 'OTHER':
      return '詩・童話・その他';
    default:
      return genre;
  }
}

/// 连载状态的显示文案
String kakuyomuSerialStatusLabel(String? status) {
  if (status == null || status.isEmpty) return '状態不明';
  switch (status) {
    case 'RUNNING':
      return '連載中';
    case 'COMPLETED':
      return '完結';
    case 'SUSPENDED':
      return '休載中';
    case 'CLOSED':
      return '公開終了';
    default:
      return status;
  }
}

/// 列表页里的作品条目
class KakuyomuWorkSummary {
  const KakuyomuWorkSummary({
    required this.id,
    required this.title,
    required this.authorName,
    required this.introduction,
    required this.episodeCount,
    required this.characterCount,
    required this.genreLabel,
    required this.serialStatusLabel,
    this.updatedAt,
    this.rank,
  });

  final String id;
  final String title;
  final String authorName;
  final String introduction;
  final int episodeCount;
  final int characterCount;
  final String genreLabel;
  final String serialStatusLabel;
  final DateTime? updatedAt;

  /// 榜单名次，来自榜单页条目上的排名数字
  ///
  /// 搜索结果没有名次，为 null；榜单第 2 页起名次接着往下排（101、102…）。
  final int? rank;

  /// 简介压成单行，供列表展示
  String get briefIntroduction {
    final String collapsed = introduction.replaceAll(RegExp(r'\s+'), ' ').trim();
    return collapsed;
  }
}

/// 作品里的一话
class KakuyomuEpisode {
  const KakuyomuEpisode({
    required this.id,
    required this.title,
    this.publishedAt,
  });

  final String id;
  final String title;
  final DateTime? publishedAt;
}

/// 目录里的一章
///
/// 站点把目录分成若干组，每组挂一个 chapter；本作没有分章时只有一组、
/// [title] 为 null，界面上不显示分组标题。
class KakuyomuChapterGroup {
  const KakuyomuChapterGroup({required this.title, required this.episodes});

  final String? title;
  final List<KakuyomuEpisode> episodes;

  int get length => episodes.length;
}

/// 作品详情（含完整章节目录）
class KakuyomuWorkDetail {
  const KakuyomuWorkDetail({
    required this.id,
    required this.title,
    required this.authorName,
    required this.catchphrase,
    required this.introduction,
    required this.genreLabel,
    required this.serialStatusLabel,
    required this.episodeCount,
    required this.characterCount,
    required this.episodes,
    required this.chapters,
    required this.tags,
    this.updatedAt,
    this.authorScreenName = '',
  });

  final String id;
  final String title;
  final String authorName;
  final String catchphrase;
  final String introduction;
  final String genreLabel;
  final String serialStatusLabel;
  final int episodeCount;
  final int characterCount;
  final List<KakuyomuEpisode> episodes;

  /// 目录的章节分组，顺序与站点一致；没分章时只有一组且标题为 null
  ///
  /// [episodes] 是各组按顺序摊平后的结果，阅读进度只用扁平下标，
  /// 章节分组只用于目录展示。
  final List<KakuyomuChapterGroup> chapters;

  /// 作品标签，站点给的原文标签（日文），数量不定，可能为空
  final List<String> tags;
  final DateTime? updatedAt;

  /// 作者主页地址里的账号名（kakuyomu.jp/users/{screenName}）
  ///
  /// 站点把作者的显示名放在 activityName、账号名放在 name，
  /// 只有账号名能拼出作者主页；为空表示取不到作者的作品列表。
  final String authorScreenName;
}

/// 作者作品列表里的一条作品
///
/// 作者主页给的是文字列表：没有封面，但带宣传语、题材、连載状態与话数字数，
/// 也带书籍化入口，够撑起一屏可点的作品清单。
class KakuyomuAuthorWork {
  const KakuyomuAuthorWork({
    required this.id,
    required this.title,
    required this.catchphrase,
    required this.genreLabel,
    required this.serialStatusLabel,
    required this.episodeCount,
    required this.characterCount,
    required this.publicationSlug,
    this.updatedAt,
  });

  final String id;
  final String title;
  final String catchphrase;
  final String genreLabel;
  final String serialStatusLabel;
  final int episodeCount;
  final int characterCount;

  /// 书籍化详情页路径里的编号，空表示这部还没有书籍化
  final String publicationSlug;
  final DateTime? updatedAt;

  bool get hasPublication => publicationSlug.trim().isNotEmpty;
}

/// 作者作品页的一页数据
class KakuyomuAuthorWorks {
  const KakuyomuAuthorWorks({
    required this.screenName,
    required this.activityName,
    required this.totalWorks,
    required this.works,
    required this.page,
    required this.hasNextPage,
  });

  /// 作者账号名，作者主页路径里那一段
  final String screenName;

  /// 作者显示名，站点给的活动名
  final String activityName;

  /// 站点上这位作者公开的作品总数，取不到时为 0
  final int totalWorks;
  final List<KakuyomuAuthorWork> works;
  final int page;
  final bool hasNextPage;

  /// 追加下一页：同一部作品在两页里重复出现时只留第一次
  KakuyomuAuthorWorks merge(KakuyomuAuthorWorks other) {
    final List<KakuyomuAuthorWork> combined = <KakuyomuAuthorWork>[...works];
    final Set<String> seen = <String>{for (final KakuyomuAuthorWork work in works) work.id};
    for (final KakuyomuAuthorWork work in other.works) {
      if (seen.add(work.id)) combined.add(work);
    }
    return KakuyomuAuthorWorks(
      screenName: other.screenName.isNotEmpty ? other.screenName : screenName,
      activityName: other.activityName.isNotEmpty ? other.activityName : activityName,
      totalWorks: other.totalWorks > 0 ? other.totalWorks : totalWorks,
      works: combined,
      page: other.page > page ? other.page : page,
      hasNextPage: other.hasNextPage,
    );
  }
}

/// 列表页的一页数据
class KakuyomuFeedPage {
  const KakuyomuFeedPage({
    required this.works,
    required this.page,
    required this.hasNextPage,
  });

  final List<KakuyomuWorkSummary> works;
  final int page;
  final bool hasNextPage;
}

/// 站点访问失败的统一异常
///
/// 网络层不把 dio 的原始异常抛给界面，界面只展示这里的友好文案。
class KakuyomuException implements Exception {
  const KakuyomuException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 排行榜的统计周期，对应站点 /rankings/{题材}/{周期} 的路径段
enum KakuyomuRankingPeriod {
  daily('daily', '日間'),
  weekly('weekly', '週間'),
  monthly('monthly', '月間'),
  yearly('yearly', '年間'),
  entire('entire', '累計');

  const KakuyomuRankingPeriod(this.value, this.label);

  /// 站点路径段
  final String value;

  /// 界面文案
  final String label;
}

/// 排行榜的题材，对应站点 /rankings/{题材}/{周期} 的路径段
///
/// 站点把题材放在路径里而不是查询参数，取值与排列都照站点排行榜导航抄下来：
/// 一共十三个入口，顺序也是站点的顺序。文案用站点原文，界面上再走在线翻译，
/// 免得自己编的中文名和站点对不上（比如 romance 是ラブコメ，不是恋愛）。
enum KakuyomuRankingGenre {
  all('all', '総合'),
  fantasy('fantasy', '異世界ファンタジー'),
  action('action', '現代ファンタジー'),
  sf('sf', 'SF'),
  loveStory('love_story', '恋愛'),
  romance('romance', 'ラブコメ'),
  drama('drama', '現代ドラマ'),
  horror('horror', 'ホラー'),
  mystery('mystery', 'ミステリー'),
  nonfiction('nonfiction', 'エッセイ・ノンフィクション'),
  history('history', '歴史・時代・伝奇'),
  criticism('criticism', '創作論・評論'),
  others('others', '詩・童話・その他');

  const KakuyomuRankingGenre(this.value, this.label);

  final String value;
  final String label;
}

/// 排行榜的作品篇幅，对应 work_variation 查询参数
///
/// 站点导航上是長編 / 短編 / すべて三项，すべて 对应 work_variation=all。
enum KakuyomuRankingLength {
  long('long', '長編'),
  short('short', '短編'),
  all('all', 'すべて');

  const KakuyomuRankingLength(this.value, this.label);

  final String value;
  final String label;
}

/// 搜索结果排序，对应搜索页的 order 查询参数
///
/// [relevance] 是站点的默认排序，不加 order 参数。
enum KakuyomuSearchOrder {
  relevance('', '相关度'),
  newest('new', '新着'),
  popular('popular', '人気');

  const KakuyomuSearchOrder(this.value, this.label);

  final String value;
  final String label;
}

/// 书籍化作品的介质类型
///
/// 站点在列表和详情里给的是 [value]（NOVEL / COMIC / MOVIE），界面只显示中文标签；
/// 站点以后加了新类型也不会解析失败，统一落到 [other]。
enum KakuyomuPublicationKind {
  novel('NOVEL', '小说'),
  comic('COMIC', '漫画'),
  movie('MOVIE', '影像'),
  other('OTHER', '书籍');

  const KakuyomuPublicationKind(this.value, this.label);

  final String value;
  final String label;
}

/// 站点给的介质类型串转枚举，认不出的按 [KakuyomuPublicationKind.other] 处理
KakuyomuPublicationKind kakuyomuPublicationKindOf(Object? value) {
  final String text = (value ?? '').toString().trim().toUpperCase();
  for (final KakuyomuPublicationKind kind in KakuyomuPublicationKind.values) {
    if (kind.value == text) return kind;
  }
  return KakuyomuPublicationKind.other;
}

/// 书籍化作品的题材分类
///
/// 站点把书籍化作品分成两套轴：题材走 /publication/category/{value}（fantasy、
/// sf 这些页面），介质走 novel / comic / movie 三个页面。题材轴站点一共 14 个
/// 值，其中 criticism 现在一件作品都没有，也照样列出来，免得以后上架时界面上
/// 找不到入口；「全部题材」不对应任何分类页，走 GraphQL 时不传 genre 参数。
enum KakuyomuPublicationGenre {
  all('all', null, '全部题材', 'すべてのジャンル'),
  fantasy('fantasy', 'FANTASY', '异世界幻想', '異世界ファンタジー'),
  action('action', 'ACTION', '现代幻想', '現代ファンタジー'),
  sf('sf', 'SF', '科幻', 'SF'),
  loveStory('love_story', 'LOVE_STORY', '恋爱', '恋愛'),
  romance('romance', 'ROMANCE', '恋爱喜剧', 'ラブコメ'),
  drama('drama', 'DRAMA', '现代剧情', '現代ドラマ'),
  horror('horror', 'HORROR', '恐怖', 'ホラー'),
  mystery('mystery', 'MYSTERY', '悬疑', 'ミステリー'),
  nonfiction('nonfiction', 'NONFICTION', '随笔·纪实', 'エッセイ・ノンフィクション'),
  history('history', 'HISTORY', '历史·时代·传奇', '歴史・時代・伝奇'),
  criticism('criticism', 'CRITICISM', '创作论·评论', '創作論・評論'),
  others('others', 'OTHERS', '诗·童话·其他', '詩・童話・その他'),
  maho('maho', 'MAHO', '魔法i乐园', '魔法のiらんど'),
  fanFiction('fan_fiction', 'FAN_FICTION', '二次创作', '二次創作');

  const KakuyomuPublicationGenre(
    this.value,
    this.graphqlValue,
    this.label,
    this.japaneseLabel,
  );

  /// 站点分类页路径里的那一段
  final String value;

  /// 站点 GraphQL 的 Work_Genre 取值，「全部题材」为 null 表示不传
  final String? graphqlValue;
  final String label;
  final String japaneseLabel;
}

/// 书籍化作品的作者或绘师
class KakuyomuPublicationAuthor {
  const KakuyomuPublicationAuthor({
    required this.name,
    this.role = '',
    this.url = '',
  });

  final String name;

  /// 担当：著 / 画 / 原作 / 漫画，站点没给时为空
  final String role;

  /// 作者在站点的主页，没有时为空
  final String url;

  /// 主页地址里的账号名（kakuyomu.jp/users/{screenName}）
  ///
  /// 站点只把主页整条地址给出来，进作者作品页要的是路径最后那一段；
  /// 不是 kakuyomu 用户主页（比如出版社页面）时返回空串。
  String get screenName {
    final String trimmed = url.trim();
    if (trimmed.isEmpty) return '';
    final int index = trimmed.indexOf('/users/');
    if (index < 0) return '';
    String name = trimmed.substring(index + '/users/'.length);
    final int cut = name.indexOf(RegExp(r'[/?#]'));
    if (cut >= 0) name = name.substring(0, cut);
    return name.trim();
  }
}

/// 站点的发售日是 UTC 零点，换算成本地时区会往前提一天，直接取 UTC 那天。
/// 只留年月日，用来比较先后与拼文案。
DateTime? kakuyomuReleaseDateOf(String releasedAt) {
  final DateTime? date = DateTime.tryParse(releasedAt);
  if (date == null) return null;
  final DateTime utc = date.toUtc();
  return DateTime.utc(utc.year, utc.month, utc.day);
}

/// 是否还没到发售日：站点按发售日从新到旧排，最前面混着一批预约中的新刊，
/// 和已经能看的摆在一起容易让人以为都已发售。
///
/// 两边都按「日历日」比：站点日子取 UTC，今天取本地日期，跨时区最多差一天，
/// 不影响预约/已发售的判定。
bool kakuyomuIsUpcomingRelease(DateTime? date) {
  if (date == null) return false;
  final DateTime now = DateTime.now();
  return date.isAfter(DateTime.utc(now.year, now.month, now.day));
}

/// 发售状态文案：已发售的给日期，预约中的在日期后面标「预定发售」
String kakuyomuReleaseStateLabelOf(String releasedAt) {
  final DateTime? date = kakuyomuReleaseDateOf(releasedAt);
  if (date == null) return '';
  final String label = '${date.year}年${date.month}月${date.day}日';
  return kakuyomuIsUpcomingRelease(date) ? label + '预定发售' : label + '发售';
}

/// 距发售还有多少天：预约中给正数，发售当天给 0，已经出过的给负数。
/// 和 [kakuyomuIsUpcomingRelease] 一样按日历日算，跨时区最多差一天。
int? kakuyomuDaysUntilRelease(DateTime? date) {
  if (date == null) return null;
  final DateTime now = DateTime.now();
  return date.difference(DateTime.utc(now.year, now.month, now.day)).inDays;
}

/// 封面上那个小角标：预约中的写还剩几天，刚出不到一个月的标「新刊」，
/// 其余留空。书籍化列表按发售日从新到旧排，光看日期看不出哪本还没上架。
String kakuyomuReleaseBadgeOf(String releasedAt) {
  final int? days = kakuyomuDaysUntilRelease(kakuyomuReleaseDateOf(releasedAt));
  if (days == null) return '';
  if (days > 1) return '还有$days天';
  if (days == 1) return '明天发售';
  if (days == 0) return '今日发售';
  if (days >= -30) return '新刊';
  return '';
}

/// 书籍化作品的列表条目
class KakuyomuPublicationSummary {
  const KakuyomuPublicationSummary({
    required this.id,
    required this.slug,
    required this.kind,
    required this.title,
    required this.catchphrase,
    required this.coverUrl,
    required this.authors,
    this.releasedAt = '',
  });

  final String id;

  /// 详情页路径里的编号（ISBN 一类的数字串）
  final String slug;
  final KakuyomuPublicationKind kind;
  final String title;
  final String catchphrase;

  /// 站点 CDN 上的封面地址，可能为空
  final String coverUrl;
  final List<KakuyomuPublicationAuthor> authors;

  /// 发售日，站点给的是 ISO 时间串，展示走 [releasedDateLabel]。
  /// 列表接口与作品页的书籍化情报都会带，取不到时留空。
  final String releasedAt;

  DateTime? get releasedDate => kakuyomuReleaseDateOf(releasedAt);

  /// 发售日按站点写法「2026年12月28日」
  String get releasedDateLabel {
    final DateTime? date = releasedDate;
    if (date == null) return '';
    return '${date.year}年${date.month}月${date.day}日';
  }

  /// 还没到发售日，站点列表最前面那批预约中的新刊都算
  bool get isUpcoming => kakuyomuIsUpcomingRelease(releasedDate);

  /// 发售状态：已发售的给日期，预约中的在日期后标「预定发售」
  String get releaseStateLabel => kakuyomuReleaseStateLabelOf(releasedAt);

  /// 作者行：带担当，多作者用斜杠隔开
  String get authorsText {
    if (authors.isEmpty) return '';
    return authors
        .map(
          (KakuyomuPublicationAuthor author) => author.role.isEmpty
              ? author.name
              : '${author.name}（${author.role}）',
        )
        .join(' / ');
  }
}

/// 书籍化作品的一页数据
class KakuyomuPublicationFeed {
  const KakuyomuPublicationFeed({
    required this.publications,
    required this.page,
    required this.totalCount,
    required this.hasNextPage,
  });

  final List<KakuyomuPublicationSummary> publications;
  final int page;

  /// 站点给出的该分类总数，列表只翻到已经加载的条数
  final int totalCount;
  final bool hasNextPage;
}

/// 站点给的出版社是代码（kadokawa），界面上按站点自己的写法展示
String kakuyomuPublisherLabelOf(String code) {
  final String key = code.trim().toLowerCase();
  if (key.isEmpty) return '';
  const Map<String, String> known = <String, String>{
    'kadokawa': 'KADOKAWA',
  };
  final String? label = known[key];
  return label ?? key.toUpperCase();
}

/// 书籍化作品详情
class KakuyomuPublicationDetail {
  const KakuyomuPublicationDetail({
    required this.id,
    required this.slug,
    required this.kind,
    required this.title,
    required this.catchphrase,
    required this.introduction,
    required this.coverUrl,
    required this.coverBackgroundColor,
    required this.authors,
    required this.sourceWorkId,
    required this.sourceWorkTitle,
    required this.sourceWorkAuthorName,
    required this.sourceWorkEpisodeCount,
    required this.publisher,
    required this.releasedAt,
    required this.labelName,
    required this.bookFormat,
    required this.isbn,
    required this.priceTag,
    this.relatedPublications = const <KakuyomuPublicationSummary>[],
  });

  final String id;
  final String slug;
  final KakuyomuPublicationKind kind;
  final String title;
  final String catchphrase;
  final String introduction;
  final String coverUrl;

  /// 站点给封面配的主色（#rrggbb），没有时为空
  final String coverBackgroundColor;
  final List<KakuyomuPublicationAuthor> authors;

  /// 原作在 kakuyomu 上的作品 id，空表示站点没有给出可读的原作
  final String sourceWorkId;
  final String sourceWorkTitle;
  final String sourceWorkAuthorName;
  final int sourceWorkEpisodeCount;

  final String publisher;

  /// 发售日，站点给的是 ISO 时间串，展示走 [releasedDateLabel]
  final String releasedAt;

  /// レーベル：単行本 / MFブックス 这类丛书名
  final String labelName;

  /// 判型，站点给 B6判 这类
  final String bookFormat;
  final String isbn;

  /// 定价，站点原样给「本体1,850円＋税」
  final String priceTag;

  /// 站点详情页给的相关书籍（同系列或同作者的其他卷），最多取前若干条
  final List<KakuyomuPublicationSummary> relatedPublications;

  String get publisherLabel => kakuyomuPublisherLabelOf(publisher);

  /// 发售日按站点写法「2026年12月28日」；站点给的是 UTC 零点，日期直接取 UTC 那天，
  /// 换算成本地时区会往前提一天
  String get releasedDateLabel {
    final DateTime? date = kakuyomuReleaseDateOf(releasedAt);
    if (date == null) return '';
    return '${date.year}年${date.month}月${date.day}日';
  }

  /// 还没到发售日：详情页要在发售日后面标出预约中，别让人以为已经上架
  bool get isUpcoming => kakuyomuIsUpcomingRelease(kakuyomuReleaseDateOf(releasedAt));

  /// 发售状态：已发售给日期，预约中的标「预定发售」
  String get releaseStateLabel => kakuyomuReleaseStateLabelOf(releasedAt);

  /// 书目信息里任意一项有值就展示这块
  bool get hasProductInfo =>
      publisherLabel.trim().isNotEmpty ||
      releasedDateLabel.isNotEmpty ||
      labelName.trim().isNotEmpty ||
      bookFormat.trim().isNotEmpty ||
      isbn.trim().isNotEmpty ||
      priceTag.trim().isNotEmpty;

  bool get hasSourceWork => sourceWorkId.isNotEmpty;

  bool get hasRelated => relatedPublications.isNotEmpty;
}


/// 赛事的部門选项
///
/// 站点把部門写在筛选下拉里，选项值就是地址（?contest_category_number=N），
/// 每个赛事的部門都不一样，只能照页面给的选项原样搬过来。総合不带参数，
/// 统一记成 0。
class KakuyomuContestCategory {
  const KakuyomuContestCategory({required this.number, required this.label});

  /// 地址里的 contest_category_number，0 表示总合（不按部門筛）
  final int number;

  /// 下拉里的文案，日文原样，展示时再翻
  final String label;

  bool get isOverall => number <= 0;
}

/// 赛事作品榜的排序
///
/// 站点只给两种：默认的周间排名，以及按最新話更新时间排的「新着順」。
enum KakuyomuContestOrder {
  weekly('', '週間ランキング'),
  latest('last_episode_published_at', '新着順');

  const KakuyomuContestOrder(this.value, this.label);

  /// 地址里的 order 参数，空串表示站点默认排序
  final String value;

  final String label;
}

/// 赛事总览里的一张卡片
///
/// 開催中与已结束共用同一套结构：已结束的多一行结果发表日期，也没有
/// 応募受付中 / 選考中 这类状态标签。
class KakuyomuContestSummary {
  const KakuyomuContestSummary({
    required this.slug,
    required this.title,
    required this.catchphrase,
    required this.description,
    required this.coverUrl,
    required this.workCount,
    required this.statusLabels,
    required this.closedNote,
    required this.closed,
  });

  /// 赛事地址的最后一段（/contests/{slug}）
  final String slug;
  final String title;

  /// 卡片上的一句话宣传语
  final String catchphrase;

  /// 赛事简介，来自页面 meta
  final String description;

  /// 赛事海报，站点 CDN 上的原图
  final String coverUrl;

  /// 参赛作品数，页面显示为「12,211 作品」
  final int workCount;

  /// 開催中的状态标签，如「応募受付中」「選考中」；已结束的赛事为空
  final List<String> statusLabels;

  /// 已结束赛事的结果发表文案，如「12月18日 結果発表！」，没结束的为空
  final String closedNote;

  /// 是否已结束（结果发表）
  final bool closed;

  String get path => '/contests/' + slug;
  bool get hasCover => coverUrl.isNotEmpty;
  bool get hasCatchphrase => catchphrase.trim().isNotEmpty;
  bool get hasStatus => statusLabels.isNotEmpty;
  String get workCountLabel => workCount > 0 ? '$workCount 作品' : '';
}

/// 赛事作品榜里的一条
///
/// 名次来自页面条目上的排名数字；[catchphrase] 是参赛时作者填的宣传语，
/// 榜单上比作品简介更抢眼，列表里优先展示它。
class KakuyomuContestWork {
  const KakuyomuContestWork({
    required this.id,
    required this.title,
    required this.authorName,
    required this.authorScreenName,
    required this.catchphrase,
    required this.reviewPoints,
    required this.genreLabel,
    required this.statusLabel,
    required this.episodeCount,
    required this.rank,
    this.updatedAt,
    this.freshNote = '',
    this.awardLabel = '',
  });

  final String id;
  final String title;
  final String authorName;

  /// 作者主页地址里的账号名，为空表示没解析到
  final String authorScreenName;

  /// 参赛宣传语，可能为空
  final String catchphrase;

  /// 评价点数，页面显示为「★3,150」，原样保留便于展示
  final String reviewPoints;

  final String genreLabel;
  final String statusLabel;
  final int episodeCount;

  /// 周间榜名次，分页时接着往下排（101、102…）
  final int rank;

  final DateTime? updatedAt;

  /// 站点给刚更新作品挂的「最新」提示原文，取不到为空
  final String freshNote;

  /// 受賞作榜上的奖项与部門（如「大 賞 · ロング部門」），其它榜为空
  final String awardLabel;

  bool get hasAwardLabel => awardLabel.trim().isNotEmpty;

  bool get hasFresh => freshNote.trim().isNotEmpty;
  bool get hasCatchphrase => catchphrase.trim().isNotEmpty;
  bool get hasReviewPoints => reviewPoints.trim().isNotEmpty;
  bool get hasAuthorPage => authorScreenName.isNotEmpty;
  String get episodeLabel => episodeCount > 0 ? '$episodeCount 話' : '';
}

/// 赛事页面上公开的是哪一种榜
///
/// 站点对不同阶段的赛事给的东西不一样：还在応募的给参赛作品名次榜，
/// 选考中的只放ノミネート作品，公布结果后放的是按奖项排的受賞作名单。
/// 三种页面的 DOM 完全不同，解析时分别回退，展示层按这里换文案。
enum KakuyomuContestBoardKind {
  /// 参赛作品名次榜
  applied,

  /// 提名作品，站点按応募順列出，没有名次
  nominated,

  /// 受賞作名单
  awarded,
}

/// 赛事作品榜的一页
class KakuyomuContestWorkFeed {
  const KakuyomuContestWorkFeed({
    required this.slug,
    required this.title,
    required this.categories,
    required this.works,
    required this.page,
    required this.hasNextPage,
    this.workCount = 0,
    this.boardKind = KakuyomuContestBoardKind.applied,
  });

  final String slug;

  /// 赛事名，取自页面标题
  final String title;

  /// 部門选项，第一项是总合
  final List<KakuyomuContestCategory> categories;

  final List<KakuyomuContestWork> works;
  final int page;
  final bool hasNextPage;

  /// 赛事总作品数，取自页头，取不到为 0
  final int workCount;

  /// 这一页是名次榜、提名作品还是受賞作名单
  final KakuyomuContestBoardKind boardKind;

  /// 只有名次榜才该讲名次
  bool get isRanked => boardKind == KakuyomuContestBoardKind.applied;
}

/// 赛事总览
class KakuyomuContestFeed {
  const KakuyomuContestFeed({required this.opened, required this.closed});

  /// 開催中的赛事
  final List<KakuyomuContestSummary> opened;

  /// 已公布结果的赛事
  final List<KakuyomuContestSummary> closed;

  bool get isEmpty => opened.isEmpty && closed.isEmpty;
}

/// 已结束赛事列表（/contests/closed）
///
/// 赛事总览只列还在跑的比赛，结果公布过的另开一页按发表日倒序排，
/// 每页 40 场上下，页尾带 page=N 的翻页。
class KakuyomuContestClosedFeed {
  const KakuyomuContestClosedFeed({
    required this.contests,
    required this.page,
    required this.hasNextPage,
  });

  /// 这一页的结果公布赛事
  final List<KakuyomuContestSummary> contests;

  /// 当前页码，从 1 开始
  final int page;

  /// 是否还有下一页
  final bool hasNextPage;

  bool get isEmpty => contests.isEmpty;
}

/// 赛事要项页页头的一条数据（応募数 / 受付期間…）
class KakuyomuContestMeta {
  const KakuyomuContestMeta({
    required this.label,
    required this.value,
    this.note = '',
  });

  /// 站点原文标签，如「応募数」
  final String label;

  /// 站点原文数值，如「12,231 作品」
  final String value;

  /// 悬停提示里的绝对时间，如受付期間的「2027年2月1日 12:00」
  final String note;

  bool get hasNote => note.trim().isNotEmpty;
}

/// 要项页募集部門里的一项
class KakuyomuContestDepartment {
  const KakuyomuContestDepartment({
    required this.name,
    required this.description,
    required this.categoryNumber,
  });

  /// 站点原名的部門名，如「エンタメ総合部門」
  final String name;

  /// 募集内容说明（含 ※ 补充说明）
  final String description;

  /// 对应作品榜的 contest_category_number，総合记 0
  final int categoryNumber;

  bool get hasDescription => description.trim().isNotEmpty;

  /// 页签名去掉了「部門」二字，这里跟着对齐，免得标题看着重复
  String get shortName {
    final String trimmed = name.trim();
    if (trimmed.endsWith('部門') && trimmed.length > 2) {
      return trimmed.substring(0, trimmed.length - 2);
    }
    return trimmed;
  }
}

/// 要项页的一个章节（賞・賞金等 / 応募資格 / スケジュール…）
///
/// 站点没有固定章节数也没有固定顺序，只能照页面给的顺序搬；正文按段落、
/// 列表、表格压成一行一条，表格行用「：」连接单元格。
class KakuyomuContestSection {
  const KakuyomuContestSection({required this.title, required this.lines});

  final String title;
  final List<String> lines;

  bool get isEmpty => title.isEmpty && lines.isEmpty;
}

/// 赛事要项（/contests/{slug}/detail）
class KakuyomuContestDetail {
  const KakuyomuContestDetail({
    required this.slug,
    required this.title,
    required this.headline,
    required this.coverUrl,
    required this.intro,
    required this.statusLabels,
    required this.metas,
    required this.departments,
    required this.sections,
  });

  const KakuyomuContestDetail.empty({required this.slug})
      : title = '',
        headline = '',
        coverUrl = '',
        intro = const <String>[],
        statusLabels = const <String>[],
        metas = const <KakuyomuContestMeta>[],
        departments = const <KakuyomuContestDepartment>[],
        sections = const <KakuyomuContestSection>[];

  final String slug;
  final String title;

  /// 页头大标题下面的宣传语
  final String headline;
  final String coverUrl;

  /// 开头的两段引言
  final List<String> intro;
  final List<String> statusLabels;
  final List<KakuyomuContestMeta> metas;
  final List<KakuyomuContestDepartment> departments;
  final List<KakuyomuContestSection> sections;

  bool get isEmpty =>
      title.isEmpty && sections.isEmpty && departments.isEmpty;

  bool get hasHeadline => headline.trim().isNotEmpty;

  bool get hasIntro => intro.isNotEmpty;

  /// 有编号的部門才能点进作品榜
  List<KakuyomuContestDepartment> get linkedDepartments =>
      departments.where((KakuyomuContestDepartment item) => item.categoryNumber > 0).toList();

  KakuyomuContestMeta? metaOf(String label) {
    for (final KakuyomuContestMeta meta in metas) {
      if (meta.label.trim() == label) {
        return meta;
      }
    }
    return null;
  }
}


/// 自主企划（/user_events）里的一条企划
///
/// 官方赛事由站点编辑挑，自主企划是普通用户自己开的，卡片上只有标题、主办方
/// 写的说明、参加作品数、状态与截止时间；征集规则全在详情页的正文里。
class KakuyomuUserEventSummary {
  const KakuyomuUserEventSummary({
    required this.id,
    required this.title,
    required this.description,
    required this.workCount,
    required this.statusLabel,
    required this.deadlineNote,
    required this.deadlineAt,
    required this.startedAt,
    required this.ended,
  });

  /// 企划地址的最后一段（/user_events/{id}）
  final String id;

  final String title;

  /// 主办方写的说明，取自页面 meta，是没被「…」截断的全文
  final String description;

  /// 参加作品数，卡片上显示为「4 作品」
  final int workCount;

  /// 状态标签：開催中 / 終了
  final String statusLabel;

  /// 站点原文的截止文案，如「2026年12月31日（木） 23:59まで」；已结束的企划为空
  final String deadlineNote;

  /// 受付終了时间（站点 endDate，已换成本地时区）
  final DateTime? deadlineAt;

  /// 企划创建时间（站点 startDate）
  final DateTime? startedAt;

  /// 是否已结束：站点把结束的企划换成另一套标签，不再给截止文案
  final bool ended;

  String get path => '/user_events/' + id;

  String get briefDescription =>
      description.replaceAll(RegExp(r'\s+'), ' ').trim();

  bool get hasDescription => briefDescription.isNotEmpty;

  bool get hasDeadline => deadlineNote.trim().isNotEmpty;

  String get workCountLabel => workCount > 0 ? '$workCount 作品' : '';

  /// 距离截止还有几天，已结束或没有截止时间时为 null
  ///
  /// 只用站点 endDate 与本地时钟粗算，供排序和「还有几天」提示；
  /// 精确到分钟的截止时间照 [deadlineNote] 显示，不由这里推算。
  int? get daysLeft {
    final DateTime? at = deadlineAt;
    if (ended || at == null) {
      return null;
    }
    final Duration left = at.difference(DateTime.now());
    return left.isNegative ? 0 : left.inDays;
  }
}

/// 自主企划总览（/user_events）
///
/// 開催中一次给全（几百条，不分页），終了段只放最近几条，
/// 想翻全部已结束的企划要走 /user_events/closed。
class KakuyomuUserEventFeed {
  const KakuyomuUserEventFeed({required this.opened, required this.ended});

  final List<KakuyomuUserEventSummary> opened;

  final List<KakuyomuUserEventSummary> ended;

  bool get isEmpty => opened.isEmpty && ended.isEmpty;

  int get total => opened.length + ended.length;
}

/// 已结束的自主企划（/user_events/closed?page=N）
///
/// 站点每页 150 条，页头给的是全部已结束企划的总数。
class KakuyomuUserEventClosedFeed {
  const KakuyomuUserEventClosedFeed({
    required this.items,
    required this.page,
    required this.total,
    required this.hasMore,
  });

  final List<KakuyomuUserEventSummary> items;

  final int page;

  /// 全部已结束企划数，取自页头「1078イベント」
  final int total;

  final bool hasMore;

  bool get isEmpty => items.isEmpty;
}

/// 自主企划里挂着的参加作品
///
/// 站点用的是作品卡片那套结构，字段比作品榜少名次与获奖标记，
/// 多一句主办方或读者写的宣传语。
class KakuyomuUserEventWork {
  const KakuyomuUserEventWork({
    required this.id,
    required this.title,
    required this.authorName,
    required this.catchphrase,
    required this.introduction,
    required this.genreLabel,
    required this.statusLabel,
    required this.episodeCount,
    required this.characterCount,
    required this.reviewPoints,
    this.updatedAt,
  });

  final String id;

  final String title;

  final String authorName;

  /// 卡片右上角的宣传语，没有就是空串
  final String catchphrase;

  final String introduction;

  final String genreLabel;

  /// 完結済 / 連載中
  final String statusLabel;

  final int episodeCount;

  final int characterCount;

  /// 站点写的「★12」
  final String reviewPoints;

  final DateTime? updatedAt;

  String get path => '/works/' + id;

  String get briefIntroduction =>
      introduction.replaceAll(RegExp(r'\s+'), ' ').trim();

  bool get hasCatchphrase => catchphrase.trim().isNotEmpty;

  bool get hasIntroduction => briefIntroduction.isNotEmpty;
}

/// 自主企划详情（/user_events/{id}）
class KakuyomuUserEventDetail {
  const KakuyomuUserEventDetail({
    required this.event,
    required this.organizerName,
    required this.organizerScreenName,
    required this.createdNote,
    required this.description,
    required this.howToApply,
    required this.notices,
    required this.works,
  });

  final KakuyomuUserEventSummary event;

  final String organizerName;

  /// 主办者的站内 ID，/users/{screenName}，空串表示页面上没给
  final String organizerScreenName;

  /// 站点原文的建企划时间，如「2026年12月20日 01:27 作成」
  final String createdNote;

  /// 企划内容：主办方写的征集规则，保留原文换行
  final String description;

  /// 参加方法，站点固定文案
  final String howToApply;

  /// 運営より那一段的条目
  final List<String> notices;

  final List<KakuyomuUserEventWork> works;

  bool get isEmpty => event.title.isEmpty;

  bool get hasDescription => description.trim().isNotEmpty;

  bool get hasHowToApply => howToApply.trim().isNotEmpty;

  int get workCount => works.length;

  bool get hasOrganizer => organizerName.trim().isNotEmpty;
}
