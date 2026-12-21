/// 多关键词单遍匹配器
///
/// 正文高亮此前对每个关键词各做一次全文 `indexOf` 扫描，词条数量一多
/// （自定义高亮词库 + 敏感词库常达上百条），每输入一个字都要把全文扫描上百遍，
/// 长章节下会明显拖慢输入响应。
///
/// 这里把关键词建成前缀树（Trie），一次遍历正文即可找出全部命中：
/// 复杂度由 O(文本长度 × 词条数) 降为 O(文本长度 × 最长词长度)，
/// 且命中规则与原逐词扫描保持一致：
/// - 同一个关键词的命中区间互不重叠（等价于 `indexOf` 后从 `index + length` 继续）；
/// - 同一位置可同时命中多个不同关键词（如「长词」与「长」），交由上层按优先级合并。
import 'dart:typed_data';

class KeywordMultiMatcher {
  KeywordMultiMatcher(Iterable<String> keywords) {
    for (final String keyword in keywords) {
      if (keyword.isEmpty) continue;
      int node = 0;
      for (int i = 0; i < keyword.length; i++) {
        final int code = keyword.codeUnitAt(i);
        int? next = _next[node][code];
        if (next == null) {
          next = _next.length;
          _next.add(<int, int>{});
          _outputs.add(<int>[]);
          _next[node][code] = next;
          if (node == 0) {
            // 节点下标从 1 开始（0 是根），块里的 0 天然表示「没有这个子节点」
            final int blockIndex = code >> _rootBlockShift;
            Uint32List? block = _rootBlocks[blockIndex];
            if (block == null) {
              block = Uint32List(_rootBlockSize);
              _rootBlocks[blockIndex] = block;
            }
            block[code & _rootBlockMask] = next;
          }
        }
        node = next;
      }
      _outputs[node].add(_keywords.length);
      _keywords.add(keyword);
    }
  }

  /// 前缀树各节点的子节点表（code unit → 节点下标）
  final List<Map<int, int>> _next = <Map<int, int>>[<int, int>{}];

  /// 根节点的子节点按码元分块的稀疏表
  ///
  /// 根节点的查询次数与正文长度同阶：每敲一个字，每个起点都要问一次「这个字能
  /// 不能作为某个关键词的首字」。走 Map 就是几十万次哈希加桶探测；换成按码元
  /// 高 8 位分块、块内低 8 位直接索引之后，未命中的情形只花两次数组下标。只有
  /// 真正用到的码元块才会分配，词库首字分散时也只多出几 KB。
  final List<Uint32List?> _rootBlocks = List<Uint32List?>.filled(256, null);

  /// 块内偏移的位数
  static const int _rootBlockShift = 8;

  /// 每块的槽数
  static const int _rootBlockSize = 1 << _rootBlockShift;

  /// 块内取下标用的掩码
  static const int _rootBlockMask = _rootBlockSize - 1;

  /// 各节点对应的关键词下标（仅词尾节点非空）
  final List<List<int>> _outputs = <List<int>>[<int>[]];

  /// 去重后的非空关键词列表，下标与 [KeywordHit.pattern] 对应
  final List<String> _keywords = <String>[];

  /// 关键词数量
  int get length => _keywords.length;

  bool get isEmpty => _keywords.isEmpty;

  /// 关键词原文的只读视图
  List<String>? _keywordsView;

  /// 关键词原文（按构造顺序）
  ///
  /// 构造完成后关键词不再变化，只读包装建一次即可；每次取都新建一层包装的话，
  /// 上层每帧取一次长度表就要多分配一个列表。
  List<String> get keywords =>
      _keywordsView ??= List<String>.unmodifiable(_keywords);

  /// 在 [text] 中查找全部关键词命中，结果按起始位置升序
  ///
  /// [text] 需与关键词大小写口径一致（调用方自行决定是否先统一小写）。
  /// 上一次匹配用的「各关键词已命中终点」表
  ///
  /// 表长只跟词库大小有关，词库不变时复用同一块内存再清零，比每次匹配都新
  /// 分配一个定长列表省事
  List<int> _lastEnd = <int>[];

  /// [findMatches] 用的复用缓冲（起点、终点、词条下标三元组）
  final List<int> _matchScratch = <int>[];

  /// 定长命中缓冲起步容量（int32 槽位数）
  ///
  /// 一次给到上千条命中的余量：常见章节的命中数远低于这个量级，起步之后基本
  /// 不会再触发扩容；真遇到密集命中再按倍数翻，不预留夸张的常驻内存。
  static const int _minFixedHitSlots = 3 * 1024;

  List<KeywordHit> findMatches(String text) {
    final int hitCount = findMatchesInto(text, _matchScratch);
    if (hitCount == 0) return const <KeywordHit>[];
    final List<int> flat = _matchScratch;
    final List<KeywordHit> hits = <KeywordHit>[];
    for (int h = 0; h < hitCount * 3; h += 3) {
      hits.add(KeywordHit(flat[h], flat[h + 1], flat[h + 2]));
    }
    return hits;
  }

