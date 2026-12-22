import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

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
    this.payloadOmitted = false,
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

  /// 规则载荷是否已被省略、需由 worker 用自己缓存的那一份补齐
  ///
  /// 词表、大纲词与配色、自定义词条都属于「整章不变、连续输入时每帧相同」的载
  /// 荷，每帧随请求重发一遍等于把上千条词条跨 isolate 深拷一次；改由这个标志
  /// 表示「与上次发出的一致」，worker 命中自身缓存就地补齐，不必再搬一遍。
  final bool payloadOmitted;

  /// 复制一份按需清掉正文、清掉规则载荷的请求
  ///
  /// 正文改走增量后不必再随请求带一份整章全文，否则主 isolate 每次输入都要把
  /// 几十万字拷一遍，增量就白做了；[omitPayload] 清掉的是四份词表类载荷，置位
  /// 后 worker 必须用自己缓存的同一份补齐。开关、配色与 [signature] 原样保留，
  /// worker 侧编译缓存照旧命中。
  HighlightComputeRequest strip({
    required bool omitText,
    required bool omitPayload,
  }) =>
      HighlightComputeRequest(
        signature: signature,
        text: omitText ? '' : text,
        dialogueEnabled: dialogueEnabled,
        dialogueColor: dialogueColor,
        highlightBold: highlightBold,
        ctrlPressed: ctrlPressed,
        outlineKeywords: omitPayload ? const <String>[] : outlineKeywords,
        outlineColors: omitPayload ? const <Color>[] : outlineColors,
        customEnabled: customEnabled,
        customItems:
            omitPayload ? const <HighlightComputeItem>[] : customItems,
        sensitiveEnabled: sensitiveEnabled,
        sensitiveColor: sensitiveColor,
        sensitiveWords: omitPayload ? const <String>[] : sensitiveWords,
        payloadOmitted: omitPayload,
      );

  /// 复制一份只把正文清空的请求
  HighlightComputeRequest get withoutText =>
      strip(omitText: true, omitPayload: false);

  /// 用 [source] 的规则载荷补齐本请求
  ///
  /// 单值字段（开关、对话色、敏感词色）一律取本帧的值，只有四份词表取自缓存：
  /// 正是 [strip] 省掉的那部分，且调用方在省略前已确认这几份与缓存等价。
  HighlightComputeRequest withPayloadFrom(HighlightComputeRequest source) =>
      HighlightComputeRequest(
        signature: signature,
        text: text,
        dialogueEnabled: dialogueEnabled,
        dialogueColor: dialogueColor,
        highlightBold: highlightBold,
        ctrlPressed: ctrlPressed,
        outlineKeywords: source.outlineKeywords,
        outlineColors: source.outlineColors,
        customEnabled: customEnabled,
        customItems: source.customItems,
        sensitiveEnabled: sensitiveEnabled,
        sensitiveColor: sensitiveColor,
        sensitiveWords: source.sensitiveWords,
      );

  /// [signature] 里已有各开关与各词库的修订号，主题色与大纲关键词配色不在其中，
  /// 判断能否复用上次结果时由 [HighlightRangeExecutor] 另行按分量补齐，正文则用
  /// 同一字符串实例判断。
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

/// 正文增量：worker 侧留一份镜像，主线程只发公共前后缀之间的那一段
///
/// 每敲一个字都整章重发的话，几十万字正文要跨 isolate 整份拷一遍；增量只带改
/// 动部分。[baseRev] 与 worker 当前镜像版本不符时说明中间漏了一步，由 worker
/// 回空标记、主线程重置镜像后全量重发，保证结果不会建立在错误正文上。
class HighlightTextPatch {
  const HighlightTextPatch({
    required this.baseRev,
    required this.newRev,
    required this.prefixLength,
    required this.suffixLength,
    required this.insertText,
  });

  /// 增量所基于的镜像版本
  final int baseRev;

  /// 应用增量后的镜像版本
  final int newRev;

  /// 与镜像相同的公共前缀长度，按 UTF-16 码元计
  final int prefixLength;

  /// 与镜像相同的公共后缀长度，不与前缀重叠
  final int suffixLength;

  /// 公共前后缀之间新增的正文
  final String insertText;
}

/// 关键词命中结果的复用缓冲
///
/// 自定义词条与大纲关键词分支在同一帧里先后使用它，用完即弃；worker 内一次
/// 只处理一个请求，主 isolate 的同步降级路径同样是单飞调用，不会跨帧残留。
///
/// 用定长缓冲而不是增长列表：命中三元组按下标写入，稳态下不再为每次命中做扩容
/// 与装箱，也不需要每帧先清空一遍。本次只读前 hitCount 条，容量涨到命中峰值
/// 之后不再变化；扩容时匹配器会换一块更大的，这里把引用跟着换过去。
Int32List _hitScratch = Int32List(0);

/// 按改动段把原文拼成新正文
///
/// 老写法先把头、尾各切一份临时串，再交给缓冲把这份「头」整段复制一遍接上尾，
/// 长正文等于多出两份整段临时串和一次整串复制；[String.replaceRange] 直接由
/// 码元段合成一块新串，只分配并拷贝一次，正好是这次编辑所需的量。
/// 段为空时不必特判：前后缀长度为 0 时它退化成插入、追加或整体替换。
String _splicePatch(
  String source,
  int prefixLength,
  int suffixLength,
  String insertText,
) =>
    source.replaceRange(
      prefixLength,
      source.length - suffixLength,
      insertText,
    );

/// 自定义词条分桶的复用缓冲
///
/// 正文每输入一个字都要按词条数铺一层桶，桶在第一次命中时才建；缓冲区留下复用，
/// 只把本次用到的前 items.length 项清空，省掉每帧一次定长表分配。同样只在
/// worker 单飞与主 isolate 同步降级这条单飞路径上使用。
final List<List<HighlightRange>?> _perItemScratch = <List<HighlightRange>?>[];

/// 大纲命中排序键的复用缓冲
///
/// 排序键按命中数铺一层，正文改一个字就重来一遍；复用后只调整长度，不再每帧
/// 分配一块新表。排序只作用于前 hitCount 项。
///
/// 这张表留增长列表：键是按「长度权重、起点、下标」拼出来的大整数，正文长几万
/// 时已经超出 32 位，塞不进 [Int32List]；而 sort 作用于整张表，表长必须恰好
/// 等于本帧键数，也没法直接换成定长块。
final List<int> _outlineHitOrder = <int>[];

/// 大纲已接受区间的复用缓冲
///
/// 本次解析只读写前 acceptedCount 项，旧内容不会被读到，因此不需要把表长撑到
/// 本帧条数：换成定长 [Int32List]、按命中数换块即可，端点最大就是正文长度，
/// 装得下。原先用增长列表还要为「长度对齐」把表长反复改到本帧条数。
Int32List _outlineAcceptedStarts = Int32List(0);
Int32List _outlineAcceptedEnds = Int32List(0);

/// 出向回包打包的复用缓冲
///
/// 每次解析的结果都要整体打包成一块 int32 再转移回主 isolate，范围多时这块
/// 缓冲几十 KB 到几百 KB，逐帧新建会让后台 isolate 的年轻代跟着正文一起抬升。
/// [TransferableTypedData.fromList] 会把传进去的字节完整复制一份，缓冲本身
/// 不参与跨 isolate 共享，所以前 [total] 项写满后可以跨帧复用；只把本次用到的
/// 前缀交给转移对象，旧内容不会被发出去。同样只在单飞路径上使用。
Int32List _packScratch = Int32List(0);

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
    required this.sensitiveLengths,
    required this.outlineMatcher,
    required this.outlineColors,
  });

  final KeywordMultiMatcher? literalMatcher;
  final List<int> literalSlots;
  final List<MapEntry<int, RegExp>> regexes;
  final KeywordMultiMatcher? sensitiveMatcher;

  /// 敏感词条长度表
  ///
  /// 词库不变时词条长度也不会变，随规则缓存一起留着，省掉每帧摊平一遍
  final List<int> sensitiveLengths;

  /// 大纲关键词的前缀树
  ///
  /// 只在按住控制键时用得上，但建树的成本按关键词总长算，正文每输入一个字
  /// 都重建一遍不划算，因此随规则指纹一起缓存。
  final KeywordMultiMatcher? outlineMatcher;

  /// 与 [outlineMatcher] 的关键词下标一一对应的配色
  final List<Color> outlineColors;
}

/// 规则缓存最多保留的份数
const int _rulesCacheLimit = 8;

/// 超过这个码元数的正文，高亮只改颜色、不改字重。
///
/// 字重变化会改变每个字的字宽，进而改变换行与行高，
/// 让整章的行高表全部失效并逐行重新测量。
/// 十余万字的章节逐行测量会长时间占住主线程，
/// 绑定大纲关键词这类一次性引入大量范围的场景会直接把界面卡死。
const int _layoutSafeTextLimit = 60000;

/// 单次计算接受的大纲关键词区间上限，防止高频词把区间数与 span 数放大到失控。
const int _outlineMaxSegments = 30000;

/// 长正文的大纲关键词区间上限。
///
/// 接受区间按起点升序插入，单次插入要后移一段，条数越多插入越贵；
/// 十万字级章节里高频词能把命中顶到上限，这里再收一档，保证首次解析
/// 也留在百毫秒级。
const int _outlineMaxSegmentsLongText = 12000;

final Map<_RulesKey, _CompiledRules> _rulesCache = <_RulesKey, _CompiledRules>{};

