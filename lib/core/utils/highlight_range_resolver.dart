import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:yunmeng/core/utils/custom_highlight_regex.dart';
import 'package:yunmeng/core/utils/keyword_multi_matcher.dart';

/// 带颜色与优先级的高亮范围
///
/// 用于统一表示对话高亮、自定义关键词高亮与查找匹配高亮，
/// 便于按优先级合并重叠区域。[priority] 数值越大优先级越高，
/// 重叠时高优先级范围的颜色覆盖低优先级。
class HighlightRange {
  /// 范围起始偏移（含）
  final int start;

  /// 范围结束偏移（不含）
  final int end;

  /// 该范围使用的高亮颜色
  final Color color;

  /// 优先级（数值越大优先级越高）
  final int priority;

  /// 颜色的呈现方式：true 作为文字底色，false 覆盖文字颜色
  final bool background;

  /// 叠加到文字上的字重（null 表示沿用编辑器基础字重）
  final FontWeight? fontWeight;

  /// 叠加到文字上的装饰线（null 表示沿用编辑器基础样式）
  ///
  /// 敏感词标红使用删除线标识，其它高亮类型不设置该字段。
  final TextDecoration? decoration;

  /// 装饰线颜色（null 表示跟随文字颜色）
  final Color? decorationColor;

  const HighlightRange(
    this.start,
    this.end,
    this.color,
    this.priority, {
    this.background = false,
    this.fontWeight,
    this.decoration,
    this.decorationColor,
  });

  @override
  String toString() => 'HighlightRange($start, $end, priority: $priority)';
}

/// 高亮范围解析器
///
/// 提供各类高亮范围的解析与合并原语，供编辑器的文本渲染层复用：
/// 解析对话范围、解析关键词范围、解析查找匹配范围，以及按优先级合并重叠范围。
///
/// 全部为无状态纯函数，调用方可自行决定缓存策略。
class HighlightRangeResolver {
  HighlightRangeResolver._();

  /// 敏感词命中缓冲
  ///
  /// 每处命中都新建一个对象时，正文里敏感词成片出现就是单帧上万次分配；
  /// 这里复用同一份扁平缓冲，命中按「起点、终点、词条下标」三元组写入。
  /// 用定长 [Int32List] 而不是增长列表：按下标写入省掉每次 `add` 的边界检查
  /// 与扩容搬运，也不会留下「读到时才发现是空槽」的隐患；容量不够时换一块更大
  /// 的，这里把引用跟着换过去。
  /// 解析过程不重入、中途不让出，同一 isolate 内反复复用不会互相覆盖；
  /// 若将来改成并发调用，必须改为按调用隔离缓冲。
  static Int32List _sensitiveScratch = Int32List(0);

  /// 敏感词命中排序用的命中词长表
  ///
  /// 与 [_sensitiveScratch] 同生命周期跨帧复用：每帧只按命中条数填前若干项，
  /// 正文里命中多少条都不新分配数组。
  static Int32List _sensitiveLengthScratch = Int32List(0);

  /// 敏感词命中排序用的桶起点表（下标即词长）
  static Int32List _sensitiveBucketScratch = Int32List(0);

  /// 敏感词命中排序用的名次表
  static Int32List _sensitiveOrderScratch = Int32List(0);

  /// 分桶排序允许的最大词长
  ///
  /// 桶表按最长命中词撑开，正文里若真出现超长词条（整句当敏感词），分桶反而
  /// 比比较器排序更费，超过这个长度就退回比较器排序。
  static const int _sensitiveBucketLimit = 1024;

  /// 复用缓冲的起步容量（int32 槽位）
  ///
  /// 一次给足上千项余量：常见正文的命中数远低于这个量级，起步之后基本不再
  /// 触发换块；真遇到密集命中再按倍数翻，不预留夸张的常驻内存。
  static const int _minScratchSlots = 1024;

  /// 容量不够时换一块更大的缓冲，够了就直接沿用
  ///
  /// 用定长 [Int32List] 而不是增长列表：按下标写入省掉每次写入的边界检查与
  /// 扩容搬运，也不会留下读到时才暴露的空槽。容量按倍数涨到命中峰值之后不再
  /// 变化，稳态下这条路径一次分配都没有。
  ///
  /// 对外开放是因为 worker 侧的复用缓冲要的是同一套容量策略：两边各写一遍迟早
  /// 走样，起步量、翻倍规则与「够用不换块」都在这里定。
  static Int32List grownInt32Buffer(Int32List buffer, int need) {
    if (buffer.length >= need) return buffer;
    int capacity = buffer.length < _minScratchSlots
        ? _minScratchSlots
        : buffer.length;
    while (capacity < need) {
      capacity *= 2;
    }
    return Int32List(capacity);
  }

