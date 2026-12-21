import 'dart:async';
import 'dart:isolate';

import 'package:material_ui/material_ui.dart';

import 'custom_highlight_regex.dart';
import 'highlight_range_resolver.dart';
import 'keyword_multi_matcher.dart';

/// 单条自定义高亮规则的纯数据快照
///
/// 高亮服务持有的是可变配置对象，不能直接送进后台 isolate；
/// 这里只取计算所需的字段，构造后即不可变。
class HighlightComputeItem {
  const HighlightComputeItem({
    required this.keyword,
    required this.color,
    required this.isRegex,
  });

  final String keyword;
  final Color color;
  final bool isRegex;
}

/// 一次全文高亮解析的输入
///
/// 只含纯数据，可安全跨 isolate 传递；主题色、开关、词表均已在此之前解析完毕，
/// 后台计算不再触碰 BuildContext 与 SettingsService。
class HighlightComputeRequest {
  const HighlightComputeRequest({
    required this.signature,
    required this.text,
    required this.dialogueEnabled,
    required this.dialogueColor,
    required this.highlightBold,
    required this.ctrlPressed,
    required this.outlineKeywords,
    required this.outlineColors,
    required this.customEnabled,
    required this.customItems,
    required this.sensitiveEnabled,
    required this.sensitiveColor,
    required this.sensitiveWords,
  });

  /// 规则指纹：词库或开关变化时才会变化，用于缓存已编译的匹配器
  final String signature;

  /// 待解析的全文
  final String text;

  final bool dialogueEnabled;
  final Color dialogueColor;

  /// 是否为高亮文字叠加加粗
  final bool highlightBold;

  /// 是否按住关键词修饰键（决定大纲关键词是否参与着色）
  final bool ctrlPressed;

  /// 大纲关键词与各自的颜色，两个列表按下标一一对应
  final List<String> outlineKeywords;
  final List<Color> outlineColors;

  final bool customEnabled;
  final List<HighlightComputeItem> customItems;

  final bool sensitiveEnabled;
  final Color sensitiveColor;

  /// 敏感词表（已统一转小写）
  final List<String> sensitiveWords;
}

/// 一次全文高亮解析的输出
///
/// 大纲关键词命中段用三个平行列表存放，避免跨 isolate 传记录类型。
class HighlightComputeResult {
  const HighlightComputeResult({
    required this.ranges,
    required this.lineStarts,
    required this.outlineStarts,
    required this.outlineEnds,
    required this.outlineKeywords,
  });

  final List<HighlightRange> ranges;
  final List<int> lineStarts;
  final List<int> outlineStarts;
  final List<int> outlineEnds;
  final List<String> outlineKeywords;
}

/// 已编译的规则缓存
///
/// 正文每输入一个字都会重新解析，但词库通常不变；把前缀树与正则的编译结果
/// 按规则指纹缓存下来，避免每次解析都重建。缓存挂在 [computeHighlightRanges]
/// 所在 isolate 的顶层，后台 worker 内长期有效。
class _CompiledRules {
  _CompiledRules({
    required this.literalMatcher,
    required this.literalSlots,
    required this.regexes,
    required this.sensitiveMatcher,
  });

  final KeywordMultiMatcher? literalMatcher;
  final List<int> literalSlots;
  final List<MapEntry<int, RegExp>> regexes;
  final KeywordMultiMatcher? sensitiveMatcher;
}

final Map<String, _CompiledRules> _rulesCache = <String, _CompiledRules>{};

_CompiledRules _compiledRulesOf(HighlightComputeRequest request) {
  final _CompiledRules? cached = _rulesCache[request.signature];
  if (cached != null) return cached;

  KeywordMultiMatcher? literalMatcher;
  final List<int> literalSlots = <int>[];
  final List<MapEntry<int, RegExp>> regexes = <MapEntry<int, RegExp>>[];
  if (request.customEnabled) {
    final List<String> literalWords = <String>[];
    for (int i = 0; i < request.customItems.length; i++) {
      final HighlightComputeItem item = request.customItems[i];
      if (item.keyword.isEmpty) continue;
      if (item.isRegex) {
        final RegExp? regex = CustomHighlightRegex.tryCompile(item.keyword);
        if (regex != null) regexes.add(MapEntry<int, RegExp>(i, regex));
        continue;
      }
      literalWords.add(item.keyword);
      literalSlots.add(i);
    }
    if (literalWords.isNotEmpty) {
      final KeywordMultiMatcher matcher = KeywordMultiMatcher(literalWords);
      if (!matcher.isEmpty) literalMatcher = matcher;
    }
  }

  KeywordMultiMatcher? sensitiveMatcher;
  if (request.sensitiveEnabled && request.sensitiveWords.isNotEmpty) {
    final KeywordMultiMatcher matcher = KeywordMultiMatcher(
      request.sensitiveWords,
    );
    if (!matcher.isEmpty) sensitiveMatcher = matcher;
  }

  final _CompiledRules compiled = _CompiledRules(
    literalMatcher: literalMatcher,
    literalSlots: literalSlots,
    regexes: regexes,
    sensitiveMatcher: sensitiveMatcher,
  );
  // 规则切换不频繁，缓存最多保留八份，超出即整体丢弃，避免长期驻留
  if (_rulesCache.length >= 8) _rulesCache.clear();
  _rulesCache[request.signature] = compiled;
  return compiled;
}