/// 上一次取到的规则，以及它的键要素
///
/// 词库与配色通常整章不变，正文每输入一个字都要取一次规则：缓存表虽然按值
/// 查找，但取一次键仍要为大纲配色摊一层 ARGB 表、算一遍哈希再查一次表。这里
/// 留一格「上次的键要素 + 对应规则」，逐项比一致就直接返回，全程不建键对象、
/// 不查表、不分配新表。
///
/// 记着的规则被缓存淘汰时会一并清空，命中语义与逐次查表保持一致。
String? _lastRulesSignature;
bool _lastRulesCtrlPressed = false;
Int32List _lastRulesOutlineArgbs = Int32List(0);
_CompiledRules? _lastRules;

/// 规则缓存键
///
/// 配置签名覆盖了各开关与词库修订号，但大纲关键词的配色不进签名；这里把当前
/// 是否按着控制键、以及大纲配色一并带上，避免换了配色仍命中旧缓存。
///
/// 键是值对象而不是拼接出来的字符串：正文每输入一个字都要取一次键，签名一长，
/// 拼接就是一条按码元整段复制的临时串，还要为它算一遍字符串哈希。值对象只持有
/// 各要素的引用，不按控制键时连配色都不看。
class _RulesKey {
  const _RulesKey(this.signature, this.ctrlPressed, this.outlineColorCodes);

  /// 请求自带的配置指纹（各开关与词库修订号）
  final String signature;

  /// 是否按着控制键：决定大纲关键词是否参与编译
  final bool ctrlPressed;