  /// mergeRanges 复用的起点排序表
  ///
  /// worker 内一次只解析一个请求，主 isolate 的同步降级路径同样是单飞调用，
  /// 因此这几张表可以跨帧复用；正文每输入一个字都要走一次范围合并，省掉每帧
  /// 六七个定长列表的分配与清零。
  ///
  /// 起点与终点两张表保留增长列表：排序键是「起点左移后拼下标」的大整数，可能
  /// 超出 32 位，只能留在 64 位的 List<int> 里；而 sort 作用在整张表上，表长必须
  /// 恰好等于本帧条数，定长块反而要另找一种排序办法。
  static final List<int> _mergeByStart = <int>[];

  /// mergeRanges 复用的终点排序表
  static final List<int> _mergeByEnd = <int>[];

  /// mergeRanges 复用的边界点表
  ///
  /// 只按下标写前 pointCount 项、条数单独记，换成定长 [Int32List] 后不必再把
  /// 表长撑到上限，也不会留下读到时才暴露的空槽。
  static Int32List _mergePoints = Int32List(0);

  /// mergeRanges 复用的活动标记表（等于本帧标记即表示在活动集合里）
  ///
  /// 换块后新块全 0，而帧标记从 0 起只增不回退，因此换块本身就等于一次清零，
  /// 不必再补一遍 0。
  static Int32List _mergeActiveStamp = Int32List(0);

  /// mergeRanges 复用的活动表位置表
  ///
  /// 每次把范围登记进活动集合时都会同时写上它在活动表里的槽位，所以换块丢掉的
  /// 旧值不会被读到。
  static Int32List _mergeActiveSlot = Int32List(0);

  /// mergeRanges 复用的活动集合
  static final List<int> _mergeActiveList = <int>[];

  /// mergeRanges 的帧标记：只加不清，省掉每帧对活动标记表的一次清零
  static int _mergeStamp = 0;

  /// 对话高亮优先级（最低）
  static const int dialoguePriority = 0;

  /// 自定义关键词高亮优先级
  static const int customKeywordPriority = 1;

  /// 大纲关键词高亮优先级（仅按住关键词修饰键时参与）
  static const int outlineKeywordPriority = 2;

  /// 查找匹配高亮优先级
  static const int findMatchPriority = 3;

  /// 当前选中查找匹配的高亮优先级（最高）
  static const int currentFindMatchPriority = 4;

  /// 敏感词高亮优先级（高于查找匹配，始终以标红呈现）
  static const int sensitiveWordPriority = 5;

  /// 中文引号对定义
  ///
  /// 覆盖中文、日文正文里实际会成对出现的全部符号：
  /// 双引号 “”、单引号 ‘’、角引号 「」、双角引号 『』、方括号 【】、
  /// 六角括号 〔〕、白方头括号 〖〗、书名号 《》、单书名号 〈〉、
  /// 圆括号 （） 与 ()、全角括号 ｛｝［］＜＞、半角日文引号 ｢｣、
  /// 竖排引号 ﹁﹂ 与 ﹃﹄、以及 〝〞。
  /// 轻小说原文与译文里用哪一对都算对话，缺一对就会出现「同屏有的亮有的不亮」。
  static const List<(String, String)> quotePairs = [
    ('\u201C', '\u201D'), // “ ”
    ('\u2018', '\u2019'), // ‘ ’
    ('\u300C', '\u300D'), // 「 」
    ('\u300E', '\u300F'), // 『 』
    ('\u3010', '\u3011'), // 【 】
    ('\u3014', '\u3015'), // 〔 〕
    ('\u3016', '\u3017'), // 〖 〗
    ('\u300A', '\u300B'), // 《 》
    ('\u3008', '\u3009'), // 〈 〉
    ('\uFF08', '\uFF09'), // （ ）
    ('(', ')'),
    ('\uFF5B', '\uFF5D'), // ｛ ｝
    ('\uFF3B', '\uFF3D'), // ［ ］
    ('\uFF1C', '\uFF1E'), // ＜ ＞
    ('\uFF62', '\uFF63'), // ｢ ｣
    ('\uFE41', '\uFE42'), // ﹁ ﹂
    ('\uFE43', '\uFE44'), // ﹃ ﹄
    ('\u301D', '\u301E'), // 〝 〞
  ];

