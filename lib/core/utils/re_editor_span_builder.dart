import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/services/workspace/custom_highlight_service.dart';
import 'package:yunmeng/core/services/workspace/outline_keyword_service.dart';
import 'package:yunmeng/core/providers/riverpod/sensitive_word_controller.dart';
import 'package:yunmeng/core/models/custom_highlight.dart';
import 'package:yunmeng/core/models/outline_keyword.dart';
import 'package:yunmeng/core/utils/color_utils.dart';
import 'package:yunmeng/core/utils/highlight_range_worker.dart';
import 'package:yunmeng/core/utils/highlight_range_resolver.dart';
import 'package:yunmeng/core/utils/sentence_lead_style.dart';
import 'package:re_editor/re_editor.dart';

/// re_editor 行样式构建器
///
/// 作为编辑器的 [CodeLineSpanBuilder] 注入，在每一行渲染前生成 TextSpan：
/// - 注入排版设置：CodeEditorStyle 提供字体、字号、行高、字间距与文字颜色，
///   加粗、斜体、下划线需要在此叠加到基础样式上
/// - 注入高亮：对话高亮、自定义关键词高亮、大纲关键词高亮、敏感词标红、
///   查找匹配高亮统一解析为带优先级的范围后着色
///
/// 范围解析在全文层面完成并缓存（含每行起始偏移），逐行渲染时按行切片，
/// 避免对全文重复解析。文本、高亮配置或查找匹配变化后需调用 [update] 刷新缓存。
class ReEditorSpanBuilder {
  ReEditorSpanBuilder({
    this.customHighlightService,
    this.outlineKeywordService,
    this.sensitiveWord,
    this.isOutline = false,
  });

  /// 是否为大纲编辑器（设定标签页）
  ///
  /// 大纲正文与小说正文使用各自独立的「句子首字加粗放大」开关。
  final bool isOutline;

  /// 当前生效的句子首字加粗放大开关（按编辑器类型取对应设置）
  bool get _sentenceLeadEnabled => isOutline
      ? SettingsService.instance.outlineSentenceLeadEnabled
      : SettingsService.instance.sentenceLeadEmphasisEnabled;

  /// 自定义关键词高亮服务（为 null 时不参与着色）
  final CustomHighlightService? customHighlightService;

  /// 大纲关键词服务（为 null 时不参与着色）
  final OutlineKeywordService? outlineKeywordService;

  /// 敏感词词库与标红配置快照
  ///
  /// 词库变化由外层监听 provider 后回写到该字段，再触发 update 重算缓存。
  SensitiveWordState? sensitiveWord;

  /// 关键词修饰键是否按住（外接键盘的 Ctrl，触摸输入时为 false）
  ///
  /// 仅按下时解析大纲关键词范围并叠加高亮与悬停注解。
  bool ctrlPressed = false;

  /// 专注模式下保持正常显示的逻辑行索引
  ///
  /// 空集合表示专注模式未开启或尚未计算，此时所有行都按原样式渲染；
  /// 行索引与 re_editor 的 [CodeLine] 索引一致（自动换行不产生新索引）。
  Set<int> focusHighlightLines = const <int>{};

  /// 专注模式淡化后保留的不透明度（越小越淡）
  ///
  /// 公开供章节标题等非正文文本复用，保证同一专注模式下整屏淡化程度一致。
  static const double focusDimOpacity = 0.22;

  /// 大纲关键词悬停进入回调（参数为关键词文本与命中的全局矩形）
  void Function(String keyword, List<Rect> rects)? onKeywordHover;

  /// 大纲关键词悬停离开回调
  void Function(String keyword)? onKeywordHoverExit;

  /// 缓存：上一次参与解析的文本
  String _text = '';

  /// 缓存：上一次参与解析的配置指纹
  String _configSignature = '';

  /// 缓存：自定义高亮词条载荷对应的服务实例与修订号
  ///
  /// 服务实例可能被整体替换（页面重建），新实例的修订号同样从 0 起算，
  /// 单看修订号会把上一个实例的载荷当成新词库，因此再记一份实例引用。
  CustomHighlightService? _customItemsOwner;
  int _customItemsRevision = -1;

  /// 缓存：自定义高亮词条载荷
  ///
  /// 每次输入都要把词条连同颜色一起搬进解析请求；词库不变时没必要逐键重新
  /// 解析一遍颜色字符串，按服务修订号缓存一份只读载荷复用。
  List<HighlightComputeItem> _customItems = const <HighlightComputeItem>[];

  /// 缓存：大纲关键词载荷对应的服务实例与修订号
  OutlineKeywordService? _outlinePayloadOwner;
  int _outlinePayloadRevision = -1;

  /// 缓存：大纲关键词与配色载荷（仅在按住控制键时构建）
  List<String> _outlineKeywords = const <String>[];
  List<Color> _outlineColors = const <Color>[];

  /// 缓存：敏感词表转小写后的结果（词库修订号不变时复用）
  ///
  /// 词库动辄上千条，逐键把整份词表重新小写一遍纯属浪费；修订号未变时直接
  /// 复用同一份只读列表，跨 isolate 的词表指纹也保持一致。
  List<String> _sensitiveWordsCache = const <String>[];
  int _sensitiveWordsRevision = -1;

  /// 缓存：敏感词自定义色（按十六进制串缓存解析结果）
  ///
  /// 用户多半整章都不改标红色，逐键把同一个十六进制串重新解析一遍没有意义；
  /// 只在串变化时重解析，顺带让请求里的颜色保持同一个实例。
  String _sensitiveColorHex = '';
  Color _sensitiveColorCache = const Color(0xFFCF1818);

  /// 行首空白（含首行缩进的全角空格）匹配式
  ///
  /// 常规空白改由 [_commonLeadingSpace] 逐码元判定，这里只在遇到判定集合
  /// 之外的边界码元时兜底，保证与改动前的正则判定逐字节一致。
  static final RegExp _leadingWhitespace = RegExp(r'^[\u3000\s]+');

  /// 缓存：上一份合成好的基础排版样式
  ///
  /// 逐行渲染都会拿同一个源样式叠加同一批排版设置，每行都 copyWith 一遍等于
  /// 每帧凭空造出与行数相同数量的 TextStyle；源样式实例与六项排版设置都没变
  /// 时直接复用上一次的结果（含专注淡出、去下划线两份）。
  TextStyle? _baseStyleSource;
  TextStyle? _baseStyleCached;
  TextStyle? _baseStylePlainCached;
  String _baseStyleFontFamily = '';
  double _baseStyleFontSize = 0;
  double _baseStyleLineHeight = 0;
  bool _baseStyleBold = false;
  bool _baseStyleItalic = false;
  bool _baseStyleUnderline = false;
  bool _baseStyleDimmed = false;

  /// 缓存：上一份合成好的范围高亮样式
  ///
  /// 相邻范围多半共用同一份配色与装饰（敏感词整章同色），逐段 copyWith 是
  /// 纯重复劳动；基础样式实例与范围属性都没变时复用上一次的样式实例。
  TextStyle? _rangeStyleBase;
  TextStyle? _rangeStyleCached;
  Color? _rangeStyleColor;
  FontWeight? _rangeStyleWeight;
  TextDecoration? _rangeStyleDecoration;
  Color? _rangeStyleDecorationColor;
  bool _rangeStyleBackground = false;
  bool _rangeStyleValid = false;

  /// 缓存：上一份句首加粗放大样式
  TextStyle? _leadStyleSource;
  TextStyle? _leadStyleCached;