  /// 大纲配色 ARGB，按关键词顺序；不按控制键时为空
  final List<int> outlineColorCodes;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! _RulesKey) return false;
    if (other.ctrlPressed != ctrlPressed) return false;
    if (other.signature != signature) return false;
    final List<int> mine = outlineColorCodes;
    final List<int> theirs = other.outlineColorCodes;
    if (identical(mine, theirs)) return true;
    final int length = mine.length;
    if (length != theirs.length) return false;
    for (int i = 0; i < length; i++) {
      if (mine[i] != theirs[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode {
    // 不按控制键时配色不进键，哈希也不该为它算一遍
    if (!ctrlPressed) return Object.hash(signature, false);
    return Object.hash(signature, true, Object.hashAll(outlineColorCodes));
  }
}

/// 从请求取出缓存键
_RulesKey _rulesKeyOf(HighlightComputeRequest request) {
  // 不按控制键时大纲关键词不参与编译、配色也进不了缓存内容，键里不必再逐个
  // 转配色：正文每输入一个字都要取一次键，省掉每帧一遍配色码的转换与比较
  if (!request.ctrlPressed) {
    return _RulesKey(request.signature, false, const <int>[]);
  }
  final List<Color> colors = request.outlineColors;
  final List<int> codes = List<int>.filled(colors.length, 0);
  for (int i = 0; i < colors.length; i++) {
    codes[i] = colors[i].toARGB32();
  }
  return _RulesKey(request.signature, true, codes);
}

/// 本次请求的键要素是否与记着的那份一致
///
/// 与 [_RulesKey] 的相等判定同口径：签名、控制键状态、大纲配色 ARGB 逐项比。
/// 不按控制键时配色不参与编译，也就不必逐个转 ARGB 比一遍。
bool _sameLastRules(HighlightComputeRequest request) {
  if (request.ctrlPressed != _lastRulesCtrlPressed) return false;
  if (request.signature != _lastRulesSignature) return false;
  if (!request.ctrlPressed) return true;
  final List<Color> colors = request.outlineColors;
  final Int32List argbs = _lastRulesOutlineArgbs;
  final int length = colors.length;
  if (argbs.length != length) return false;
  for (int i = 0; i < length; i++) {
    if (argbs[i] != colors[i].toARGB32()) return false;
  }
  return true;
}

/// 记下本次取到的规则，供下一次输入先比一遍
void _rememberRules(
  HighlightComputeRequest request,
  _CompiledRules rules,
) {
  _lastRulesSignature = request.signature;
  _lastRulesCtrlPressed = request.ctrlPressed;
  // 不按控制键时配色不进键，清空即可，下次按下时再重新摊一遍
  final int length = request.ctrlPressed ? request.outlineColors.length : 0;
  Int32List argbs = _lastRulesOutlineArgbs;
  if (argbs.length != length) {
    argbs = length == 0 ? Int32List(0) : Int32List(length);
  }
  if (length > 0) {
    final List<Color> colors = request.outlineColors;
    for (int i = 0; i < length; i++) {
      argbs[i] = colors[i].toARGB32();
    }
  }
  _lastRulesOutlineArgbs = argbs;
  _lastRules = rules;
}

/// 作废单槽快路径（缓存的规则被淘汰时用，避免留着表里已经没有的那份）
void _forgetLastRules() {
  _lastRulesSignature = null;
  _lastRulesCtrlPressed = false;
  _lastRulesOutlineArgbs = Int32List(0);
  _lastRules = null;
}

_CompiledRules _compiledRulesOf(HighlightComputeRequest request) {
  // 上一次的键要素一致就直接复用，正文连续输入时九成以上走这条路径
  final _CompiledRules? lastRules = _lastRules;
  if (lastRules != null && _sameLastRules(request)) return lastRules;

  final _RulesKey key = _rulesKeyOf(request);
  final _CompiledRules? cached = _rulesCache[key];
  if (cached != null) {
    _rememberRules(request, cached);
    return cached;
  }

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
  List<int> sensitiveLengths = const <int>[];
  if (request.sensitiveEnabled && request.sensitiveWords.isNotEmpty) {
    final KeywordMultiMatcher matcher = KeywordMultiMatcher(
      request.sensitiveWords,
    );
    if (!matcher.isEmpty) {
      sensitiveMatcher = matcher;
      sensitiveLengths = HighlightRangeResolver.sensitiveWordLengths(matcher);
    }
  }

  KeywordMultiMatcher? outlineMatcher;
  List<Color> outlineColors = const <Color>[];
  if (request.ctrlPressed && request.outlineKeywords.isNotEmpty) {
    final Map<String, Color> colorOf = <String, Color>{};
    for (int i = 0; i < request.outlineKeywords.length; i++) {
      final String keyword = request.outlineKeywords[i];
      if (keyword.isEmpty) continue;
      if (i < request.outlineColors.length) {
        colorOf[keyword] = request.outlineColors[i];
      }
    }
    if (colorOf.isNotEmpty) {
      final KeywordMultiMatcher matcher = KeywordMultiMatcher(
        colorOf.keys.toList(),
      );
      if (!matcher.isEmpty) {
        outlineMatcher = matcher;
        outlineColors = <Color>[
          for (final String keyword in matcher.keywords) colorOf[keyword]!,
        ];
      }
    }
  }

  final _CompiledRules compiled = _CompiledRules(
    literalMatcher: literalMatcher,
    literalSlots: literalSlots,
    regexes: regexes,
    sensitiveMatcher: sensitiveMatcher,
    sensitiveLengths: sensitiveLengths,
    outlineMatcher: outlineMatcher,
    outlineColors: outlineColors,
  );
  // 规则切换不频繁，缓存满了淘汰最早写入的一份，不整体清空：刚用完的规则
  // 下一次输入还要接着用，清空等于每按一次都重建一遍前缀树
  if (_rulesCache.length >= _rulesCacheLimit) {
    final _CompiledRules? evicted = _rulesCache.remove(_rulesCache.keys.first);
    // 淘汰掉的若正是快路径记着的那份，快路径一并作废：下次按原逻辑重编，
    // 命中行为与逐次查表完全一致
    if (identical(evicted, _lastRules)) _forgetLastRules();
  }
  _rulesCache[key] = compiled;
  _rememberRules(request, compiled);
  return compiled;
}

/// 行首表增量重算所需的上一次结果与本次改动的差分位置
///
/// worker 侧持有正文镜像，增量补丁里已经带着公共前后缀长度与插入文本长度，正
/// 好够把行首表按改动段局部重算：改动点之前的行首一个都不动，之后的行首整体
/// 平移，只有跨过改动点的那几行需要重新找换行。
class HighlightLineStartsHint {
  const HighlightLineStartsHint({
    required this.previousStarts,
    required this.previousLength,
    required this.prefixLength,
    required this.insertLength,
    required this.suffixLength,
  });

  /// 上一版正文的行首表
  final List<int> previousStarts;

  /// 上一版正文的码元长度
  final int previousLength;

  /// 公共前缀长度
  final int prefixLength;

  /// 插入段的码元长度
  final int insertLength;

  /// 公共后缀长度
  final int suffixLength;
}

/// 按改动段局部重算行首表
///
/// 结果与逐码元重扫整章逐项一致；差分字段与正文长度对不上（说明缓存与正文不是
/// 同一版本）时退回整章重扫，宁可多扫一遍也不给出错位的行首。
/// 主 isolate 的编辑增量路径与 worker 共用这一实现，两条路径的行首表来源一致。
List<int> lineStartsWithHint(String text, HighlightLineStartsHint hint) {
  final List<int> previous = hint.previousStarts;
  final int oldLength = hint.previousLength;
  final int prefix = hint.prefixLength;
  final int insertLength = hint.insertLength;
  final int suffix = hint.suffixLength;
  if (previous.isEmpty ||
      prefix < 0 ||
      suffix < 0 ||
      insertLength < 0 ||
      prefix + suffix > oldLength ||
      prefix + insertLength + suffix != text.length) {
    return HighlightRangeResolver.lineStarts(text);
  }
  final int delta = text.length - oldLength;
  // 改动点之前（含正好落在改动点上的）行首原样保留
  final int keep = _lastLineStartAtOrBefore(previous, prefix);
  final int limit = prefix + insertLength;
  // 插入段里会新增几个行首先数一遍：插入段只有几十个码元，多扫这一遍换来的是
  // 一次精确预分配，后面按下标写值既不扩容也不再为「先 sublist 取保留段」多
  // 分配一份表；长章节几万行时省掉的是逐次扩容的整表搬移
  int insertedLines = 0;
  int cursor = prefix;
  while (true) {
    final int index = text.indexOf('\n', cursor);
    if (index < 0 || index >= limit) break;
    insertedLines++;
    cursor = index + 1;
  }
  // 保留段 + 插入段新行首 + 后缀段整体上界就是旧表长加新行首数，一次给足
  final List<int> starts = List<int>.filled(
    previous.length + insertedLines,
    0,
    growable: true,
  );
  int count = 0;
  for (int i = 0; i < keep; i++) {
    starts[count++] = previous[i];
  }
  // 插入段里出现的换行全是新的行首
  cursor = prefix;
  while (true) {
    final int index = text.indexOf('\n', cursor);
    if (index < 0 || index >= limit) break;
    starts[count++] = index + 1;
    cursor = index + 1;
  }
  // 后缀段整体平移；产生旧行首的那个换行若落在被删掉的那一段里，这个行首跟着
  // 消失，不能只按「行首本身是否在删除区间内」判断。
  // 末项单独记着，不再每写一条都回头读一次表尾
  final int oldSuffixStart = oldLength - suffix;
  int last = count == 0 ? -1 : starts[count - 1];
  for (int i = keep; i < previous.length; i++) {
    final int old = previous[i];
    if (old <= oldSuffixStart) continue;
    final int moved = old + delta;
    if (moved <= last) continue;
    starts[count++] = moved;
    last = moved;
  }
  // 预分配只是上界，实际条数可能少几条（边界处的旧行首会被丢掉）
  if (starts.length != count) starts.length = count;
  return starts;
}

/// 行首表里最后一个不超过 [offset] 的行首个数
int _lastLineStartAtOrBefore(List<int> starts, int offset) {
  int low = 0;
  int high = starts.length;
  while (low < high) {
    final int mid = (low + high) >> 1;
    if (starts[mid] <= offset) {
      low = mid + 1;
    } else {
      high = mid;
    }
  }
  return low;
}

/// 解析全文高亮范围
///
/// 可在主 isolate 直接调用，也可在后台 worker 内调用；两条路径共用同一实现，
/// 保证后台算出的范围与同步算出的完全一致。
HighlightComputeResult computeHighlightRanges(
  HighlightComputeRequest request, {
  String? textOverride,
  HighlightLineStartsHint? lineStartsHint,
  String? foldedText,
}) {
  // worker 侧正文由镜像拼出来，不再随请求传输；同步降级路径仍用请求自带的全文
  final String text = textOverride ?? request.text;
  final List<HighlightRange> ranges = <HighlightRange>[];
  final List<int> outlineStarts = <int>[];
  final List<int> outlineEnds = <int>[];
  final List<String> outlineKeywords = <String>[];

  // 规则缓存键要按配置指纹拼一遍字符串（含大纲配色），一次解析里三处都要用同
  // 一份规则，键只值得拼一次；开关全关时连缓存都不必查
  final bool layoutSafe = text.length <= _layoutSafeTextLimit;
  final bool needsRules =
      request.customEnabled || request.ctrlPressed || request.sensitiveEnabled;
  final _CompiledRules? rules = needsRules ? _compiledRulesOf(request) : null;

  if (request.dialogueEnabled) {
    // 直接追加到本次结果列表，不再先攒一个临时列表再整段拷一遍
    HighlightRangeResolver.parseDialogueRangesInto(
      ranges,
      text,
      request.dialogueColor,
      fontWeight: request.highlightBold && layoutSafe ? FontWeight.bold : null,
    );
  }

  if (request.customEnabled) {
    final _CompiledRules compiled = rules!;
    final List<HighlightComputeItem> items = request.customItems;
    // 按词条下标分桶，桶在第一次命中时才建：词条几十条而正文里只命中少数几条
    // 时，不必为每个词条都先建一个空列表
    final List<List<HighlightRange>?> perItem = _perItemScratch;
    final int itemCount = items.length;
    if (perItem.length != itemCount) {
      perItem.length = itemCount;
    }
    for (int i = 0; i < itemCount; i++) {
      perItem[i] = null;
    }

    for (final MapEntry<int, RegExp> entry in compiled.regexes) {
      perItem[entry.key] = HighlightRangeResolver.parseRegexRanges(
        text,
        entry.value,
        items[entry.key].color,
      );
    }

    final KeywordMultiMatcher? matcher = compiled.literalMatcher;
    if (matcher != null) {
      final List<int> slots = compiled.literalSlots;
      // 命中结果直接写进复用缓冲，不再为每次命中分配 KeywordHit 对象，
      // 也不再多一层结果列表；扩容后缓冲是新的一块，引用跟着换
      final (Int32List hits, int hitCount) =
          matcher.findMatchesIntoFixed(text, _hitScratch);
      _hitScratch = hits;
      // 字重每帧只算一次：命中密集时不必为每条命中重复一遍三元判断
      // 与对话高亮同一套口径：超过排版安全长度只着色不加粗，
      // 否则字宽变化让整章行高表失效并逐行重测
      final FontWeight? keywordWeight =
          request.highlightBold && layoutSafe ? FontWeight.bold : null;
      for (int h = 0; h < hitCount * 3; h += 3) {
        final int slot = slots[hits[h + 2]];
        (perItem[slot] ??= <HighlightRange>[]).add(
          HighlightRange(
            hits[h],
            hits[h + 1],
            items[slot].color,
            HighlightRangeResolver.customKeywordPriority,
            fontWeight: keywordWeight,
          ),
        );
      }
    }

    // 按词条顺序拼接，同优先级下与配置里的先后顺序一致
    for (final List<HighlightRange>? itemRanges in perItem) {
      if (itemRanges != null && itemRanges.isNotEmpty) {
        ranges.addAll(itemRanges);
      }
    }
  }

  if (request.ctrlPressed) {
    final _CompiledRules compiled = rules!;
    final KeywordMultiMatcher? matcher = compiled.outlineMatcher;
    if (matcher != null) {
      // 单遍扫描拿到全部命中，再按长度从长到短裁决占位：长词优先、区间互不
      // 重叠，结果与原先「每个关键词各扫一遍全文」一致，但省掉逐词全文扫描
      final (Int32List hits, int hitCount) =
          matcher.findMatchesIntoFixed(text, _hitScratch);
      _hitScratch = hits;
      // 排序键打包成单个整数：先按长度降序、长度相同按起点升序，再拿原始下标做
      // 末位打破平手，比较器里只剩一次整数比较，不必每比一次都进闭包取字段
      final int hitBase = text.length + 1;
      // 预分配后直接按下标写值，不再经 generate 的闭包逐条回调；表体复用，
      // 本次只重写前 hitCount 项
      final List<int> hitOrder = _outlineHitOrder;
      // 同上：非空 List<int> 放大 length 会抛 null 转 int，扩容走 addAll 补 0
      final int hitOrderLength = hitOrder.length;
      if (hitOrderLength < hitCount) {
        hitOrder.addAll(List<int>.filled(hitCount - hitOrderLength, 0));
      } else if (hitOrderLength > hitCount) {
        hitOrder.length = hitCount;
      }
      for (int i = 0; i < hitCount; i++) {
        final int offset = i * 3;
        final int weight = hitBase - (hits[offset + 1] - hits[offset]);
        hitOrder[i] = (weight * hitBase + hits[offset]) * hitCount + i;
      }
      hitOrder.sort();
      final List<Color> colors = compiled.outlineColors;
      // keywords 的 getter 每次调用都会新建一层只读包装，循环外取一次
      final List<String> keywords = matcher.keywords;
      // 已接受区间按起点升序维护：原先用一块覆盖命中跨度的位图记占位，命中分散
      // 在全章时这块字节数组会跟着正文一起变长，每帧都要分配并清零；改成有序
      // 区间加二分探邻后，占用只跟已接受条数有关
      // 容量按命中数一次铺好，配合手写后移：原先用 growable 列表逐条 insert，
      // 每接受一条都要右移一段并为扩容再搬一遍，命中分散在全章时会退化成平方
      // 级搬移；定长缓冲把这两笔开销都省掉，缓冲本身还能跨帧复用
      final Int32List acceptedStarts = HighlightRangeResolver.grownInt32Buffer(
        _outlineAcceptedStarts,
        hitCount,
      );
      _outlineAcceptedStarts = acceptedStarts;
      final Int32List acceptedEnds = HighlightRangeResolver.grownInt32Buffer(
        _outlineAcceptedEnds,
        hitCount,
      );
      _outlineAcceptedEnds = acceptedEnds;
      int acceptedCount = 0;
      final int segmentLimit =
          layoutSafe ? _outlineMaxSegments : _outlineMaxSegmentsLongText;
      for (int hi = 0; hi < hitCount && acceptedCount < segmentLimit; hi++) {
        final int offset = (hitOrder[hi] % hitCount) * 3;
        final int hitStart = hits[offset];
        final int hitEnd = hits[offset + 1];
        // 二分找第一个「起点不早于本段终点」的已接受区间，只需再看它前一个
        int low = 0;
        int high = acceptedCount;
        while (low < high) {
          final int mid = (low + high) >> 1;
          if (acceptedStarts[mid] < hitEnd) {
            low = mid + 1;
          } else {
            high = mid;
          }
        }
        // 与已接受的更长关键词重叠，整段丢弃，避免两层着色在边界处叠加
        if (low > 0 && acceptedEnds[low - 1] > hitStart) continue;
        for (int s = acceptedCount; s > low; s--) {
          acceptedStarts[s] = acceptedStarts[s - 1];
          acceptedEnds[s] = acceptedEnds[s - 1];
        }
        acceptedStarts[low] = hitStart;
        acceptedEnds[low] = hitEnd;
        acceptedCount++;
        outlineStarts.add(hitStart);
        outlineEnds.add(hitEnd);
        outlineKeywords.add(keywords[hits[offset + 2]]);
        ranges.add(
          HighlightRange(
            hitStart,
            hitEnd,
            colors[hits[offset + 2]],
            HighlightRangeResolver.outlineKeywordPriority,
            fontWeight: layoutSafe ? FontWeight.w500 : null,
          ),
        );
      }
    }
  }

  if (request.sensitiveEnabled) {
    final KeywordMultiMatcher? matcher = rules!.sensitiveMatcher;
    if (matcher != null) {
      HighlightRangeResolver.resolveSensitiveWordRangesInto(
        ranges,
        text,
        matcher,
        request.sensitiveColor,
        matchedLengths: rules!.sensitiveLengths,
        foldedText: foldedText,
        // 同上：长正文只改颜色与删除线，不叠字重
        fontWeight: layoutSafe ? FontWeight.w600 : null,
      );
    }
  }

  final List<HighlightRange> merged = HighlightRangeResolver.mergeRanges(
    ranges,
  );
  List<int> lineStarts;
  if (merged.isEmpty) {
    lineStarts = const <int>[];
  } else if (lineStartsHint == null) {
    lineStarts = HighlightRangeResolver.lineStarts(text);
  } else {
    lineStarts = lineStartsWithHint(text, lineStartsHint);
  }

  return HighlightComputeResult(
    ranges: merged,
    lineStarts: lineStarts,
    outlineStarts: outlineStarts,
    outlineEnds: outlineEnds,
    outlineKeywords: outlineKeywords,
  );
}

/// 出向回包中单条高亮范围占用的 int32 槽位数
///
/// 槽位布局：start、end、颜色 ARGB、priority、background(0/1)、
/// 字重索引(-1 表示 null)、装饰线位掩码(-1 表示 null)、
/// 装饰线颜色存在标志(0/1)、装饰线颜色 ARGB。
/// 全部压成定长整数槽，省掉逐条对象跨 isolate 的序列化开销。
const int _rangeSlotCount = 9;
const int _absentCode = -1;
const Color _blankRangeColor = Color(0x00000000);
const HighlightRange _blankRange = HighlightRange(0, 0, _blankRangeColor, 0);

int _fontWeightCode(FontWeight? weight) =>
    weight == null ? _absentCode : weight.index;

int _decorationCode(TextDecoration? decoration) {
  if (decoration == null) return _absentCode;
  int code = 0;
  if (decoration.contains(TextDecoration.underline)) code |= 1;
  if (decoration.contains(TextDecoration.overline)) code |= 2;
  if (decoration.contains(TextDecoration.lineThrough)) code |= 4;
  return code;
}

/// 打包侧产出的八种装饰码值对应的固定对象
///
/// 0/1/2/4 原本就走常量；3/5/6/7 这类组合每还原一次都要摊一个部件列表再
/// `TextDecoration.combine` 出一份新对象，而组合装饰的取值空间只有这四种。
/// 直接按下标记住，取值与逐次 combine 出的对象逐值相等（combine 只按位记
/// 装饰种类，与部件顺序无关）。
final List<TextDecoration> _decorationTable = <TextDecoration>[
  TextDecoration.none,
  TextDecoration.underline,
  TextDecoration.overline,
  TextDecoration.combine(<TextDecoration>[
    TextDecoration.underline,
    TextDecoration.overline,
  ]),
  TextDecoration.lineThrough,
  TextDecoration.combine(<TextDecoration>[
    TextDecoration.underline,
    TextDecoration.lineThrough,
  ]),
  TextDecoration.combine(<TextDecoration>[
    TextDecoration.overline,
    TextDecoration.lineThrough,
  ]),
  TextDecoration.combine(<TextDecoration>[
    TextDecoration.underline,
    TextDecoration.overline,
    TextDecoration.lineThrough,
  ]),
];

TextDecoration? _decorationOf(int code) {
  if (code == _absentCode) return null;
  if (code >= 0 && code < _decorationTable.length) {
    return _decorationTable[code];
  }
  final List<TextDecoration> parts = <TextDecoration>[
    if ((code & 1) != 0) TextDecoration.underline,
    if ((code & 2) != 0) TextDecoration.overline,
    if ((code & 4) != 0) TextDecoration.lineThrough,
  ];
  return parts.isEmpty ? TextDecoration.none : TextDecoration.combine(parts);
}

FontWeight? _fontWeightOf(int code) {
  if (code < 0 || code >= FontWeight.values.length) return null;
  return FontWeight.values[code];
}

/// 颜色还原表的上限：一次结果里的配色最多也就几种，留 64 格足够
const int _colorCacheLimit = 64;

/// ARGB 到颜色的复用表
///
/// 解包时每条范围都要还原一次颜色（还有装饰色），一次结果动辄几千条，而配色
/// 始终是同一批：逐条 `Color.fromARGB` 就是几千次对象分配，全落在主线程上。
/// 按 ARGB 记住最近还原过的那几份，命中直接给同一实例；[Color] 不可变，复用
/// 实例与新建实例逐值相等，渲染侧表现完全一致。
final Map<int, Color> _colorCache = <int, Color>{};

Color _colorOfArgb32(int argb) {
  final Color? cached = _colorCache[argb];
  if (cached != null) return cached;
  final Color color = Color.fromARGB(
    (argb >> 24) & 0xFF,
    (argb >> 16) & 0xFF,
    (argb >> 8) & 0xFF,
    argb & 0xFF,
  );
  if (_colorCache.length >= _colorCacheLimit) {
    // 配色换了整套就整表作废：条目极少，清空比重建淘汰顺序简单得多
    _colorCache.clear();
  }
  _colorCache[argb] = color;
  return color;
}

/// 出向回包头部槽位数
///
/// 头部依次是：高亮范围条数、行首偏移条数、大纲段数、大纲关键词个数、
/// 关键词总码元数；其后按顺序排各段数据。
const int _resultHeaderLength = 5;

/// 把一次解析结果整体打包为可零拷贝转移的字节块
///
/// 之前范围、行首偏移、两段大纲区间与关键词分五段跨 isolate，主 isolate 要
/// materialize 四次，再分别把三份整数列表拷一遍、把关键词列表也拷一遍。合成
/// 一块后只需 materialize 一次，整数段按视图切片直接取用，关键词按 UTF-16
/// 码元随块一起搬，省掉三次转移与三次列表拷贝。
TransferableTypedData _packResult(HighlightComputeResult result) {
  final List<HighlightRange> ranges = result.ranges;
  final List<int> lineStarts = result.lineStarts;
  final List<int> outlineStarts = result.outlineStarts;
  final List<int> outlineEnds = result.outlineEnds;
  final List<String> keywords = result.outlineKeywords;
  int codeUnits = 0;
  for (final String keyword in keywords) {
    codeUnits += keyword.length;
  }
  final int total = _resultHeaderLength +
      ranges.length * _rangeSlotCount +
      lineStarts.length +
      outlineStarts.length +
      outlineEnds.length +
      keywords.length +
      codeUnits;
  Int32List packed = _packScratch;
  if (packed.length < total) {
    packed = Int32List(total);
    _packScratch = packed;
  } else if (packed.length > total * 4) {
    // 一次超长章节会把缓冲撑到很大，之后小结果一直贴着这块大缓冲常驻内存；
    // 比本次长度大出一个量级时换一块贴合的，宁可多分配一次也别长期占着
    packed = Int32List(total);
    _packScratch = packed;
  }
  int slot = 0;
  packed[slot++] = ranges.length;
  packed[slot++] = lineStarts.length;
  packed[slot++] = outlineStarts.length;
  packed[slot++] = keywords.length;
  packed[slot++] = codeUnits;
  // 同一批范围通常共用同一份配色对象：相邻两条颜色实例没变时直接沿用上一次
  // 算出来的 ARGB，省掉逐条 toARGB32 的分支与位移。只是省重复计算，换实例时
  // 照旧重算，取值不受影响
  Color? packedColor;
  int packedArgb = 0;
  for (final HighlightRange range in ranges) {
    final Color? decorationColor = range.decorationColor;
    final Color rangeColor = range.color;
    if (!identical(rangeColor, packedColor)) {
      packedColor = rangeColor;
      packedArgb = rangeColor.toARGB32();
    }
    packed[slot++] = range.start;
    packed[slot++] = range.end;
    packed[slot++] = packedArgb;
    packed[slot++] = range.priority;
    packed[slot++] = range.background ? 1 : 0;
    packed[slot++] = _fontWeightCode(range.fontWeight);
    packed[slot++] = _decorationCode(range.decoration);
    packed[slot++] = decorationColor == null ? 0 : 1;
    packed[slot++] = decorationColor == null ? 0 : decorationColor.toARGB32();
  }
  // 整数段按下标写：worker 路径上这几张表是增长列表，for-in 每条都要过一次
  // 迭代器；索引访问对增长列表与 Int32List 都是直接取，打包时少一层中转
  for (int i = 0; i < lineStarts.length; i++) {
    packed[slot++] = lineStarts[i];
  }
  for (int i = 0; i < outlineStarts.length; i++) {
    packed[slot++] = outlineStarts[i];
  }
  for (int i = 0; i < outlineEnds.length; i++) {
    packed[slot++] = outlineEnds[i];
  }
  for (int i = 0; i < keywords.length; i++) {
    packed[slot++] = keywords[i].length;
  }
  for (int i = 0; i < keywords.length; i++) {
    final String keyword = keywords[i];
    for (int c = 0; c < keyword.length; c++) {
      packed[slot++] = keyword.codeUnitAt(c);
    }
  }
  // 缓冲按最大规模常驻，本次只把写过的那一段交出去：视图不复制，转移对象
  // 复制视图覆盖的这 total 个 int32，长度与原先逐帧新建时完全一致
  final Int32List exact =
      packed.length == total ? packed : Int32List.view(packed.buffer, 0, total);
  return TransferableTypedData.fromList(<TypedData>[exact]);
}

/// 主 isolate 侧把字节块还原为解析结果
///
/// 头部长度与各段条数先校验一遍总长，字节块与当前协议对不上时立刻抛错，不让
/// 越界访问抛进端口回调里；整数段全部按视图切片，不再逐段拷贝。
HighlightComputeResult _unpackResult(TransferableTypedData data) {
  final Int32List packed = data.materialize().asInt32List();
  if (packed.length < _resultHeaderLength) {
    throw StateError('高亮结果字节长度不合法');
  }
  int slot = 0;
  final int rangeCount = packed[slot++];
  final int lineCount = packed[slot++];
  final int outlineCount = packed[slot++];
  final int keywordCount = packed[slot++];
  final int codeUnitCount = packed[slot++];
  if (rangeCount < 0 ||
      lineCount < 0 ||
      outlineCount < 0 ||
      keywordCount < 0 ||
      codeUnitCount < 0) {
    throw StateError('高亮结果字节长度不合法');
  }
  final int expected = _resultHeaderLength +
      rangeCount * _rangeSlotCount +
      lineCount +
      outlineCount * 2 +
      keywordCount +
      codeUnitCount;
  if (expected != packed.length) {
    throw StateError('高亮结果字节长度不合法');
  }
  final List<HighlightRange> ranges =
      List<HighlightRange>.filled(rangeCount, _blankRange);
  for (int i = 0; i < rangeCount; i++) {
    final Color? decorationColor =
        packed[slot + 7] == 0 ? null : _colorOfArgb32(packed[slot + 8]);
    ranges[i] = HighlightRange(
      packed[slot],
      packed[slot + 1],
      _colorOfArgb32(packed[slot + 2]),
      packed[slot + 3],
      background: packed[slot + 4] != 0,
      fontWeight: _fontWeightOf(packed[slot + 5]),
      decoration: _decorationOf(packed[slot + 6]),
      decorationColor: decorationColor,
    );
    slot += _rangeSlotCount;
  }
  final Int32List lineStarts = _sliceInts(packed, slot, lineCount);
  slot += lineCount;
  final Int32List outlineStarts = _sliceInts(packed, slot, outlineCount);
  slot += outlineCount;
  final Int32List outlineEnds = _sliceInts(packed, slot, outlineCount);
  slot += outlineCount;
  final Int32List keywordLengths = _sliceInts(packed, slot, keywordCount);
  slot += keywordCount;
  // 关键词条数头部已经给了，按条数一次分配再按下标写，不走 growable 的
  // 逐次扩容；下游仍按可增长列表用，不改结果对象的既有契约
  final List<String> keywords = List<String>.filled(keywordCount, '');
  if (keywordCount > 0) {
    int codeStart = slot;
    for (int i = 0; i < keywordCount; i++) {
      final int length = keywordLengths[i];
      keywords[i] = String.fromCharCodes(packed, codeStart, codeStart + length);
      codeStart += length;
    }
  }
  return HighlightComputeResult(
    ranges: ranges,
    lineStarts: lineStarts,
    outlineStarts: outlineStarts,
    outlineEnds: outlineEnds,
    outlineKeywords: keywords,
  );
}

/// 按视图切一段整数，不做拷贝；空段直接给空数组
Int32List _sliceInts(Int32List packed, int offset, int count) {
  if (count <= 0) return Int32List(0);
  // 带上原视图自己的起始字节，别假设字节块一定从 0 开始
  return Int32List.view(
    packed.buffer,
    packed.offsetInBytes + offset * 4,
    count,
  );
}

/// worker 报正文镜像版本对不上
///
/// 镜像已重置、下一次会自动全量重发，不能算成 worker 计算失败：否则几次协议
/// 抖动就会把后台解析永久关掉，又退回主线程解析全文。
class _TextMirrorMismatch implements Exception {
  const _TextMirrorMismatch();
}

/// 两段正文的公共前缀长度，按 UTF-16 码元比较，不做逐字解码
///
/// [maxScan] 是扫描上限：扫到这个数就直接返回，调用方据此判断改动点离端点太远，
/// 改为全量重发，免得为了算一个精确的差分点在主线程上把整章比一遍。
int _commonPrefixLength(String previous, String next, int maxScan) {
  final int shorter =
      previous.length < next.length ? previous.length : next.length;
  final int limit = shorter < maxScan ? shorter : maxScan;
  int index = 0;
  while (index < limit &&
      previous.codeUnitAt(index) == next.codeUnitAt(index)) {
    index++;
  }
  return index;
}

/// 公共后缀长度；从 [prefix] 之后开始算，不与前缀重叠，否则全文删光时会拼出
/// 重复片段，高亮区间整体错位
int _commonSuffixLength(
  String previous,
  String next,
  int prefix,
  int maxScan,
) {
  final int shorter =
      previous.length < next.length ? previous.length : next.length;
  int limit = shorter - prefix;
  if (limit > maxScan) limit = maxScan;
  int index = 0;
  while (index < limit &&
      previous.codeUnitAt(previous.length - 1 - index) ==
          next.codeUnitAt(next.length - 1 - index)) {
    index++;
  }
  return index;
}

/// 两份请求的规则载荷是否等价
///
/// 载荷被省略时 worker 不能只凭 [HighlightComputeRequest.signature] 信任缓存：
/// 签名覆盖各词库修订号与开关，但配色（大纲关键词色、敏感词色）并不在其中，
/// 必须逐项比到 ARGB。词表逐条比内容，比较发生在后台 isolate 内、不占输入
/// 路径，而且是零分配，比把上千条词条再深拷一遍便宜。
bool _samePayload(HighlightComputeRequest a, HighlightComputeRequest b) {
  if (a.signature != b.signature) return false;
  if (a.sensitiveColor.toARGB32() != b.sensitiveColor.toARGB32()) return false;
  final List<String> aOutline = a.outlineKeywords;
  final List<Color> aOutlineColors = a.outlineColors;
  final List<String> bOutline = b.outlineKeywords;
  final List<Color> bOutlineColors = b.outlineColors;
  if (aOutline.length != bOutline.length ||
      aOutlineColors.length != bOutlineColors.length) {
    return false;
  }
  for (int i = 0; i < aOutline.length; i++) {
    if (aOutline[i] != bOutline[i]) return false;
  }
  for (int i = 0; i < aOutlineColors.length; i++) {
    if (aOutlineColors[i].toARGB32() != bOutlineColors[i].toARGB32()) {
      return false;
    }
  }
  final List<HighlightComputeItem> aItems = a.customItems;
  final List<HighlightComputeItem> bItems = b.customItems;
  if (aItems.length != bItems.length) return false;
  for (int i = 0; i < aItems.length; i++) {
    final HighlightComputeItem left = aItems[i];
    final HighlightComputeItem right = bItems[i];
    if (left.isRegex != right.isRegex || left.keyword != right.keyword) {
      return false;
    }
    if (left.color.toARGB32() != right.color.toARGB32()) return false;
  }
  final List<String> aWords = a.sensitiveWords;
  final List<String> bWords = b.sensitiveWords;
  if (aWords.length != bWords.length) return false;
  for (int i = 0; i < aWords.length; i++) {
    if (aWords[i] != bWords[i]) return false;
  }
  return true;
}

/// 后台 worker 入口
///
/// 顶层函数，不接受任何闭包上下文；收到请求后在自身 isolate 内解析，
/// 把结果发回主 isolate。
void _highlightWorkerEntry(SendPort toMain) {
  final ReceivePort port = ReceivePort();
  toMain.send(port.sendPort);
  // 主线程已放弃的序号水位：消息排队期间正文又被改过，这条结果已经没人要，
  // 直接跳过，把时间让给最新的那次请求
  int dropBelow = 0;
  // 正文镜像：增量落地后 worker 自己就有一份最新全文，主 isolate 不必每敲一个
  // 字都把整章正文拷过来
  String mirrored = '';
  int mirroredRev = 0;
  bool mirroredValid = false;
  // 折叠串镜像：正文折成小写后的结果，跟正文镜像按同一个 rev 增量维护。
  // 敏感词匹配每帧都要一份小写全文，而改动通常只有一小段，没必要整章再折一遍
  String? folded;
  int foldedRev = -1;
  // 上一帧行首表：正文每次只改一小段，改动点之前的行首不动、之后的整体平移，
  // 只有跨过改动点的那几行要重扫，不必每帧把整章再扫一遍
  List<int> mirroredLineStarts = const <int>[];
  int mirroredLineStartsRev = -1;
  bool mirroredLineStartsValid = false;
  // 规则载荷镜像：最近一次随请求收到的完整词表类载荷。连续输入时词库不变，
  // 主线程只发一个省略标志，这里就地补齐，省掉每帧上千条词条的深拷
  HighlightComputeRequest? cachedPayload;
  port.listen((dynamic message) {
    if (message is! List || message.length < 2) return;
    if (message.length > 2 && message[2] is int) {
      final int hint = message[2] as int;
      if (hint > dropBelow) dropBelow = hint;
    }
    final int seq = message[0] as int;
    final HighlightComputeRequest incoming =
        message[1] as HighlightComputeRequest;
    // 载荷被省略时用自己缓存的那一份补齐；对不上（worker 重启过、或主线程漏记
    // 了一版）就回空标记，由主线程重置后带全量载荷重发，宁可多跑一次也不能拿
    // 错的词表算出满屏错色
    final HighlightComputeRequest request;
    if (incoming.payloadOmitted) {
      final HighlightComputeRequest? cached = cachedPayload;
      if (cached == null || !_samePayload(incoming, cached)) {
        toMain.send(<Object?>[seq, null]);
        return;
      }
      request = incoming.withPayloadFrom(cached);
    } else {
      // 缓存时清掉正文：镜像已经持有同一份正文，这里只留词表类载荷，免得旧版
      // 整章正文因为被这条缓存引用而多留一份在堆上
      cachedPayload = incoming.withoutText;
      request = incoming;
    }
    // 镜像必须无条件跟上，哪怕这次请求已经过期：漏掉一步之后每条增量都对不上
    // rev，后面全部退化成全量重发，增量等于白做
    final Object? payload = message.length > 3 ? message[3] : null;
    final String? text;
    // 只有走增量、且行首表缓存的版本正是这次补丁的基线时才带上，否则全量重扫
    HighlightLineStartsHint? lineStartsHint;
    if (payload is HighlightTextPatch) {
      final bool usable = mirroredValid &&
          payload.baseRev == mirroredRev &&
          payload.prefixLength >= 0 &&
          payload.suffixLength >= 0 &&
          payload.prefixLength + payload.suffixLength <= mirrored.length;
      if (!usable) {
        // 版本对不上说明镜像与主线程不同步，回空标记让主线程重置后全量重发，
        // 宁可贵一次也不能拿错的正文算出一堆错位的高亮区间
        toMain.send(<Object?>[seq, null]);
        return;
      }
      // 行首表缓存的版本必须与这次补丁的基线对齐，对不上就整章重扫：宁可多扫
      // 一帧，也不能拿别的版本的行首表平移出错位的偏移
      if (mirroredLineStartsValid && mirroredLineStartsRev == payload.baseRev) {
        lineStartsHint = HighlightLineStartsHint(
          previousStarts: mirroredLineStarts,
          previousLength: mirrored.length,
          prefixLength: payload.prefixLength,
          insertLength: payload.insertText.length,
          suffixLength: payload.suffixLength,
        );
      }
      // 折叠串只在确认属于同一版正文时才做增量，否则留给这一帧整章重折；
      // 敏感词高亮没开时连增量都不必维护，这一帧省掉整章小写串的一次拼接
      final String? previousFolded = request.sensitiveEnabled &&
              foldedRev == payload.baseRev
          ? folded
          : null;
      final bool foldedUsable =
          previousFolded != null && previousFolded.length == mirrored.length;
      // 头、插入段、尾一次合成为新正文：不再先切出两段临时串、再由缓冲把「头」
      // 整段复制一遍，整章正文只分配并拷贝这一次
      mirrored = _splicePatch(
        mirrored,
        payload.prefixLength,
        payload.suffixLength,
        payload.insertText,
      );
      mirroredRev = payload.newRev;
      mirroredValid = true;
      text = mirrored;
      if (foldedUsable) {
        // 布尔变量不会给可空类型做提升，这里显式取一次非空引用
        final String previousFoldedText = previousFolded!;
        final String inserted = payload.insertText.isEmpty
            ? ''
            : HighlightRangeResolver.foldText(payload.insertText);
        // 折叠串按同一处改动段合成：头尾取自上一版折叠串、中间是插入段的折叠
        // 结果，同样只分配并拷贝一次
        final String candidate = _splicePatch(
          previousFoldedText,
          payload.prefixLength,
          payload.suffixLength,
          inserted,
        );
        // 折完仍与正文等长，说明逐码元对齐，下一帧还能继续增量
        if (candidate.length == mirrored.length) {
          folded = candidate;
          foldedRev = payload.newRev;
        } else {
          folded = null;
          foldedRev = -1;
        }
      } else if (request.sensitiveEnabled) {
        // 基线对不上时原先只是把折叠串丢掉，此后每帧都拿不到基线、只能整章
        // 重折，直到下一次全量才恢复；镜像此刻已是本帧正文，就地整章折一次，
        // 从下一帧起就能重新走增量
        final String rebuilt = HighlightRangeResolver.foldText(mirrored);
        if (rebuilt.length == mirrored.length) {
          folded = rebuilt;
          foldedRev = mirroredRev;
        } else {
          folded = null;
          foldedRev = -1;
        }
      } else {
        folded = null;
        foldedRev = -1;
      }
    } else if (payload is int) {
      // 全量：正文随请求带过来，顺带把镜像重置到这个版本
      mirrored = request.text;
      mirroredRev = payload;
      mirroredValid = true;
      text = mirrored;
      // 敏感词高亮关着时这一帧根本用不到折叠串，整章折一遍纯属白做：全量正文
      // 几十万字时每帧都要扫一遍大小写、再复制一份小写全文，只有开着敏感词
      // 才值得付这笔钱
      if (request.sensitiveEnabled) {
        // 这一帧本来就要折一次，顺手存下来给后面的编辑当增量基线
        final String foldedAll = HighlightRangeResolver.foldText(mirrored);
        if (foldedAll.length == mirrored.length) {
          folded = foldedAll;
          foldedRev = payload;
        } else {
          folded = null;
          foldedRev = -1;
        }
      } else {
        folded = null;
        foldedRev = -1;
      }
    } else {
      text = null;
    }
    if (seq < dropBelow) return;
    if (text == null) {
      // 协议对不上时按失败回包，由主 isolate 降级为同步计算
      toMain.send(<Object?>[seq, null]);
      return;
    }
    try {
      final HighlightComputeResult result = computeHighlightRanges(
        request,
        textOverride: text,
        lineStartsHint: lineStartsHint,
        // 折叠串与正文镜像同属一个 rev 才能用，否则交给解析时整章折叠
        foldedText: foldedRev == mirroredRev ? folded : null,
      );
      // 行首表缓存跟着这次结果走，版本推进到与正文镜像同一个 rev
      mirroredLineStarts = result.lineStarts;
      mirroredLineStartsRev = mirroredRev;
      mirroredLineStartsValid = result.lineStarts.isNotEmpty;
      toMain.send(<Object>[seq, _packResult(result)]);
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

  /// 已发给 worker 的正文镜像：下一次只发公共前后缀之外的编辑增量
  String _mirrorText = '';

  /// 镜像版本，与 worker 侧镜像版本一一对应，对不上就全量重发
  int _mirrorRev = 0;

  /// 镜像是否可信：worker 换过、请求超时或回包对不上时置假，下一次走全量
  bool _mirrorValid = false;

  /// 镜像版本号的自增值，只增不减，避免复用旧 rev 让 worker 误判为命中
  int _nextTextRev = 0;

  /// 已发给 worker 的规则载荷分量：签名、敏感词色与四份词表
  ///
  /// 四份词表在上层按修订号缓存成不变列表，连续输入时跨帧是同一个实例，所以这
  /// 里全是 O(1) 的实例比较，输入路径上不为比对摊平词表；任一处换成新列表（哪
  /// 怕内容相同）都按变化处理，退回随请求重发全量载荷。
  String? _sentSignature;
  int _sentSensitiveArgb = 0;
  List<String>? _sentSensitiveWords;
  List<HighlightComputeItem>? _sentCustomItems;
  List<String>? _sentOutlineKeywords;
  List<Color>? _sentOutlineColors;

  /// 后台 isolate 确实不可用（spawn 失败，或连续多次计算异常）时置位，
  /// 置位期间走同步解析；冷却期过后会放一次探活，能起来就恢复后台解析
  bool _unavailable = false;

  /// 判定不可用的时间，用来算探活冷却
  DateTime? _unavailableAt;

  /// 上一次成功解析的规则分量、正文与结果
  ///
  /// 样式重算、词库修订号或配色变化时会拿同一份正文再问一次，正文没变就没必要
  /// 再跨一趟 isolate 把整章重新解析；正文按同一字符串实例判断，宁可少命中
  /// 也不拿不同实例去猜内容相同。
  ///
  /// 规则部分按分量逐项比，不再拼中间串：原先每次输入都把签名、对话色与整套
  /// 大纲配色拼成一个字符串再比对，签名本身不短，拼一次就是按码元整段复制的
  /// 临时串，还要为它算一遍字符串哈希，而这笔开销每帧都要付。配色逐项比较的
  /// 条数本来就少，改成按分量比之后全程零分配。
  String? _lastSignature;
  int _lastDialogueArgb = 0;
  Int32List _lastOutlineArgbs = Int32List(0);
  String? _lastText;
  HighlightComputeResult? _lastResult;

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

  /// 判定不可用之后隔多久允许再探一次
  ///
  /// 一次 spawn 失败或连续几次计算异常就永久退回主线程的代价更大：长章节每次
  /// 输入都要在主 isolate 上全文解析一遍，而探活失败只是多起一个 isolate 失败。
  static const Duration _retryUnavailableAfter = Duration(minutes: 2);

  /// 主线程算正文差分时前后缀各自的码元扫描上限
  ///
  /// 常写章节几万字，逐码元比对的开销可忽略；真出现几十万字的超长正文又恰好在
  /// 正中间改动时，扫完整章要几十万次比较，全部压在主线程输入路径上。触到上限
  /// 就直接按全量重发：这条路径只在超长文远离端点处编辑时才走到，退化成传输量
  /// 大一点，好过让主线程陪着扫完整章。
  static const int _maxMirrorScan = 131072;

  /// 按正文长度分桶记录的实测耗时（同桶内三次滑动平均），超时按它留余量
  ///
  /// 只留一个全局值的话，几十万字的章节会把短文本的超时一起抬到上限，
  /// worker 真卡住时小请求也要干等很久；分桶之后互不牵连。
  final Map<int, Duration> _costByBucket = <int, Duration>{};

  /// 耗时桶最多保留几个，超出只留最新的一个，避免无限增长
  static const int _maxCostBuckets = 24;

  /// 生命周期通知的订阅，主动收 worker 前要先断掉
  StreamSubscription<dynamic>? _lifecycleSub;

  /// spawn 本身失败，区别于并发启动过程中等到的「未就绪」
  bool _startFailed = false;

  final Map<int, Completer<HighlightComputeResult>> _pending =
      <int, Completer<HighlightComputeResult>>{};

  /// 规则是否与上次一致
  ///
  /// 签名覆盖各开关与词库修订号，对话色与大纲配色不在签名里，这里逐项补齐；
  /// 与复用判断里的正文实例比对合起来才等于「同一份输入」。逐项比全程零分配，
  /// 大纲配色即使一条都没配也只是比一次长度。
  bool _sameRules(HighlightComputeRequest request) {
    if (_lastSignature != request.signature) return false;
    if (_lastDialogueArgb != request.dialogueColor.toARGB32()) return false;
    final List<Color> colors = request.outlineColors;
    final Int32List remembered = _lastOutlineArgbs;
    if (remembered.length != colors.length) return false;
    for (int i = 0; i < colors.length; i++) {
      if (remembered[i] != colors[i].toARGB32()) return false;
    }
    return true;
  }

  /// 记下这次请求的规则分量，配色折算成 ARGB 存一份定长表
  void _rememberRules(HighlightComputeRequest request) {
    _lastSignature = request.signature;
    _lastDialogueArgb = request.dialogueColor.toARGB32();
    final List<Color> colors = request.outlineColors;
    final Int32List argbs = Int32List(colors.length);
    for (int i = 0; i < colors.length; i++) {
      argbs[i] = colors[i].toARGB32();
    }
    _lastOutlineArgbs = argbs;
  }

  /// 本帧的规则载荷是否与上次发给 worker 的完全一致
  ///
  /// 四份词表都由上层按修订号缓成不变列表，连续输入时跨帧是同一个实例，因此这
  /// 里全是 O(1) 的实例比较：输入热路径上不为判定摊平上千条词条。签名与敏感词
  /// 色是单值，顺手补齐配色这一类不在签名里的维度；实例与颜色任一处对不上就按
  /// 变化处理，宁可多传一版也不能让 worker 拿旧词表算色。
  bool _payloadUnchanged(HighlightComputeRequest request) {
    if (_sentSignature == null || _sentSignature != request.signature) {
      return false;
    }
    if (_sentSensitiveArgb != request.sensitiveColor.toARGB32()) return false;
    return identical(_sentSensitiveWords, request.sensitiveWords) &&
        identical(_sentCustomItems, request.customItems) &&
        identical(_sentOutlineKeywords, request.outlineKeywords) &&
        identical(_sentOutlineColors, request.outlineColors);
  }

  /// 记下这次随请求发出去的完整规则载荷
  ///
  /// 只留四份词表的引用与两个单值，不连正文一起留：缓存正文会让每次输入都多
  /// 攥住一份整章字符串不放。worker 侧在同一时刻持有的是同一份内容，两边口径
  /// 一一对应，作废时一起清空。
  void _rememberSentPayload(HighlightComputeRequest request) {
    _sentSignature = request.signature;
    _sentSensitiveArgb = request.sensitiveColor.toARGB32();
    _sentSensitiveWords = request.sensitiveWords;
    _sentCustomItems = request.customItems;
    _sentOutlineKeywords = request.outlineKeywords;
    _sentOutlineColors = request.outlineColors;
  }

  /// 载荷镜像作废：下一次请求把词表类载荷连同正文一起重发
  void _forgetSentPayload() {
    _sentSignature = null;
    _sentSensitiveArgb = 0;
    _sentSensitiveWords = null;
    _sentCustomItems = null;
    _sentOutlineKeywords = null;
    _sentOutlineColors = null;
  }

  /// 首帧之后提前把 worker 起好
  ///
  /// 首次长正文输入时才去 spawn，那一次必然赶不上，只能先用主线程同步解析
  /// 一遍；启动空闲期先把 isolate 建好就没有这段空窗。
  Future<void> warmUp() async {
    if (_sendPort != null) return;
    _recoverFromUnavailable();
    if (_unavailable) return;
    try {
      await _ensureStarted();
    } catch (_) {
      // 起不来就当后台解析不可用，后面的请求直接走主线程
      if (_startFailed) _markUnavailable();
    }
  }

  /// 提交一次解析；isolate 不可用或超时则就地同步计算，保证功能不降级
  Future<HighlightComputeResult> compute(
    HighlightComputeRequest request,
  ) async {
    // 同一份正文、同一套规则又问一次（样式重算、配色或词库修订号变化后重建）
    // 时直接复用上次结果，省掉一整轮跨 isolate 的全文重解析
    final HighlightComputeResult? cached = _lastResult;
    if (cached != null &&
        identical(_lastText, request.text) &&
        _sameRules(request)) {
      return cached;
    }
    _recoverFromUnavailable();
    if (_unavailable) return computeHighlightRanges(request);
    // 单次超时只是这一次慢，不能据此把整个会话的高亮永久退回主 isolate——
    // 长章节每次输入都在主线程解析全文，正是后台解析要避免的卡顿。
    final SendPort port;
    try {
      port = await _ensureStarted();
    } catch (_) {
      // 只有 spawn 真失败才算 worker 用不了；并发启动时等到的「未就绪」只是
      // 这一轮没赶上，下一次会重新起，不能据此把整个会话的高亮退回主线程
      if (_startFailed) _markUnavailable();
      return computeHighlightRanges(request);
    }
    final int seq = ++_seq;
    final Stopwatch stopwatch = Stopwatch()..start();
    try {
      final Completer<HighlightComputeResult> completer =
          Completer<HighlightComputeResult>();
      _pending[seq] = completer;
      // 第三位是作废水位：比本序号更早的请求主线程都已放弃，worker 不必再算，
      // 免得过期请求占着 worker 把后面的请求一起拖到超时；
      // 第四位是正文：镜像可用时只发公共前后缀之外的编辑增量
      final int textRev = ++_nextTextRev;
      final Object? textPayload;
      final HighlightComputeRequest outgoing;
      // 差分只扫到上限为止：改动点离两端都很远时，扫完整章换来的那点传输节省
      // 抵不过主线程的扫描开销，因此扫描本身有上限。
      final int prefix = _mirrorValid
          ? _commonPrefixLength(_mirrorText, request.text, _maxMirrorScan)
          : 0;
      final int suffix = _mirrorValid
          ? _commonSuffixLength(_mirrorText, request.text, prefix, _maxMirrorScan)
          : 0;
      // 扫到上限也不能白扫：已确认相同的头尾本身就是合法锚点，补丁并不要求前后
      // 缀最长。只要改动段比全文明显短，照样走增量，省下整章跨 isolate 的那次拷
      // 贝；原先一律退回全量，等于把刚付过的扫描白扔掉，长章正文每帧还要整章发
      // 一遍。改动段接近全文时仍退回全量：那种情况下拼接的开销已经抵掉省下的传输。
      final int textLength = request.text.length;
      final int insertLength = textLength - prefix - suffix;
      final bool patchWins = insertLength * 4 <= textLength * 3;
      // 规则载荷同理：词库一整章不变，连续输入时四份词表都是同一个列表实例，
      // 判成没变就只发省略标志，worker 用自己缓存的那份补齐
      final bool omitPayload = _payloadUnchanged(request);
      if (_mirrorValid && patchWins) {
        textPayload = HighlightTextPatch(
          baseRev: _mirrorRev,
          newRev: textRev,
          prefixLength: prefix,
          suffixLength: suffix,
          insertText: request.text.substring(prefix, textLength - suffix),
        );
        outgoing = request.strip(omitText: true, omitPayload: omitPayload);
      } else {
        textPayload = textRev;
        outgoing = omitPayload
            ? request.strip(omitText: false, omitPayload: true)
            : request;
      }
      // 镜像当场记账：这次请求就算随后超时降级，worker 侧也已落到同一版本，
      // 下一次必须按「已发出」的正文算增量，不能因为降级就错位；载荷缓存同理，
      // 发出去就等于 worker 手里有了这一份，降级不影响下次省略
      _mirrorText = request.text;
      _mirrorRev = textRev;
      _mirrorValid = true;
      if (!omitPayload) _rememberSentPayload(request);
      port.send(<Object>[seq, outgoing, seq - 1, textPayload]);
      final Duration budget = _timeoutFor(request.text.length);
      final HighlightComputeResult result =
          await completer.future.timeout(budget);
      _consecutiveFailures = 0;
      _consecutiveTimeouts = 0;
      stopwatch.stop();
      _rememberCost(request.text.length, stopwatch.elapsed);
      // 记下这次输入的规则分量、正文与结果，下一次同样的输入直接复用它
      _rememberRules(request);
      _lastText = request.text;
      _lastResult = result;
      return result;
    } on TimeoutException {
      // 超时时后台任务还在跑、占着 worker，连续几次说明它卡住了，杀掉重起
      _noteTimeout(request.text.length, _timeoutFor(request.text.length));
      _consecutiveTimeouts++;
      if (_consecutiveTimeouts >= _maxConsecutiveTimeouts) {
        _consecutiveTimeouts = 0;
        _restart();
      }
      return computeHighlightRanges(request);
    } catch (error) {
      // 正文版本对不上属于协议层重试，不算 worker 算出错
      if (error is! _TextMirrorMismatch) {
        _consecutiveFailures++;
        if (_consecutiveFailures >= _maxConsecutiveFailures) {
          _markUnavailable();
        }
      }
      return computeHighlightRanges(request);
    } finally {
      _pending.remove(seq);
    }
  }

  /// 后台解析判定不可用：记下时间，冷却期满后允许再探一次
  ///
  /// 时间只在首次置位时记录，重复置位不刷新，否则每次都把探活往后推，一旦降级
  /// 就再也回不到后台解析。
  void _markUnavailable() {
    _unavailable = true;
    _unavailableAt ??= DateTime.now();
  }

  /// 冷却期满就放一次探活：worker 能起来就恢复后台解析
  ///
  /// 永久退回主线程的代价是长章节每次输入都在主 isolate 上全文解析，比偶尔试
  /// 一次启动失败贵得多；探活失败会重新置位并重新计时，不会连着猛试。
  void _recoverFromUnavailable() {
    if (!_unavailable) return;
    final DateTime? at = _unavailableAt;
    if (at != null && DateTime.now().difference(at) < _retryUnavailableAfter) {
      return;
    }
    _unavailable = false;
    _unavailableAt = null;
    _consecutiveFailures = 0;
    _consecutiveTimeouts = 0;
    _restarts = 0;
    _restartAt = null;
    _startFailed = false;
  }

  /// 正文字数落在哪个耗时桶
  int _bucketOf(int chars) {
    final int buckets = chars ~/ _charsPerExtraSecond;
    return buckets > _maxCostBuckets ? _maxCostBuckets : buckets;
  }

  /// 记下本次耗时，同桶内三次滑动平均；首次直接采用
  void _rememberCost(int chars, Duration cost) {
    if (cost <= Duration.zero) return;
    final int bucket = _bucketOf(chars);
    final Duration? previous = _costByBucket[bucket];
    _costByBucket[bucket] = previous == null
        ? cost
        : Duration(
            microseconds:
                (previous.inMicroseconds * 2 + cost.inMicroseconds) ~/ 3,
          );
    if (_costByBucket.length > _maxCostBuckets) _trimCostBuckets(bucket);
  }

  /// 超时说明这段正文不止这点时间：把同桶下限抬到本次预算的一半，后面同长度
  /// 的请求才拿得到更大预算，不至于一次慢就次次超时；只抬同桶，短文本不受牵
  /// 连，worker 真卡住时也不会让小请求陪着干等。
  void _noteTimeout(int chars, Duration budget) {
    final int bucket = _bucketOf(chars);
    final Duration floor = Duration(microseconds: budget.inMicroseconds ~/ 2);
    final Duration? previous = _costByBucket[bucket];
    if (previous == null || floor > previous) _costByBucket[bucket] = floor;
    if (_costByBucket.length > _maxCostBuckets) _trimCostBuckets(bucket);
  }

  /// 桶数超限时只留刚更新的这个，宁可少记几次也别一直扩容
  void _trimCostBuckets(int keep) {
    final Duration? kept = _costByBucket[keep];
    _costByBucket.clear();
    if (kept != null) _costByBucket[keep] = kept;
  }

  /// 按正文字数给超时：基础值 + 长度加成，再与同长度实测耗时取大
  Duration _timeoutFor(int chars) {
    final Duration bySize =
        _baseTimeout + Duration(seconds: chars ~/ _charsPerExtraSecond);
    final Duration? recent = _costByBucket[_bucketOf(chars)];
    final Duration byCost = recent == null ? Duration.zero : recent * 3;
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
      _startFailed = true;
      rethrow;
    }
    _workerDown = false;
    _startFailed = false;
    _receivePort = receivePort;
    _lifecyclePort = lifecyclePort;
    _isolate = isolate;
    // 崩了要第一时间知道：只听业务端口的话，worker 挂掉以后没人回包，
    // 每个请求都要干等到超时才降级，输入一卡一大片
    isolate.addErrorListener(lifecyclePort.sendPort);
    isolate.addOnExitListener(lifecyclePort.sendPort, response: _exitSignal);
    _lifecycleSub = lifecyclePort.listen(_onWorkerDown);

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
      // 握手超时说明这个 worker 已经不可信，直接收掉，下次重新起；
      // 端口一并关掉，否则每次握手失败都会留下一个永远收不到消息的空端口
      _startFailed = true;
      _killWorker();
      _releasePorts();
      rethrow;
    }
    _sendPort = port;
    // 新 worker 的镜像是空的，之前的进度作废，下一次走全量
    _resetMirror();
  }

  /// worker 退出或抛异常：清掉端口、结算等待中的请求，并按需重启
  void _onWorkerDown(dynamic message) {
    if (_workerDown) return;
    _workerDown = true;
    // 进程没了，镜像同步进度一起作废
    _resetMirror();
    if (message is List && message.isNotEmpty) {
      debugPrint('高亮 worker 异常退出: ${message.first}');
    }
    // 在自己的监听回调里关自己，等这一轮事件处理完再关，别丢后面的通知
    _releasePorts();
    _isolate = null;
    _sendPort = null;
    _starting = null;
    _failPending(StateError('高亮 worker 已退出'));

    final DateTime now = DateTime.now();
    final DateTime? last = _restartAt;
    if (last == null || now.difference(last) > _restartWindow) _restarts = 0;
    _restartAt = now;
    _restarts++;
    // 一直崩就一直起会白白烧 CPU，超过上限就退到同步解析，冷却期满再探活
    if (_restarts > _maxRestarts) _markUnavailable();
  }

  /// 断开生命周期通知；主动收 worker 时用
  void _silenceWorker() {
    final StreamSubscription<dynamic>? sub = _lifecycleSub;
    _lifecycleSub = null;
    if (sub != null) unawaited(sub.cancel());
  }

  /// 收掉业务端口与生命周期端口
  void _releasePorts() {
    _silenceWorker();
    _receivePort?.close();
    _receivePort = null;
    final ReceivePort? lifecycle = _lifecyclePort;
    _lifecyclePort = null;
    if (lifecycle != null) scheduleMicrotask(lifecycle.close);
  }

  /// 主动收掉当前 worker（超时判定卡死，或启动超时）
  void _killWorker() {
    // 先断退出通知再 kill：kill 之后 isolate 仍会往 lifecyclePort 发退出事件，
    // 监听还挂着的话，主动重启会被记成一次崩溃并累加重启计数，几次超时重启
    // 就能把后台解析永久关掉，正好是超时判定最该避免的后果
    _silenceWorker();
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _sendPort = null;
    _starting = null;
    _workerDown = false;
    _resetMirror();
  }

  /// 镜像作废：下一次请求改为全量发送，worker 侧收到全量后也重建镜像
  ///
  /// 规则载荷与正文镜像同生共死：worker 换过、回包对不上或结果解不开时，它手里
  /// 那份载荷也不再可信，必须一起作废，否则下一次只发省略标志会算出满屏错色。
  void _resetMirror() {
    _mirrorValid = false;
    _mirrorText = '';
    _mirrorRev = 0;
    _forgetSentPayload();
  }

  /// 卡死后的重启：杀掉并结算在飞请求，下一次请求会重新 spawn
  void _restart() {
    _killWorker();
    _releasePorts();
    _failPending(StateError('高亮 worker 已重启'));
  }

  void _dispatch(dynamic message) {
    if (message is! List || message.length < 2) return;
    final int seq = message[0] as int;
    final Completer<HighlightComputeResult>? completer = _pending[seq];
    if (completer == null) return;
    _pending.remove(seq);
    // worker 回包缺项说明协议对不上，按失败处理，别让越界访问抛到端口回调里
    if (message.length != 2 || message[1] is! TransferableTypedData) {
      // 空标记有两种来源：worker 报正文 rev 对不上，或主线程省了载荷、worker 手里
      // 那份对不上。两者都是基线错位，处理相同：重置镜像（连同载荷记录）后下次全量
      // 其余缺项是协议错误，仍按普通失败累计，避免一直白发请求
      _resetMirror();
      if (!completer.isCompleted) {
        completer.completeError(
          message[1] == null
              ? const _TextMirrorMismatch()
              : StateError('高亮解析失败'),
        );
      }
      return;
    }
    if (completer.isCompleted) return;
    try {
      completer.complete(
        _unpackResult(message[1] as TransferableTypedData),
      );
    } catch (_) {
      // 字节块与当前协议对不上，说明两边已不在同一套协议上，镜像进度一并作废，
      // 下一次按全量重发，别拿不可信的基线继续算增量
      _resetMirror();
      if (!completer.isCompleted) {
        completer.completeError(StateError('高亮解析结果解包失败'));
      }
    }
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
    _releasePorts();
    _consecutiveFailures = 0;
    _consecutiveTimeouts = 0;
    _restarts = 0;
    _restartAt = null;
    _startFailed = false;
    _unavailable = false;
    _unavailableAt = null;
    // 上一次结果里握着整章范围列表与正文引用，释放时一并放掉
    _lastSignature = null;
    _lastOutlineArgbs = Int32List(0);
    _lastText = null;
    _lastResult = null;
    _costByBucket.clear();
    // 载荷镜像由 _killWorker 里的 _resetMirror 一并清空，这里补一道显式兜底
    _forgetSentPayload();
    _failPending(StateError('高亮 worker 已释放'));
  }
}