  /// 解析文本中的对话范围
  ///
  /// 每一对符号各扫一遍，用栈记左符号位置：遇到左符号压栈，遇到右符号就和最近
  /// 的左符号成段，因此「他说『别走』」里外层角引号与内层双角引号各自成形，
  /// 嵌套、跨句都能对上。没配对的左符号只作废它自己，不会像原先那样一遇到
  /// 未闭合就直接放弃该符号后面的整段正文（轻小说里断在章末的引号很常见）。
  /// 命中直接追加到 [out]，不再先攒一份临时列表再由调用方整段拷一遍。
  ///
  /// 配对的作用域是**单个段落**，不跨段共用栈：轻小说译文里断在段末的引号、
  /// 从上一段延续下来的孤立右符号都很常见，一旦整章共用一个栈，前面某段漏一个
  /// 右符号就会把后面所有段落的配对整体错位，表现成「同一对符号，这一段亮、
  /// 那一段不亮」。逐段配对后，每段是否着色只取决于本段内容，同样的成对符号在
  /// 任何段落表现一致。跨段对话按轻小说惯例处理：段末未闭合就着色到段末，段首
  /// 出现的孤立右符号从段首着色到该符号，两者都只影响本段、不外溢。
  static void parseDialogueRangesInto(
    List<HighlightRange> out,
    String text,
    Color color, {
    int priority = dialoguePriority,
    FontWeight? fontWeight,
  }) {
    final int length = text.length;
    if (length == 0) return;
    final List<int> stack = <int>[];
    for (final (String open, String close) in quotePairs) {
      int paragraphStart = 0;
      while (paragraphStart < length) {
        int paragraphEnd = text.indexOf('\n', paragraphStart);
        if (paragraphEnd < 0) paragraphEnd = length;
        if (paragraphEnd <= paragraphStart) {
          // 空段落：没有可着色的内容，直接跳到下一段
          paragraphStart = paragraphEnd + 1;
          continue;
        }
        stack.clear();
        // 本段是否出现过左符号：出现过的段落里，多余的右符号按孤立符号丢掉，
        // 不能把整段首尾都当成对话，否则段内的普通叙述会被一起染色
        bool sawOpen = false;
        // 段首孤立右符号只认第一个，后面的连续右符号不再扩大着色范围
        bool implicitStartUsed = false;
        int cursor = paragraphStart;
        while (cursor < paragraphEnd) {
          final int openIndex = indexOfInRange(text, open, cursor, paragraphEnd);
          final bool hasOpen = openIndex != -1;
          final int closeIndex = indexOfInRange(text, close, cursor, paragraphEnd);
          final bool hasClose = closeIndex != -1;
          if (!hasOpen && !hasClose) break;
          // 先出现的那一个优先：右符号先到（如 』」）说明内层已闭合
          if (hasOpen && (!hasClose || openIndex < closeIndex)) {
            stack.add(openIndex);
            sawOpen = true;
            cursor = openIndex + open.length;
            continue;
          }
          if (stack.isNotEmpty) {
            final int start = stack.removeLast();
            out.add(HighlightRange(
              start,
              closeIndex + close.length,
              color,
              priority,
              fontWeight: fontWeight,
            ));
          } else if (!sawOpen && !implicitStartUsed) {
            // 本段没有任何左符号却先遇到右符号：当作上一段对话在本段收尾，
            // 从段首着色到该右符号，让承接段的台词也能亮起来
            implicitStartUsed = true;
            out.add(HighlightRange(
              paragraphStart,
              closeIndex + close.length,
              color,
              priority,
              fontWeight: fontWeight,
            ));
          }
          cursor = closeIndex + close.length;
        }
        if (stack.isNotEmpty) {
          // 段末仍未闭合：按对话延续到段末处理，只取最外层的左符号到段末，
          // 内层未闭合的左符号已包含在这一段里，不再重复成段
          out.add(HighlightRange(
            stack.first,
            paragraphEnd,
            color,
            priority,
            fontWeight: fontWeight,
          ));
        }
        paragraphStart = paragraphEnd + 1;
      }
    }
  }

