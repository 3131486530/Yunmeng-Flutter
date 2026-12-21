import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:yunmeng/core/models/kakuyomu_models.dart';
import 'package:yunmeng/core/services/translation/translation_service.dart';

/// 取一段轻小说文本的译文
///
/// 有缓存直接给中文，没有就返回原文并把这段排进后台队列，译完后通过
/// [kakuyomuTranslationRevision] 通知页面重建。
/// [priority] 给书名、简介、标签、目录标题这类骨架文本用，它们会插到
/// 正文段落前面先翻：每分钟只有 7 次请求，先让页面整体变成中文。
///
/// [force] 给「総合」「恋愛」「連載中」这类全汉字、但没有假名的日文词用。
///
/// 入队门槛统一走 [TranslationService.needsTranslation]，这里不再自己拿假名
/// 正则判一遍：以前两层规则不同步，服务层已经放行含拉丁字母的段落，入口却把
/// 它挡回去，状态面板与技能名那类整句英文的段落永远进不了队列，界面上就一直
/// 挂着英文。返回原文时同样过一次 [TranslationService.localizeSource]，
/// 让繁体原文至少先变成简体。
String kakuTranslate(
  String text, {
  bool priority = false,
  bool force = false,
}) {
  if (text.isEmpty) return text;
  if (!force && !TranslationService.needsTranslation(text)) {
    return TranslationService.localizeSource(text);
  }
  // force 要一路传到底：翻译服务自己还有一道"没有可译的字就不译"的过滤，
  // 只在函数入口放行，纯英文的分类名照样会被它挡回来。
  return TranslationService.instance.translateSync(
    text,
    priority: priority,
    force: force,
  );
}

/// 列表卡片里的简介摘录
///
/// 列表最多显示三行，榜单一次几十部作品，完整简介动辄几百字，会把一次请求
/// 的字符预算占满，标题这类决定页面骨架的短文本反而排不上。截到三行左右
/// 的长度，既够看懂，也让一个批次装得下更多作品。
String kakuIntroExcerpt(String text, {int maxChars = 120}) {
  final String source = text.trim();
  if (source.length <= maxChars) return source;
  int end = maxChars;
  // 别把代理对（emoji 之类）切成半个字符，切出来会是乱码方块
  final int last = source.codeUnitAt(end - 1);
  if (last >= 0xD800 && last <= 0xDBFF) end -= 1;
  return '${source.substring(0, end)}…';
}

/// 列表页预翻译的队列门槛
///
/// 榜单一次几十部作品，若数据到手就整页入队，队列会先堆几百段，用户当下看到
/// 的那几条反而排在后面。这里给待译段数设上限：队列已经很长时不再为新条目
/// 预热，等它被滚进视口再由卡片自己的 [kakuTranslate] 入队。
const int kakuyomuPrimeQueueLimit = 40;

/// 单部作品的骨架文本预热：作品标题 + 分类
///
/// 由列表卡片在被构建时调用，也就是只覆盖真正滚动到视口附近的条目。以前是
/// 整页数据到手就把标题、作者、分类、简介全部入队，从顶部滚到底等于把整页
/// 几十条内容一次性塞进去，队列越滚越长、当前看到的内容反而要等很久。
///
/// 列表页只翻标题与分类：标题决定列表能不能看懂，分类只有有限几种取值，
/// 几十部作品共用同一批译文，命中缓存等于不再花额度。简介留到详情页再翻，
/// 没点进去的作品不必先付这份额度。
/// 队列已经积压超过 [kakuyomuPrimeQueueLimit] 时直接跳过，避免滚动过快把
/// 队列继续拉长；跳过的条目返回 false，调用方不要记成已预热，等队列消化后再来。
bool primeKakuyomuWork(KakuyomuWorkSummary work) {
  if (TranslationService.instance.pendingCount >= kakuyomuPrimeQueueLimit) {
    return false;
  }
  kakuTranslate(work.title, priority: true);
  if (work.genreLabel.isNotEmpty) {
    kakuTranslate(work.genreLabel, priority: true, force: true);
  }
  return true;
}

