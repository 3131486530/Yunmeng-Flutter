import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:yunmeng/core/services/translation/translation_exception.dart';

/// Agnes AI 在线大模型翻译通道（OpenAI 兼容 /chat/completions）
///
/// 免费账户（default）文本接口实际是每分钟 10 次请求，所以这里第一目标
/// 不是快，而是省请求数：一次请求译一整批段落，本地限流按固定窗口算
/// （窗口从第一条请求起算，满 60 秒整窗重置；窗口内攒够
/// [localRequestsPerWindow] 次就停发，等下个窗口）——额度内不等间隔，
/// 能发就立刻发；撞上 429 按 retry-after 退避，正文超长先按句切分再分组。
class AgnesTranslator {
  AgnesTranslator({Dio? dio}) : _dio = dio ?? _createDio();

  /// 默认 Base URL（国内站）
  static const String defaultBaseUrl = 'https://api.agnes-ai.cn/v1';

  /// 旧版默认基址（国际站），读到它按未设置处理，自动迁到当前默认
  static const String legacyBaseUrl = 'https://apihub.agnes-ai.com/v1';

  /// 提示词版本：提示词改动后递增，旧译文缓存随之失效
  ///
  /// p3：正文禁止繁体与英文残留，读者只认简体。
  /// p4：原文整句是英文的段落（状态面板、技能名、数值说明）也必须整句译成
  /// 简体中文，不许照抄字母回来；繁简对照补上状态面板高频词（營養、技術、
  /// 狀態、屬性这类），旧译文随指纹变化按需重译。
  static const String promptRevision = 'p4';

  /// 默认文本模型
  static const String defaultModel = 'agnes-3.0-flash';

  /// 单次请求原文上限（日文字符）
  ///
  /// 按次占额度，但单批越大回包越慢，长批尾部也更容易被截断而走降级重发。
  /// 2400 字是速度与额度的折中：一分钟 9 次请求，可见内容几批内就能出中文。
  /// 原先 2000 字时，一话八千字要 5 次请求；提到 2400 后同样一话 4 次就够，
  /// 请求数降近两成，读者等到的中文也更早。三处上限一起核过：输出侧
  /// 2400 日文字符译成中文约 2400 余字，加 JSON 包裹 6000 token 上下，
  /// [maxOutputTokens] 余量够；超时侧单批最长按 2400 字给 180 秒，
  /// 与 [TranslationService] 的整批上限、[receiveTimeout] 层层留了余量。
  static const int chunkLimit = 2400;

  /// 单次请求输出上限（token），与 [chunkLimit] 成对调整，否则译文被截断
  ///
  /// 模型官方规格：上下文窗口 512K token，单次最大输出 65536 token。
  /// 2400 日文字符译成中文约 2400 余字，加 JSON 包裹 6000 token 上下，
  /// 取 30000 是把可用余量拿满、又不贴着 65536 上限，留出协议开销与
  /// 模型偶发冗长输出的安全边距；真超长时仍由 [TranslationTruncatedException]
  /// 判掉并走拆批降级，不会把半截译文落库。
  static const int maxOutputTokens = 30000;

  /// 一批最多拼多少段
  ///
  /// 段数只作防爆保护，真正的闸门是字数：短段小说一章动辄几百段，
  /// 段数限太小会导致每批只送几百字就发一次请求。
  static const int maxBatchSegments = 200;

  /// 免费账户每分钟请求上限
  static const int maxRequestsPerWindow = 10;

  /// 本地实际发出上限：每分钟最多 9 次
  ///
  /// 额度是**固定窗口**：从窗口内第一条请求开始计时，满 60 秒整窗重置，
  /// 不是按秒匀速补回。服务端按 [maxRequestsPerWindow] 次算，本地只留一次
  /// 余量：两边窗口起点未必分秒对齐（本地从首发起算，服务端有自己的边界），
  /// 少发一次才不会在交界处整分钟被 429 拦住。
  static const int localRequestsPerWindow = 9;

  /// 失败后的重试间隔
  ///
  /// 这不属于限速：额度只按"窗口内满 9 次就停"控制。这里的等待只用于
  /// 请求失败或撞限后重发，免得连着空转把一秒内失败堆成雪崩。
  static const Duration retryDelay = Duration(seconds: 3);

  static const Duration _window = Duration(minutes: 1);

  /// 长句硬切用的句末标点
  static const String _sentenceEnds = '。！？!?…；;';

  /// 句末标点找不到时的退让位置
  ///
  /// 长对白、连续心理描写常常两千字没有一个句号。这时在逗号、顿号、引号、
  /// 括号或空格处下刀，切出来仍是完整的短语；直接按字数硬切多半会把一个词
  /// 劈成两半，前后两块各翻一遍，拼回正文就是断在词中间的半截话。
  static const String _softEnds = '、，,）」』】》〉"\' \u3000';

  /// 三条提示词共用的一条硬要求
  ///
  /// 模型偶尔把「図書館」「広い」这类日文字原样留在中文里，也常在前后两段把
  /// 同一个人名译成两种写法；这两类毛病肉眼最刺眼，又不会触发没译判定，
  /// 只能在提示词里先说死。
  static const String _glyphRule =
      '译文只写简体中文，读者只认简体：不要残留日文假名或日文专用字形'
      '（図、沢、広 这类），也不要写成繁体字，繁体写法一律换成简体'
      '（這→这、個→个、們→们、說→说、時→时、間→间、國→国、學→学、會→会、'
      '來→来、後→后、發→发、現→现、實→实、際→际、樣→样、對→对、開→开、'
      '關→关、為→为、與→与、麼→么、營→营、養→养、術→术、態→态、質→质、'
      '體→体、級→级、屬→属、調→调、數→数、據→据、總→总、點→点、變→变、'
      '轉→转、驗→验、戰→战、鬥→斗、鍊→炼、練→练、職→职、稱→称、號→号）；'
      '不要保留英文单词或拉丁字母缩写，一律译成中文说法'
      '（SF→科幻、Web→网页、SNS→社交平台、RPG→角色扮演、Twitter→推特、'
      'TV→电视、OK→好、NG→不行、LV→等级、HP→体力、MP→魔力、EXP→经验值）；'
      '原文整句是英文的段落同样要整句译成简体中文，状态面板、技能名、数值说明'
      '尤其常见（Mild alcohol dependence→轻度酒精依赖、'
      'Physical strength is -2 from status.→体力因状态值下降两点、'
      'Skills→技能、Nicknames→别名）：不要因为原文里没有日文就把字母照抄回来，'
      '也不要在中文句子里夹英文单词；'
      '品牌与人名确实没有通行中文译名时可以音译，'
      '但不要整句照抄字母；'
      '同一批里人名、地名与专有名词的译法必须前后一致。';

  /// 标点与排版的统一口径
  ///
  /// 模型会把日式标点原样搬进译文：「」不换成引号、省略号打成三点、
  /// 破折号只画一道，读起来一眼就是机翻。这几条写死，省得逐段纠正。
  static const String _styleRule =
      '标点按中文习惯：引号用“”和‘’，省略号用……，破折号用——，'
      '顿号与逗号按中文语感调整；不要保留「」『』这类日式引号，'
      '不要自行添加译者注、括号补充或原文对照。';

  /// 批量：要求返回 JSON 数组，元素个数与输入行数一致
  static const String _batchSystem =
      '你是日文到简体中文的翻译引擎。用户给出若干行日文，每行一段。'
      '把每一行独立译成简洁、忠实、通顺的简体中文，保持原意与语气，'
      '不要合并段落也不要拆开段落。'
      '$_glyphRule'
      '$_styleRule'
      '只输出一个 JSON 字符串数组，元素个数必须与输入行数完全一致、顺序对应；'
      '不要输出解释、编号或任何多余文字。';

  /// 形状不符时的补救提示：把条数说死，并允许输入带序号
  static String _numberedSystem(int count) {
    return '你是日文到简体中文的翻译引擎。用户给出 $count 条日文，'
        '每条前面带形如“1. ”的序号。序号只用于定位，不要译进正文。'
        '逐条独立译成简洁、忠实、通顺的简体中文，不要合并条目，不要漏条。'
        '$_glyphRule'
        '$_styleRule'
        '只输出一个 JSON 字符串数组，数组长度必须正好是 $count，'
        '第 k 个元素是第 k 条日文的译文，顺序严格对应；'
        '不要输出解释、序号或任何多余文字。';
  }

  /// 批量形状不符最多拆几层，超过就直接逐段单发
  static const int maxDegradeDepth = 2;

  /// 单段：直接输出译文，省 token
  static const String _singleSystem =
      '你是日文到简体中文的翻译引擎。把用户给出的日文译成简洁、忠实、通顺的简体中文。'
      '$_glyphRule'
      '$_styleRule'
      '只输出译文正文，不要解释、不要附原文，也不要用引号把整段译文包起来。';
  /// 运行时配置，由设置页写入
  static String baseUrl = defaultBaseUrl;
  static String model = defaultModel;
  static String apiKey = '';

  /// 归一化基址：空值与旧默认值都回落到当前默认地址
  static String normalizeBase(String raw) {
    final String value = raw.trim();
    if (value.isEmpty || value == legacyBaseUrl) return defaultBaseUrl;
    return value;
  }

  /// 一次性套用运行时配置，空值回落到默认
  static void applyConfig({
    required String key,
    required String model,
    required String base,
  }) {
    apiKey = key.trim();
    AgnesTranslator.model =
        model.trim().isEmpty ? defaultModel : model.trim();
    AgnesTranslator.baseUrl =
        normalizeBase(base);
  }