  /// 缓存：专注模式淡出色复用表
  ///
  /// 专注模式下每行每一段都要把颜色按固定系数压暗，配色只有少数几种，逐段
  /// 新建 Color 纯属重复；表满整表作废，避免长期运行无界增长。
  static const int _dimColorCacheLimit = 64;
  final Map<Color, Color> _dimColorCache = <Color, Color>{};

  /// 缓存：按优先级合并后的全文高亮范围（按起始偏移升序）
  List<HighlightRange> _ranges = const [];

  /// 缓存：大纲关键词命中区间（未与其他关键词重叠，供悬停注解识别关键词）
  List<({int start, int end, String keyword})> _outlineSegments = const [];

  /// 缓存：每一行在全文中的起始偏移量
  List<int> _lineStarts = const [];

  /// [_lineStarts] 是按哪一版正文算出来的；与该版正文不是同一对象时
  /// 说明行首表已过期，下次编辑只能整章重扫，不能按增量平移
  String? _lineStartsText;

  /// 缓存：每一行在全文中的起始偏移量（句首开关开启时单独维护）
  ///
  /// 高亮范围为空时 [_lineStarts] 会被清空，句首渲染仍需按行取全文偏移，
  /// 因此这里独立缓存一份，避免两套逻辑互相牵制。
  List<int> _sentenceLineStarts = const [];

  /// 缓存：全文所有句子首字的起始偏移（按偏移升序，句首开关关闭时为空表）
  ///
  /// 保存有序表而不是集合：按行取句首时二分定位本行区间即可，编辑时也能
  /// 按改动段平移与局部重扫，不必每键重建一次整章集合。
  List<int> _sentenceLeadStarts = const <int>[];

  /// [_sentenceLeadStarts] 是按哪一版正文算出来的；与该版正文不是同一对象时
  /// 说明句首表已过期，下次编辑只能整章重扫
  /// [_sentenceLeadText] 是按哪一版正文算出来的；与该版正文不是同一对象时
  /// 说明句首表已过期，下次编辑只能整章重扫
  String? _sentenceLeadText;

  /// 触发段落级增量重算的最小正文字数：短稿整章解析本就快，不必走窗口重算
  static const int _incrementalTextThreshold = 20000;

  /// 增量重算窗口的码元上限：改动落在超长段落里时窗口会跟着变长，
  /// 超过这个长度说明段落级重算已不划算，退回整章后台解析
  static const int _incrementalWindowLimit = 8192;

  /// 上一次编辑的差分（公共前缀、插入长度、公共后缀），由 [_shiftRangesForEdit] 写入
  int _editPrefix = 0;
  int _editInsert = 0;
  int _editSuffix = 0;

  /// 与 worker 侧 [_layoutSafeTextLimit] 同一口径：超过这个长度的正文只改颜色、
  /// 不改字重，否则字宽与换行变化会让整章行高表失效
  static const int _layoutSafeTextLimit = 60000;

  /// 主线程同步补算的正文长度上限：十万字级正文整章同步重算会长时间占住主线程，
  /// 超过这个长度只走后台重试，绝不在主线程补算
  static const int _syncFallbackTextLimit = 20000;

  /// 长正文后台解析失败后的重试次数上限，避免 isolate 长期不可用时无限重试
  static const int _asyncParseRetryLimit = 3;
  int _asyncParseRetry = 0;

  /// 高亮范围异步刷新回调
  ///
  /// 后台解析完成后范围才落地，逐行 TextSpan 需要重建，由编辑器在此挂重绘。
  VoidCallback? onRangesUpdated;

  /// 转后台 isolate 的正文长度阈值
  ///
  /// 短文同步算完当帧即可着色，不必多等一趟跨 isolate 通信；
  /// 正文越长单次解析越贵，超过阈值才移出主线程。
  static const int _asyncParseThreshold = 2000;

  /// 后台解析的节流间隔
  ///
  /// 连续输入时只保留最后一次请求，避免每敲一个字都排一次跨 isolate 计算。
  static const Duration _asyncParseThrottle = Duration(milliseconds: 16);

  /// 长正文的后台解析防抖间隔
  ///
  /// 整章解析耗时随字数线性增长，逐键提交会让结果几乎连成一串，每份结果又
  /// 触发一次整屏重绘；真实输入节奏通常有 100ms 以上间隙，拉到 64ms 仍能在
  /// 停手后立即着色，却把长章节的解析与重绘次数压掉一多半。
  static const Duration _asyncParseThrottleLongText =
      Duration(milliseconds: 64);

  /// 启用长正文防抖的字数阈值
  static const int _asyncParseLongTextThreshold = 20000;

  Timer? _asyncParseTimer;

  /// 最近一次解析请求号：后台结果回来时据此丢弃过期结果
  int _asyncParseRequestId = 0;
  /// 行级切片缓存：行索引 -> 该行涉及的高亮范围，未变化的行不再重复二分查找
  final Map<int, _LineRangesEntry> _lineRangesCache = <int, _LineRangesEntry>{};
  /// 范围版本：增量平移或结果落地时递增，让行级缓存自动失效
  int _rangesVersion = 0;
  /// 后台解析是否在飞，用于合并连续输入产生的多余请求
  bool _asyncParseInFlight = false;
  /// 在飞期间收到的最新请求，解析返回后立即补发，保证停手后一次着色到位
  HighlightComputeRequest? _pendingRequest;

  /// [_pendingRequest] 对应的正文，随结果一起回传，用于给行首表打版本标记
  String? _pendingText;
  int _pendingRequestId = 0;
  /// 最近一批结果中失效的行区间（含端点），无变化时 first > last
  int _firstDirtyLine = 0;
  int _lastDirtyLine = -1;

  /// 最近一批结果中失效的行区间（含端点），无变化时 first > last
  int get firstDirtyLine => _firstDirtyLine;

  int get lastDirtyLine => _lastDirtyLine;


  /// 根据当前文本与高亮配置刷新缓存
  ///
  /// 文本与配置均未变化时直接复用缓存，避免逐帧重复解析。短文在主 isolate
  /// 当帧算完即可着色；正文超过阈值后转到后台 isolate，算完再回调重绘。
  void update({required BuildContext context, required String text}) {
    final String signature = _configSignatureOf();
    if (text == _text && signature == _configSignature) return;
    final bool configChanged = signature != _configSignature;
    final String previousText = _text;
    _text = text;
    _configSignature = signature;
    // 文本变化后先按编辑增量平移旧范围：编辑点之前原样保留、之后整体偏移、
    // 跨越编辑点的范围按增量收缩，避免插入或删除后颜色整体错位跳变
    _shiftRangesForEdit(previousText, text);

    // 长章节里改一行只影响改动所在段落：就地按段落窗口重算，主线程一次几微秒，
    // 既不必等后台 isolate 往返，也不会把整章范围整表重建
    if (!configChanged &&
        previousText.isNotEmpty &&
        text.length >= _incrementalTextThreshold &&
        _applyIncrementalParse(context, text, previousText)) {
      _asyncParseTimer?.cancel();
      _asyncParseRequestId++;
      _pendingRequest = null;
      _pendingText = null;
      return;
    }

    final HighlightComputeRequest request = _buildRequest(context, text);
    if (text.length <= _asyncParseThreshold) {
      // 短文同步解析，顺带作废可能在途的后台结果
      _asyncParseTimer?.cancel();
      _asyncParseRequestId++;
      // 同步解析异常不能冒进 build：逐行 TextSpan 是在渲染期构建的，异常会把
      // 整章行都顶成错误块；保留上一次的高亮范围，比整章失去着色好
      try {
        _applyResult(computeHighlightRanges(request), text);
      } catch (_) {
        // 保留旧范围，等下一次文本或配置变化再重算
      }
      return;
    }
    _scheduleAsyncParse(request, text);
  }