  /// 解析文本中的对话范围
  ///
  /// 需要一份独立结果时用这个重载；解析过程与 [parseDialogueRangesInto] 完全
  /// 一致，逐项结果相同。返回结果按起始偏移升序：多个符号对各自成段，追加顺序
  /// 是「按符号对、按闭合位置」，与起点顺序并不一致，而下游按行/按块取范围都
  /// 依赖升序（二分查找与「起点越过就收尾」的早退），这里统一排一次。
  /// 在 [start] 到 [end) 之间查找 [pattern]，找不到就立即返回 -1。
  ///
  /// 段落内不存在该符号时，全文范围查找会一路扫到章节末尾，
  /// 长章上退化成平方级开销（十余万字单章接近一分钟才出高亮）。
  static int indexOfInRange(String text, String pattern, int start, int end) {
    final int textLength = text.length;
    final int limit = end > textLength ? textLength : end;
    if (limit <= start) return -1;
    final int firstUnit = pattern.codeUnitAt(0);
    if (pattern.length == 1) {
      for (int i = start; i < limit; i++) {
        if (text.codeUnitAt(i) == firstUnit) return i;
      }
      return -1;
    }
    final int lastPossible = limit - pattern.length;
    for (int i = start; i <= lastPossible; i++) {
      if (text.codeUnitAt(i) == firstUnit && text.startsWith(pattern, i)) {
        return i;
      }
    }
    return -1;
  }

  static List<HighlightRange> parseDialogueRanges(
    String text,
    Color color, {
    int priority = dialoguePriority,
    FontWeight? fontWeight,
  }) {
    final List<HighlightRange> ranges = <HighlightRange>[];
    parseDialogueRangesInto(
      ranges,
      text,
      color,
      priority: priority,
      fontWeight: fontWeight,
    );
    if (ranges.length > 1) {
      ranges.sort((HighlightRange a, HighlightRange b) => a.start.compareTo(b.start));
    }
    return ranges;
  }

  /// 解析单个关键词在文本中的所有出现范围
  static List<HighlightRange> parseKeywordRanges(
    String text,
    String keyword,
    Color color, {
    int priority = customKeywordPriority,
  }) {
    if (keyword.isEmpty) return const [];
    final List<HighlightRange> ranges = [];
    int searchStart = 0;
    while (searchStart <= text.length - keyword.length) {
      final int index = text.indexOf(keyword, searchStart);
      if (index == -1) break;
      ranges.add(HighlightRange(index, index + keyword.length, color, priority));
      searchStart = index + keyword.length;
    }
    return ranges;
  }

  /// 解析单个正则表达式在文本中的所有命中范围
  ///
  /// 字面量模式仍走 [parseKeywordRanges]，此处只处理已经编译成功的表达式；
  /// 编译失败（非法正则）由调用方跳过，不产生任何范围。命中区间由
  /// CustomHighlightRegex 计算，含捕获组时只着色第 1 组。
  static List<HighlightRange> parseRegexRanges(
    String text,
    RegExp regex,
    Color color, {
    int priority = customKeywordPriority,
  }) {
    final List<HighlightRange> ranges = [];
    for (final match in CustomHighlightRegex.findMatches(text, regex)) {
      ranges.add(HighlightRange(match.start, match.end, color, priority));
    }
    return ranges;
  }