/// 解析全文高亮范围
///
/// 可在主 isolate 直接调用，也可在后台 worker 内调用；两条路径共用同一实现，
/// 保证后台算出的范围与同步算出的完全一致。
HighlightComputeResult computeHighlightRanges(HighlightComputeRequest request) {
  final String text = request.text;
  final List<HighlightRange> ranges = <HighlightRange>[];
  final List<int> outlineStarts = <int>[];
  final List<int> outlineEnds = <int>[];
  final List<String> outlineKeywords = <String>[];

  if (request.dialogueEnabled) {
    ranges.addAll(
      HighlightRangeResolver.parseDialogueRanges(
        text,
        request.dialogueColor,
        fontWeight: request.highlightBold ? FontWeight.bold : null,
      ),
    );
  }

  if (request.customEnabled) {
    final _CompiledRules rules = _compiledRulesOf(request);
    final List<HighlightComputeItem> items = request.customItems;
    final List<List<HighlightRange>> perItem =
        List<List<HighlightRange>>.generate(
          items.length,
          (_) => <HighlightRange>[],
        );

    for (final MapEntry<int, RegExp> entry in rules.regexes) {
      perItem[entry.key] = HighlightRangeResolver.parseRegexRanges(
        text,
        entry.value,
        items[entry.key].color,
      );
    }

    final KeywordMultiMatcher? matcher = rules.literalMatcher;
    if (matcher != null) {
      final List<int> slots = rules.literalSlots;
      for (final KeywordHit hit in matcher.findMatches(text)) {
        final int slot = slots[hit.pattern];
        perItem[slot].add(
          HighlightRange(
            hit.start,
            hit.end,
            items[slot].color,
            HighlightRangeResolver.customKeywordPriority,
            fontWeight: request.highlightBold ? FontWeight.bold : null,
          ),
        );
      }
    }

    // 按词条顺序拼接，同优先级下与配置里的先后顺序一致
    for (final List<HighlightRange> itemRanges in perItem) {
      if (itemRanges.isNotEmpty) ranges.addAll(itemRanges);
    }
  }

  if (request.ctrlPressed) {
    final List<String> keywords = request.outlineKeywords.toList()
      ..sort((String a, String b) => b.length.compareTo(a.length));
    final Map<String, Color> colorOf = <String, Color>{};
    for (int i = 0; i < request.outlineKeywords.length; i++) {
      colorOf[request.outlineKeywords[i]] = request.outlineColors[i];
    }
    final List<({int start, int end, String keyword})> accepted =
        <({int start, int end, String keyword})>[];
    for (final String keyword in keywords) {
      final Color? color = colorOf[keyword];
      if (color == null) continue;
      final List<HighlightRange> matches =
          HighlightRangeResolver.parseKeywordRanges(
            text,
            keyword,
            color,
            priority: HighlightRangeResolver.outlineKeywordPriority,
          );
      for (final HighlightRange match in matches) {
        // 与已接受的关键词区间重叠时跳过，保证长词优先且区间互不重叠
        bool overlapped = false;
        for (final ({int start, int end, String keyword}) segment in accepted) {
          if (match.start < segment.end && match.end > segment.start) {
            overlapped = true;
            break;
          }
        }
        if (overlapped) continue;
        accepted.add((start: match.start, end: match.end, keyword: keyword));
        outlineStarts.add(match.start);
        outlineEnds.add(match.end);
        outlineKeywords.add(keyword);
        ranges.add(
          HighlightRange(
            match.start,
            match.end,
            color,
            HighlightRangeResolver.outlineKeywordPriority,
            fontWeight: FontWeight.w500,
          ),
        );
      }
    }
  }

  if (request.sensitiveEnabled) {
    final KeywordMultiMatcher? matcher = _compiledRulesOf(
      request,
    ).sensitiveMatcher;
    if (matcher != null) {
      ranges.addAll(
        HighlightRangeResolver.resolveSensitiveWordRanges(
          text,
          matcher,
          request.sensitiveColor,
        ),
      );
    }
  }

  final List<HighlightRange> merged = HighlightRangeResolver.mergeRanges(
    ranges,
  );
  final List<int> lineStarts = merged.isEmpty
      ? const <int>[]
      : HighlightRangeResolver.lineStarts(text);

  return HighlightComputeResult(
    ranges: merged,
    lineStarts: lineStarts,
    outlineStarts: outlineStarts,
    outlineEnds: outlineEnds,
    outlineKeywords: outlineKeywords,
  );
}