  /// 构建单行的 TextSpan，供 re_editor 逐行调用
  TextSpan call({
    required BuildContext context,
    required int index,
    required CodeLine codeLine,
    required TextStyle style,
    required TextSpan textSpan,
  }) {
    final SettingsService settings = SettingsService.instance;
    // 专注模式：光标所在段落以外的文字淡出，
    // 只改颜色不透明度、不改字号字宽与行高，避免版面跳动与光标错位
    final bool focusDimmed =
        settings.focusModeEnabled &&
        focusHighlightLines.isNotEmpty &&
        !focusHighlightLines.contains(index);
    // 叠加编辑器的排版设置（CodeEditorStyle 未覆盖的部分）
    // 同一份源样式 + 同一批设置是逐行重复的输入，命中单槽缓存就不再构造
    final TextStyle baseStyle;
    final TextStyle plainStyleHint;
    if (identical(style, _baseStyleSource) &&
        focusDimmed == _baseStyleDimmed &&
        settings.fontFamily == _baseStyleFontFamily &&
        settings.fontSize == _baseStyleFontSize &&
        settings.lineHeight == _baseStyleLineHeight &&
        settings.isBold == _baseStyleBold &&
        settings.isItalic == _baseStyleItalic &&
        settings.isUnderline == _baseStyleUnderline) {
      baseStyle = _baseStyleCached!;
      plainStyleHint = _baseStylePlainCached!;
    } else {
      TextStyle composed = style.copyWith(
        fontFamily: settings.fontFamily,
        fontSize: settings.fontSize,
        height: settings.lineHeight,
        fontWeight: settings.isBold ? FontWeight.bold : FontWeight.normal,
        fontStyle: settings.isItalic ? FontStyle.italic : FontStyle.normal,
        decoration: settings.isUnderline ? TextDecoration.underline : TextDecoration.none,
      );
      if (focusDimmed) {
        composed = _dimStyle(composed);
      }
      baseStyle = composed;
      plainStyleHint = settings.isUnderline
          ? composed.copyWith(decoration: TextDecoration.none)
          : composed;
      _baseStyleSource = style;
      _baseStyleDimmed = focusDimmed;
      _baseStyleFontFamily = settings.fontFamily;
      _baseStyleFontSize = settings.fontSize;
      _baseStyleLineHeight = settings.lineHeight;
      _baseStyleBold = settings.isBold;
      _baseStyleItalic = settings.isItalic;
      _baseStyleUnderline = settings.isUnderline;
      _baseStyleCached = baseStyle;
      _baseStylePlainCached = plainStyleHint;
    }

    final String lineText = codeLine.text;
    // 行首缩进等空白不属于正文内容，下划线不绘制在其下方
    final int indentLength = settings.isUnderline ? _leadingWhitespaceLength(lineText) : 0;
    final List<HighlightRange> lineRanges = _rangesForLine(index, lineText.length);
    // 本行各句首字符的区间（相对行首偏移）；开关关闭时为空，退化为原有切片
    final List<({int start, int end})> leads = _sentenceLeadsForLine(index, lineText);
    if (lineRanges.isEmpty && indentLength == 0 && leads.isEmpty) {
      return TextSpan(text: lineText, style: baseStyle);
    }
    // 行首缩进只在开启下划线时才有长度，去下划线的那一份随基础样式一起缓存
    final TextStyle plainStyle = indentLength > 0 ? plainStyleHint : baseStyle;

    final List<InlineSpan> spans = [];
    int cursor = 0;
    // 先按无下划线样式补出行首缩进空白
    if (indentLength > 0) {
      spans.add(TextSpan(text: lineText.substring(0, indentLength), style: plainStyle));
      cursor = indentLength;
    }

    // 将全文范围换算为行内范围后按边界切片着色
    // 范围非空时偏移表必然存在；这里仍做越界兜底，避免异常文本导致渲染崩溃
    final int lineStart = index < _lineStarts.length ? _lineStarts[index] : 0;
    for (final HighlightRange range in lineRanges) {
      final int start = (range.start - lineStart).clamp(cursor, lineText.length);
      final int end = (range.end - lineStart).clamp(start, lineText.length);
      if (start > cursor) {
        _appendSpans(
          spans: spans,
          lineText: lineText,
          from: cursor,
          to: start,
          style: baseStyle,
          leads: leads,
        );
      }
      if (end > start) {
        // 淡化时高亮色同样降低不透明度，否则被淡化的段落仍会被高亮抢走视线
        final Color rangeColor = focusDimmed ? _dimColor(range.color) : range.color;
        // 基础样式与范围属性都没变时复用上一次合成好的样式实例：相邻范围
        // 多半同色同装饰（敏感词整章同色），逐段 copyWith 是纯重复劳动
        final TextStyle highlightStyle;
        if (_rangeStyleValid &&
            identical(baseStyle, _rangeStyleBase) &&
            identical(rangeColor, _rangeStyleColor) &&
            range.background == _rangeStyleBackground &&
            range.fontWeight == _rangeStyleWeight &&
            range.decoration == _rangeStyleDecoration &&
            range.decorationColor == _rangeStyleDecorationColor) {
          highlightStyle = _rangeStyleCached!;
        } else {
          // 查找匹配以文字底色标识，其余高亮覆盖文字颜色并可按范围叠加字重
          TextStyle composed = range.background
              ? baseStyle.copyWith(backgroundColor: rangeColor)
              : baseStyle.copyWith(color: rangeColor, fontWeight: _resolveFontWeight(baseStyle, range.fontWeight));
          // 范围自带装饰线时叠加到文字上（敏感词以删除线标识）
          if (range.decoration != null) {
            composed = composed.copyWith(
              decoration: range.decoration,
              decorationColor: range.decorationColor,
            );
          }
          highlightStyle = composed;
          _rangeStyleValid = true;
          _rangeStyleBase = baseStyle;
          _rangeStyleColor = rangeColor;
          _rangeStyleBackground = range.background;
          _rangeStyleWeight = range.fontWeight;
          _rangeStyleDecoration = range.decoration;
          _rangeStyleDecorationColor = range.decorationColor;
          _rangeStyleCached = composed;
        }
        final String? keyword = _outlineKeywordFor(range.start, range.end);
        _appendSpans(
          spans: spans,
          lineText: lineText,
          from: start,
          to: end,
          style: highlightStyle,
          leads: leads,
          annotationKeyword: keyword != null && onKeywordHover != null ? keyword : null,
        );
      }
      cursor = end;
    }
    if (cursor < lineText.length) {
      _appendSpans(
        spans: spans,
        lineText: lineText,
        from: cursor,
        to: lineText.length,
        style: baseStyle,
        leads: leads,
      );
    }
    return TextSpan(children: spans, style: baseStyle);
  }

  /// 按句首区间切分后追加到 [spans]
  ///
  /// [style] 为该段常规样式；命中句首的字符改用「加粗 + 1.15 倍字号」样式，
  /// 并在 [annotationKeyword] 非空时同样包成关键词悬停注解，避免拆段后
  /// 丢失指针交互。
  void _appendSpans({
    required List<InlineSpan> spans,
    required String lineText,
    required int from,
    required int to,
    required TextStyle style,
    required List<({int start, int end})> leads,
    String? annotationKeyword,
  }) {
    if (from >= to) return;
    int cursor = from;
    // 句首区间按行内偏移升序且互不重叠：二分定位本段起点之后的第一个句首，
    // 不必每切一段都从第一句开始逐项跳过
    for (int i = _firstLeadAtOrAfter(leads, from); i < leads.length; i++) {
      final ({int start, int end}) lead = leads[i];
      if (lead.start < cursor) continue;
      if (lead.start >= to) break;
      if (lead.start > cursor) {
        spans.add(_decoratedSpan(lineText.substring(cursor, lead.start), style, annotationKeyword));
      }
      final int end = lead.end < to ? lead.end : to;
      spans.add(_decoratedSpan(
        lineText.substring(lead.start, end),
        _leadStyleOf(style),
        annotationKeyword,
      ));
      cursor = end;
    }
    if (cursor < to) {
      spans.add(_decoratedSpan(lineText.substring(cursor, to), style, annotationKeyword));
    }
  }

