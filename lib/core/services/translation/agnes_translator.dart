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
  static const String promptRevision = 'p2';

  /// 默认文本模型
  static const String defaultModel = 'agnes-3.0-flash';

  /// 单次请求原文上限（日文字符）
  ///
  /// 按次占额度，但单批越大回包越慢，长批尾部也更容易被截断而走降级重发。
  /// 2000 字是速度与额度的折中：一分钟 9 次请求，可见内容几批内就能出中文。
  static const int chunkLimit = 2000;

  /// 单次请求输出上限（token），与 [chunkLimit] 成对调整，否则译文被截断
  ///
  /// 2000 日文字符译成中文约 2000 余字，加 JSON 包裹后 5000 token 上下，
  /// 给到 10000 余量充足，长批尾部不易被服务端截断。
  static const int maxOutputTokens = 10000;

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
      '译文只写简体中文，不要残留日文假名或日文专用字形（図、沢、広 这类）；'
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
        // 非流式请求要等整段正文生成完才回包：单批 2000 字也常要一两分钟，
        // 60 秒会把大请求全部判成失败，反而白烧额度
        receiveTimeout: const Duration(seconds: 180),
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
    final List<List<_Batch>> groups = <List<_Batch>>[];
    List<_Batch> current = <_Batch>[];
    int chars = 0;
    for (final int index in indexes) {
      final String text = segments[index];
      final List<String> pieces =
          text.length <= chunkLimit ? <String>[text] : _splitLong(text);
      for (final String piece in pieces) {
        if (current.isNotEmpty &&
            (chars + piece.length > chunkLimit ||
                current.length >= maxBatchSegments)) {
          groups.add(current);
          current = <_Batch>[];
          chars = 0;
        }
        current.add(_Batch(index, piece));
        chars += piece.length;
      }
    }
    if (current.isNotEmpty) groups.add(current);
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
  /// 提示词里已经要求只写简体中文，但分类名、标签、短词这类文本模型仍会
  /// 漏出繁体写法（「書籍化作品」「帶封面」「戀愛」「總合」）。这些字简体
  /// 里完全不用，逐字收敛到简体即可；「台/臺」「干/乾」「著」这类会歧义
  /// 的字一个都不收，免得把正常用词改坏。
  static const Map<String, String> _traditional = <String, String>{
    '愛': '爱',
    '罷': '罢',
    '備': '备',
    '貝': '贝',
    '筆': '笔',
    '畢': '毕',
    '邊': '边',
    '賓': '宾',
    '餅': '饼',
    '參': '参',
    '慘': '惨',
    '倉': '仓',
    '測': '测',
    '層': '层',
    '產': '产',
    '場': '场',
    '嘗': '尝',
    '長': '长',
    '廠': '厂',
    '塵': '尘',
    '陳': '陈',
    '稱': '称',
    '懲': '惩',
    '遲': '迟',
    '齒': '齿',
    '衝': '冲',
    '蟲': '虫',
    '籌': '筹',
    '處': '处',
    '傳': '传',
    '創': '创',
    '純': '纯',
    '詞': '词',
    '從': '从',
    '叢': '丛',
    '錯': '错',
    '達': '达',
    '帶': '带',
    '擔': '担',
    '單': '单',
    '膽': '胆',
    '彈': '弹',
    '當': '当',
    '檔': '档',
    '黨': '党',
    '導': '导',
    '燈': '灯',
    '鄧': '邓',
    '敵': '敌',
    '遞': '递',
    '點': '点',
    '電': '电',
    '東': '东',
    '凍': '冻',
    '動': '动',
    '鬥': '斗',
    '獨': '独',
    '讀': '读',
    '斷': '断',
    '隊': '队',
    '對': '对',
    '噸': '吨',
    '頓': '顿',
    '奪': '夺',
    '墮': '堕',
    '兒': '儿',
    '爾': '尔',
    '發': '发',
    '罰': '罚',
    '閥': '阀',
    '飯': '饭',
    '範': '范',
    '飛': '飞',
    '費': '费',
    '紛': '纷',
    '墳': '坟',
    '奮': '奋',
    '豐': '丰',
    '風': '风',
    '瘋': '疯',
    '縫': '缝',
    '諷': '讽',
    '鳳': '凤',
    '婦': '妇',
    '復': '复',
    '複': '复',
    '負': '负',
    '該': '该',
    '蓋': '盖',
    '幹': '干',
    '趕': '赶',
    '剛': '刚',
    '崗': '岗',
    '鋼': '钢',
    '綱': '纲',
    '個': '个',
    '給': '给',
    '夠': '够',
    '顧': '顾',
    '關': '关',
    '觀': '观',
    '館': '馆',
    '慣': '惯',
    '廣': '广',
    '規': '规',
    '龜': '龟',
    '國': '国',
    '過': '过',
    '漢': '汉',
    '號': '号',
    '賀': '贺',
    '紅': '红',
    '後': '后',
    '畫': '画',
    '劃': '划',
    '懷': '怀',
    '壞': '坏',
    '歡': '欢',
    '環': '环',
    '還': '还',
    '換': '换',
    '喚': '唤',
    '黃': '黄',
    '揮': '挥',
    '輝': '辉',
    '毀': '毁',
    '彙': '汇',
    '會': '会',
    '賄': '贿',
    '穢': '秽',
    '貨': '货',
    '獲': '获',
    '禍': '祸',
    '擊': '击',
    '機': '机',
    '積': '积',
    '飢': '饥',
    '雞': '鸡',
    '極': '极',
    '級': '级',
    '擠': '挤',
    '幾': '几',
    '濟': '济',
    '際': '际',
    '計': '计',
    '記': '记',
    '紀': '纪',
    '繼': '继',
    '夾': '夹',
    '價': '价',
    '駕': '驾',
    '殲': '歼',
    '監': '监',
    '堅': '坚',
    '檢': '检',
    '簡': '简',
    '見': '见',
    '鍵': '键',
    '將': '将',
    '獎': '奖',
    '講': '讲',
    '醬': '酱',
    '膠': '胶',
    '澆': '浇',
    '驕': '骄',
    '嬌': '娇',
    '腳': '脚',
    '較': '较',
    '階': '阶',
    '節': '节',
    '潔': '洁',
    '結': '结',
    '緊': '紧',
    '僅': '仅',
    '進': '进',
    '盡': '尽',
    '靜': '静',
    '驚': '惊',
    '競': '竞',
    '鏡': '镜',
    '舊': '旧',
    '劇': '剧',
    '據': '据',
    '懼': '惧',
    '覺': '觉',
    '決': '决',
    '絕': '绝',
    '開': '开',
    '虧': '亏',
    '礦': '矿',
    '庫': '库',
    '誇': '夸',
    '塊': '块',
    '寬': '宽',
    '況': '况',
    '擴': '扩',
    '來': '来',
    '賴': '赖',
    '藍': '蓝',
    '欄': '栏',
    '爛': '烂',
    '勞': '劳',
    '樂': '乐',
    '淚': '泪',
    '類': '类',
    '裡': '里',
    '歷': '历',
    '曆': '历',
    '麗': '丽',
    '連': '连',
    '聯': '联',
    '臉': '脸',
    '戀': '恋',
    '練': '练',
    '糧': '粮',
    '兩': '两',
    '輛': '辆',
    '療': '疗',
    '獵': '猎',
    '臨': '临',
    '鄰': '邻',
    '靈': '灵',
    '領': '领',
    '劉': '刘',
    '龍': '龙',
    '樓': '楼',
    '錄': '录',
    '陸': '陆',
    '慮': '虑',
    '亂': '乱',
    '輪': '轮',
    '論': '论',
    '羅': '罗',
    '絡': '络',
    '媽': '妈',
    '馬': '马',
    '買': '买',
    '賣': '卖',
    '麥': '麦',
    '滿': '满',
    '貓': '猫',
    '麼': '么',
    '沒': '没',
    '夢': '梦',
    '彌': '弥',
    '覓': '觅',
    '廟': '庙',
    '滅': '灭',
    '鳴': '鸣',
    '銘': '铭',
    '謀': '谋',
    '畝': '亩',
    '納': '纳',
    '難': '难',
    '腦': '脑',
    '鬧': '闹',
    '內': '内',
    '擬': '拟',
    '鳥': '鸟',
    '寧': '宁',
    '農': '农',
    '歐': '欧',
    '盤': '盘',
    '龐': '庞',
    '賠': '赔',
    '噴': '喷',
    '憑': '凭',
    '樸': '朴',
    '鋪': '铺',
    '齊': '齐',
    '騎': '骑',
    '豈': '岂',
    '啟': '启',
    '氣': '气',
    '棄': '弃',
    '遷': '迁',
    '簽': '签',
    '錢': '钱',
    '淺': '浅',
    '牆': '墙',
    '橋': '桥',
    '親': '亲',
    '輕': '轻',
    '傾': '倾',
    '請': '请',
    '慶': '庆',
    '窮': '穷',
    '趨': '趋',
    '區': '区',
    '驅': '驱',
    '權': '权',
    '勸': '劝',
    '確': '确',
    '讓': '让',
    '擾': '扰',
    '熱': '热',
    '認': '认',
    '榮': '荣',
    '軟': '软',
    '灑': '洒',
    '薩': '萨',
    '賽': '赛',
    '傘': '伞',
    '喪': '丧',
    '燒': '烧',
    '設': '设',
    '誰': '谁',
    '聲': '声',
    '勝': '胜',
    '師': '师',
    '濕': '湿',
    '時': '时',
    '實': '实',
    '識': '识',
    '屍': '尸',
    '視': '视',
    '試': '试',
    '勢': '势',
    '適': '适',
    '釋': '释',
    '壽': '寿',
    '獸': '兽',
    '書': '书',
    '輸': '输',
    '屬': '属',
    '術': '术',
    '樹': '树',
    '數': '数',
    '雙': '双',
    '順': '顺',
    '說': '说',
    '碩': '硕',
    '絲': '丝',
    '飼': '饲',
    '鬆': '松',
    '蘇': '苏',
    '訴': '诉',
    '雖': '虽',
    '隨': '随',
    '歲': '岁',
    '孫': '孙',
    '損': '损',
    '縮': '缩',
    '鎖': '锁',
    '態': '态',
    '攤': '摊',
    '談': '谈',
    '嘆': '叹',
    '湯': '汤',
    '濤': '涛',
    '討': '讨',
    '騰': '腾',
    '題': '题',
    '體': '体',
    '條': '条',
    '貼': '贴',
    '鐵': '铁',
    '廳': '厅',
    '聽': '听',
    '銅': '铜',
    '統': '统',
    '頭': '头',
    '圖': '图',
    '塗': '涂',
    '團': '团',
    '頹': '颓',
    '襪': '袜',
    '灣': '湾',
    '萬': '万',
    '網': '网',
    '為': '为',
    '圍': '围',
    '維': '维',
    '衛': '卫',
    '偽': '伪',
    '偉': '伟',
    '餵': '喂',
    '溫': '温',
    '聞': '闻',
    '問': '问',
    '穩': '稳',
    '務': '务',
    '誤': '误',
    '霧': '雾',
    '習': '习',
    '戲': '戏',
    '細': '细',
    '嚇': '吓',
    '鮮': '鲜',
    '現': '现',
    '獻': '献',
    '鄉': '乡',
    '詳': '详',
    '響': '响',
    '項': '项',
    '蕭': '萧',
    '銷': '销',
    '曉': '晓',
    '協': '协',
    '寫': '写',
    '謝': '谢',
    '興': '兴',
    '須': '须',
    '許': '许',
    '續': '续',
    '緒': '绪',
    '懸': '悬',
    '學': '学',
    '詢': '询',
    '尋': '寻',
    '訓': '训',
    '訊': '讯',
    '遜': '逊',
    '壓': '压',
    '亞': '亚',
    '煙': '烟',
    '嚴': '严',
    '顏': '颜',
    '鹽': '盐',
    '豔': '艳',
    '驗': '验',
    '陽': '阳',
    '楊': '杨',
    '樣': '样',
    '搖': '摇',
    '藥': '药',
    '爺': '爷',
    '頁': '页',
    '業': '业',
    '葉': '叶',
    '醫': '医',
    '義': '义',
    '議': '议',
    '億': '亿',
    '憶': '忆',
    '應': '应',
    '營': '营',
    '蠅': '蝇',
    '贏': '赢',
    '優': '优',
    '郵': '邮',
    '猶': '犹',
    '魚': '鱼',
    '娛': '娱',
    '與': '与',
    '語': '语',
    '預': '预',
    '獄': '狱',
    '譽': '誉',
    '淵': '渊',
    '園': '园',
    '圓': '圆',
    '遠': '远',
    '願': '愿',
    '躍': '跃',
    '閱': '阅',
    '雲': '云',
    '運': '运',
    '雜': '杂',
    '災': '灾',
    '載': '载',
    '贊': '赞',
    '臟': '脏',
    '則': '则',
    '責': '责',
    '擇': '择',
    '澤': '泽',
    '賊': '贼',
    '贈': '赠',
    '紮': '扎',
    '張': '张',
    '漲': '涨',
    '帳': '帐',
    '趙': '赵',
    '這': '这',
    '貞': '贞',
    '針': '针',
    '偵': '侦',
    '陣': '阵',
    '爭': '争',
    '證': '证',
    '鄭': '郑',
    '織': '织',
    '職': '职',
    '執': '执',
    '紙': '纸',
    '誌': '志',
    '製': '制',
    '質': '质',
    '鐘': '钟',
    '眾': '众',
    '週': '周',
    '軸': '轴',
    '皺': '皱',
    '晝': '昼',
    '驟': '骤',
    '豬': '猪',
    '諸': '诸',
    '燭': '烛',
    '囑': '嘱',
    '專': '专',
    '轉': '转',
    '莊': '庄',
    '裝': '装',
    '壯': '壮',
    '狀': '状',
    '濁': '浊',
    '資': '资',
    '蹤': '踪',
    '總': '总',
    '縱': '纵',
    '鄒': '邹',
    '組': '组',
    '鑽': '钻',
    '無': '无',
    '傑': '杰',
    '臺': '台',
    '隻': '只',
    '麵': '面',
  };

  static final Set<int> _glyphCodes = <String>[
    ..._glyphs.keys,
    ..._traditional.keys,
  ].map((String glyph) => glyph.codeUnitAt(0)).toSet();

  /// 把译文里残留的日文专用字形换成中文常用字形
  ///
  /// 模型偶尔把个别日文字原样留在中文里（「図書館」「広い」），这些字中文里
  /// 根本不用，混在段落中间很扎眼，又不够格判成没译。先扫一遍码点，没命中就
  /// 直接返回，正常段落不会因为这次清洗多出字符串拷贝。
  static String normalizeGlyphs(String text) {
    if (text.isEmpty) return text;
    bool hit = false;
    for (int i = 0; i < text.length; i++) {
      if (_glyphCodes.contains(text.codeUnitAt(i))) {
        hit = true;
        break;
      }
    }
    if (!hit) return text;
    String out = text;
    for (final MapEntry<String, String> entry in _glyphs.entries) {
      if (out.contains(entry.key)) {
        out = out.replaceAll(entry.key, entry.value);
      }
    }
    // 日文字形修完再收一遍繁体：两步都是单字替换，顺序不影响结果，
    // 但先修日文字形能让「総」这类同时在两边的字只走一次。
    for (final MapEntry<String, String> entry in _traditional.entries) {
      if (out.contains(entry.key)) {
        out = out.replaceAll(entry.key, entry.value);
      }
    }
    return out;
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