/// 后台 worker 入口
///
/// 顶层函数，不接受任何闭包上下文；收到请求后在自身 isolate 内解析，
/// 把结果发回主 isolate。
void _highlightWorkerEntry(SendPort toMain) {
  final ReceivePort port = ReceivePort();
  toMain.send(port.sendPort);
  port.listen((dynamic message) {
    if (message is! List || message.length < 2) return;
    final int seq = message[0] as int;
    final HighlightComputeRequest request =
        message[1] as HighlightComputeRequest;
    try {
      final HighlightComputeResult result = computeHighlightRanges(request);
      toMain.send(<Object>[
        seq,
        result.ranges,
        result.lineStarts,
        result.outlineStarts,
        result.outlineEnds,
        result.outlineKeywords,
      ]);
    } catch (_) {
      // 解析失败时回一个空标记，由主 isolate 降级为同步计算
      toMain.send(<Object?>[seq, null]);
    }
  });
}

/// 高亮解析执行器
///
/// 全局单例：所有编辑器标签页共用一个后台 isolate，避免每个标签页各起一个；
/// isolate 与进程同寿命，无需跟随标签页销毁，标签页关闭也不会留下悬空任务。
///
/// 一次解析要多久取决于正文长度，所以超时按字符数放宽，不拿固定秒数去卡
/// 几十万字的章节；worker 意外退出时立刻感知并重起，不让后面的请求一个个
/// 干等到超时才降级。
class HighlightRangeExecutor {
  HighlightRangeExecutor._();

  static final HighlightRangeExecutor instance = HighlightRangeExecutor._();

  Isolate? _isolate;
  ReceivePort? _receivePort;
  ReceivePort? _lifecyclePort;
  SendPort? _sendPort;
  Future<void>? _starting;
  int _seq = 0;

  /// 后台 isolate 确实不可用（spawn 失败，或连续多次计算异常）时置位，
  /// 之后一直走同步解析，避免每敲一个字都去重试一次启动
  bool _unavailable = false;

  /// 连续计算异常次数；成功一次即清零，避免偶发失败累积成永久降级
  int _consecutiveFailures = 0;

  /// 连续超时次数。超时多半是这次正文太长，不能与「worker 坏了」混在一起
  /// 记，否则连续几个长章节就会把后台解析永久关掉，反而退化成主线程解析
  int _consecutiveTimeouts = 0;

  /// 意外退出后的重启次数，短时间内连崩多轮才放弃重启
  int _restarts = 0;

  /// 上一次重启的时间，用来给重启计数分窗口
  DateTime? _restartAt;

  /// 「worker 已退出」是否已处理过：错误通知与退出通知可能先后到达
  bool _workerDown = false;

  /// 连续失败多少次才判定 worker 不可用
  static const int _maxConsecutiveFailures = 3;

  /// 连续超时多少次判定 worker 卡在某个任务上
  static const int _maxConsecutiveTimeouts = 3;

  /// 同一窗口内最多重启几次
  static const int _maxRestarts = 3;

  /// 重启计数的统计窗口：偶发崩溃隔久了重新计数，避免几次偶发就永久停用
  static const Duration _restartWindow = Duration(minutes: 1);

  /// 单次解析的基础超时，只留消息往返与调度余量
  static const Duration _baseTimeout = Duration(seconds: 4);

  /// 每多少个字符多给一秒
  static const int _charsPerExtraSecond = 8000;

  /// 超时上限，避免异常请求把界面挂太久
  static const Duration _maxTimeout = Duration(seconds: 30);

  /// 退出通知的标记值，用来与错误通知（[错误, 堆栈] 两元列表）区分
  static const String _exitSignal = 'highlight-worker-exit';