  /// [leads] 中第一个起始偏移不小于 [offset] 的下标（区间按升序排列）
  static int _firstLeadAtOrAfter(List<({int start, int end})> leads, int offset) {
    int low = 0;
    int high = leads.length;
    while (low < high) {
      final int mid = (low + high) >> 1;
      if (leads[mid].start < offset) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  /// 句首加粗放大样式
  ///
  /// 同一行内各句首个字符共用同一份基础样式，逐句再 copyWith 一遍没有意义；
  /// 源样式实例未变时复用上一次的结果。
  TextStyle _leadStyleOf(TextStyle style) {
    final TextStyle? cached = _leadStyleCached;
    if (cached != null && identical(style, _leadStyleSource)) return cached;
    final TextStyle lead = SentenceLeadStyle.emphasize(style);
    _leadStyleSource = style;
    _leadStyleCached = lead;
    return lead;
  }

  /// 生成文本片段：关键词命中段需要保留悬停注解，其余为普通 TextSpan
  InlineSpan _decoratedSpan(String text, TextStyle style, String? annotationKeyword) {
    if (text.isEmpty) return const TextSpan(text: '');
    if (annotationKeyword == null || onKeywordHover == null) {
      return TextSpan(text: text, style: style);
    }
    return MouseTrackerAnnotationTextSpan(
      text: text,
      style: style,
      mouseCursor: SystemMouseCursors.click,
      onEnterWithRect: (event, id, rects) => onKeywordHover?.call(annotationKeyword, rects),
      onExitWithRect: (event, id, rects) => onKeywordHoverExit?.call(annotationKeyword),
    );
  }

  /// 取本行句首字符区间（相对行首偏移）
  ///
  /// 句首集合按全文偏移保存，这里换算到行内；开关关闭或文本为空时返回空列表。
  List<({int start, int end})> _sentenceLeadsForLine(int index, String lineText) {
    if (_sentenceLeadStarts.isEmpty || lineText.isEmpty) return const [];
    if (index < 0 || index >= _sentenceLineStarts.length) return const [];
    final int lineStart = _sentenceLineStarts[index];
    final int lineEnd = lineStart + lineText.length;
    // 句首表按偏移升序：二分定位本行第一个句首后逐个换算到行内，
    // 不必再逐字符查表
    int low = 0;
    int high = _sentenceLeadStarts.length;
    while (low < high) {
      final int mid = (low + high) >> 1;
      if (_sentenceLeadStarts[mid] < lineStart) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    if (low >= _sentenceLeadStarts.length) return const [];
    final List<({int start, int end})> result = <({int start, int end})>[];
    for (int i = low; i < _sentenceLeadStarts.length; i++) {
      final int offset = _sentenceLeadStarts[i];
      if (offset >= lineEnd) break;
      final int local = offset - lineStart;
      if (local < 0) continue;
      result.add((start: local, end: SentenceLeadStyle.charEnd(lineText, local)));
    }
    return result;
  }

  /// 刷新句子首字缓存（开关关闭时清空，正文退化为不区分句首）
  ///
  /// [previousText] 与差分字段来自同一次编辑：句首表确认属于上一版正文时只重扫
  /// 改动段覆盖的那几行，长章节每键省掉一次全文分句扫描。
  void _refreshSentenceLeads(
    String text, {
    String? previousText,
    int prefixLength = 0,
    int insertLength = 0,
    int suffixLength = 0,
  }) {
    if (!_sentenceLeadEnabled) {
      _sentenceLineStarts = const [];
      _sentenceLeadStarts = const <int>[];
      _sentenceLeadText = null;
      return;
    }
    final bool reusable = previousText != null &&
        identical(_sentenceLeadText, previousText) &&
        _sentenceLineStarts.isNotEmpty;
    final ({List<int> lineStarts, List<int> leadStarts}) scan = reusable
        ? SentenceLeadStyle.scanDocumentHinted(
            text,
            SentenceLeadHint(
              previousText: previousText!,
              previousLineStarts: _sentenceLineStarts,
              previousLeadStarts: _sentenceLeadStarts,
              previousLength: previousText!.length,
              prefixLength: prefixLength,
              insertLength: insertLength,
              suffixLength: suffixLength,
            ),
          )
        : SentenceLeadStyle.scanDocument(text);
    _sentenceLineStarts = scan.lineStarts;
    _sentenceLeadStarts = scan.leadStarts;
    _sentenceLeadText = text;
  }

  /// 计算行首连续空白字符的数量（首行缩进等，含全角空格）
  ///
  /// 原来每行都跑一次正则匹配，长行短行一样要付匹配引擎的开销；改成逐码元
  /// 判定，集合取自 ECMAScript 的 `\s` 规范空白，开头不是空白时立刻返回 0。
  /// 与引擎实现相关、判定集合外的边界码元（NBSP、BOM）交回正则定夺，保证
  /// 与改动前的判定完全一致。
  int _leadingWhitespaceLength(String text) {
    final int length = text.length;
    int i = 0;
    while (i < length) {
      final int unit = text.codeUnitAt(i);
      if (unit == 0x00A0 || unit == 0xFEFF) {
        return _leadingWhitespace.matchAsPrefix(text)?.end ?? 0;
      }
      if (!_commonLeadingSpace(unit)) break;
      i++;
    }
    return i;
  }

  /// 常见行首空白码元（ECMAScript `\s` 规范集合的子集，判定结果与正则一致）
  static bool _commonLeadingSpace(int unit) {
    if (unit == 0x20) return true;
    if (unit >= 0x09 && unit <= 0x0D) return true;
    if (unit == 0x1680) return true;
    if (unit >= 0x2000 && unit <= 0x200A) return true;
    if (unit == 0x2028 || unit == 0x2029) return true;
    if (unit == 0x202F || unit == 0x205F) return true;
    return unit == 0x3000;
  }

  /// 专注模式：把文字颜色压到淡出透明度
  ///
  /// 主题未指定文字颜色（color 为 null）时保持原样式，交由编辑器默认色渲染。
  TextStyle _dimStyle(TextStyle style) {
    final Color? color = style.color;
    if (color == null) return style;
    return style.copyWith(color: _dimColor(color));
  }

  /// 专注模式：按固定系数降低颜色不透明度
  ///
  /// 配色只有少数几种，同一份颜色的淡出结果逐段重算没有意义：按源色缓存
  /// 结果实例，命中直接返回；表满整表作废，避免长期运行无界增长。
  Color _dimColor(Color color) {
    final Color? cached = _dimColorCache[color];
    if (cached != null) return cached;
    final Color dimmed = color.withValues(alpha: color.a * focusDimOpacity);
    if (_dimColorCache.length >= _dimColorCacheLimit) _dimColorCache.clear();
    _dimColorCache[color] = dimmed;
    return dimmed;
  }

  /// 解析高亮范围的字重
  ///
  /// 范围自带字重时取基础字重与范围字重中更粗的一个，
  /// 避免把用户设置的加粗文本反而改细。
  FontWeight? _resolveFontWeight(TextStyle baseStyle, FontWeight? rangeWeight) {
    if (rangeWeight == null) return null;
    final FontWeight baseWeight = baseStyle.fontWeight ?? FontWeight.normal;
    return baseWeight.value > rangeWeight.value ? baseWeight : rangeWeight;
  }

  /// 查找覆盖指定全文区间的大纲关键词
  ///
  /// 命中区间互不重叠，合并后的着色段必然完整落在某一个关键词区间内。
  String? _outlineKeywordFor(int start, int end) {
    final int index = _outlineSegmentIndexAt(start);
    if (index < 0) return null;
    final ({int start, int end, String keyword}) segment = _outlineSegments[index];
    return segment.end >= end ? segment.keyword : null;
  }

  /// 查找覆盖指定全文偏移的大纲关键词
  ///
  /// 供移动端点按关键词时定位命中词，需在关键词高亮开启后调用。
  String? outlineKeywordAt(int offset) {
    final int index = _outlineSegmentIndexAt(offset);
    if (index < 0) return null;
    final ({int start, int end, String keyword}) segment = _outlineSegments[index];
    return offset < segment.end ? segment.keyword : null;
  }

  /// 起始偏移不超过 [offset] 的最后一个大纲段下标（段按升序且互不重叠）
  int _outlineSegmentIndexAt(int offset) {
    final List<({int start, int end, String keyword})> segments = _outlineSegments;
    if (segments.isEmpty) return -1;
    int low = 0;
    int high = segments.length;
    while (low < high) {
      final int mid = (low + high) >> 1;
      if (segments[mid].start <= offset) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low - 1;
  }

  /// 依据当前文本与配置构造一次解析请求
  ///
  /// 主题错误色与各类开关必须在此取好：后台 isolate 里既没有 BuildContext，
  /// 也读不到 SettingsService。
  HighlightComputeRequest _buildRequest(BuildContext context, String text) {
    final SettingsService settings = SettingsService.instance;
    final CustomHighlightService? customService = customHighlightService;
    final bool customEnabled = customService != null && customService.enabled;
    List<HighlightComputeItem> customItems = const <HighlightComputeItem>[];
    if (customEnabled) {
      final CustomHighlightService service = customService!;
      final int customRevision = service.revision;
      if (!identical(_customItemsOwner, service) ||
          _customItemsRevision != customRevision) {
        final List<HighlightComputeItem> items = <HighlightComputeItem>[];
        for (final CustomHighlightItem item in service.items) {
          items.add(HighlightComputeItem(
            keyword: item.keyword,
            color: ColorUtils.parseHex(item.colorHex),
            isRegex: item.isRegex,
          ));
        }
        _customItems = List<HighlightComputeItem>.unmodifiable(items);
        _customItemsOwner = service;
        _customItemsRevision = customRevision;
      }
      customItems = _customItems;
    }

    final OutlineKeywordService? keywordService = outlineKeywordService;
    final bool outlineActive = ctrlPressed && keywordService != null;
    if (outlineActive) {
      final OutlineKeywordService service = keywordService!;
      final int keywordRevision = service.revision;
      if (!identical(_outlinePayloadOwner, service) ||
          _outlinePayloadRevision != keywordRevision) {
        final List<String> keywords = <String>[];
        final List<Color> colors = <Color>[];
        for (final String keyword in service.keywords) {
          final OutlineKeywordEntry? entry = service.entryForKeyword(keyword);
          if (entry == null) continue;
          for (final OutlineKeyword binding in entry.keywords) {
            if (binding.keyword == keyword) {
              keywords.add(keyword);
              colors.add(binding.color);
              break;
            }
          }
        }
        _outlineKeywords = List<String>.unmodifiable(keywords);
        _outlineColors = List<Color>.unmodifiable(colors);
        _outlinePayloadOwner = service;
        _outlinePayloadRevision = keywordRevision;
      }
    }
    // 松开控制键时不做大纲高亮，载荷留空，省掉一次跨 isolate 的词表复制
    final List<String> outlineKeywords =
        outlineActive ? _outlineKeywords : const <String>[];
    final List<Color> outlineColors =
        outlineActive ? _outlineColors : const <Color>[];

    final SensitiveWordState? sensitiveState = sensitiveWord;
    final bool sensitiveEnabled = sensitiveState != null && sensitiveState.highlightEnabled;
    List<String> sensitiveWords = const <String>[];
    // 未自定义颜色时使用统一的标红默认值 #CF1818，不再跟随主题错误色
    Color sensitiveColor = const Color(0xFFCF1818);
    // 仅在标红开启时读取词库，关闭状态下不参与高亮计算
    final SensitiveWordState? activeSensitiveState = sensitiveEnabled ? sensitiveState : null;
    if (activeSensitiveState != null) {
      if (_sensitiveWordsRevision != activeSensitiveState.revision) {
        final List<String> words = <String>[];
        for (final String word in activeSensitiveState.words) {
          if (word.isNotEmpty) words.add(word.toLowerCase());
        }
        // 普通列表即可：这份缓存只被读取（随请求发往后台 isolate 时会被复制）
        _sensitiveWordsCache = words;
        _sensitiveWordsRevision = activeSensitiveState.revision;
      }
      sensitiveWords = _sensitiveWordsCache;
      // 颜色优先取用户自定义值，未设置时用默认标红；十六进制串没变就复用上次
      // 解析出来的颜色，省掉逐键重新解析一遍字符串
      final String customHex = activeSensitiveState.colorHex;
      if (customHex.isNotEmpty) {
        if (customHex != _sensitiveColorHex) {
          _sensitiveColorCache = ColorUtils.parseHex(customHex);
          _sensitiveColorHex = customHex;
        }
        sensitiveColor = _sensitiveColorCache;
      }
    }

    return HighlightComputeRequest(
      signature: _configSignature,
      text: text,
      dialogueEnabled: settings.dialogueHighlightEnabled,
      dialogueColor: ColorUtils.getDialogueHighlightColorForTheme(context),
      highlightBold: settings.highlightBoldEnabled,
      ctrlPressed: ctrlPressed,
      outlineKeywords: outlineKeywords,
      outlineColors: outlineColors,
      customEnabled: customEnabled,
      customItems: customItems,
      sensitiveEnabled: sensitiveEnabled,
      sensitiveColor: sensitiveColor,
      sensitiveWords: sensitiveWords,
    );
  }

  /// 接收解析结果，刷新逐行切片所需的缓存；返回本次是否有可见变化
  ///
  /// [text] 是这份结果对应的正文，用于给行首表打版本标记：正文在后台解析期间
  /// 又变过时两者不是同一对象，标记清空，下次数不到增量就整章重扫
  bool _applyResult(HighlightComputeResult result, [String? text]) {
    final List<HighlightRange> previousRanges = _ranges;
    final List<int> previousLineStarts = _lineStarts;
    final bool rangesChanged = !_sameRanges(previousRanges, result.ranges);
    final bool linesChanged = !_sameInts(previousLineStarts, result.lineStarts);
    _ranges = result.ranges;
    _lineStarts = result.lineStarts;
    _lineStartsText = identical(text, _text) ? text : null;
    _rangesVersion++;
    _lineRangesCache.clear();
    _firstDirtyLine = 0;
    _lastDirtyLine = -1;
    if (rangesChanged) _markDirtyLines(previousRanges, result.ranges);
    final int segmentCount = result.outlineStarts.length;
    if (segmentCount == 0) {
      _outlineSegments = const [];
    } else {
      final List<({int start, int end, String keyword})> segments =
          List<({int start, int end, String keyword})>.generate(
        segmentCount,
        (int i) => (
          start: result.outlineStarts[i],
          end: result.outlineEnds[i],
          keyword: result.outlineKeywords[i],
        ),
      );
      // 命中段必须按起点升序才能二分查找：worker 一般已按位置输出，
      // 乱序时补一次排序，段互不重叠，排序不改变覆盖关系
      bool ordered = true;
      for (int i = 1; i < segments.length; i++) {
        if (segments[i].start < segments[i - 1].start) {
          ordered = false;
          break;
        }
      }
      if (!ordered) segments.sort((a, b) => a.start.compareTo(b.start));
      _outlineSegments = segments;
    }
    return rangesChanged || linesChanged;
  }

  /// 长正文转后台解析：帧对齐提交，在飞时只保留最新一次请求
  ///
  /// 请求体由 [update] 构建后传入：颜色、开关与词表已在主 isolate 取好，
  /// 定时器回调里不再触碰 context，同一个正文也不必重复构建两次请求。
  void _scheduleAsyncParse(HighlightComputeRequest request, String text) {
    final int requestId = ++_asyncParseRequestId;
    // 旧范围已按编辑增量平移，这里只做长度兜底，避免着色串到行尾之外
    final List<HighlightRange> clipped = _clipRanges(_ranges, text.length);
    if (!identical(clipped, _ranges)) {
      // 尾部范围被裁掉后，行级切片里可能还留着已丢弃的范围，一并作废
      _ranges = clipped;
      _lineRangesCache.clear();
    }
    if (_ranges.isEmpty) {
      _lineStarts = const <int>[];
      _lineStartsText = null;
    }
    _pendingRequest = request;
    _pendingText = text;
    _pendingRequestId = requestId;
    // 新一轮输入把重试额度还回去，避免偶发失败把长稿的解析能力永久废掉
    _asyncParseRetry = 0;
    _asyncParseTimer?.cancel();
    // 短稿压到一帧后提交，停手即起算；长章节整章解析更贵，逐键提交会把
    // 后台 isolate 和主线程重绘一起排满，改用更长的防抖等输入节奏落下
    _asyncParseTimer = Timer(
      text.length >= _asyncParseLongTextThreshold
          ? _asyncParseThrottleLongText
          : _asyncParseThrottle,
      _flushPendingParse,
    );
  }

  /// 提交挂起的解析请求；已有请求在飞时不动，等它返回后自动补发最新一次
  void _flushPendingParse() {
    if (_asyncParseInFlight) return;
    final HighlightComputeRequest? request = _pendingRequest;
    if (request == null) return;
    _pendingRequest = null;
    final String? text = _pendingText;
    _pendingText = null;
    _runAsyncParse(request, _pendingRequestId, text);
  }

  /// 执行一次后台解析，过期结果直接丢弃；返回后若有挂起请求立即补发
  ///
  /// 后台解析失败（isolate 异常退出、回包协议对不上、超时后 completer 报错）
  /// 时必须兜底：原先这里不兜底，[HighlightComputeResult] 拿不到就直接跳过
  /// [_applyResult]，编辑器会整章停在上一次的旧范围上——表现就是「阅读模式有
  /// 对话高亮，编辑器里一点都没有」，且不报错、不进日志。
  ///
  /// 兜底方式按正文长度分档：短稿就地同步补算；长正文改走后台退避重试，
  /// 十万字级正文在主线程整章重算一次就是数秒，界面会直接无响应。
  Future<void> _runAsyncParse(
    HighlightComputeRequest request,
    int requestId,
    String? text,
  ) async {
    _asyncParseInFlight = true;
    HighlightComputeResult? result;
    try {
      result = await HighlightRangeExecutor.instance.compute(request);
    } catch (error) {
      // 后台失败不改变功能：短稿就地同步补算，慢一点也要把高亮算出来；
      // 长正文绝不在主线程整章重算——十万字级一次同步解析就是数秒主线程占用，
      // 界面会直接卡死（表现为闪退/无响应），改为后台退避重试
      if (request.text.length <= _syncFallbackTextLimit) {
        try {
          result = computeHighlightRanges(request);
        } catch (_) {
          result = null;
        }
      } else {
        result = null;
        _scheduleAsyncRetry(request, requestId, text);
      }
    } finally {
      _asyncParseInFlight = false;
    }
    final HighlightComputeResult? computed = result;
    // 等待期间又有新输入，本次结果已过期，交给最后一次请求着色
    if (computed != null && requestId == _asyncParseRequestId) {
      // 结果没有任何可见变化时跳过重绘，避免整屏无谓刷新
      if (_applyResult(computed, text)) {
        onRangesUpdated?.call();
      }
    }
    // 在飞期间攒下的最新请求立即补发，保证停手后一次着色到位
    if (_pendingRequest != null) _flushPendingParse();
  }

  /// 把范围裁剪到指定文本长度内（范围按起始偏移升序，越界只会出现在尾部）
  static List<HighlightRange> _clipRanges(List<HighlightRange> ranges, int length) {
    if (ranges.isEmpty) return ranges;
    int keep = ranges.length;
    while (keep > 0 && ranges[keep - 1].end > length) {
      keep--;
    }
    if (keep == ranges.length) return ranges;
    if (keep == 0) return const [];
    return ranges.sublist(0, keep);
  }

  /// 按一次编辑的增量平移旧高亮范围：编辑点之前原样保留、之后整体偏移、
  /// 跨越编辑点的范围按增量收缩。旧逻辑只裁尾部，中间插入或删除会让颜色整体错位。
  void _shiftRangesForEdit(String previous, String current) {
    final int previousLength = previous.length;
    final int currentLength = current.length;
    final int shortest = previousLength < currentLength ? previousLength : currentLength;
    // 先算公共前后缀：行首表的增量重算要靠它定位改动段，范围平移也复用同一组值
    int prefix = 0;
    while (prefix < shortest &&
        previous.codeUnitAt(prefix) == current.codeUnitAt(prefix)) {
      prefix++;
    }
    int suffix = 0;
    while (suffix < shortest - prefix &&
        previous.codeUnitAt(previousLength - 1 - suffix) ==
            current.codeUnitAt(currentLength - 1 - suffix)) {
      suffix++;
    }
    // 增量重算要按改动段定位窗口，差分留一份给 [_applyIncrementalParse]
    _editPrefix = prefix;
    _editInsert = currentLength - prefix - suffix;
    _editSuffix = suffix;
    // 行首偏移表必须跟着文本重建，否则逐行切片会错行；编辑只动光标附近几行，
    // 缓存里的行首表确认是上一版正文生成的就按改动段局部重算——十万字长章节
    // 每敲一个键省掉一次全文扫换行与整表分配
    final List<int>? cachedStarts =
        identical(_lineStartsText, previous) ? _lineStarts : null;
    _lineStarts = cachedStarts == null
        ? HighlightRangeResolver.lineStarts(current)
        : lineStartsWithHint(
            current,
            HighlightLineStartsHint(
              previousStarts: cachedStarts,
              previousLength: previousLength,
              prefixLength: prefix,
              insertLength: currentLength - prefix - suffix,
              suffixLength: suffix,
            ),
          );
    _lineStartsText = current;
    // 句首表与行首表共用同一组前后缀值，同样按改动段增量重算
    _refreshSentenceLeads(
      current,
      previousText: previous,
      prefixLength: prefix,
      insertLength: currentLength - prefix - suffix,
      suffixLength: suffix,
    );
    if (_ranges.isEmpty) {
      if (_lineRangesCache.isNotEmpty) _lineRangesCache.clear();
      return;
    }
    if (prefix == shortest && previousLength == currentLength) return;
    final int oldChangeEnd = previousLength - suffix;
    final int delta = currentLength - previousLength;
    final List<HighlightRange> shifted = <HighlightRange>[];
    // 行起点与行长都没变的行，切片结果仍是本帧可用的：按受影响行下界局部
    // 作废旧条目即可。改动点之后的范围内整体平移，跨越改动点的范围会被裁剪，
    // 两者所在的行（含跨越范围的起始行）都要重建切片
    int floorOffset = prefix;
    for (int i = 0; i < _ranges.length; i++) {
      final HighlightRange range = _ranges[i];
      int start = range.start;
      int end = range.end;
      if (end <= prefix) {
        shifted.add(range);
        continue;
      }
      if (start >= oldChangeEnd) {
        start += delta;
        end += delta;
      } else {
        if (start > prefix) start = prefix;
        end += delta;
        if (end < prefix) end = prefix;
      }
      if (start < 0) start = 0;
      if (end > currentLength) end = currentLength;
      if (end <= start) {
        if (start < floorOffset) floorOffset = start;
        continue;
      }
      if (start == range.start && end == range.end) {
        shifted.add(range);
      } else {
        if (start < floorOffset) floorOffset = start;
        shifted.add(HighlightRange(
          start,
          end,
          range.color,
          range.priority,
          background: range.background,
          fontWeight: range.fontWeight,
          decoration: range.decoration,
          decorationColor: range.decorationColor,
        ));
      }
    }
    _ranges = shifted;
    _invalidateLineRangesFrom(_lineIndexOf(floorOffset));
  }

  /// 按行号下界作废行级切片缓存
  ///
  /// 编辑只影响改动点之后的行：整表清空会让连续输入时每一帧都把视口内的行
  /// 全部重算一遍二分定位与切片分配，而在文末输入时几乎整章切片都仍然有效。
  void _invalidateLineRangesFrom(int firstLine) {
    if (_lineRangesCache.isEmpty) return;
    if (firstLine <= 0) {
      _lineRangesCache.clear();
      return;
    }
    _lineRangesCache.removeWhere(
      (int line, _LineRangesEntry entry) => line >= firstLine,
    );
  }

  /// 记录新旧结果的差异映射到行号，供上层只刷新受影响的行
  void _markDirtyLines(
    List<HighlightRange> previous,
    List<HighlightRange> current,
  ) {
    final int previousLength = previous.length;
    final int currentLength = current.length;
    final int shortest = previousLength < currentLength ? previousLength : currentLength;
    int firstDiff = 0;
    while (firstDiff < shortest && _sameRange(previous[firstDiff], current[firstDiff])) {
      firstDiff++;
    }
    if (firstDiff >= shortest && previousLength == currentLength) return;
    int lastDiff = shortest - 1;
    while (lastDiff >= firstDiff && _sameRange(previous[lastDiff], current[lastDiff])) {
      lastDiff--;
    }
    final int fromOffset = firstDiff < currentLength ? current[firstDiff].start : _text.length;
    final int toOffset = (lastDiff >= 0 && lastDiff < currentLength)
        ? current[lastDiff].end
        : _text.length;
    _firstDirtyLine = _lineIndexOf(fromOffset);
    _lastDirtyLine = _lineIndexOf(toOffset);
  }

  /// 把全文偏移换算成行号（行首偏移表二分）
  int _lineIndexOf(int offset) {
    final List<int> starts = _lineStarts;
    if (starts.isEmpty) return 0;
    int low = 0;
    int high = starts.length - 1;
    while (low < high) {
      final int mid = (low + high + 1) >> 1;
      if (starts[mid] <= offset) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return low;
  }

  static bool _sameRange(HighlightRange a, HighlightRange b) =>
      a.start == b.start &&
      a.end == b.end &&
      a.color == b.color &&
      a.priority == b.priority &&
      a.background == b.background &&
      a.fontWeight == b.fontWeight &&
      a.decoration == b.decoration &&
      a.decorationColor == b.decorationColor;

  static bool _sameRanges(List<HighlightRange> a, List<HighlightRange> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (!_sameRange(a[i], b[i])) return false;
    }
    return true;
  }

  static bool _sameInts(List<int> a, List<int> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }


  /// 取指定行内涉及的高亮范围（返回全文偏移，由调用方换算行内偏移）
  List<HighlightRange> _rangesForLine(int index, int lineLength) {
    if (_lineStarts.isEmpty || index < 0 || index >= _lineStarts.length) return const [];
    // 整章没有高亮范围时逐行建空切片并写进缓存纯属浪费：直接返回共享空表，
    // 调用方本就会把空切片当成「整行原样输出」
    if (_ranges.isEmpty) return const [];
    final int lineStart = _lineStarts[index];
    final _LineRangesEntry? cached = _lineRangesCache[index];
    if (cached != null && cached.matches(lineStart, lineLength, _rangesVersion)) {
      return cached.ranges;
    }
    final int lineEnd = lineStart + lineLength;
    final List<HighlightRange> result = [];
    int i = HighlightRangeResolver.firstOverlappingIndex(_ranges, lineStart);
    while (i < _ranges.length && _ranges[i].start < lineEnd) {
      result.add(_ranges[i]);
      i++;
    }
    if (_lineRangesCache.length > 4096) _lineRangesCache.clear();
    _lineRangesCache[index] =
        _LineRangesEntry(lineStart, lineLength, _rangesVersion, result);
    return result;
  }

  /// 按改动段所在段落窗口增量重算高亮范围
  ///
  /// 对话配对按段落独立、关键词与敏感词都在段落内命中，因此改一段只需重算这一段：
  /// 窗口外的旧范围原样保留，改动点之后的范围按长度差平移。这样每敲一个键的主
  /// 线程开销只与本段长度有关，与全章字数无关——十万字章节输入时不再整章重解析。
  ///
  /// 返回 false 表示这次编辑不适合增量（公共前缀未变、窗口过长、有旧范围跨过窗口
  /// 边界、行首表不可信），调用方退回整章后台解析。
  bool _applyIncrementalParse(
    BuildContext context,
    String text,
    String previousText,
  ) {
    if (!identical(_lineStartsText, text)) return false;
    final int previousLength = previousText.length;
    final int prefix = _editPrefix;
    final int suffix = _editSuffix;
    final int insertLength = _editInsert;
    // 整篇都被换掉（粘贴、全选替换）时没有可复用的窗口，交给整章解析
    if (prefix <= 0 && suffix <= 0) return false;
    final int oldChangeEnd = previousLength - suffix;
    if (oldChangeEnd < prefix) return false;
    final int delta = text.length - previousLength;
    // 公共前缀未变，改动点之前的段落边界在两侧完全一致，窗口左端取同一处；
    // 两端各多带一段，覆盖「改动点前后本属同一段」的情形
    final int windowStart = _paragraphStartBefore(previousText, prefix, 1);
    final int oldEnd = _paragraphEndAfter(previousText, oldChangeEnd, 1);
    final int newEnd = _paragraphEndAfter(text, prefix + insertLength, 1);
    if (newEnd <= windowStart) return false;
    if (newEnd - windowStart > _incrementalWindowLimit) return false;
    // 跨过窗口边界的旧范围无法靠段落重算补齐（可能跨段），一律退回整章解析
    final List<HighlightRange> ranges = _ranges;
    for (int i = 0; i < ranges.length; i++) {
      final HighlightRange range = ranges[i];
      if (range.start < windowStart && range.end > windowStart) return false;
      if (range.start < oldEnd && range.end > oldEnd) return false;
    }
    final String windowText = text.substring(windowStart, newEnd);
    final HighlightComputeResult windowResult;
    try {
      windowResult = computeHighlightRanges(_buildRequest(context, windowText));
    } catch (_) {
      return false;
    }
    // 窗口正文很短，worker 会按「短稿」判定给出字重；整篇是长正文时必须跟随
    // 整篇口径把字重去掉，否则这一段加粗而其余不加粗，既不一致又会触发整章重排
    final bool allowWeight = text.length <= _layoutSafeTextLimit;
    final List<HighlightRange> replaced = <HighlightRange>[];
    for (final HighlightRange range in windowResult.ranges) {
      final int start = range.start + windowStart;
      final int end = range.end + windowStart;
      if (start < windowStart || end > newEnd) return false;
      replaced.add(HighlightRange(
        start,
        end,
        range.color,
        range.priority,
        background: range.background,
        fontWeight: allowWeight ? range.fontWeight : null,
        decoration: range.decoration,
        decorationColor: range.decorationColor,
      ));
    }
    final List<HighlightRange> head = <HighlightRange>[];
    final List<HighlightRange> tail = <HighlightRange>[];
    for (int i = 0; i < ranges.length; i++) {
      final HighlightRange range = ranges[i];
      if (range.end <= windowStart) {
        head.add(range);
        continue;
      }
      if (range.start < oldEnd) continue;
      final int start = range.start + delta;
      final int end = range.end + delta;
      if (start < newEnd || end > text.length) return false;
      tail.add(HighlightRange(
        start,
        end,
        range.color,
        range.priority,
        background: range.background,
        fontWeight: range.fontWeight,
        decoration: range.decoration,
        decorationColor: range.decorationColor,
      ));
    }
    final List<HighlightRange> total = <HighlightRange>[];
    total.addAll(head);
    total.addAll(replaced);
    total.addAll(tail);
    int previousStart = -1;
    for (int i = 0; i < total.length; i++) {
      final int start = total[i].start;
      if (start < previousStart) return false;
      previousStart = start;
    }
    final List<({int start, int end, String keyword})> headSegments =
        <({int start, int end, String keyword})>[];
    final List<({int start, int end, String keyword})> tailSegments =
        <({int start, int end, String keyword})>[];
    for (final ({int start, int end, String keyword}) segment
        in _outlineSegments) {
      if (segment.end <= windowStart) {
        headSegments.add(segment);
        continue;
      }
      if (segment.start < oldEnd) continue;
      tailSegments.add((
        start: segment.start + delta,
        end: segment.end + delta,
        keyword: segment.keyword,
      ));
    }
    final List<({int start, int end, String keyword})> segments =
        <({int start, int end, String keyword})>[];
    segments.addAll(headSegments);
    final int windowSegments = windowResult.outlineStarts.length;
    for (int i = 0; i < windowSegments; i++) {
      segments.add((
        start: windowResult.outlineStarts[i] + windowStart,
        end: windowResult.outlineEnds[i] + windowStart,
        keyword: windowResult.outlineKeywords[i],
      ));
    }
    segments.addAll(tailSegments);
    for (int i = 1; i < segments.length; i++) {
      if (segments[i].start < segments[i - 1].start) return false;
    }
    _ranges = total;
    _outlineSegments = segments;
    _rangesVersion++;
    _lineRangesCache.removeWhere(
      (int line, _LineRangesEntry entry) =>
          entry.lineStart + entry.lineLength >= windowStart &&
          entry.lineStart <= newEnd,
    );
    return true;
  }

  /// 段落起点：返回 [offset] 所在段落再往前数 [extra] 个段落的起始偏移
  static int _paragraphStartBefore(String text, int offset, int extra) {
    int start = offset < 0 ? 0 : (offset > text.length ? text.length : offset);
    while (start > 0 && text.codeUnitAt(start - 1) != 0x0A) {
      start--;
    }
    for (int i = 0; i < extra; i++) {
      if (start <= 0) return 0;
      start--;
      while (start > 0 && text.codeUnitAt(start - 1) != 0x0A) {
        start--;
      }
    }
    return start;
  }

  /// 段落终点：返回 [offset] 所在段落再往后数 [extra] 个段落的结束偏移（不含换行）
  static int _paragraphEndAfter(String text, int offset, int extra) {
    int end = offset < 0 ? 0 : (offset > text.length ? text.length : offset);
    while (end < text.length && text.codeUnitAt(end) != 0x0A) {
      end++;
    }
    for (int i = 0; i < extra; i++) {
      if (end >= text.length) return text.length;
      end++;
      while (end < text.length && text.codeUnitAt(end) != 0x0A) {
        end++;
      }
    }
    return end;
  }

  /// 长正文后台解析失败后的退避重试
  ///
  /// 只在主线程排一次定时器，真正的解析仍交给后台 isolate；重试次数用尽就停在
  /// 现有高亮上，宁可少刷新也不把主线程卡死。
  void _scheduleAsyncRetry(
    HighlightComputeRequest request,
    int requestId,
    String? text,
  ) {
    if (_asyncParseRetry >= _asyncParseRetryLimit) return;
    _asyncParseRetry++;
    _asyncParseTimer?.cancel();
    _asyncParseTimer = Timer(Duration(milliseconds: 200 * _asyncParseRetry), () {
      if (requestId != _asyncParseRequestId) return;
      _pendingRequest = request;
      _pendingText = text;
      _pendingRequestId = requestId;
      _flushPendingParse();
    });
  }

  /// 生成高亮配置指纹，用于判断是否需要重新解析
  String _configSignatureOf() {
    final SettingsService settings = SettingsService.instance;
    final StringBuffer buffer = StringBuffer()
      ..write(settings.dialogueHighlightEnabled)
      ..write('|')
      ..write(settings.highlightBoldEnabled)
      // 句子首字开关变化后行内切片方式随之改变，需重新计算句首缓存
      ..write('|')
      ..write(settings.sentenceLeadEmphasisEnabled)
      ..write('|')
      ..write(_sentenceLeadEnabled);

    // 关键词修饰键状态决定是否参与大纲关键词高亮；按住时还需纳入关键词索引版本
    buffer
      ..write('|')
      ..write(ctrlPressed);
    if (ctrlPressed) {
      buffer
        ..write('|')
        ..write(outlineKeywordService?.revision ?? -1);
    }

    // 自定义高亮只需比对「是否启用 + 修订号」：任何词库改动都会递增修订号，
    // 避免每次输入都把全部词条拼进指纹（词库上百条时这段字符串开销不小）
    final CustomHighlightService? service = customHighlightService;
    buffer
      ..write('|')
      ..write(service?.enabled ?? false)
      ..write('|')
      ..write(service?.revision ?? -1);

    // 敏感词标红开关与词库版本共同决定是否参与高亮、是否需要重新解析词条
    final SensitiveWordState? sensitiveState = sensitiveWord;
    buffer
      ..write('|')
      ..write(sensitiveState?.highlightEnabled ?? false)
      ..write('|')
      ..write(sensitiveState?.colorHex ?? '')
      ..write('|')
      ..write(sensitiveState?.revision ?? -1);
    return buffer.toString();
  }
}

/// 行级切片缓存条目：命中前校验行起点、行长与范围版本，避免过期数据着色
///
/// 编辑点之前的行既不换起点也不换长度，切片结果完全可复用；行起点纳入校验后，
/// 局部失效只需按行号下界丢弃条目，不必整表清空。
class _LineRangesEntry {
  const _LineRangesEntry(this.lineStart, this.lineLength, this.version, this.ranges);

  final int lineStart;
  final int lineLength;
  final int version;
  final List<HighlightRange> ranges;

  bool matches(int otherStart, int otherLength, int otherVersion) =>
      lineStart == otherStart &&
      lineLength == otherLength &&
      version == otherVersion;
}