  /// 复用已构建的前缀树解析敏感词范围
  ///
  /// 词库未变时调用方可缓存 [matcher]，避免每敲一个字都重建一次前缀树。
  /// [foldedText] 是调用方已经折好的等价串（与 [text] 逐码元对齐、长度相同）；
  /// 后台 worker 自己维护折叠串镜像，编辑时只折改动段，不必每帧整章折叠。
  /// 命中直接追加到 [out]，不再先攒一份临时列表再由调用方整段拷一遍。
  static void resolveSensitiveWordRangesInto(
    List<HighlightRange> out,
    String text,
    KeywordMultiMatcher matcher,
    Color color, {
    List<int>? matchedLengths,
    String? foldedText,
    FontWeight? fontWeight = FontWeight.w600,
  }) {
    if (text.isEmpty || matcher.isEmpty) return;
    // 折叠串与正文逐码元对齐时直接沿用；对不上就退回归一化折叠
    final String lowerText =
        foldedText != null && foldedText.length == text.length
            ? foldedText
            : foldText(text);
    // 命中直接写进复用缓冲，不再为每一处命中新建 KeywordHit 再攒成列表：
    // 扁平三元组与对象列表逐项等价，条数由 out.length ~/ 3 得出
    final (Int32List hits, int hitCount) =
        matcher.findMatchesIntoFixed(lowerText, _sensitiveScratch);
    _sensitiveScratch = hits;
    if (hitCount == 0) return;
    final Int32List flat = hits;

    // 按词长降序、起点升序排列：合并重叠时同优先级下先出现者生效，
    // 由此保持「长词优先着色」的既有表现
    // 词库不变时词条长度表也不变，由调用方随规则缓存传进来，省掉每帧摊平
    final List<int> lengths = matchedLengths ?? sensitiveWordLengths(matcher);
    // 命中按正文扫描顺序产出，本身就满足「起点升序、同起点按词条顺序」，再按
    // 词长做一次稳定分桶，就等价于「词长降序、起点升序、原始顺序升序」的全序。
    // 分桶只走三遍线性扫描，省掉每帧一个下标数组分配与 O(k log k) 次比较器
    // 回调；命中词长表、桶起点表与名次表都跨帧复用
    final Int32List hitLengths =
        grownInt32Buffer(_sensitiveLengthScratch, hitCount);
    _sensitiveLengthScratch = hitLengths;
    int maxHitLength = 0;
    for (int i = 0; i < hitCount; i++) {
      final int wordLength = lengths[flat[i * 3 + 2]];
      hitLengths[i] = wordLength;
      if (wordLength > maxHitLength) maxHitLength = wordLength;
    }
    Int32List order = grownInt32Buffer(_sensitiveOrderScratch, hitCount);
    _sensitiveOrderScratch = order;
    if (maxHitLength <= _sensitiveBucketLimit) {
      final Int32List bucketStart = grownInt32Buffer(
        _sensitiveBucketScratch,
        maxHitLength + 1,
      );
      _sensitiveBucketScratch = bucketStart;
      for (int wordLength = 0; wordLength <= maxHitLength; wordLength++) {
        bucketStart[wordLength] = 0;
      }
      for (int i = 0; i < hitCount; i++) {
        bucketStart[hitLengths[i]] += 1;
      }
      // 桶起点按词长从大到小累加，长词所在桶排在名次表最前面
      int cursor = 0;
      for (int wordLength = maxHitLength; wordLength >= 0; wordLength--) {
        final int count = bucketStart[wordLength];
        bucketStart[wordLength] = cursor;
        cursor += count;
      }
      // 桶起点逐个后移：同一个桶里先写入的命中仍排在前面，分桶是稳定的，
      // 因此同词长命中的相对次序与逐对比较时完全相同
      for (int i = 0; i < hitCount; i++) {
        final int wordLength = hitLengths[i];
        final int slot = bucketStart[wordLength];
        order[slot] = i;
        bucketStart[wordLength] = slot + 1;
      }
    } else {
      // 命中里有超长词条时桶表会按最长词条撑开，改用比较器排序兜底
      final List<int> fallback =
          List<int>.generate(hitCount, (int i) => i, growable: false);
      fallback.sort((int a, int b) {
        final int offsetA = a * 3;
        final int offsetB = b * 3;
        final int byLength =
            lengths[flat[offsetB + 2]].compareTo(lengths[flat[offsetA + 2]]);
        if (byLength != 0) return byLength;
        final int byStart = flat[offsetA].compareTo(flat[offsetB]);
        if (byStart != 0) return byStart;
        return a.compareTo(b);
      });
      // 排序结果拷回复用名次表，下面按名次回填的分支不必区分两套缓冲
      for (int i = 0; i < hitCount; i++) {
        order[i] = fallback[i];
      }
    }

    for (int i = 0; i < hitCount; i++) {
      final int offset = order[i] * 3;
      out.add(HighlightRange(
        flat[offset],
        flat[offset + 1],
        color,
        sensitiveWordPriority,
        fontWeight: fontWeight,
        decoration: TextDecoration.lineThrough,
        decorationColor: color,
      ));
    }
  }

  /// 复用已构建的前缀树解析敏感词范围
  ///
  /// 需要一份独立结果时用这个重载；解析过程与
  /// [resolveSensitiveWordRangesInto] 完全一致，逐项结果相同。
  static List<HighlightRange> resolveSensitiveWordRanges(
    String text,
    KeywordMultiMatcher matcher,
    Color color, {
    List<int>? matchedLengths,
    String? foldedText,
  }) {
    final List<HighlightRange> ranges = <HighlightRange>[];
    resolveSensitiveWordRangesInto(
      ranges,
      text,
      matcher,
      color,
      matchedLengths: matchedLengths,
      foldedText: foldedText,
    );
    if (ranges.isEmpty) return const <HighlightRange>[];
    return ranges;
  }

  /// 摊平敏感词词条长度
  ///
  /// 比较器会被调用 O(k log k) 次，每次进 getter 取一次字符串长度不划算；
  /// 先把各词条长度摊平到一个数组，比较时只做两次数组下标加一次比较。
  /// 词库不变时这份表也不变，调用方可以随规则缓存留着跨帧复用。
  static List<int> sensitiveWordLengths(KeywordMultiMatcher matcher) {
    final List<String> matched = matcher.keywords;
    return List<int>.generate(
      matched.length,
      (int index) => matched[index].length,
      growable: false,
    );
  }

