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
  int findMatchesInto(String text, List<int> out) {
    out.clear();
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
            out.add(start);
            out.add(end);
            out.add(pattern);
          }
        }
        i++;
        if (i >= textLength) break;
        final int? next = _next[node][text.codeUnitAt(i)];
        if (next == null) break;
        node = next;
      }
    }
    return out.length ~/ 3;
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