  /// 把全部命中按三元组（起点、终点、词条下标）写进 [out]，返回命中条数
  ///
  /// 渲染热路径每帧都要用命中结果，若为每次命中都分配一个 [KeywordHit] 对象，
  /// 密集命中时要扔掉成百上千个短命对象；改成写进调用方提供的可复用缓冲后，
  /// 这条路径只剩三次 `add`。返回条数而不是列表长度，是为了让调用方拿到的
  /// 三元组个数与 [out] 里可能残留的旧内容区分开。
  int findMatchesInto(String text, List<int> out) => _scan(text, null, out);

  /// 把命中写进调用方提供的定长缓冲，返回实际使用的缓冲与命中条数
  ///
  /// 渲染热路径每帧都要取一次命中结果，写增长列表时每次 `add` 都要做边界检查，
  /// 命中密集还要为扩容把已写内容整段搬一遍。改成按下标写定长缓冲后，稳态下
  /// 每条命中只剩三次赋值，缓冲还能跨帧复用。
  ///
  /// 容量不够时按倍数换一块更大的重扫一遍：扩容次数与命中峰值同阶，涨到峰值
  /// 之后不再发生。重扫只写前若干项，上一次的残留不会被读到。返回缓冲是因为
  /// 扩容后是新的一块，调用方要把引用换过去。
  (Int32List buffer, int count) findMatchesIntoFixed(
    String text,
    Int32List out,
  ) {
    // 起步容量不够时先换一块整的：否则第一次扫描写第一条命中就要溢出重来，
    // 白扫一遍。换过之后只要命中数不涨，这条路径不再分配
    Int32List buffer =
        out.length < _minFixedHitSlots ? Int32List(_minFixedHitSlots) : out;
    while (true) {
      final int count = _scan(text, buffer, null);
      if (count >= 0) return (buffer, count);
      buffer = Int32List(buffer.length * 2);
    }
  }

  /// 一次扫描的公共实现，命中三元组写进定长缓冲或增长列表
  ///
  /// [fixed] 与 [growable] 二选一：写定长缓冲时容量不足立刻返回 -1，交调用方
  /// 扩容后重扫；写增长列表时直接追加。两种目标的差别只在写入那一步，扫描与
  /// 去重规则仍是同一份，不会出现两套口径。
  int _scan(String text, Int32List? fixed, List<int>? growable) {
    growable?.clear();
    final int textLength = text.length;
    if (_keywords.isEmpty || textLength == 0) return 0;
    // 记录每个关键词上一次命中的结束位置，保证同一关键词不重叠
    final int patternCount = _keywords.length;
    List<int> lastEnd = _lastEnd;
    if (lastEnd.length == patternCount) {
      lastEnd.fillRange(0, patternCount, 0);
    } else {
      lastEnd = List<int>.filled(patternCount, 0);
      _lastEnd = lastEnd;
    }
    final List<Uint32List?> rootBlocks = _rootBlocks;
    final Int32List? buffer = fixed;
    final List<int>? list = growable;
    final int capacity = buffer == null ? 0 : buffer.length;
    // 定长缓冲的写指针；写增长列表时用不到
    int write = 0;
    for (int start = 0; start < textLength; start++) {
      // 首字符先查根节点的分块表：绝大多数起点在这一步就被排除，省掉整条
      // 前缀树路径上的哈希查询
      final int firstCode = text.codeUnitAt(start);
      final Uint32List? firstBlock = rootBlocks[firstCode >> _rootBlockShift];
      if (firstBlock == null) continue;
      int node = firstBlock[firstCode & _rootBlockMask];
      if (node == 0) continue;
      int i = start;
      while (true) {
        final List<int> outs = _outputs[node];
        if (outs.isNotEmpty) {
          final int end = i + 1;
          for (final int pattern in outs) {
            if (lastEnd[pattern] > start) continue;
            lastEnd[pattern] = end;
            if (buffer == null) {
              final List<int> target = list!;
              target.add(start);
              target.add(end);
              target.add(pattern);
            } else {
              if (write + 3 > capacity) return -1;
              buffer[write++] = start;
              buffer[write++] = end;
              buffer[write++] = pattern;
            }
          }
        }
        i++;
        if (i >= textLength) break;
        final int? next = _next[node][text.codeUnitAt(i)];
        if (next == null) break;
        node = next;
      }
    }
    return buffer == null ? list!.length ~/ 3 : write ~/ 3;
  }
}

/// 一次关键词命中
class KeywordHit {
  const KeywordHit(this.start, this.end, this.pattern);

  /// 命中起点（含）
  final int start;

  /// 命中终点（不含）
  final int end;

  /// 命中的关键词在 [KeywordMultiMatcher.keywords] 中的下标
  final int pattern;

  int get length => end - start;
}