  final Dio _dio;

  /// 当前窗口内每次请求的发送时间，第一条的时间点就是窗口起点
  final List<DateTime> _sentAt = <DateTime>[];

  /// 撞过 429 之后，到这个时刻之前一律当作"本窗口额度已满"
  ///
  /// 服务端判限流时本地窗口往往还没满（两边起点不同步）。以前只把本地计数
  /// 清空，等于告诉界面"已用 0 次、可立即发送"，下一批立刻又撞一次墙，
  /// 整分钟全耗在撞限上。改成记一个冷却截止时间：额度照实显示满格，
  /// 发送也等到点之后，和 retry-after 保持一致。
  DateTime? _throttledUntil;

  int _successCount = 0;
  int _failureCount = 0;
  int _requestCount = 0;
  String? _lastError;

  int get successCount => _successCount;
  int get failureCount => _failureCount;
  int get requestCount => _requestCount;

  /// 额度窗口是固定窗口：以窗口内第一条请求为起点，满 60 秒整窗清零
  ///
  /// 不按“每一次请求各自 60 秒后释放”的滑动窗口算：服务端是按窗口重置的，
  /// 滑着算只会把下一次请求推得更晚，白白少发几次。
  void _rollWindow(DateTime now) {
    if (_sentAt.isEmpty) return;
    if (now.difference(_sentAt.first) >= _window) _sentAt.clear();
  }

  /// 当前窗口内已用掉的请求次数
  ///
  /// 设置页据此显示"本分钟还剩几次"，把看不见的限速变成看得见的额度。
  int get usedInWindow {
    final DateTime now = DateTime.now();
    final DateTime? until = _throttledUntil;
    if (until != null) {
      if (now.isBefore(until)) return localRequestsPerWindow;
      _throttledUntil = null;
    }
    _rollWindow(now);
    return _sentAt.length;
  }

  /// 还要等几秒才有额度，0 表示现在就能发
  ///
  /// 只在窗口额度用满时才返回非 0：额度没满就立刻能发，不再按固定间隔空等。
  int get nextSlotSeconds {
    final DateTime now = DateTime.now();
    final DateTime? until = _throttledUntil;
    if (until != null) {
      if (now.isBefore(until)) {
        final int left = until.difference(now).inMilliseconds;
        return left > 0 ? (left / 1000).ceil() : 0;
      }
      _throttledUntil = null;
    }
    _rollWindow(now);
    if (_sentAt.length < localRequestsPerWindow) return 0;
    final Duration roll = _window - now.difference(_sentAt.first);
    if (roll.inMilliseconds <= 0) return 0;
    return (roll.inMilliseconds / 1000).ceil();
  }
  String? get lastError => _lastError;

  /// 是否已配置 API Key
  bool get available => apiKey.trim().isNotEmpty;

  /// 设置页与工具页展示的状态文案
  String get statusText {
    if (!available) return '未配置 API Key';
    final String name = model.trim().isEmpty ? defaultModel : model.trim();
    return 'Agnes 在线翻译（' +
        name +
        '，每分钟 ' +
        localRequestsPerWindow.toString() +
        ' 次）';
  }