  /// 把正文折叠成匹配用的小写串
  ///
  /// 没有带大小写映射的码元时直接返回原串：整章 `toLowerCase` 要遍历并新分配
  /// 一份字符串，而中文小说正文的折叠结果与原串完全一致，这次分配纯属浪费。
  /// 返回值可能与入参只有大小写之差，也可能长度不同（极少数码元折叠后变成
  /// 多个码元），调用方要按长度判断能否与正文逐码元对齐。
  static String foldText(String text) =>
      _needsCaseFold(text) ? text.toLowerCase() : text;

  /// 正文是否含有带大小写映射的码元
  ///
  /// 敏感词匹配前要把正文折叠成小写，而 `toLowerCase` 对十多万字的整章正文
  /// 每次都要整串遍历并新分配一份字符串；中文小说正文几乎不含带大小写的
  /// 字母，折叠结果与原串完全一致，此时直接复用原串即可。
  /// 只放行确定没有大小写映射的区段，其余码元（含代理对）一律保守折叠，
  /// 正确性仍交给 `toLowerCase`。
  static bool _needsCaseFold(String text) {
    for (int i = 0; i < text.length; i++) {
      final int unit = text.codeUnitAt(i);
      if (unit < 0x80) {
        if (unit >= 0x41 && unit <= 0x5A) return true;
        continue;
      }
      if (!_isCaselessUnit(unit)) return true;
    }
    return false;
  }

  /// 该码元是否确定没有大小写映射（汉字、假名、谚文与全角非字母标点）
  static bool _isCaselessUnit(int unit) {
    return (unit >= 0x3000 && unit <= 0x303F) ||
        (unit >= 0x3040 && unit <= 0x30FF) ||
        (unit >= 0x3130 && unit <= 0x318F) ||
        (unit >= 0x3400 && unit <= 0x4DBF) ||
        (unit >= 0x4E00 && unit <= 0x9FFF) ||
        (unit >= 0xAC00 && unit <= 0xD7AF) ||
        (unit >= 0xF900 && unit <= 0xFAFF) ||
        (unit >= 0xFF01 && unit <= 0xFF20) ||
        (unit >= 0xFF3B && unit <= 0xFF40) ||
        (unit >= 0xFF5B && unit <= 0xFF65);
  }

  /// 把复用缓冲调整到恰好 [count] 个槽位
  ///
  /// 非空 `List<int>` 放大 length 时新槽由 null 填充，运行期直接抛
  /// 「type 'Null' is not a subtype of type 'int'」；因此扩容补 0、缩容才改 length。
  static void _sizeMergeBuffer(List<int> buffer, int count) {
    final int length = buffer.length;
    if (length < count) {
      buffer.addAll(List<int>.filled(count - length, 0));
    } else if (length > count) {
      buffer.length = count;
    }
  }