/// 滚进视口才排队的译文
///
/// 列表和详情都可能挂着几百条待译标题。以前只在首屏固定给前十几条排队，其余
/// 滚到深处一直是日文原文，越往下翻越像没做翻译；全量入队又会把队列拉到几千段，
/// 用户正看着的那几条反而排在最后。这里按「构建到谁就排谁」处理：已经有译文直接
/// 复用，队列积压超过上限就先返回原文，等队列消化后重建时再补。
String kakuTranslateWhenQueueFree(String text, {bool force = false}) {
  if (text.isEmpty) return text;
  final String? cached = TranslationService.instance.peekTranslated(text);
  if (cached != null && cached.isNotEmpty) return cached;
  if (TranslationService.instance.pendingCount >= kakuyomuPrimeQueueLimit) {
    return TranslationService.localizeSource(text);
  }
  return kakuTranslate(text, priority: true, force: force);
}

/// 只取已有译文，没有就原样返回，不排队列
///
/// 作者名这类"每部作品各一份、跨作品几乎不复用"的短文本用它：详情页译过就
/// 直接复用中文，没译过保持原文，把额度集中给标题。
String kakuCachedTranslation(String text) {
  final String source = text.trim();
  if (source.isEmpty) return text;
  return TranslationService.instance.peekTranslated(source) ??
      TranslationService.localizeSource(text);
}

/// 赛事介绍这类"整段一处、分段另一处"的文本：先查整段译文，再按段落拼
///
/// 要项页翻的是 h2 抬头与 lead-message 段落，赛事列表卡片用的是另一段宣传语，
/// 两边键对不上，返回列表时只查整段缓存必然回落到日文。这里把整段按换行拆开
/// 逐段查：能拼出至少一段译文就先显示中文，一段都没命中且 [enqueue] 为真时才入队。
String kakuCachedOrParagraphs(
  String text, {
  bool enqueue = false,
  bool priority = false,
}) {
  final String source = text.trim();
  if (source.isEmpty) return text;
  final String? whole = TranslationService.instance.peekTranslated(source);
  if (whole != null && whole.isNotEmpty) return whole;
  final List<String> parts = source.split(RegExp(r'\n+'));
  if (parts.length > 1) {
    final StringBuffer buffer = StringBuffer();
    bool hit = false;
    for (final String part in parts) {
      final String piece = part.trim();
      if (piece.isEmpty) continue;
      final String? one = TranslationService.instance.peekTranslated(piece);
      if (one != null && one.isNotEmpty) {
        hit = true;
        buffer.write(one);
      } else {
        buffer.write(TranslationService.localizeSource(piece));
      }
      buffer.write('\n');
    }
    if (hit) return buffer.toString().trim();
  }
  if (!enqueue) return TranslationService.localizeSource(text);
  return kakuTranslate(source, priority: priority);
}

/// 列表卡片的简介预览：只用已译文，不在列表页催翻译
///
/// 详情页译的是完整简介，这里也拿完整简介去查缓存，键一致才谈得上复用：
/// 点进去译过一次的作品，回到列表直接显示中文；没点进去的保持日文摘录。
/// 命中后按中文字数截断，列表本来也只显示三行。
String kakuIntroPreview(String introduction, {int maxChars = 120}) {
  final String source = introduction.trim();
  if (source.isEmpty) return source;
  final String? cached = TranslationService.instance.peekTranslated(source);
  return kakuIntroExcerpt(
    cached ?? TranslationService.localizeSource(source),
    maxChars: maxChars,
  );
}

/// 译文进度的通知源
Listenable get kakuyomuTranslationRevision =>
    TranslationService.instance.revision;

Future<void> warmUpKakuyomuTranslation() async {
  await TranslationService.instance.warmUp();
}

void flushKakuyomuTranslation() {
  unawaited(TranslationService.instance.flush());
}

/// 译文进度监听的合并器
///
/// 后台每译完一批就推进一次 revision，批量与降级重发叠加时一秒内可能来好几次。
/// 列表页整页重建要重算几百个标题的指纹，通知一次就 setState 一次会明显掉帧。
/// 这里统一合并成 400ms 一次，肉眼仍然即时，重建次数降到十分之一。
class KakuTranslationThrottle {
  KakuTranslationThrottle(this._onChanged);

  static const Duration _interval = Duration(milliseconds: 400);

  final VoidCallback _onChanged;
  Timer? _timer;