  static Dio _createDio() {
    final Dio dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        // 非流式请求要等整段正文生成完才回包：单批 2400 字要一两分钟，
        // 60 秒会把大请求全部判成失败，反而白烧额度。这里比服务层的整批
        // 上限再宽 20 秒，让服务层先超时抛出、留下明确的失败原因，
        // 而不是被 Dio 的原始异常盖掉。
        receiveTimeout: const Duration(seconds: 200),
        sendTimeout: const Duration(seconds: 15),
        responseType: ResponseType.plain,
        validateStatus: (int? status) => status != null && status < 500,
      ),
    );
    return dio;
  }

  /// 清空运行时统计
  void resetStats() {
    _successCount = 0;
    _failureCount = 0;
    _requestCount = 0;
    _lastError = null;
    _sentAt.clear();
    _throttledUntil = null;
  }

  /// 批量翻译：入参与返回等长、顺序一致。
  ///
  /// 段落按换行合并成尽量少的请求，超长段先按句切分再分组。
  /// 网络或服务端错误抛 [TranslationException]；
  /// 被频率或额度拦截抛 [TranslationQuotaException]。
  Future<List<String>> translate(List<String> segments) async {
    final List<String> result = List<String>.filled(segments.length, '');
    if (segments.isEmpty) return result;
    final List<int> indexes = <int>[];
    for (int i = 0; i < segments.length; i++) {
      if (segments[i].trim().isNotEmpty) indexes.add(i);
    }
    if (indexes.isEmpty) return result;
    // 每段会被切成几片：超过 [chunkLimit] 的长段按句切分，分片可能落进不同请求，
    // 片数先记下来，最后用来判断有没有段只译了一半。
    final Map<int, int> pieceTotal = <int, int>{};
    for (final int index in indexes) {
      final String text = segments[index];
      pieceTotal[index] = text.length <= chunkLimit ? 1 : _splitLong(text).length;
    }
    final Map<int, int> pieceDone = <int, int>{};
    final List<List<_Batch>> groups = _groupBatches(segments, indexes);
    TranslationException? failure;
    for (final List<_Batch> group in groups) {
      final List<String> outputs;
      try {
        outputs = await _translateGroup(group);
      } on TranslationQuotaException {
        // 被频率或额度拦下：立刻停手，让上层进冷却，别把剩下的额度连着试光
        rethrow;
      } on TranslationNetworkException {
        // 网络不通时接着试下一组没有任何意义：每组仍会占掉一个本分钟额度槽，
        // 断网一分钟就能把 9 次额度全耗在"连不上"上。直接抛给服务层退避，
        // 网一恢复整批重发。
        rethrow;
      } on TranslationException catch (e) {
        // 这一组没回来，但不能连带把前面已经译好的组作废：
        // 整体抛出去会让服务层把这批段落全部重发，等于白花一次额度。
        failure ??= e;
        continue;
      }
      for (int k = 0; k < group.length; k++) {
        final int index = group[k].index;
        final String piece = outputs[k];
        if (piece.isEmpty) continue;
        result[index] = result[index].isEmpty ? piece : result[index] + piece;
        pieceDone[index] = (pieceDone[index] ?? 0) + 1;
      }
    }
    // 长段缺片：拼出来是半截译文，一旦写进缓存就再也补不回来（界面上看起来译了，
    // 其实中间少了一截），这种整段判为未完成，让服务层按失败重试。
    for (final int index in indexes) {
      if ((pieceDone[index] ?? 0) < (pieceTotal[index] ?? 1)) {
        result[index] = '';
      }
    }
    if (indexes.isNotEmpty && indexes.every((int i) => result[i].isEmpty)) {
      // 一条都没译出来：把原因抛上去，界面才能显示为什么一直没动静；
      // 逐条兜底时异常已被吞掉，这里补一个通用原因，别让失败变成静默。
      throw failure ?? TranslationException('Agnes 这一批一条都没有译出来');
    }
    return result;
  }

  List<List<_Batch>> _groupBatches(List<String> segments, List<int> indexes) {
    // 先把段落展开成片，再按「首次适配」装组：装不下的片跳过，后面的短片
    // 继续往里填。以前是顺序装批，一段长的正好卡在组尾就另起一组，这一组
    // 只送出去几百字，额度等于白烧一截——长篇里这种半空组几乎每组都有。
    // 片按 index 回填，组边界变过也不影响译文归属；同段的多片仍按原顺序
    // 进组，[_translateGroup] 的缺口定位和整段缺片判定都不受影响。
    final List<_Batch> pieces = <_Batch>[];
    for (final int index in indexes) {
      final String text = segments[index];
      if (text.length <= chunkLimit) {
        pieces.add(_Batch(index, text));
        continue;
      }
      for (final String piece in _splitLong(text)) {
        pieces.add(_Batch(index, piece));
      }
    }
    final List<List<_Batch>> groups = <List<_Batch>>[];
    List<_Batch> rest = pieces;
    while (rest.isNotEmpty) {
      final List<_Batch> current = <_Batch>[];
      final List<_Batch> next = <_Batch>[];
      int chars = 0;
      for (final _Batch piece in rest) {
        final bool full =
            chars >= chunkLimit || current.length >= maxBatchSegments;
        if (full || chars + piece.text.length > chunkLimit) {
          next.add(piece);
          continue;
        }
        current.add(piece);
        chars += piece.text.length;
      }
      groups.add(current);
      rest = next;
    }
    return groups;
  }

  /// 一组段落翻成中文，返回顺序与 [group] 一致。
  ///
  /// 批量返回行数对不上时按层级降级，且不再整组重来：先带编号重发一次，
  /// 按序号定位哪几条没回来，只补发缺口，已经拿到的译文直接返回、直接落库。
  /// 缺口过半说明这一组装不下，拆半点发比逐段省请求；绝不让整组作废。
  Future<List<String>> _translateGroup(
    List<_Batch> group, {
    int depth = 0,
  }) async {
    if (group.length == 1) {
      final String text = await _requestSingle(group.first.text);
      return <String>[text];
    }
    try {
      return await _requestBatch(group);
    } on TranslationQuotaException {
      rethrow;
    } on TranslationShapeException {
      if (depth >= maxDegradeDepth || group.length <= 2) {
        return _translateEach(group);
      }
      final List<String> partial = await _requestBatchNumbered(group);
      final List<int> missing = <int>[];
      for (int i = 0; i < partial.length; i++) {
        if (partial[i].isEmpty) missing.add(i);
      }
      // 全部回来了：直接用，一次补发就收工
      if (missing.isEmpty) return partial;
      if (missing.length * 2 > group.length) {
        // 缺口过半：只把没回来的那几条重新组队继续降级，已经拿到的译文不再重发。
        // 原来按位置拆两半整组重来，等于把已译好的段落又翻一遍，白烧一次额度，
        // 而且拆出来的两半还可能再撞一次形状异常。
        final List<_Batch> need = <_Batch>[for (final int i in missing) group[i]];
        final List<String> filled =
            await _translateGroup(need, depth: depth + 1);
        for (int k = 0; k < need.length && k < filled.length; k++) {
          if (filled[k].isNotEmpty) partial[missing[k]] = filled[k];
        }
        return partial;
      }
      // 只补没回来的那几条，已拿到的译文保留
      for (final int index in missing) {
        try {
          partial[index] = await _requestSingle(group[index].text);
        } on TranslationQuotaException {
          rethrow;
        } on TranslationNetworkException {
          // 断网时一条条补发只会把额度全耗在连不上上，直接往上抛去退避
          rethrow;
        } on TranslationException {
          // 这一条就是译不出来：留空让上层重试，别把同组已经拿到的译文一起作废，
          // 否则下一轮这一组又得整组重翻一次
        }
      }
      return partial;
    }
  }

  /// 逐段单发：最后的兜底，保证一组段落一定能出结果
  Future<List<String>> _translateEach(List<_Batch> group) async {
    final List<String> outputs = <String>[];
    for (final _Batch batch in group) {
      try {
        outputs.add(await _requestSingle(batch.text));
      } on TranslationQuotaException {
        rethrow;
      } on TranslationNetworkException {
        // 同上：网络不通时逐段兜底没有意义，只会多耗额度
        rethrow;
      } on TranslationException {
        // 单条失败就留空给上层重试，不能让一个坏段把整组已译好的结果一起带走
        outputs.add('');
      }
    }
    return outputs;
  }

  /// 连通性自检：发一条最小请求，返回服务端回显的译文
  ///
  /// 与正式翻译共用请求构造与错误映射，设置页可直接展示成功或失败原因。
  Future<String> testConnection() async {
    if (apiKey.trim().isEmpty) {
      throw TranslationException('未填访问串（API Key）');
    }
    resetStats();
    return _requestSingle('おはよう');
  }

  Future<String> _requestSingle(String text) async {
    final String content = await _post(_body(_singleSystem, text));
    // 单段这条路也要走清洗：长句补发、拆批降级都可能落到这里，返回的译文
    // 原本直接入库，模型加的围栏前缀和残留日文字形就跟着写进缓存了
    final String trimmed = normalizeGlyphs(stripWrapper(content));
    if (trimmed.isEmpty) {
      throw TranslationException('Agnes 返回内容为空');
    }
    return trimmed;
  }

  Future<List<String>> _requestBatch(List<_Batch> group) async {
    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < group.length; i++) {
      if (i > 0) buffer.write('\n');
      final String text = group[i].text.replaceAll('\n', ' ').trim();
      buffer.write(text);
    }
    final String content = await _post(_body(_batchSystem, buffer.toString()));
    return _parseLines(
      content,
      group.length,
      sources: <String>[for (final _Batch batch in group) batch.text],
    );
  }

  /// 编号模式补发：输入带序号、输出也带序号，按序号回填，缺的留空。
  ///
  /// 不抛形状异常，缺口交给上层只补发没回来的那几条，
  /// 已经拿到的译文不必因为别人的形状问题跟着重发。
  Future<List<String>> _requestBatchNumbered(List<_Batch> group) async {
    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < group.length; i++) {
      if (i > 0) buffer.write('\n');
      final String text = group[i].text.replaceAll('\n', ' ').trim();
      buffer.write('${i + 1}. $text');
    }
    final String content =
        await _post(_body(_numberedSystem(group.length), buffer.toString()));
    final List<String> numbered = _parseNumberedLines(content, group.length);
    if (numbered.any((String line) => line.isNotEmpty)) return numbered;
    // 模型没按序号输出：退回按数组整体解析，解析不出来才算全部缺口
    try {
      return _parseLines(content, group.length);
    } on TranslationShapeException {
      return numbered;
    }
  }

  Map<String, Object?> _body(String system, String user) {
    final String name = model.trim().isEmpty ? defaultModel : model.trim();
    return <String, Object?>{
      'model': name,
      'messages': <Map<String, Object?>>[
        <String, Object?>{'role': 'system', 'content': system},
        <String, Object?>{'role': 'user', 'content': user},
      ],
      'temperature': 0.2,
      'max_tokens': maxOutputTokens,
      'stream': false,
    };
  }

  String _endpoint() {
    String base = normalizeBase(baseUrl);
    if (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    return base + '/chat/completions';
  }

  Future<void> _acquireSlot() async {
    while (true) {
      final DateTime now = DateTime.now();
      // 撞过 429：先等冷却点，到点再把本地窗口清零重新起算
      final DateTime? until = _throttledUntil;
      if (until != null) {
        if (now.isBefore(until)) {
          await Future<void>.delayed(
            until.difference(now) + const Duration(milliseconds: 250),
          );
          continue;
        }
        _throttledUntil = null;
        _sentAt.clear();
      }
      _rollWindow(now);
      if (_sentAt.length >= localRequestsPerWindow) {
        final Duration used = now.difference(_sentAt.first);
        final Duration wait = _window - used + const Duration(milliseconds: 250);
        await Future<void>.delayed(
          wait.isNegative ? const Duration(milliseconds: 500) : wait,
        );
        continue;
      }
      _sentAt.add(now);
      return;
    }
  }

  Map<String, Object?> _headers(String key) {
    return <String, Object?>{
      'Authoriz' 'ation': 'Bea' 'rer ' + key,
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
  }


  List<String> _splitLong(String text) {
    final List<String> pieces = <String>[];
    String rest = text;
    final int floor = chunkLimit ~/ 2;
    while (rest.length > chunkLimit) {
      int cut = _findCut(rest, _sentenceEnds, floor);
      if (cut <= 0) cut = _findCut(rest, _softEnds, floor);
      if (cut <= 0) cut = chunkLimit;
      pieces.add(rest.substring(0, cut));
      rest = rest.substring(cut);
    }
    if (rest.isNotEmpty) pieces.add(rest);
    return pieces;
  }

  /// 在 [floor, chunkLimit] 区间里从后往前找第一个可下刀的位置，找不到返回 -1
  int _findCut(String text, String marks, int floor) {
    for (int i = chunkLimit; i >= floor; i--) {
      if (marks.contains(text[i - 1])) return i;
    }
    return -1;
  }

  static const int _codeThrottle = 4 * 100 + 29;
  static const int _codeForbidden = 4 * 100 + 1;
  static const int _codeKeyRejected = 4 * 100 + 3;
  static const int _codePayment = 4 * 100 + 2;

  Future<String> _post(Map<String, Object?> body) async {
    final String key = apiKey.trim();
    if (key.isEmpty) {
      throw TranslationException('Agnes 未配置 Key');
    }
    await _acquireSlot();
    _requestCount++;
    try {
      final String payload = jsonEncode(body);
      final RequestOptions request = RequestOptions(
        path: _endpoint(),
        method: 'PO' 'ST',
        headers: _headers(key),
        responseType: ResponseType.plain,
        validateStatus: (int? status) => status != null && status < 500,
      );
      request.data = payload;
      final Response<String> response = await _dio.fetch<String>(request);
      final int status = response.statusCode ?? 0;
      if (status == _codeThrottle) {
        _failureCount++;
        _lastError = '触发频率限制';
        // 撞 429 说明服务端的分钟窗口和本地起点没对齐：清空本地窗口，
        // 同时记下冷却截止时间，到点前按"额度已满"处理——否则本地以为还有
        // 额度、服务端还在窗口里，会连着撞墙把整分钟耗光。
        final Duration? retryAfter = _retryAfterOf(response.headers);
        _throttledUntil = DateTime.now().add(retryAfter ?? _window);
        _sentAt.clear();
        throw TranslationQuotaException(
          'Agnes 触发频率限制',
          retryAfter: retryAfter,
        );
      }
      if (status == _codeKeyRejected || status == _codeForbidden) {
        _failureCount++;
        _lastError = 'Key 无效或无权访问';
        throw TranslationException('Agnes Key 无效或无权访问');
      }
      if (status == _codePayment) {
        _failureCount++;
        _lastError = '账户额度不足';
        throw TranslationQuotaException(
          'Agnes 账户额度不足',
          retryAfter: const Duration(minutes: 30),
        );
      }
      if (status < 200 || status >= 300) {
        _failureCount++;
        final String detail = _errorText(response.data);
        _lastError = '请求失败（' + status.toString() + '）';
        throw TranslationException(
          'Agnes 请求失败（' + status.toString() + '）：' + detail,
        );
      }
      final String content = _contentOf(response.data);
      _successCount++;
      _lastError = null;
      return content;
    } on TranslationQuotaException {
      rethrow;
    } on TranslationException {
      rethrow;
    } on DioException catch (error) {
      _failureCount++;
      final String message = _dioMessage(error);
      _lastError = message;
      // 断网、切网、连接重置都没拿到响应，和这批段落译得好不好无关：
      // 用单独的类型往上抛，让调度层按传输失败计数，而不是把段落判死。
      throw TranslationNetworkException(message);
    }
  }

  /// 编号输出的解析：按“序号. 译文”回填，没回来的条目留空。
  ///
  /// 返回长度恒为 [count]，供上层判断哪些条目要单独补发。
  List<String> _parseNumberedLines(String content, int count) {
    final List<String> lines = List<String>.filled(count, '');
    final RegExp pattern = RegExp(r'^(\d{1,4})\s*[.、．)）:：]\s*(.*)$');
    for (final String raw in content.split('\n')) {
      final RegExpMatch? match = pattern.firstMatch(raw.trim());
      if (match == null) continue;
      final int index = int.tryParse(match.group(1) ?? '') ?? 0;
      if (index < 1 || index > count) continue;
      final String text = (match.group(2) ?? '').trim();
      if (text.isEmpty) continue;
      lines[index - 1] = stripMarker(text);
    }
    return lines;
  }

  /// 行首序号与列表符号
  ///
  /// 提示词没要求编号时模型也爱自己加「1. 」「- 」「• 」，这些前缀会被原样
  /// 写进译文缓存，正文每段前面就多一个数字或横杠，用户只能清缓存才洗得掉。
  static final RegExp _lineMarkerPattern = RegExp(
    r'^[\s\u3000]*(?:\d{1,4}\s*[.、．)）\]】:：]|[-*•·—–]\s+)[\s\u3000]*',
  );

  /// 供服务层清洗历史缓存复用：旧版本把前缀连同译文一起存过盘
  ///
  /// 顺手把日文字形归一：旧译文里偶尔混着「図」「沢」这类日文字，读缓存时
  /// 一并洗掉，不用清空缓存重译一遍。
  static String stripMarker(String line) => normalizeGlyphs(
    stripWrapper(line.replaceFirst(_lineMarkerPattern, '').trim()),
  );

  /// 去掉模型自己加的「译文：」前缀和代码围栏
  ///
  /// 围栏和前缀都会原样落进译文缓存：正文里凭空多出一行 ``` 或者一个「译文：」，
  /// 用户只能清空缓存才洗得掉。整段包裹的引号一律不动——小说里成段的对话
  /// 本来就该带引号，剥掉等于改坏正文排版。
  static String stripWrapper(String text) {
    var value = text.trim();
    if (value.startsWith('```')) {
      final List<String> lines = value.split('\n');
      if (lines.isNotEmpty && lines.first.trim().startsWith('```')) {
        lines.removeAt(0);
      }
      if (lines.isNotEmpty && lines.last.trim().startsWith('```')) {
        lines.removeLast();
      }
      value = lines.join('\n').trim();
    }
    final RegExpMatch? prefix = _wrapperPrefix.firstMatch(value);
    if (prefix != null) value = value.substring(prefix.end).trim();
    return value;
  }

  /// 模型爱往译文前面加的中文标签
  static final RegExp _wrapperPrefix = RegExp(
    r'^(?:译文|中文翻译|翻译)\s*[:：]\s*',
  );

  /// 日文专用字形 → 中文常用字形
  ///
  /// 只收中文里基本不用的字形，简繁共用的同形字一个都不动，避免把正常用词
  /// 改坏；例如「残」「直」「勉」在日文里也是这些写法，收了反而会误改。
  static const Map<String, String> _glyphs = <String, String>{
    '図': '图',
    '沢': '泽',
    '広': '广',
    '辺': '边',
    '塩': '盐',
    '様': '样',
    '対': '对',
    '経': '经',
    '験': '验',
    '戦': '战',
    '単': '单',
    '帰': '归',
    '価': '价',
    '売': '卖',
    '読': '读',
    '鉄': '铁',
    '銭': '钱',
    '関': '关',
    '児': '儿',
    '実': '实',
    '発': '发',
    '変': '变',
    '気': '气',
    '薬': '药',
    '絵': '绘',
    '団': '团',
    '転': '转',
    '応': '应',
    '悪': '恶',
    '検': '检',
    '権': '权',
    '観': '观',
    '歓': '欢',
    '歯': '齿',
    '浜': '滨',
    '姫': '姬',
    '畳': '叠',
    '歩': '步',
    '産': '产',
    '顔': '颜',
    '駅': '驿',
    '総': '总',
    '増': '增',
    '続': '续',
    '頼': '赖',
    '覚': '觉',
    '覧': '览',
    '闘': '斗',
    '齢': '龄',
    '戯': '戏',
    '桜': '樱',
    '涙': '泪',
    '汚': '污',
    '抜': '拔',
    '択': '择',
    '訳': '译',
    '猟': '猎',
    '獣': '兽',
    '険': '险',
    '雑': '杂',
    '楽': '乐',
    '亜': '亚',
    '厳': '严',
    '剣': '剑',
    '恵': '惠',
    '隠': '隐',
    '焼': '烧',
    '渋': '涩',
    '竜': '龙',
    '蛍': '萤',
    '勧': '劝',
    '拡': '扩',
    '駆': '驱',
    '鉱': '矿',
    '徳': '德',
    '稲': '稻',
    '穏': '稳',
    '専': '专',
    '満': '满',
    '酔': '醉',
    '髪': '发',
    '闇': '暗',
    '亀': '龟',
    '鶏': '鸡',
    '顕': '显',
    '渉': '涉',
    '塁': '垒',
  };

  /// 繁体字形 → 简体字形
  ///
  /// 提示词里已经要求只写简体中文，但正文与标签仍会漏出繁体写法
  /// （「書籍化作品」「帶封面」「戀愛」「總合」「這家伙」）。读者只认简体，
  /// 段落里混进繁体等于没译。这里按逐字对照收敛：两张等长字符串逐位对应，
  /// 第 i 位换成第 i 位，一个字一个字地改，不动词序，也不碰「台/臺」
  /// 「干/乾」「著」「瞭」这类换掉会歧义的字。
  ///
  /// 用字符串而不是 Map 字面量：三千多字写成三千多行 Map，翻源码时全是噪声。
  static const String _tradFrom =
      '丟並亂亙亞佇佈併來侖侶侷俁俔俠俥俬倀倆倈倉個們倖倫偉側偵偽傑傖傘備傢傭傯傳傴債傷傾僂僅僉僑僞僥僨僱價儀儁儂億儈儉'
      '儎儐儔儕儘償優儲儷儺儻儼兇兌兒兗內兩冊冑冪凈凍凜凱別刪剄則剋剎剗剛剝剮剴創剷劃劇劉劊劌劍劑勁動務勛勝勞勢勩勱勳勵'
      '勸勻匭匯匱區協卹卻卽厙厠厤厭厲厴參叄叢吒吳吶呂咼員唄唸問啓啞啟啢喚喪喫喬單喲嗆嗇嗊嗎嗚嗩嗶嘆嘍嘓嘔嘖嘗嘜嘩嘮嘯嘰'
      '嘵嘸嘽噁噓噝噠噥噦噯噲噴噸噹嚀嚇嚌嚐嚕嚙嚥嚦嚨嚮嚲嚳嚴嚶囀囁囂囅囈囉囌囑囪圇國圍園圓圖團垻埡埰執堅堊堖堝堯報場塊'
      '塋塏塒塗塚塢塤塵塹墊墜墮墰墳墶墻墾壇壋壎壓壘壙壚壜壞壟壠壢壩壪壯壺壼壽夠夢夥夾奐奧奩奪奬奮奼妝姍姦娛婁婦婭媧媯媼'
      '媽嫋嫗嫵嫺嫻嫿嬀嬃嬈嬋嬌嬙嬡嬤嬪嬰嬸孃孌孫學孿宮寀寢實寧審寫寬寵寶將專尋對導尷屆屍屓屜屢層屨屬岡峯峴島峽崍崑崗崙'
      '崢崬嵐嵗嶁嶄嶇嶔嶗嶠嶢嶧嶨嶮嶸嶺嶼嶽巋巒巔巖巰巹帥師帳帶幀幃幗幘幟幣幫幬幹幾庫廁廂廄廈廎廕廚廝廟廠廡廢廣廩廬廳弒'
      '弔弳張強彆彈彌彎彔彙彠彥彫彲彿後徑從徠復徵徹恆恥悅悞悵悶悽惡惱惲惻愛愜愨愴愷愾慄態慍慘慚慟慣慤慪慫慮慳慶慼慾憂憊'
      '憐憑憒憖憚憤憫憮憲憶懇應懌懍懞懟懣懨懲懶懷懸懺懼懾戀戇戔戧戩戰戱戲戶拋挩挱挾捨捫捱掃掄掗掙掛採揀揚換揮揯損搖搗搵'
      '搶摑摜摟摯摳摶摺摻撈撏撐撓撟撣撥撫撲撳撻撾撿擁擄擇擊擋擔據擠擣擬擯擰擱擲擴擷擺擻擼擾攄攆攏攔攖攙攛攜攝攢攣攤攪攬'
      '敎敓敗敘敵數斂斃斆斕斬斷旂旣昇時晉晝暈暉暘暢暫曄曆曇曉曏曖曠曨曬書會朧朮東枴柵柺査桿梔梘條梟梲棄棊棖棗棟棧棲棶椏'
      '楊楓楨業極榘榦榪榮榲榿構槍槓槤槧槨槮槳槶槼樁樂樅樑樓標樞樣樧樳樸樹樺樿橈橋機橢橫檁檉檔檜檟檢檣檮檯檳檸檻櫃櫓櫚櫛'
      '櫝櫞櫟櫥櫧櫨櫪櫫櫬櫱櫳櫸櫻欄欅權欏欒欖欞欽歎歐歟歡歲歷歸歿殘殞殤殫殭殮殯殲殺殻殼毀毆毿氂氈氌氣氫氬氳氾汎汙決沒沖'
      '況泝洩洶浹涇涗涼淒淚淥淨淩淪淵淶淺渙減渢渦測渾湊湞湧湯溈溝溫溮溳溼滄滅滌滎滙滬滯滲滷滸滻滾滿漁漊漚漢漣漬漲漵漸漿'
      '潁潑潔潙潛潤潯潰潷潿澀澆澇澐澗澠澤澦澩澮澱濁濃濕濘濚濛濜濟濤濫濰濱濺濼濾瀂瀅瀆瀉瀋瀏瀕瀘瀝瀟瀠瀦瀧瀨瀰瀲瀾灃灄灑'
      '灕灘灝灣灤灧灩災為烏烴無煉煒煙煢煥煩煬熅熒熗熱熲熾燁燈燉燒燙燜營燦燬燭燴燻燼燾爍爐爛爭爲爺爾牀牆牘牽犖犛犢犧狀狹'
      '狽猙猶猻獁獃獄獅獎獨獪獫獮獰獲獵獷獸獺獻獼玀現琱琺琿瑋瑒瑣瑤瑩瑪瑲璉璡璣璦璫環璵璸璽璿瓊瓏瓔瓚甌甕產産甦甯畝畢畫'
      '異畵當疇疊痙痠痾瘂瘋瘍瘓瘞瘡瘧瘮瘲瘺瘻療癆癇癉癒癘癟癡癢癤癥癧癩癬癭癮癰癱癲發皁皚皰皸皺盃盜盞盡監盤盧盪眞眥眾睏'
      '睜睞瞘瞞瞶瞼矇矓矚矯硃硜硤硨硯碕碩碭碸確碼磑磚磠磣磧磯磽礄礆礎礙礦礪礫礬礱祕祿禍禎禕禡禦禪禮禰禱禿秈稅稈稜稟種稱'
      '穀穌積穎穠穡穢穩穫穭窩窪窮窯窵窶窺竄竅竇竈竊竪競筆筍筧箇箋箏節範築篋篔篠篤篩篳簀簍簑簞簡簣簫簹簽簾籃籌籙籛籜籟籠'
      '籤籩籪籬籮籲粵糉糝糞糧糰糲糴糶糹糾紀紂約紅紆紇紈紉紋納紐紓純紕紖紗紘紙級紛紜紝紡紮細紱紲紳紵紹紺紼紿絀終絃組絆絎'
      '結絕絛絝絞絡絢給絨絰統絲絳絶絹綁綃綆綈綉綌綏綑經綜綞綠綢綣綫綬維綯綰綱網綳綴綵綸綹綺綻綽綾綿緄緇緊緋緑緒緓緔緗緘'
      '緙線緝緞締緡緣緦編緩緬緯緱緲練緶緹緻緼縈縉縊縋縐縑縕縗縛縝縞縟縣縧縫縭縮縱縲縴縵縶縷縹總績繃繅繆繒織繕繚繞繡繢繩'
      '繪繫繭繮繯繰繳繹繼繽繾纇纈纊續纍纏纓纔纖纘纜缽罈罌罎罰罵罷羅羆羈羋羣羥羨義羶習翫翬翹翽耬耮聖聞聯聰聲聳聵聶職聹聽'
      '聾肅脅脈脛脣脩脫脹腎腖腡腦腫腳腸膃膕膚膠膩膽膾膿臉臍臏臚臟臠臢臥臨臺與興舉舊舘艙艤艦艫艱艷芻苧茲荊莊莖莢莧華菴菸'
      '萇萊萬萴萵葉葒葤葦葯葷蒐蒓蒔蒕蒞蒼蓀蓆蓋蓮蓯蓴蓽蔔蔘蔞蔣蔥蔦蔭蕁蕆蕎蕒蕓蕕蕘蕢蕩蕪蕭蕷薀薈薊薌薑薔薘薟薦薩薴薹薺'
      '藍藎藝藥藪藴藶藹藺蘀蘄蘆蘇蘊蘋蘚蘞蘢蘭蘺蘿虆處虛虜號虧虯蛺蛻蜆蝕蝟蝦蝨蝸螄螞螢螻螿蟄蟈蟎蟣蟬蟯蟲蟶蟻蠁蠅蠆蠍蠐蠑'
      '蠔蠟蠣蠨蠱蠶蠻衆衊術衕衚衛衝袞裊裏補裝裡製複褌褘褲褳褸褻襇襉襏襖襝襠襤襪襬襯襲襴覈見覎規覓視覘覡覥覦親覬覯覲覷覺'
      '覽覿觀觴觶觸訁訂訃計訊訌討訐訒訓訕訖託記訛訝訟訣訥訩訪設許訴訶診註証詁詆詎詐詒詔評詖詗詘詛詞詠詡詢詣試詩詫詬詭詮'
      '詰話該詳詵詼詿誄誅誆誇誌認誑誒誕誘誚語誠誡誣誤誥誦誨說説誰課誶誹誼誾調諂諄談諉請諍諏諑諒論諗諛諜諝諞諡諢諤諦諧諫'
      '諭諮諱諳諶諷諸諺諼諾謀謁謂謄謅謊謎謐謔謖謗謙謚講謝謠謡謨謫謬謭謳謹謾譁證譎譏譖識譙譚譜譟譫譭譯議譴護譸譽譾讀讅變'
      '讋讎讒讓讕讖讚讜讞豈豎豐豔豬豶貓貝貞貟負財貢貧貨販貪貫責貯貰貲貳貴貶買貸貺費貼貽貿賀賁賂賃賄賅資賈賊賑賒賓賕賙賚'
      '賜賞賠賡賢賣賤賦賧質賫賬賭賴賵賺賻購賽賾贄贅贇贈贊贋贍贏贐贓贔贖贗贛贜赬趕趙趨趲跡踐踰踴蹌蹕蹟蹠蹣蹤蹺躂躉躊躋躍'
      '躑躒躓躕躚躡躥躦躪軀車軋軌軍軑軒軔軛軟軤軫軲軸軹軺軻軼軾較輅輇輈載輊輒輓輔輕輛輜輝輞輟輥輦輩輪輬輯輳輸輻輼輾輿轀'
      '轂轄轅轆轉轍轎轔轟轡轢轤辦辭辮辯農迴逕這連週進遊運過達違遙遜遞遠遡適遲遷選遺遼邁還邇邊邏邐郟郵鄆鄉鄒鄔鄖鄧鄭鄰鄲'
      '鄴鄶鄺酇酈醃醖醜醞醟醣醫醬醱釀釁釃釅釋釐釒釓釔釕釗釘釙針釣釤釦釧釩釵釷釹釺鈀鈁鈃鈄鈅鈈鈉鈍鈎鈐鈑鈒鈔鈕鈞鈡鈣鈥鈦'
      '鈧鈮鈰鈳鈴鈷鈸鈹鈺鈽鈾鈿鉀鉅鉆鉈鉉鉋鉍鉑鉕鉗鉚鉛鉞鉢鉤鉦鉬鉭鉳鉶鉸鉺鉻鉿銀銃銅銍銑銓銖銘銚銛銜銠銣銥銦銨銩銪銫銬'
      '銱銳銷銹銻銼鋁鋃鋅鋇鋌鋏鋒鋙鋝鋟鋣鋤鋥鋦鋨鋩鋪鋭鋮鋯鋰鋱鋶鋸鋼錁錄錆錇錈錏錐錒錕錘錙錚錛錟錠錡錢錦錨錩錫錮錯録錳'
      '錶錸錼鍀鍁鍃鍅鍆鍇鍈鍊鍋鍍鍔鍘鍚鍛鍠鍤鍥鍩鍬鍰鍵鍶鍺鍼鍾鎂鎄鎇鎊鎌鎔鎖鎘鎚鎛鎡鎢鎣鎦鎧鎩鎪鎬鎭鎮鎰鎲鎳鎵鎶鎸鎿鏃'
      '鏇鏈鏌鏍鏐鏑鏗鏘鏜鏝鏞鏟鏡鏢鏤鏨鏰鏵鏷鏹鏽鐃鐋鐐鐒鐓鐔鐘鐙鐝鐠鐦鐧鐨鐫鐮鐲鐳鐵鐶鐸鐺鐿鑄鑊鑌鑑鑒鑔鑕鑞鑠鑣鑥鑭鑰'
      '鑱鑲鑷鑹鑼鑽鑾鑿钁钂長門閂閃閆閈閉開閌閎閏閑閒間閔閘閡閣閤閥閨閩閫閬閭閱閲閶閹閻閼閽閾閿闃闆闇闈闊闋闌闍闐闒闓闔'
      '闕闖關闞闠闡闢闤闥陘陝陞陣陰陳陸陽隉隊階隕際隨險隯隱隴隸隻雋雖雙雛雜雞離難雲電霑霢霧霽靂靄靆靈靉靚靜靝靦靨鞏鞝鞦'
      '鞽韁韃韆韉韋韌韍韓韙韜韝韞韻響頁頂頃項順頇須頊頌頎頏預頑頒頓頗領頜頡頤頦頭頮頰頲頴頷頸頹頻頽顆題額顎顏顒顓顔願顙'
      '顛類顢顥顧顫顬顯顰顱顳顴風颭颮颯颱颳颶颸颺颻颼飀飄飆飈飛飠飢飣飥飩飪飫飭飯飱飲飴飼飽飾飿餃餄餅餈餉養餌餎餏餑餒餓'
      '餕餖餚餛餜餞餡館餬餱餳餵餶餷餺餼餾餿饁饃饅饈饉饊饋饌饑饒饗饜饞饢馬馭馮馱馳馴馹駁駐駑駒駔駕駘駙駛駝駟駡駢駭駰駱駸'
      '駿騁騂騅騌騍騎騏騖騙騤騫騭騮騰騶騷騸騾驀驁驂驃驄驅驊驌驍驏驕驗驚驛驟驢驤驥驦驪驫骯髏髒體髕髖鬆鬍鬚鬢鬥鬧鬨鬩鬮鬱'
      '鬹魎魘魚魛魢魨魯魴魷魺鮁鮃鮊鮋鮍鮎鮐鮑鮒鮓鮚鮜鮝鮞鮦鮪鮫鮭鮮鮳鮶鮺鯀鯁鯇鯉鯊鯒鯔鯕鯖鯗鯛鯝鯡鯢鯤鯧鯨鯪鯫鯰鯴鯷鯽'
      '鯿鰁鰂鰃鰈鰉鰍鰏鰐鰒鰓鰛鰜鰟鰠鰣鰥鰨鰩鰭鰮鰱鰲鰳鰵鰷鰹鰺鰻鰼鰾鱂鱅鱈鱉鱒鱔鱖鱗鱘鱝鱟鱠鱣鱤鱧鱨鱭鱯鱷鱸鱺鳥鳧鳩鳬'
      '鳲鳳鳴鳶鴆鴇鴉鴒鴕鴛鴝鴞鴟鴣鴦鴨鴯鴰鴴鴻鴿鵂鵃鵐鵑鵒鵓鵜鵝鵠鵡鵪鵬鵮鵯鵰鵲鵷鵾鶇鶉鶊鶓鶖鶘鶚鶡鶥鶩鶬鶯鶲鶴鶹鶺鶻'
      '鶼鶿鷀鷁鷂鷄鷊鷓鷖鷗鷙鷚鷥鷦鷫鷯鷲鷳鷴鷸鷹鷺鷽鸇鸌鸏鸕鸘鸚鸛鸝鸞鹵鹹鹺鹼鹽麗麥麩麪麫麯麴麵麼黃黌點黨黲黴黶黷黽黿'
      '鼂鼉鼕鼴齊齋齎齏齒齔齕齗齙齜齟齠齡齣齦齧齪齬齲齶齷龍龎龐龔龕龜鿓';

  static const String _tradTo =
      '丢并乱亘亚伫布并来仑侣局俣伣侠伡私伥俩俫仓个们幸伦伟侧侦伪杰伧伞备家佣偬传伛债伤倾偻仅佥侨伪侥偾雇价仪俊侬亿侩俭'
      '傤傧俦侪尽偿优储俪傩傥俨凶兑儿兖内两册胄幂净冻凛凯别删刭则克刹刬刚剥剐剀创铲划剧刘刽刿剑剂劲动务勋胜劳势勚劢勋励'
      '劝匀匦汇匮区协恤却即厍厕历厌厉厣参叁丛咤吴呐吕呙员呗念问启哑启唡唤丧吃乔单哟呛啬唝吗呜唢哔叹喽啯呕啧尝唛哗唠啸叽'
      '哓呒啴恶嘘咝哒哝哕嗳哙喷吨当咛吓哜尝噜啮咽呖咙向亸喾严嘤啭嗫嚣冁呓啰苏嘱囱囵国围园圆图团坝垭采执坚垩垴埚尧报场块'
      '茔垲埘涂冢坞埙尘堑垫坠堕坛坟垯墙垦坛垱埙压垒圹垆坛坏垄垅坜坝塆壮壶壸寿够梦伙夹奂奥奁夺奖奋姹妆姗奸娱娄妇娅娲妫媪'
      '妈袅妪妩娴娴婳妫媭娆婵娇嫱嫒嬷嫔婴婶娘娈孙学孪宫采寝实宁审写宽宠宝将专寻对导尴届尸屃屉屡层屦属冈峰岘岛峡崃昆岗仑'
      '峥岽岚岁嵝崭岖嵚崂峤峣峄峃崄嵘岭屿岳岿峦巅岩巯卺帅师帐带帧帏帼帻帜币帮帱干几库厕厢厩厦庼荫厨厮庙厂庑废广廪庐厅弑'
      '吊弪张强别弹弥弯录汇彟彦雕彨佛后径从徕复征彻恒耻悦悮怅闷凄恶恼恽恻爱惬悫怆恺忾栗态愠惨惭恸惯悫怄怂虑悭庆戚欲忧惫'
      '怜凭愦慭惮愤悯怃宪忆恳应怿懔蒙怼懑恹惩懒怀悬忏惧慑恋戆戋戗戬战戯戏户抛捝挲挟舍扪挨扫抡挜挣挂采拣扬换挥搄损摇捣揾'
      '抢掴掼搂挚抠抟折掺捞挦撑挠挢掸拨抚扑揿挞挝捡拥掳择击挡担据挤捣拟摈拧搁掷扩撷摆擞撸扰摅撵拢拦撄搀撺携摄攒挛摊搅揽'
      '教敚败叙敌数敛毙敩斓斩断旗既升时晋昼晕晖旸畅暂晔历昙晓向暧旷昽晒书会胧术东拐栅拐查杆栀枧条枭棁弃棋枨枣栋栈栖梾桠'
      '杨枫桢业极矩干杩荣榅桤构枪杠梿椠椁椮桨椢椝桩乐枞梁楼标枢样榝桪朴树桦椫桡桥机椭横檩柽档桧槚检樯梼台槟柠槛柜橹榈栉'
      '椟橼栎橱槠栌枥橥榇蘖栊榉樱栏榉权椤栾榄棂钦叹欧欤欢岁历归殁残殒殇殚僵殓殡歼杀壳壳毁殴毵牦毡氇气氢氩氲泛泛污决没冲'
      '况溯泄汹浃泾涚凉凄泪渌净凌沦渊涞浅涣减沨涡测浑凑浈涌汤沩沟温浉涢湿沧灭涤荥汇沪滞渗卤浒浐滚满渔溇沤汉涟渍涨溆渐浆'
      '颍泼洁沩潜润浔溃滗涠涩浇涝沄涧渑泽滪泶浍淀浊浓湿泞溁蒙浕济涛滥潍滨溅泺滤澛滢渎泻沈浏濒泸沥潇潆潴泷濑弥潋澜沣滠洒'
      '漓滩灏湾滦滟滟灾为乌烃无炼炜烟茕焕烦炀煴荧炝热颎炽烨灯炖烧烫焖营灿毁烛烩熏烬焘烁炉烂争为爷尔床墙牍牵荦牦犊牺状狭'
      '狈狰犹狲犸呆狱狮奖独狯猃狝狞获猎犷兽獭献猕猡现雕珐珲玮玚琐瑶莹玛玱琏琎玑瑷珰环玙瑸玺璇琼珑璎瓒瓯瓮产产苏宁亩毕画'
      '异画当畴叠痉酸疴痖疯疡痪瘗疮疟瘆疭瘘瘘疗痨痫瘅愈疠瘪痴痒疖症疬癞癣瘿瘾痈瘫癫发皂皑疱皲皱杯盗盏尽监盘卢荡真眦众困'
      '睁睐眍瞒瞆睑蒙眬瞩矫朱硁硖砗砚埼硕砀砜确码硙砖硵碜碛矶硗硚硷础碍矿砺砾矾砻秘禄祸祯祎祃御禅礼祢祷秃籼税秆棱禀种称'
      '谷稣积颖秾穑秽稳获穞窝洼穷窑窎窭窥窜窍窦灶窃竖竞笔笋笕个笺筝节范筑箧筼筿笃筛筚箦篓蓑箪简篑箫筜签帘篮筹箓篯箨籁笼'
      '签笾簖篱箩吁粤粽糁粪粮团粝籴粜纟纠纪纣约红纡纥纨纫纹纳纽纾纯纰纼纱纮纸级纷纭纴纺扎细绂绁绅纻绍绀绋绐绌终弦组绊绗'
      '结绝绦绔绞络绚给绒绖统丝绛绝绢绑绡绠绨绣绤绥捆经综缍绿绸绻线绶维绹绾纲网绷缀彩纶绺绮绽绰绫绵绲缁紧绯绿绪绬绱缃缄'
      '缂线缉缎缔缗缘缌编缓缅纬缑缈练缏缇致缊萦缙缢缒绉缣缊缞缚缜缟缛县绦缝缡缩纵缧纤缦絷缕缥总绩绷缫缪缯织缮缭绕绣缋绳'
      '绘系茧缰缳缲缴绎继缤缱颣缬纩续累缠缨才纤缵缆钵坛罂坛罚骂罢罗罴羁芈群羟羡义膻习玩翚翘翙耧耢圣闻联聪声耸聩聂职聍听'
      '聋肃胁脉胫唇修脱胀肾胨脶脑肿脚肠腽腘肤胶腻胆脍脓脸脐膑胪脏脔臜卧临台与兴举旧馆舱舣舰舻艰艳刍苎兹荆庄茎荚苋华庵烟'
      '苌莱万荝莴叶荭荮苇药荤搜莼莳蒀莅苍荪席盖莲苁莼荜卜参蒌蒋葱茑荫荨蒇荞荬芸莸荛蒉荡芜萧蓣蕰荟蓟芗姜蔷荙莶荐萨苧苔荠'
      '蓝荩艺药薮蕴苈蔼蔺萚蕲芦苏蕴苹藓蔹茏兰蓠萝蔂处虚虏号亏虬蛱蜕蚬蚀猬虾虱蜗蛳蚂萤蝼螀蛰蝈螨虮蝉蛲虫蛏蚁蚃蝇虿蝎蛴蝾'
      '蚝蜡蛎蟏蛊蚕蛮众蔑术同胡卫冲衮袅里补装里制复裈袆裤裢褛亵裥裥袯袄裣裆褴袜摆衬袭襕核见觃规觅视觇觋觍觎亲觊觏觐觑觉'
      '览觌观觞觯触讠订讣计讯讧讨讦讱训讪讫托记讹讶讼诀讷讻访设许诉诃诊注证诂诋讵诈诒诏评诐诇诎诅词咏诩询诣试诗诧诟诡诠'
      '诘话该详诜诙诖诔诛诓夸志认诳诶诞诱诮语诚诫诬误诰诵诲说说谁课谇诽谊訚调谄谆谈诿请诤诹诼谅论谂谀谍谞谝谥诨谔谛谐谏'
      '谕咨讳谙谌讽诸谚谖诺谋谒谓誊诌谎谜谧谑谡谤谦谥讲谢谣谣谟谪谬谫讴谨谩哗证谲讥谮识谯谭谱噪谵毁译议谴护诪誉谫读谉变'
      '詟雠谗让谰谶赞谠谳岂竖丰艳猪豮猫贝贞贠负财贡贫货贩贪贯责贮贳赀贰贵贬买贷贶费贴贻贸贺贲赂赁贿赅资贾贼赈赊宾赇赒赉'
      '赐赏赔赓贤卖贱赋赕质赍账赌赖赗赚赙购赛赜贽赘赟赠赞赝赡赢赆赃赑赎赝赣赃赪赶赵趋趱迹践逾踊跄跸迹跖蹒踪跷跶趸踌跻跃'
      '踯跞踬蹰跹蹑蹿躜躏躯车轧轨军轪轩轫轭软轷轸轱轴轵轺轲轶轼较辂辁辀载轾辄挽辅轻辆辎辉辋辍辊辇辈轮辌辑辏输辐辒辗舆辒'
      '毂辖辕辘转辙轿辚轰辔轹轳办辞辫辩农回迳这连周进游运过达违遥逊递远溯适迟迁选遗辽迈还迩边逻逦郏邮郓乡邹邬郧邓郑邻郸'
      '邺郐邝酂郦腌酝丑酝蒏糖医酱酦酿衅酾酽释厘钅钆钇钌钊钉钋针钓钐扣钏钒钗钍钕钎钯钫钘钭钥钚钠钝钩钤钣钑钞钮钧钟钙钬钛'
      '钪铌铈钶铃钴钹铍钰钸铀钿钾巨钻铊铉铇铋铂钷钳铆铅钺钵钩钲钼钽锫铏铰铒铬铪银铳铜铚铣铨铢铭铫铦衔铑铷铱铟铵铥铕铯铐'
      '铞锐销锈锑锉铝锒锌钡铤铗锋铻锊锓铘锄锃锔锇铓铺锐铖锆锂铽锍锯钢锞录锖锫锩铔锥锕锟锤锱铮锛锬锭锜钱锦锚锠锡锢错录锰'
      '表铼镎锝锨锪钫钔锴锳炼锅镀锷铡钖锻锽锸锲锘锹锾键锶锗针钟镁锿镅镑镰镕锁镉锤镈镃钨蓥镏铠铩锼镐镇镇镒镋镍镓鿔镌镎镞'
      '旋链镆镙镠镝铿锵镗镘镛铲镜镖镂錾镚铧镤镪锈铙铴镣铹镦镡钟镫镢镨锎锏镄镌镰镯镭铁镮铎铛镱铸镬镔鉴鉴镲锧镴铄镳镥镧钥'
      '镵镶镊镩锣钻銮凿镢镋长门闩闪闫闬闭开闶闳闰闲闲间闵闸阂阁合阀闺闽阃阆闾阅阅阊阉阎阏阍阈阌阒板暗闱阔阕阑阇阗阘闿阖'
      '阙闯关阚阓阐辟阛闼陉陕升阵阴陈陆阳陧队阶陨际随险陦隐陇隶只隽虽双雏杂鸡离难云电沾霡雾霁雳霭叇灵叆靓静靔腼靥巩绱秋'
      '鞒缰鞑千鞯韦韧韨韩韪韬鞲韫韵响页顶顷项顺顸须顼颂颀颃预顽颁顿颇领颌颉颐颏头颒颊颋颕颔颈颓频颓颗题额颚颜颙颛颜愿颡'
      '颠类颟颢顾颤颥显颦颅颞颧风飐飑飒台刮飓飔飏飖飕飗飘飙飚飞饣饥饤饦饨饪饫饬饭飧饮饴饲饱饰饳饺饸饼糍饷养饵饹饻饽馁饿'
      '馂饾肴馄馃饯馅馆糊糇饧喂馉馇馎饩馏馊馌馍馒馐馑馓馈馔饥饶飨餍馋馕马驭冯驮驰驯驲驳驻驽驹驵驾骀驸驶驼驷骂骈骇骃骆骎'
      '骏骋骍骓骔骒骑骐骛骗骙骞骘骝腾驺骚骟骡蓦骜骖骠骢驱骅骕骁骣骄验惊驿骤驴骧骥骦骊骉肮髅脏体髌髋松胡须鬓斗闹哄阋阄郁'
      '鬶魉魇鱼鱽鱾鲀鲁鲂鱿鲄鲅鲆鲌鲉鲏鲇鲐鲍鲋鲊鲒鲘鲞鲕鲖鲔鲛鲑鲜鲓鲪鲝鲧鲠鲩鲤鲨鲬鲻鲯鲭鲞鲷鲴鲱鲵鲲鲳鲸鲮鲰鲶鲺鳀鲫'
      '鳊鳈鲗鳂鲽鳇鳅鲾鳄鳆鳃鳁鳒鳑鳋鲥鳏鳎鳐鳍鳁鲢鳌鳓鳘鲦鲣鲹鳗鳛鳔鳉鳙鳕鳖鳟鳝鳜鳞鲟鲼鲎鲙鳣鳡鳢鲿鲚鳠鳄鲈鲡鸟凫鸠凫'
      '鸤凤鸣鸢鸩鸨鸦鸰鸵鸳鸲鸮鸱鸪鸯鸭鸸鸹鸻鸿鸽鸺鸼鹀鹃鹆鹁鹈鹅鹄鹉鹌鹏鹐鹎雕鹊鹓鹍鸫鹑鹒鹋鹙鹕鹗鹖鹛鹜鸧莺鹟鹤鹠鹡鹘'
      '鹣鹚鹚鹢鹞鸡鹝鹧鹥鸥鸷鹨鸶鹪鹔鹩鹫鹇鹇鹬鹰鹭鸴鹯鹱鹲鸬鹴鹦鹳鹂鸾卤咸鹾碱盐丽麦麸面面曲曲面么黄黉点党黪霉黡黩黾鼋'
      '鼌鼍冬鼹齐斋赍齑齿龀龁龂龅龇龃龆龄出龈啮龊龉龋腭龌龙厐庞龚龛龟鿒';

  /// 逐字对照表，首次使用时从上面两张串展开
  static final Map<int, int> _traditionalCodes = <int, int>{
    for (int i = 0; i < _tradFrom.length; i++)
      _tradFrom.codeUnitAt(i): _tradTo.codeUnitAt(i),
  };

  /// 整段就是一串英文的小标签 → 中文说法
  ///
  /// 分类名、状态徽标这类整词文本，源站原本就写成「SF」「Web」「SNS」，
  /// 模型见没有日文可译，多半照抄回来。读者不认字母，这里直接给中文。
  /// 只对"整段都是字母"的短串生效，正文里出现的英文词不在此列。
  static const Map<String, String> _latinLabels = <String, String>{
    'SF': '科幻',
    'WEB': '网页',
    'SNS': '社交平台',
    'RPG': '角色扮演',
    'TV': '电视',
    'OK': '好',
    'NG': '不行',
    'TEL': '电话',
    'URL': '网址',
    'AI': '人工智能',
    'DX': '数字化',
    'PV': '宣传片',
    'MV': '音乐视频',
    'BGM': '配乐',
    'CG': '插画',
    'HP': '官网',
    'BL': '耽美',
    'GL': '百合',
    'TL': '成人恋爱',
    'TWITTER': '推特',
    'YOUTUBE': '油管',
    // 状态面板与技能标签：轻小说里的游戏化界面整块写成英文，模型偶尔把整词
    // 照抄回来，这里给一份中文兜底，命不中再靠翻译队列解决。
    'LV': '等级',
    'LEVEL': '等级',
    'HP': '体力',
    'MP': '魔力',
    'SP': '技能点',
    'EXP': '经验值',
    'XP': '经验值',
    'STR': '力量',
    'AGI': '敏捷',
    'ATK': '攻击',
    'DEF': '防御',
    'STAT': '属性',
    'STATUS': '状态',
    'SKILL': '技能',
    'SKILLS': '技能',
    'NPC': '非玩家角色',
  };

  /// 日文字形与繁体字形的合并对照表，首次使用时展开
  ///
  /// 两张表都做逐字替换，日文字形优先：这样「総」这类同时在两边的字只走一次。
  static final Map<int, int> _glyphMap = <int, int>{
    for (final MapEntry<String, String> entry in _glyphs.entries)
      entry.key.codeUnitAt(0): entry.value.codeUnitAt(0),
    ..._traditionalCodes,
  };

  /// 把译文里残留的日文专用字形与繁体字形换成简体
  ///
  /// 模型偶尔把个别日文字原样留在中文里（「図書館」「広い」），也常整段
  /// 写成繁体（「這家伙」「總合」）。这些字混在段落中间，读者要么读着别扭，
  /// 要么干脆不认识，又不够格判成没译。先扫一遍码点，没命中就直接返回，
  /// 正常段落不会因为这次清洗多出字符串拷贝；命中就整段重建一次，
  /// 逐字符查表，避免对三千多条对照逐条 replaceAll。
  static String normalizeGlyphs(String text) {
    if (text.isEmpty) return text;
    bool hit = false;
    for (int i = 0; i < text.length; i++) {
      if (_glyphMap.containsKey(text.codeUnitAt(i))) {
        hit = true;
        break;
      }
    }
    if (!hit) return _normalizeLatinLabels(text);
    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < text.length; i++) {
      final int code = text.codeUnitAt(i);
      final int? mapped = _glyphMap[code];
      if (mapped == null) {
        buffer.writeCharCode(code);
      } else {
        buffer.writeCharCode(mapped);
      }
    }
    return _normalizeLatinLabels(buffer.toString());
  }

  /// 整段是英文缩写的小标签按 [_latinLabels] 换成中文
  ///
  /// 只认 1~10 位、不含空格与标点的纯字母串，正文里的英文句子一律不动：
  /// 那种段落该重新翻译，而不是拿字典硬换。
  static String _normalizeLatinLabels(String text) {
    final String trimmed = text.trim();
    if (trimmed.isEmpty || trimmed.length > 10) return text;
    for (int i = 0; i < trimmed.length; i++) {
      final int code = trimmed.codeUnitAt(i);
      final bool letter = (code >= 0x41 && code <= 0x5A) ||
          (code >= 0x61 && code <= 0x7A);
      if (!letter) return text;
    }
    final String? mapped = _latinLabels[trimmed.toUpperCase()];
    if (mapped == null) return text;
    return text.replaceFirst(trimmed, mapped);
  }

  List<String> _parseLines(String content, int count, {List<String>? sources}) {
    final String text = content.trim();
    final int start = text.indexOf('[');
    final int end = text.lastIndexOf(']');
    if (start >= 0 && end > start) {
      try {
        final Object? decoded = jsonDecode(text.substring(start, end + 1));
        if (decoded is List) {
          final List<String> lines = <String>[];
          for (final Object? item in decoded) {
            lines.add(item is String ? stripMarker(item) : '');
          }
          // 行数必须严格相等：多出来的行说明模型把某一段拆开或重复译了，
          // 此时按下标截断会让后面每一段都错位（张冠李戴比漏翻更难看），
          // 直接判成形状异常交给编号模式按序号重新定位。
          if (lines.length == count) {
            _rejectCopies(lines, sources);
            return lines;
          }
          // 模型常在同一数组里多塞一个空串（尤其末尾），先裁掉首尾空串再看条数，
          // 能对上就直接用，省掉编号重发那一到两次请求额度。
          final List<String> trimmedLines = _trimBlankEdges(lines);
          if (trimmedLines.length == count) {
            _rejectCopies(trimmedLines, sources);
            return trimmedLines;
          }
          throw TranslationShapeException(
            'Agnes 返回 ${trimmedLines.length} 行，请求 $count 行',
          );
        }
      } on FormatException {
        // 落到逐行兜底
      }
    }
    final List<String> raw = text.split('\n').map(stripMarker).toList();
    // 模型有两种常见毛病：在每条译文后面补一个空行，或者把某一条直接返回成
    // 空行（等于漏译一条）。先只裁首尾空行，长度刚好对上就按位保留——空行
    // 当缺口交给上层单条补发；对不上再把空行当分隔符全过滤后重数一遍。
    // 这样两种情况都能接住，不必一上来就判形状异常去触发编号重发和拆批，
    // 那要多花一到两次请求额度。
    final List<String> padded = _trimBlankEdges(raw);
    if (padded.length == count) {
      _rejectCopies(padded, sources);
      return padded;
    }
    final List<String> compact =
        padded.where((String line) => line.isNotEmpty).toList();
    if (compact.length == count) {
      _rejectCopies(compact, sources);
      return compact;
    }
    throw TranslationShapeException(
      'Agnes 返回 ${compact.length} 行，请求 $count 行',
    );
  }

  /// 只裁掉首尾空行，中间的空行原样保留
  List<String> _trimBlankEdges(List<String> lines) {
    int start = 0;
    int end = lines.length;
    while (start < end && lines[start].isEmpty) {
      start++;
    }
    while (end > start && lines[end - 1].isEmpty) {
      end--;
    }
    return lines.sublist(start, end);
  }

  /// 同一批里两条明显不同的原文却拿到一模一样的长译文，基本是模型把某一行
  /// 复制了两遍、把另一行挤掉了。这种错位过不了行数校验，只能在这里判掉。
  ///
  /// 只抓长句（译文 6 字以上）且原文长度差 4 字以上的组合：短套话（はい / ええ）
  /// 本来就会译成同一个词，全量比对会把正常结果误判成异常，白白多花一次请求。
  void _rejectCopies(List<String> lines, List<String>? sources) {
    if (sources == null || sources.length != lines.length) return;
    final Map<String, List<int>> seen = <String, List<int>>{};
    for (int i = 0; i < lines.length; i++) {
      final String line = lines[i];
      if (line.isEmpty || line.length < 6) continue;
      final List<int>? same = seen[line];
      if (same == null) {
        seen[line] = <int>[i];
        continue;
      }
      for (final int j in same) {
        final int a = sources[i].trim().length;
        final int b = sources[j].trim().length;
        if ((a - b).abs() >= 4) {
          throw TranslationShapeException('Agnes 有两条不同原文返回了相同译文');
        }
      }
      same.add(i);
    }
  }

  String _contentOf(String? raw) {
    if (raw == null || raw.isEmpty) {
      // 200 却给了空 body，多半是服务端过载或网关抖了一下，跟这批段落译得
      // 好不好没关系。按内容失败算会把这批正常段落判死三次、直接拉进放弃
      // 列表，这里归到传输失败：只做退避，段落全部留在队列里。
      throw TranslationNetworkException('Agnes 返回空响应');
    }
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      // 网关 502/504 的 HTML 错误页也是这种情况，同样按传输失败处理
      throw TranslationNetworkException('Agnes 返回非 JSON 内容');
    }
    if (decoded is! Map) {
      throw TranslationException('Agnes 返回结构异常');
    }
    final Object? choices = decoded['choices'];
    if (choices is! List || choices.isEmpty) {
      throw TranslationException('Agnes 返回缺少 choices');
    }
    final Object? first = choices.first;
    if (first is! Map) {
      throw TranslationException('Agnes 返回缺少 choices');
    }
    // 被 max_tokens 截断时正文是半截的，但行数可能刚好对上请求数，
    // 半截译文一旦落库就再也补不回来，这里先判掉交给拆批降级重发。
    final Object? reason = first['finish_reason'];
    if (reason == 'length' ||
        reason == 'max_tokens' ||
        reason == 'max_output_tokens') {
      throw TranslationTruncatedException('Agnes 输出被长度上限截断');
    }
    final Object? message = first['message'];
    if (message is! Map) {
      throw TranslationException('Agnes 返回缺少 message');
    }
    final Object? content = message['content'];
    if (content is String) {
      return content;
    }
    if (content is List) {
      final StringBuffer buffer = StringBuffer();
      for (final Object? part in content) {
        if (part is Map && part['text'] is String) {
          buffer.write(part['text'] as String);
        }
      }
      return buffer.toString();
    }
    throw TranslationException('Agnes 返回内容为空');
  }

  String _errorText(String? raw) {
    if (raw == null || raw.isEmpty) return '无响应正文';
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is Map) {
        final Object? error = decoded['error'];
        if (error is Map && error['message'] is String) {
          return error['message'] as String;
        }
        if (decoded['message'] is String) {
          return decoded['message'] as String;
        }
      }
    } on FormatException {
      // 忽略，退回截断原文
    }
    final String text = raw.trim();
    return text.length > 120 ? text.substring(0, 120) : text;
  }

  Duration? _retryAfterOf(Headers headers) {
    final String? token = headers.value('retry-after');
    if (token == null || token.trim().isEmpty) return null;
    final int? seconds = int.tryParse(token.trim());
    if (seconds != null && seconds > 0) {
      final Duration wait = Duration(seconds: seconds);
      return wait > const Duration(minutes: 5)
          ? const Duration(minutes: 5)
          : wait;
    }
    return null;
  }

  String _dioMessage(DioException error) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return 'Agnes 请求超时';
      case DioExceptionType.connectionError:
        return '无法连接 Agnes 服务';
      case DioExceptionType.cancel:
        return 'Agnes 请求已取消';
      case DioExceptionType.badCertificate:
        return 'Agnes 证书校验失败';
      case DioExceptionType.badResponse:
        final int status = error.response?.statusCode ?? 0;
        return 'Agnes 服务异常（' + status.toString() + '）';
      default:
        return 'Agnes 网络异常';
    }
  }
}
class _Batch {
  const _Batch(this.index, this.text);

  final int index;
  final String text;
}