  /// 合并带颜色的范围，处理重叠区域（高优先级覆盖低优先级）
  ///
  /// 使用扫描线算法：按所有边界点把文本切成不重叠的小段，每段取覆盖它的
  /// 最高优先级范围。活动集合随边界点逐步进出，避免原先「每个小段都遍历
  /// 全部范围」的 O(区间数²) 开销——正文高亮命中密集时这是输入卡顿的来源。
  static List<HighlightRange> mergeRanges(List<HighlightRange> input) {
    if (input.isEmpty) return const [];
    // 只有一条时排序、边界归并、裁决都省掉：结果就是它自己，正文里常常只有
    // 零星几处高亮，这条快路径比每次走完整流程省下四趟列表分配与两趟排序
    if (input.length == 1) return <HighlightRange>[input.first];

    final int count = input.length;
    // 排序键打包成单个整数：起点左移、下标填进低位，数值序等价于「先比起点、
    // 相同再比下标」，比较器里只剩一次整数比较，不必每次比较都进闭包取字段。
    // 左移位数取下标所需位宽，配套掩码解包，比原先的乘 base 加取模各便宜一截
    final int shift = count.bitLength;
    final int mask = (1 << shift) - 1;
    final List<int> byStart = _mergeByStart;
    final List<int> byEnd = _mergeByEnd;
    // 非空 List<int> 直接放大 length 会用 null 填新槽，运行期抛
    // 「type 'Null' is not a subtype of type 'int'」，整帧合成就废了；扩容只能
    // 走 addAll 补 0，缩容才允许直接改 length
    _sizeMergeBuffer(byStart, count);
    _sizeMergeBuffer(byEnd, count);
    for (int i = 0; i < count; i++) {
      final HighlightRange range = input[i];
      byStart[i] = (range.start << shift) | i;
      byEnd[i] = (range.end << shift) | i;
    }
    byStart.sort();

    // 两两不重叠时扫描线退化成「按起点排序后逐条输出」：正文里大多数帧只有
    // 零星几处高亮、彼此不交叠，这条快路径省掉终点排序、边界归并、活动集合
    // 维护与逐段裁决；零长范围在扫描线里从不参与裁决，判定时一并跳过
    int reach = -1;
    bool disjoint = true;
    for (int i = 0; i < count; i++) {
      final HighlightRange range = input[byStart[i] & mask];
      // 零长范围在扫描线里要等下一段才失效，会盖住紧邻的后一段，快路径照搬
      // 不了这种时序，遇到就整帧退回扫描线
      if (range.start >= range.end || reach > range.start) {
        disjoint = false;
        break;
      }
      reach = range.end;
    }
    if (disjoint) return _mergeDisjoint(input, byStart, mask, count);

    byEnd.sort();

    // 边界点由两串本就排好序的起点、终点归并去重得到：原先要把 2n 个偏移量
    // 摊平再整体排序，等于多排了一倍的元素。边界点直接写进复用表，不再为了
    // 裁掉尾巴整段拷一份新列表
    final Int32List pointBuffer = grownInt32Buffer(_mergePoints, count * 2);
    _mergePoints = pointBuffer;
    int pointCount = 0;
    int leftCursor = 0;
    int rightCursor = 0;
    int lastPoint = 0;
    while (leftCursor < count || rightCursor < count) {
      int value;
      if (rightCursor >= count) {
        value = byStart[leftCursor] >> shift;
        leftCursor++;
      } else if (leftCursor >= count) {
        value = byEnd[rightCursor] >> shift;
        rightCursor++;
      } else {
        final int fromStart = byStart[leftCursor] >> shift;
        final int fromEnd = byEnd[rightCursor] >> shift;
        if (fromStart < fromEnd) {
          value = fromStart;
          leftCursor++;
        } else if (fromEnd < fromStart) {
          value = fromEnd;
          rightCursor++;
        } else {
          value = fromStart;
          leftCursor++;
          rightCursor++;
        }
      }
      if (pointCount == 0 || lastPoint != value) {
        pointBuffer[pointCount++] = value;
        lastPoint = value;
      }
    }

    // 活动集合用帧标记代替布尔表：标记每次调用只加一、不清零，原先每帧要给整张
    // 活动表填一遍 false，范围越多越费。标记现在存在 32 位定长表里，涨到上限
    // 先把表整块丢掉再从头计数，免得截断后与旧标记撞成同一个值
    if (_mergeStamp >= 0x7FFFFFFF) {
      _mergeStamp = 0;
      _mergeActiveStamp = Int32List(0);
    }
    final int stamp = ++_mergeStamp;
    final Int32List activeStamp = grownInt32Buffer(_mergeActiveStamp, count);
    _mergeActiveStamp = activeStamp;
    final Int32List activeSlot = grownInt32Buffer(_mergeActiveSlot, count);
    _mergeActiveSlot = activeSlot;
    final List<int> activeList = _mergeActiveList..clear();
    int startCursor = 0;
    int endCursor = 0;

    final List<HighlightRange> result = <HighlightRange>[];
    HighlightRange? last;
    for (int i = 0; i < pointCount - 1; i++) {
      final int segStart = pointBuffer[i];
      final int segEnd = pointBuffer[i + 1];
      if (segStart >= segEnd) continue;

      // 覆盖本段需要 range.start <= segStart 且 range.end >= segEnd
      while (endCursor < count && (byEnd[endCursor] >> shift) < segEnd) {
        final int index = byEnd[endCursor++] & mask;
        if (activeStamp[index] == stamp) {
          activeStamp[index] = 0;
          // 位置表加末尾交换移除：原先 List.remove 要线性找再整体前移，重叠密集
          // 时每次失效都要扫一遍活动表；裁决只认「优先级最高、同级下标最小」这
          // 一全序最优解，与活动表内顺序无关，交换元素不改变结果
          final int slot = activeSlot[index];
          final int moved = activeList.removeLast();
          if (moved != index) {
            activeList[slot] = moved;
            activeSlot[moved] = slot;
          }
        }
      }
      while (startCursor < count &&
          (byStart[startCursor] >> shift) <= segStart) {
        final int index = byStart[startCursor++] & mask;
        if (activeStamp[index] != stamp) {
          activeStamp[index] = stamp;
          activeSlot[index] = activeList.length;
          activeList.add(index);
        }
      }
      if (activeList.isEmpty) continue;

      // 同优先级时保留原始顺序在前的范围，与逐条遍历的实现保持一致
      // 顺带把当前最优的优先级留在局部变量里，内层循环少读一次列表
      int best = activeList.first;
      int bestPriority = input[best].priority;
      for (int j = 1; j < activeList.length; j++) {
        final int candidate = activeList[j];
        final int candidatePriority = input[candidate].priority;
        if (candidatePriority > bestPriority ||
            (candidatePriority == bestPriority && candidate < best)) {
          best = candidate;
          bestPriority = candidatePriority;
        }
      }

      final HighlightRange bestRange = input[best];
      if (last != null &&
          last.color == bestRange.color &&
          last.background == bestRange.background &&
          last.fontWeight == bestRange.fontWeight &&
          last.decoration == bestRange.decoration &&
          last.decorationColor == bestRange.decorationColor &&
          last.end == segStart) {
        last = HighlightRange(last.start, segEnd, bestRange.color,
            bestRange.priority,
            background: bestRange.background,
            fontWeight: bestRange.fontWeight,
            decoration: bestRange.decoration,
            decorationColor: bestRange.decorationColor);
        result[result.length - 1] = last;
      } else {
        last = HighlightRange(segStart, segEnd, bestRange.color,
            bestRange.priority,
            background: bestRange.background,
            fontWeight: bestRange.fontWeight,
            decoration: bestRange.decoration,
            decorationColor: bestRange.decorationColor);
        result.add(last);
      }
    }
    return result;
  }

