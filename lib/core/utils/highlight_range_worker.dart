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
class HighlightRangeExecutor {
  HighlightRangeExecutor._();

  static final HighlightRangeExecutor instance = HighlightRangeExecutor._();

  Isolate? _isolate;
  ReceivePort? _receivePort;
  SendPort? _sendPort;
  Future<void>? _starting;
  int _seq = 0;

  /// 后台 isolate 确实不可用（spawn 失败，或连续多次超时/解析异常）时置位，
  /// 之后一直走同步解析，避免每敲一个字都去重试一次启动
  bool _unavailable = false;

  /// 连续失败次数；成功一次即清零，避免偶发慢请求累积成永久降级
  int _consecutiveFailures = 0;

  /// 连续失败多少次才判定 worker 不可用
  static const int _maxConsecutiveFailures = 3;

  final Map<int, Completer<HighlightComputeResult>> _pending =
      <int, Completer<HighlightComputeResult>>{};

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
    int seq = -1;
    try {
      seq = ++_seq;
      final Completer<HighlightComputeResult> completer =
          Completer<HighlightComputeResult>();
      _pending[seq] = completer;
      port.send(<Object>[seq, request]);
      final HighlightComputeResult result = await completer.future.timeout(
        const Duration(seconds: 5),
      );
      _consecutiveFailures = 0;
      return result;
    } catch (_) {
      // 超时或解析异常：本次就地同步解析，连续多次失败才判定 worker 不可用，
      // 避免一次慢请求就永久降级
      _consecutiveFailures++;
      if (_consecutiveFailures >= _maxConsecutiveFailures) {
        _unavailable = true;
      }
      return computeHighlightRanges(request);
    } finally {
      if (seq >= 0) _pending.remove(seq);
    }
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
    await task;
    final SendPort? started = _sendPort;
    if (started == null) throw StateError('highlight isolate 未就绪');
    return started;
  }

  Future<void> _start() async {
    final ReceivePort receivePort = ReceivePort();
    final Isolate isolate = await Isolate.spawn(
      _highlightWorkerEntry,
      receivePort.sendPort,
    );
    _receivePort = receivePort;
    _isolate = isolate;

    final Completer<SendPort> handshake = Completer<SendPort>();
    receivePort.listen((dynamic message) {
      if (message is SendPort) {
        if (!handshake.isCompleted) handshake.complete(message);
        return;
      }
      _dispatch(message);
    });
    final SendPort port = await handshake.future.timeout(
      const Duration(seconds: 5),
    );
    _sendPort = port;
  }

  void _dispatch(dynamic message) {
    if (message is! List || message.length < 2) return;
    final int seq = message[0] as int;
    final Completer<HighlightComputeResult>? completer = _pending[seq];
    if (completer == null) return;
    _pending.remove(seq);
    if (message[1] == null) {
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

  /// 释放全局 worker（目前只在测试中需要）
  void dispose() {
    _receivePort?.close();
    _receivePort = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _sendPort = null;
    _starting = null;
    _consecutiveFailures = 0;
    // 等待中的请求不会再有回包，直接以失败结束，避免调用方空等到 5 秒超时
    for (final Completer<HighlightComputeResult> completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('高亮 worker 已释放'));
      }
    }
    _pending.clear();
  }
}