  /// 请求刷新：间隔内的多次请求只算一次
  void schedule() {
    if (_timer != null) return;
    _timer = Timer(_interval, () {
      _timer = null;
      _onChanged();
    });
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}

/// 译文版本号：页面把过滤结果缓存起来时，要跟着它一起失效
int kakuyomuTranslationVersion() =>
    TranslationService.instance.revision.value;

/// 长文翻译的单段长度上限
///
/// 企划规约动辄上千字，整段塞进一次请求：一旦超时或被判成没译出来，重试几次
/// 后这段就进了放弃列表，读者只能一直看日文。切成小段翻，单段更容易成功，
/// 译文也能一段一段显示出来，缓存也按段复用。
const int kakuLongTextChunkChars = 300;

/// 是否高位代理：按长度硬切时不能把表情符号切成两半
bool _kakuIsHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;

/// 把一行长文切成适合单次翻译的小段
///
/// 优先在句读处下刀，找不到句读再按长度硬断；段与段之间不改写、不补空格，
/// 拼回去还是主办方原来那段话。
List<String> kakuTranslationPieces(
  String line, {
  int maxChars = kakuLongTextChunkChars,
}) {
  final String source = line.trim();
  if (source.isEmpty) return const <String>[];
  if (source.length <= maxChars) return <String>[source];
  final List<String> pieces = <String>[];
  int start = 0;
  while (start < source.length) {
    int end = start + maxChars;
    if (end >= source.length) {
      pieces.add(source.substring(start));
      break;
    }
    int cut = -1;
    for (int i = end; i > start + (maxChars ~/ 3); i -= 1) {
      if ('。．！？!?'.contains(source[i - 1])) {
        cut = i;
        break;
      }
    }
    if (cut <= start) {
      cut = end;
      if (_kakuIsHighSurrogate(source.codeUnitAt(cut - 1))) {
        cut -= 1;
      }
    }
    if (cut <= start) cut = end;
    pieces.add(source.substring(start, cut));
    start = cut;
  }
  return pieces;
}

/// 长文逐段翻译：企划规约、参加方法这类正文用它
///
/// [priorityLimit] 只把开头几段提到队首，其余按普通优先级排队，避免一进企划页
/// 就把上千字全塞到书名、标签前面，让标题迟迟出不来中文。
String kakuTranslateLongText(
  String text, {
  bool priority = true,
  int priorityLimit = 3,
  int maxChars = kakuLongTextChunkChars,
}) {
  if (text.trim().isEmpty) return text;
  final StringBuffer buffer = StringBuffer();
  int primed = 0;
  final List<String> lines = text.split('\n');
  for (int i = 0; i < lines.length; i += 1) {
    if (i > 0) buffer.write('\n');
    for (final String piece
        in kakuTranslationPieces(lines[i], maxChars: maxChars)) {
      final bool hot = priority && primed < priorityLimit;
      if (hot) primed += 1;
      buffer.write(kakuTranslate(piece, priority: hot));
    }
  }
  return buffer.toString();
}

/// 折叠态的长文：只翻读者看得到的开头，其余用已有译文顶着
///
/// 折叠时屏幕上只有十几行，把剩下的几千字一起排队并不划算；展开后由
/// [kakuTranslateLongText] 补齐，缓存已经存过前几段，不会重译。
String kakuTranslatePreview(
  String text, {
  int previewChars = 240,
  int priorityLimit = 2,
  int maxChars = kakuLongTextChunkChars,
}) {
  if (text.trim().isEmpty) return text;
  final StringBuffer buffer = StringBuffer();
  int consumed = 0;
  int primed = 0;
  final List<String> lines = text.split('\n');
  for (int i = 0; i < lines.length; i += 1) {
    if (i > 0) buffer.write('\n');
    for (final String piece
        in kakuTranslationPieces(lines[i], maxChars: maxChars)) {
      if (consumed < previewChars) {
        final bool hot = primed < priorityLimit;
        if (hot) primed += 1;
        buffer.write(kakuTranslate(piece, priority: hot));
      } else {
        buffer.write(kakuCachedTranslation(piece));
      }
      consumed += piece.length;
    }
  }
  return buffer.toString();
}

/// 企划列表卡片的简介：截到两三行再翻
///
/// 列表一次几十上百条，整段简介会把字符预算吃光。这里先截断再翻这一段，
/// 队列已经积压时就先显示原文或已有译文，等队列消化后重建自然补上；
/// 用普通优先级排队，不跟书名抢队首。
String kakuTranslateIntroExcerpt(String text, {int maxChars = 120}) {
  final String source = text.trim();
  if (source.isEmpty) return source;
  final String excerpt = kakuIntroExcerpt(source, maxChars: maxChars);
  final String? cached = TranslationService.instance.peekTranslated(excerpt);
  if (cached != null && cached.isNotEmpty) return cached;
  if (TranslationService.instance.pendingCount >= kakuyomuPrimeQueueLimit) {
    return excerpt;
  }
  return kakuTranslate(excerpt);
}