  /// 把两两不重叠的范围按起点顺序输出，相接且样式相同的相邻段合并
  ///
  /// 无重叠时每个小段只会被一个范围覆盖，扫描线的边界归并与逐段裁决都退化成
  /// 恒等，直接按起点顺序产出即可，结果与扫描线逐项一致。
  static List<HighlightRange> _mergeDisjoint(
    List<HighlightRange> input,
    List<int> byStart,
    int mask,
    int count,
  ) {
    final List<HighlightRange> result = <HighlightRange>[];
    HighlightRange? last;
    for (int i = 0; i < count; i++) {
      final HighlightRange range = input[byStart[i] & mask];
      if (range.start >= range.end) continue;
      if (last != null &&
          last.color == range.color &&
          last.background == range.background &&
          last.fontWeight == range.fontWeight &&
          last.decoration == range.decoration &&
          last.decorationColor == range.decorationColor &&
          last.end == range.start) {
        last = HighlightRange(last.start, range.end, range.color,
            range.priority,
            background: range.background,
            fontWeight: range.fontWeight,
            decoration: range.decoration,
            decorationColor: range.decorationColor);
        result[result.length - 1] = last;
        continue;
      }
      last = HighlightRange(range.start, range.end, range.color, range.priority,
          background: range.background,
          fontWeight: range.fontWeight,
          decoration: range.decoration,
          decorationColor: range.decorationColor);
      result.add(last);
    }
    return result;
  }

  /// 计算每一行在全文中的起始偏移量
  ///
  /// 行分隔符使用 `\n`，与编辑器的行模型保持一致；结果长度等于文本行数。
  static List<int> lineStarts(String text) {
    final List<int> starts = <int>[0];
    // 逐码元判等要在 Dart 层跑完整章，长章节每帧都是几十万次比较；改成直接找
    // 换行位置，工作量只与行数有关，结果与逐码元判定完全一致
    int from = 0;
    while (true) {
      final int index = text.indexOf('\n', from);
      if (index < 0) break;
      starts.add(index + 1);
      from = index + 1;
    }
    return starts;
  }

  /// 在排序后的范围列表中查找第一个可能与 `[rangeStart, rangeEnd)` 相交的范围下标
  ///
  /// 用于按行取范围时避免逐条扫描全文范围。二分按终点做，只在终点序列单调时
  /// 严格成立；调用方传入的是「按起点排序、彼此不重叠」的合并结果时两者等价，
  /// 但增量平移或合并不完全时终点未必单调，这里二分后再向前回退，宁可多扫
  /// 几条也不能漏掉跨行的那一段（漏掉的表现就是个别段落不高亮）。
  static int firstOverlappingIndex(List<HighlightRange> sortedRanges, int rangeStart) {
    int low = 0;
    int high = sortedRanges.length;
    while (low < high) {
      final int mid = (low + high) >> 1;
      if (sortedRanges[mid].end <= rangeStart) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    while (low > 0 && sortedRanges[low - 1].end > rangeStart) {
      low--;
    }
    return low;
  }
}