  /// 最近一次成功解析的耗时（三次滑动平均），超时按它留余量
  Duration _recentCost = Duration.zero;

  final Map<int, Completer<HighlightComputeResult>> _pending =
      <int, Completer<HighlightComputeResult>>{};

  /// 首帧之后提前把 worker 起好
  ///
  /// 首次长正文输入时才去 spawn，那一次必然赶不上，只能先用主线程同步解析
  /// 一遍；启动空闲期先把 isolate 建好就没有这段空窗。
  Future<void> warmUp() async {
    if (_unavailable || _sendPort != null) return;
    try {
      await _ensureStarted();
    } catch (_) {
      // 起不来就当后台解析不可用，后面的请求直接走主线程
      _unavailable = true;
    }
  }

  /// 提交一次解析；isolate 不可用或超时则就地同步计算，保证功能不降级
  Future<HighlightComputeResult> compute(
    HighlightComputeRequest request,
  ) async {
    if (_unavailable) return computeHighlightRanges(request);
    // 只有「启动失败」才说明 worker 真的用不了；单次计算超时只是这一次慢，
    // 不能据此把整个会话的高亮永久退回主 isolate——长章节每次输入都在主线程
    // 解析全文，正是后台解析要避免的卡顿。
    final SendPort port;
    try {
      port = await _ensureStarted();
    } catch (_) {
      _unavailable = true;
      return computeHighlightRanges(request);
    }
    final int seq = ++_seq;
    final Stopwatch stopwatch = Stopwatch()..start();
    try {
      final Completer<HighlightComputeResult> completer =
          Completer<HighlightComputeResult>();
      _pending[seq] = completer;
      port.send(<Object>[seq, request]);
      final HighlightComputeResult result = await completer.future.timeout(
        _timeoutFor(request.text.length),
      );
      _consecutiveFailures = 0;
      _consecutiveTimeouts = 0;
      stopwatch.stop();
      _rememberCost(stopwatch.elapsed);
      return result;
    } on TimeoutException {
      // 超时时后台任务还在跑、占着 worker，连续几次说明它卡住了，杀掉重起
      _consecutiveTimeouts++;
      if (_consecutiveTimeouts >= _maxConsecutiveTimeouts) {
        _consecutiveTimeouts = 0;
        _restart();
      }
      return computeHighlightRanges(request);
    } catch (_) {
      _consecutiveFailures++;
      if (_consecutiveFailures >= _maxConsecutiveFailures) {
        _unavailable = true;
      }
      return computeHighlightRanges(request);
    } finally {
      _pending.remove(seq);
    }
  }

  /// 记下本次耗时，三次滑动平均；首次直接采用
  void _rememberCost(Duration cost) {
    if (cost <= Duration.zero) return;
    final Duration previous = _recentCost;
    _recentCost = previous == Duration.zero
        ? cost
        : Duration(
            microseconds:
                (previous.inMicroseconds * 2 + cost.inMicroseconds) ~/ 3,
          );
  }

  /// 按正文字数给超时：基础值 + 长度加成，再与最近实测耗时取大
  Duration _timeoutFor(int chars) {
    final Duration bySize =
        _baseTimeout + Duration(seconds: chars ~/ _charsPerExtraSecond);
    final Duration byCost = _recentCost * 3;
    Duration timeout = byCost > bySize ? byCost : bySize;
    if (timeout > _maxTimeout) timeout = _maxTimeout;
    return timeout;
  }

  Future<SendPort> _ensureStarted() async {
    final SendPort? ready = _sendPort;
    if (ready != null) return ready;
    final Future<void>? starting = _starting;
    if (starting != null) {
      await starting;
      final SendPort? afterWait = _sendPort;
      if (afterWait == null) throw StateError('highlight isolate 未就绪');
      return afterWait;
    }
    final Future<void> task = _start();
    _starting = task;
    try {
      await task;
    } finally {
      _starting = null;
    }
    final SendPort? started = _sendPort;
    if (started == null) throw StateError('highlight isolate 未就绪');
    return started;
  }

  Future<void> _start() async {
    final ReceivePort receivePort = ReceivePort();
    final ReceivePort lifecyclePort = ReceivePort();
    final Isolate isolate;
    try {
      isolate = await Isolate.spawn(
        _highlightWorkerEntry,
        receivePort.sendPort,
      );
    } catch (_) {
      receivePort.close();
      lifecyclePort.close();
      rethrow;
    }
    _workerDown = false;
    _receivePort = receivePort;
    _lifecyclePort = lifecyclePort;
    _isolate = isolate;
    // 崩了要第一时间知道：只听业务端口的话，worker 挂掉以后没人回包，
    // 每个请求都要干等到超时才降级，输入一卡一大片
    isolate.addErrorListener(lifecyclePort.sendPort);
    isolate.addOnExitListener(lifecyclePort.sendPort, response: _exitSignal);
    lifecyclePort.listen(_onWorkerDown);

    final Completer<SendPort> handshake = Completer<SendPort>();
    receivePort.listen((dynamic message) {
      if (message is SendPort) {
        if (!handshake.isCompleted) handshake.complete(message);
        return;
      }
      _dispatch(message);
    });
    final SendPort port;
    try {
      port = await handshake.future.timeout(const Duration(seconds: 5));
    } catch (_) {
      // 握手超时说明这个 worker 已经不可信，直接收掉，下次重新起
      _killWorker();
      rethrow;
    }
    _sendPort = port;
  }

  /// worker 退出或抛异常：清掉端口、结算等待中的请求，并按需重启
  void _onWorkerDown(dynamic message) {
    if (_workerDown) return;
    _workerDown = true;
    if (message is List && message.isNotEmpty) {
      debugPrint('高亮 worker 异常退出: ${message.first}');
    }
    _receivePort?.close();
    _receivePort = null;
    final ReceivePort? lifecycle = _lifecyclePort;
    _lifecyclePort = null;
    // 在自己的监听回调里关自己，等这一轮事件处理完再关，别丢后面的通知
    if (lifecycle != null) scheduleMicrotask(lifecycle.close);
    _isolate = null;
    _sendPort = null;
    _starting = null;
    _failPending(StateError('高亮 worker 已退出'));

    final DateTime now = DateTime.now();
    final DateTime? last = _restartAt;
    if (last == null || now.difference(last) > _restartWindow) _restarts = 0;
    _restartAt = now;
    _restarts++;
    // 一直崩就一直起会白白烧 CPU，超过上限就永久退回同步解析
    if (_restarts > _maxRestarts) _unavailable = true;
  }

  /// 主动收掉当前 worker（超时判定卡死，或启动超时）
  void _killWorker() {
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _sendPort = null;
    _starting = null;
    _workerDown = false;
  }

  /// 卡死后的重启：杀掉并结算在飞请求，下一次请求会重新 spawn
  void _restart() {
    _killWorker();
    _receivePort?.close();
    _receivePort = null;
    final ReceivePort? lifecycle = _lifecyclePort;
    _lifecyclePort = null;
    if (lifecycle != null) scheduleMicrotask(lifecycle.close);
    _failPending(StateError('高亮 worker 已重启'));
  }

  void _dispatch(dynamic message) {
    if (message is! List || message.length < 2) return;
    final int seq = message[0] as int;
    final Completer<HighlightComputeResult>? completer = _pending[seq];
    if (completer == null) return;
    _pending.remove(seq);
    // worker 回包缺项说明协议对不上，按失败处理，别让越界访问抛到端口回调里
    if (message[1] == null || message.length < 6) {
      if (!completer.isCompleted) completer.completeError(StateError('高亮解析失败'));
      return;
    }
    if (completer.isCompleted) return;
    completer.complete(
      HighlightComputeResult(
        ranges: List<HighlightRange>.from(message[1] as List),
        lineStarts: List<int>.from(message[2] as List),
        outlineStarts: List<int>.from(message[3] as List),
        outlineEnds: List<int>.from(message[4] as List),
        outlineKeywords: List<String>.from(message[5] as List),
      ),
    );
  }

  /// 结算所有等待中的请求，避免调用方空等到超时
  void _failPending(Object error) {
    if (_pending.isEmpty) return;
    final List<Completer<HighlightComputeResult>> waiting =
        _pending.values.toList(growable: false);
    _pending.clear();
    for (final Completer<HighlightComputeResult> completer in waiting) {
      if (!completer.isCompleted) completer.completeError(error);
    }
  }

  /// 释放全局 worker（目前只在测试中需要）
  void dispose() {
    _killWorker();
    _receivePort?.close();
    _receivePort = null;
    final ReceivePort? lifecycle = _lifecyclePort;
    _lifecyclePort = null;
    if (lifecycle != null) scheduleMicrotask(lifecycle.close);
    _consecutiveFailures = 0;
    _consecutiveTimeouts = 0;
    _restarts = 0;
    _restartAt = null;
    _recentCost = Duration.zero;
    _failPending(StateError('高亮 worker 已释放'));
  }
}
