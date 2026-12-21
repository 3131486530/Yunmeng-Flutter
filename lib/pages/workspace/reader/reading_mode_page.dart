import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/providers/riverpod/custom_highlight_controller.dart';
import 'package:yunmeng/core/providers/riverpod/outline_keyword_controller.dart';
import 'package:yunmeng/core/utils/keyword_multi_matcher.dart';
import 'package:yunmeng/core/utils/no_transition_route.dart';
import 'package:yunmeng/core/models/custom_highlight.dart';
import 'package:flutter/services.dart';
import 'package:yunmeng/core/services/reader/reader_tts_service.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/models/outline_keyword.dart';
import 'package:yunmeng/core/services/workspace/custom_highlight_service.dart';
import 'package:yunmeng/core/services/workspace/outline_keyword_service.dart';
import 'package:yunmeng/core/utils/clipboard_state_cache.dart';
import 'package:yunmeng/core/utils/color_utils.dart';
import 'package:yunmeng/core/utils/custom_highlight_regex.dart';
import 'package:yunmeng/core/utils/highlight_range_resolver.dart';
import 'package:yunmeng/core/utils/sentence_lead_style.dart';
import 'package:yunmeng/pages/workspace/reader/reader_paginator.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';

/// 阅读模式中的一章
///
/// 章节正文按需加载，避免一次性把全书读进内存；
/// [loadContent] 由调用方决定取文件内容还是编辑器里尚未落盘的正文，
/// [saveContent] 供长按段落的「编辑」把改后的整章正文写回。
/// [localize] 把原始正文变成展示用正文（例如逐段换成译文），可空。
class ReaderChapter {
  const ReaderChapter({
    required this.title,
    required this.loadContent,
    this.saveContent,
    this.prefetchContent,
    this.localize,
    this.localizeTitle,
  });

  /// 章节标题（[localizeTitle] 还没给出译文时的兜底）
  final String title;

  /// 章节标题的动态译文，可空
  ///
  /// 在线翻译的章标题在打开阅读模式时往往还没译出来，[title] 只是那一刻的快照，
  /// 之后译文到齐也不会回填到这里，标题就一直停在日文。阅读页每次重建都重新问
  /// 一次它，译文就绪的通知一到，标题跟着换中文。
  /// 与 [localize] 一样必须可重复调用且无副作用（只读缓存、顺带入队）。
  final String Function()? localizeTitle;

  /// 读取章节正文
  ///
  /// 返回的是**原始正文**，展示前的二次加工交给 [localize]：
  /// 这样译文陆续就绪时只需对同一份原始正文重新加工，不必重新联网取正文。
  final Future<String> Function() loadContent;

  /// 写回整章正文，返回是否成功；为空表示该章只读
  final Future<bool> Function(String content)? saveContent;

  /// 预取用的正文读取入口，可空
  ///
  /// 必须与 [loadContent] 分开：翻到某一章时才该跑的东西（记进度、切翻译
  /// 优先级、上报阅读统计）不能因为阅读页多读了一章而被触发。没给就不预取。
  final Future<String> Function()? prefetchContent;

  /// 展示前加工：入参是 [loadContent] 的原始正文，返回要参与排版显示的正文
  ///
  /// 每次调用都必须可重复执行且无副作用（只读缓存、不写状态），
  /// 阅读页会在翻译进展通知到来时重复调用它。
  final String Function(String content)? localize;
}

/// 打开阅读模式
///
/// 以全屏路由进入，翻页阅读当前章节，并可跨章连续阅读。
Future<void> showReadingMode(
  BuildContext context, {
  required String bookTitle,
  required List<ReaderChapter> chapters,
  int initialChapterIndex = 0,
  CustomHighlightService? customHighlightService,
  OutlineKeywordService? outlineKeywordService,
  Listenable? contentRevision,
  String Function()? localizeBookTitle,
  bool Function()? isTranslating,
  String Function()? translateStatus,
  bool restoreProgress = false,
}) {
  if (chapters.isEmpty) return Future<void>.value();
  return Navigator.of(context).push(
    NoTransitionPageRoute<void>(
      builder: (BuildContext context) => ReadingModePage(
        bookTitle: bookTitle,
        chapters: chapters,
        initialChapterIndex: initialChapterIndex.clamp(0, chapters.length - 1),
        customHighlightService: customHighlightService,
        outlineKeywordService: outlineKeywordService,
        contentRevision: contentRevision,
        localizeBookTitle: localizeBookTitle,
        isTranslating: isTranslating,
        translateStatus: translateStatus,
        restoreProgress: restoreProgress,
      ),
    ),
  );
}

/// 阅读模式页面
///
/// 排版完全沿用章节编辑器的设置：正文的字体、字号、行高、字间距、字重、斜体、
/// 下划线、字体颜色、对话高亮、自定义关键词高亮、行分隔线与编辑器背景色，
/// 以及章节标题的字体、字号、颜色、对齐方式与顶边距，读起来与写作时所见一致。
///
/// 交互：点击屏幕左右三分之一区域或按键翻页（无动画直接换页），
/// 点击中间区域显隐顶部栏；读完一章最后一页后继续翻页即进入下一章，
/// 已是最后一章时不再翻页。
class ReadingModePage extends ConsumerStatefulWidget {
  const ReadingModePage({
    super.key,
    required this.bookTitle,
    required this.chapters,
    required this.initialChapterIndex,
    this.customHighlightService,
    this.outlineKeywordService,
    this.contentRevision,
    this.localizeBookTitle,
    this.isTranslating,
    this.translateStatus,
    this.restoreProgress = false,
  });

  /// 书名（[localizeBookTitle] 还没给出译文时的兜底，同时用作本地位置键）
  final String bookTitle;

  /// 书名的动态译文，可空
  ///
  /// 作品标题同样可能在进入阅读模式之后才译出来，[bookTitle] 只是当时的快照，
  /// 顶部栏就会一直是日文。它只用于显示：位置键仍用原始 [bookTitle]，
  /// 否则译文一到键就变，上次读到的位置会丢。
  final String Function()? localizeBookTitle;

  /// 后台是否还有译文在排队，可空
  ///
  /// 阅读页本身不认识翻译，这里只问一句"现在还在译吗"：在译时顶栏章名旁边
  /// 挂一个小提示，读者知道日文不是翻不出来了，只是还没轮到，不会反复退出重进。
  /// 必须可重复调用且无副作用。
  final bool Function()? isTranslating;

  /// 顶栏翻译状态的一句话说明，可空
  ///
  /// 只挂一个「翻译中」，读者分不出还要等几秒还是几分钟；翻译侧能报出待译段数、
  /// 额度的下一批等待与剩余额度，交给它组织成一句话。同样必须可重复调用且
  /// 无副作用：阅读页每秒问一次，用于更新等待秒数
  final String Function()? translateStatus;

  /// 章节列表
  final List<ReaderChapter> chapters;

  /// 初始章节序号
  final int initialChapterIndex;

  /// 自定义关键词高亮服务（与编辑器共用同一份配置）
  final CustomHighlightService? customHighlightService;

  /// 大纲节点关键词服务（与编辑器共用同一份索引）
  ///
  /// 阅读模式没有修饰键与工具栏开关，节点关键词始终参与着色，
  /// 与写作页开启关键词高亮后的正文观感保持一致。
  final OutlineKeywordService? outlineKeywordService;

  /// 正文内容版本（例如译文陆续就绪）
  ///
  /// 通知到来时就地重跑当前章的 [ReaderChapter.localize] 并重新分页，
  /// 不必退出重进阅读模式；为空表示正文不会变，不订阅。
  final Listenable? contentRevision;

  /// 是否续读上次位置
  ///
  /// 为真时进入即落回上次读到的章节与段落，并在翻页/退出时记录位置；
  /// 作品页之类的只读预览不参与，避免与工作区里的阅读进度互相覆盖。
  final bool restoreProgress;

  @override
  ConsumerState<ReadingModePage> createState() => _ReadingModePageState();
}

class _ReadingModePageState extends ConsumerState<ReadingModePage>
    with WidgetsBindingObserver {
  /// 正文左右留白
  static const double _horizontalPadding = 20;

  /// 正文顶部留白：不留白，正文自 SafeArea 顶部铺排
  static const double _topPadding = 0;

  /// 页面底部不可见的 UI 占位区域：正文排到该区域上沿即止，
  /// 永不越过，页码安放在这块区域内，因此不会压到正文
  static const double _bottomSafeArea = 28;

  /// 正文底部留白：等于底部不可见区域高度
  static const double _bottomPadding = _bottomSafeArea;

  /// 页码距页面底部距离（在底部不可见区域内上移，不贴底）
  static const double _pageNumberBottomOffset = 10;

  /// 页码字号：放大以便看清
  static const double _pageNumberFontSize = 14;

  /// 行分隔线高度
  ///
  /// 与编辑器保持一致：每段正文后额外占 1 像素，分页时按块累加。
  static const double _separatorHeight = 1;

  /// 已加载章节的原始正文（按章节序号缓存）
  ///
  /// 存的是**未加工**的原文：译文陆续就绪时只需对这份原文重新跑一遍
  /// [ReaderChapter.localize]，不用重新联网取正文。当前展示正文见 [_content]。
  final Map<int, String> _rawContentCache = <int, String>{};

  /// 正文缓存最多留几章
  ///
  /// 一章正文几十 KB，整本通读会一直往上涨；只留最近读过的几章，
  /// 前后翻页通常还在窗口内，翻远了再读一次也不亏。
  static const int _rawCacheLimit = 8;

  /// 正文缓存的访问顺序（最新写的在末尾），超出上限时从头部淘汰
  final List<int> _rawCacheOrder = <int>[];

  /// 正在预取正文的章节序号，避免同一章被重复请求
  final Set<int> _prefetching = <int>{};

  /// 相邻章节预取的延迟定时器
  Timer? _prefetchTimer;

  /// 正文内容版本通知的合并定时器
  ///
  /// 后台翻译按批通知，一批几段会连着来好几次；这里合并成一次重排，
  /// 避免章节分页在短时间内反复重算、页面来回跳。
  Timer? _contentRevisionTimer;

  late final PageController _pageController;

  int _chapterIndex = 0;

  /// 当前章正文，null 表示正在加载
  String? _content;

  /// 当前章高亮范围（整章解析一次）
  List<HighlightRange> _ranges = const <HighlightRange>[];

  /// 当前章按换行拆出的段落与其在全文中的起始偏移
  List<String> _paragraphs = const <String>[];
  List<int> _paragraphStarts = const <int>[];

  /// 分页结果
  List<ReaderPageSlice> _pages = const <ReaderPageSlice>[];

  /// 上一次分页所依据的参数指纹，变化时重新分页
  String _paginationSignature = '';

  /// 上一次分页时用的章标题
  ///
  /// 章标题占首屏高度，原文与译文字数不同、换行不同，排版会跟着变；
  /// 译文到位后标题变了就必须重新分页，这里记着当前已排版的标题。
  String _lastPaginatedTitle = '';

  /// 上一次重建时顶栏书名显示的文字，用来发现书名译文到位
  String _lastBookTitle = '';

  /// 上一次重建时后台是否还在翻译，用来在译文排空后收起顶栏提示
  bool _lastTranslating = false;

  /// 顶栏翻译状态文案（待译段数、额度等待、剩余额度）
  ///
  /// 翻译进展本身有 revision 通知，但「还要等几秒」只是随时间流逝变化，
  /// 没有通知可听，所以这段文案由定时器按秒刷新
  String _translateStatusText = '翻译中';

  /// 翻译状态文案的刷新定时器
  Timer? _translateStatusTimer;

  int _pageIndex = 0;

  /// 阅读位置持久化实例（仅在开启续读时读写）
  SharedPreferences? _prefs;

  /// 分页完成后待落位的段落序号（null 表示无需恢复）
  int? _restoreParagraph;

  /// 进度跳转的目标章序号与章内比例（null 表示没有待跳转的进度）
  ///
  /// 目标章还没分页时拿不到真实页数，只能先记住章内比例，
  /// 等 [_ensurePaginated] 分出页之后按段落换算出页码。
  int? _restoreRatioChapter;
  double? _restoreRatio;

  /// 已读完的章节序号：读到本章最后一页即算读完，目录里据此区分读过与没读
  final Set<int> _readChapters = <int>{};

  bool _loading = true;

  /// 当前章正文是否取失败：失败时正文区给可点重试的提示，
  /// 与「这章确实没有内容」区分开
  bool _loadFailed = false;

  /// 顶部栏是否显示
  bool _chromeVisible = false;

  /// 分页完成后是否停在最后一页正文（用于「上一章」回退）
  bool _pendingChapterEnd = false;

  /// 换章请求序号：只有序号最新的一次加载允许落地，避免并发换章互相覆盖
  int _loadRequestId = 0;

  /// 语音朗读服务
  final ReaderTtsService _tts = ReaderTtsService();

  /// 听书模式是否开启
  bool _ttsEnabled = false;

  /// 是否正在朗读
  bool _ttsPlaying = false;

  /// 当前朗读段落序号（用于段落选中态，null 表示无朗读锚点）
  int? _speakingParagraph;

  /// 下一段待读的段落序号
  int _ttsCursor = 0;

  /// 分页还没完成时先记下要显形的段落，分页后落到它所在的页
  int? _pendingRevealParagraph;

  /// 听书控制条是否可见（听书开启且顶栏可见）
  bool get _ttsBarVisible => _ttsEnabled && _chromeVisible;

  /// 根节点 Key：长按后把屏幕坐标换算成浮层坐标
  final GlobalKey _rootKey = GlobalKey();

  /// 阅读页根焦点：键盘翻页依赖该节点持有焦点
  final FocusNode _rootFocusNode = FocusNode(debugLabel: 'reading_mode_root');

  /// 长按选中的段落序号（null 表示没有选中）
  int? _selectedParagraph;

  /// 长按位置（浮层定位锚点，Stack 局部坐标）
  Offset _selectionAnchor = Offset.zero;

  /// 段落浮动栏是否可见
  bool _selectionBarVisible = false;

  /// 自定义高亮配置变更订阅（配置变化后重新解析高亮并重新分页）
  ProviderSubscription<int>? _customHighlightSubscription;

  /// 大纲关键词索引变更订阅（索引变化后重新解析高亮并重新分页）
  ProviderSubscription<int>? _outlineKeywordSubscription;

  @override
  void initState() {
    super.initState();
    _chapterIndex = widget.initialChapterIndex;
    _pageController = PageController();
    // 关键词索引变化（新增、改色、删除关键词或删除整个设定项）后，
    // 需要立即按新索引重新解析高亮并重新分页，不能等下一次进入阅读模式；
    // 索引变更经 Riverpod 通知，未注入服务的只读入口不订阅
    if (widget.outlineKeywordService != null) {
      _outlineKeywordSubscription = ref.listenManual(
        outlineKeywordProvider.select(
          (OutlineKeywordState snapshot) => snapshot.revision,
        ),
        (int? previous, int next) => _onKeywordIndexChanged(),
      );
    }
    // 自定义高亮词库变化（启用开关、增删改词条、改色）同样要重新解析高亮，
    // 否则停留在阅读页时改完配置回来看到的仍是旧高亮；配置变更经 Riverpod 通知。
    // 未注入服务的入口（如作品页只读预览）不订阅，避免空转拉取工作区状态
    if (widget.customHighlightService != null) {
      _customHighlightSubscription = ref.listenManual(
        customHighlightProvider.select(
          (CustomHighlightState snapshot) => snapshot.revision,
        ),
        (int? previous, int next) => _onKeywordIndexChanged(),
      );
    }
    // 退到后台时停止朗读，回到前台由用户自行继续
    WidgetsBinding.instance.addObserver(this);
    // 正文内容版本变化（译文陆续就绪）后当前章要就地换成中文，
    // 否则读到的仍是进入时抓到的日文，只能退出重进才看到译文
    widget.contentRevision?.addListener(_onContentRevision);
    // 语速与单章循环是本地持久化偏好，读到后刷新一次按钮状态
    _tts.loadPreferences().then((_) {
      if (mounted) setState(() {});
    });
    // 额度等待与剩余额度只随时间变化、不发通知，按秒读一次才报得出剩余秒数；
    // 没在翻译时回调里直接返回，不做任何计算
    if (widget.translateStatus != null) {
      _translateStatusTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => _refreshTranslateStatus(),
      );
    }
    // 续读：按上次位置切章，分页完成后由 [_ensurePaginated] 落到对应页
    if (widget.restoreProgress) _loadSavedPosition();
    // 已读章节与续读点无关，没开续读也要读出来给目录用
    _loadReadChapters();
    _loadChapter(_chapterIndex);
  }

  @override
  void didUpdateWidget(covariant ReadingModePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 切换书籍时关键词服务实例会变，需要重新绑定监听
    if (!identical(
      oldWidget.outlineKeywordService,
      widget.outlineKeywordService,
    )) {
      _outlineKeywordSubscription?.close();
      _outlineKeywordSubscription = null;
      if (widget.outlineKeywordService != null) {
        _outlineKeywordSubscription = ref.listenManual(
          outlineKeywordProvider.select(
            (OutlineKeywordState snapshot) => snapshot.revision,
          ),
          (int? previous, int next) => _onKeywordIndexChanged(),
        );
      }
    }
    if (!identical(
      oldWidget.customHighlightService,
      widget.customHighlightService,
    )) {
      _customHighlightSubscription?.close();
      _customHighlightSubscription = null;
      if (widget.customHighlightService != null) {
        _customHighlightSubscription = ref.listenManual(
          customHighlightProvider.select(
            (CustomHighlightState snapshot) => snapshot.revision,
          ),
          (int? previous, int next) => _onKeywordIndexChanged(),
        );
      }
    }
    // 换书或换入参时内容版本源可能变，重新绑定，避免继续监听旧的翻译服务
    if (!identical(oldWidget.contentRevision, widget.contentRevision)) {
      oldWidget.contentRevision?.removeListener(_onContentRevision);
      widget.contentRevision?.addListener(_onContentRevision);
    }
  }

  /// 关键词索引变化：触发重建，[_ensurePaginated] 会因版本号变化而重新分页
  void _onKeywordIndexChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void dispose() {
    _savePosition();
    _rootFocusNode.dispose();
    // 先摘掉内容版本监听与合并定时器，避免销毁后回调继续 setState
    widget.contentRevision?.removeListener(_onContentRevision);
    _contentRevisionTimer?.cancel();
    _contentRevisionTimer = null;
    _prefetchTimer?.cancel();
    _prefetchTimer = null;
    _translateStatusTimer?.cancel();
    _translateStatusTimer = null;
    _outlineKeywordSubscription?.close();
    _outlineKeywordSubscription = null;
    _customHighlightSubscription?.close();
    _customHighlightSubscription = null;
    WidgetsBinding.instance.removeObserver(this);
    _tts.dispose();
    _pageController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) return;
    // 退到后台可能直接被系统回收，先把当前阅读位置写下去
    _savePosition();
    if (!_ttsPlaying) return;
    // 退到后台或被其他应用覆盖时停止朗读，避免后台持续发声
    _tts.stop();
    if (!mounted) return;
    setState(() => _ttsPlaying = false);
  }

  /// 刷新顶栏的翻译状态文案
  ///
  /// 只在后台确实还有译文排队时才问翻译侧：队列空的时候顶栏本来就收起，
  /// 再算一遍没有意义
  void _refreshTranslateStatus() {
    if (!mounted || !_translating) return;
    final String? raw = widget.translateStatus?.call();
    final String next = raw == null || raw.trim().isEmpty ? '翻译中' : raw.trim();
    if (next == _translateStatusText) return;
    setState(() {
      _translateStatusText = next;
    });
  }

  /// 章名：优先取动态译文，没有译文才用构造时传入的标题
  String get _chapterTitle => _resolveChapterTitle(_chapterIndex);

  /// 取某章的章名
  ///
  /// 在线翻译的章标题在打开阅读模式时多半还没译出来，[ReaderChapter.title] 只是
  /// 那一刻的快照；这里每次重建都重新问一次，译文就绪后标题才会跟着变。
  /// 解析器由调用方提供，异常一律退回快照标题，别让标题把整页搞崩。
  String _resolveChapterTitle(int index) {
    if (index < 0 || index >= widget.chapters.length) return '';
    final ReaderChapter chapter = widget.chapters[index];
    final String Function()? resolve = chapter.localizeTitle;
    if (resolve == null) return chapter.title;
    try {
      final String title = resolve();
      return title.isEmpty ? chapter.title : title;
    } catch (_) {
      return chapter.title;
    }
  }

  /// 顶栏书名：优先动态译文，位置键仍用原始书名
  String get _bookTitle {
    final String Function()? resolve = widget.localizeBookTitle;
    if (resolve == null) return widget.bookTitle;
    try {
      final String title = resolve();
      return title.isEmpty ? widget.bookTitle : title;
    } catch (_) {
      return widget.bookTitle;
    }
  }

  /// 后台是否还有译文在排队
  bool get _translating => widget.isTranslating?.call() ?? false;

  @override
  Widget build(BuildContext context) {
    final Color background = ColorUtils.getEditorBackgroundColorForTheme(
      context,
    );
    return Scaffold(
      backgroundColor: background,
      // 阅读页本身没有内联输入框，弹窗/输入法的安全区由弹窗自己处理；
      // 若跟随键盘缩放，正文高度会变，段落编辑保存后分页会按键盘高度重排一次，
      // 键盘收起再重排时页码已落错位置（表现就是跳到不相关的一页）。
      resizeToAvoidBottomInset: false,
      // 阅读排版不随系统字体缩放变化，与编辑器正文保持一致
      body: MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.noScaling),
        child: Focus(
          focusNode: _rootFocusNode,
          autofocus: true,
          onKeyEvent: _handleKeyEvent,
          child: Stack(
            key: _rootKey,
            children: <Widget>[
              SafeArea(
                child: LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints constraints) {
                    final double contentWidth = math.max(
                      80.0,
                      constraints.maxWidth - _horizontalPadding * 2,
                    );
                    final double contentHeight = math.max(
                      80.0,
                      constraints.maxHeight - _topPadding - _bottomPadding,
                    );
                    _ensurePaginated(context, contentWidth, contentHeight);

                    return Stack(
                      children: <Widget>[
                        Positioned.fill(
                          child: _loading
                              ? const Center(child: CircularProgressIndicator())
                              : Stack(
                                  children: <Widget>[
                                    Positioned.fill(child: _buildPages(context)),
                                    // 正文取失败时给可点重试的提示：与「这章真没内容」
                                    // 分开说，否则读者会以为整本书是空的
                                    // 只让文字本身可点：整屏铺一层点击区会把
                                    // 左右三分之一的翻页手势一起吞掉
                                    if (_loadFailed)
                                      Center(
                                        child: GestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          onTap: _reloadCurrentChapter,
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 24,
                                              vertical: 12,
                                            ),
                                            child: Text(
                                              '正文加载失败，点按重试',
                                              textAlign: TextAlign.center,
                                              style: TextStyle(
                                                fontFamily:
                                                    SettingsService
                                                        .instance
                                                        .fontFamily,
                                                fontSize: 14,
                                                color: ColorUtils.getFontColorForTheme(
                                                  context,
                                                ).withValues(alpha: 0.6),
                                              ),
                                            ),
                                          ),
                                        ),
                                      )
                                    // 抓取失败或章节本身为空时正文区一片空白，
                                    // 读者分不清是在加载还是这章真没内容
                                    else if (_contentEmpty)
                                      Positioned.fill(
                                        child: IgnorePointer(
                                          child: Center(
                                            child: Text(
                                              '本章暂无正文',
                                              style: TextStyle(
                                                fontFamily:
                                                    SettingsService
                                                        .instance
                                                        .fontFamily,
                                                fontSize: 14,
                                                color: ColorUtils.getFontColorForTheme(
                                                  context,
                                                ).withValues(alpha: 0.5),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                        ),
                        // 页码固定在页面右侧的底部不可见区域内，正文不越过该区域；
                        // 点页码打开进度跳转面板，点击区只包住文字本身，
                        // 不铺满整屏，否则会把左右三分之一的翻页手势一起吞掉
                        // 听书控制条占据同一块底部区域时页码改由控制条显示，避免被盖住
                        if (!_ttsBarVisible && !_loading)
                          Positioned(
                            bottom: _pageNumberBottomOffset,
                            right: _horizontalPadding,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: _openJumpSheet,
                              child: Text(
                                _progressLabel,
                                style: TextStyle(
                                  fontFamily:
                                      SettingsService.instance.fontFamily,
                                  fontSize: _pageNumberFontSize,
                                  fontWeight: FontWeight.w500,
                                  height: 1.1,
                                  color: ColorUtils.getFontColorForTheme(
                                    context,
                                  ).withValues(alpha: 0.7),
                                ),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
              _buildTopBar(context, background),
              _buildTtsBar(context, background),
              _buildSelectionBar(context, background),
            ],
          ),
        ),
      ),
    );
  }

  /// 键盘翻页：左右方向键与翻页键，空格/回车前进
  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final LogicalKeyboardKey key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.pageUp) {
      _turnBack();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.space) {
      _turnForward();
      return KeyEventResult.handled;
    }
    // Home / End 跳到本章首页与末页
    if (key == LogicalKeyboardKey.home) {
      _jumpToPage(0);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.end) {
      _jumpToPage(_pages.length - 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 加载指定章节的正文
  Future<void> _loadChapter(int index, {bool keepJumpTarget = false}) async {
    final int target = index.clamp(0, widget.chapters.length - 1);
    final bool chapterChanged = target != _chapterIndex;
    // 除进度跳转外，任何换章都作废残留的跳转比例：
    // 留着它会让下一次进入该章时莫名其妙停在中间某页
    if (!keepJumpTarget) {
      _restoreRatioChapter = null;
      _restoreRatio = null;
    }
    // 换章请求可能并发发生（目录跳转 + 听书自动续章 + 快速翻页）：
    // 读文件是异步的，后发起的请求可能先返回，先发起的请求随后落地就会
    // 把界面和朗读推进到用户已经离开的章节。这里用序号保证只有最新请求生效
    final int requestId = ++_loadRequestId;
    // 换章后旧的朗读锚点与段落序号都失效，听书续读时由新章章首重新给锚点
    _speakingParagraph = null;
    _pendingRevealParagraph = null;
    // 长按选中的段落同样属于旧章，换章时收起浮动栏
    _selectedParagraph = null;
    _selectionBarVisible = false;
    String? raw = _rawContentCache[target];
    // 取正文失败与「这章本来没内容」在界面上都是空正文，但前者要能重试
    bool failed = false;
    if (raw == null) {
      setState(() {
        _loading = true;
        _loadFailed = false;
        _chapterIndex = target;
        _content = null;
        _pages = const <ReaderPageSlice>[];
        _paginationSignature = '';
      });
      try {
        raw = await widget.chapters[target].loadContent();
      } catch (_) {
        raw = '';
        failed = true;
      }
      // 原始正文单独存一份：译文陆续就绪时对它重新加工即可换出中文
      _cacheRawContent(target, raw);
    }
    // 已有更新的换章请求：本次结果作废，但仍保留上面的缓存写入
    if (!mounted || requestId != _loadRequestId) return;
    if (chapterChanged) {
      // 换章后段落序号全部作废：不重置的话，朗读会拿着旧章的段落下标
      // 去新章里续读，越界后直接跳章，甚至误报「全书已朗读完毕」
      _ttsCursor = 0;
      if (_ttsPlaying) {
        // 用户手动跳章时旧章的朗读必须立刻停下，否则新章页面上还在播
        // 上一章的内容；读完继续朗读由用户点播放或自动续章流程重新发起
        await _tts.stop();
        if (!mounted || requestId != _loadRequestId) return;
        _ttsPlaying = false;
      }
    }
    final String display = _localizeContent(target, raw);
    setState(() {
      _chapterIndex = target;
      _content = display;
      _loading = false;
      _loadFailed = failed;
      _pages = const <ReaderPageSlice>[];
      _paginationSignature = '';
      // 只有真换章才回到章首：目录里点当前正在读的章，位置应当留在原处
      if (chapterChanged) _pageIndex = 0;
    });
    // 首屏渲染稳定后再悄悄备好前后两章，翻过去就不用等读取
    _prefetchNeighbors(target);
  }

  /// 写入原始正文缓存，并按上限淘汰最久未读的章节
  void _cacheRawContent(int chapter, String raw) {
    _rawContentCache[chapter] = raw;
    _rawCacheOrder
      ..remove(chapter)
      ..add(chapter);
    while (_rawCacheOrder.length > _rawCacheLimit &&
        _rawCacheOrder.length > 1) {
      final int evicted = _rawCacheOrder.removeAt(0);
      // 正在读的这一章无论如何都留着，宁可多占一章内存
      if (evicted == _chapterIndex) {
        _rawCacheOrder.add(evicted);
        continue;
      }
      _rawContentCache.remove(evicted);
    }
  }

  /// 预取相邻章节正文
  ///
  /// 只取正文、不做加工：加工会顺带把段落送进翻译队列，那是翻译策略的事，
  /// 不该由阅读页代决定。取失败静默丢弃，翻过去时 [_loadChapter] 会再取一次。
  void _prefetchNeighbors(int chapter) {
    final List<int> targets = <int>[chapter + 1, chapter - 1]
        .where((int i) => i >= 0 && i < widget.chapters.length)
        // 只认调用方显式给出的无副作用入口：loadContent 可能顺带记进度、
        // 切翻译优先级，预取借用它就会把续读点和译文优先级一起带偏
        .where((int i) => widget.chapters[i].prefetchContent != null)
        .where((int i) => !_rawContentCache.containsKey(i))
        .where((int i) => !_prefetching.contains(i))
        .toList();
    if (targets.isEmpty) return;
    _prefetchTimer?.cancel();
    // 刚换章时先让首屏排版与落位跑完，别和当前章抢同一个读盘/网络
    _prefetchTimer = Timer(const Duration(milliseconds: 800), () {
      _prefetchTimer = null;
      _runPrefetch(targets);
    });
  }

  /// 串行执行预取：一章读完再读下一章，避免并发把当前页拖慢
  Future<void> _runPrefetch(List<int> targets) async {
    for (final int index in targets) {
      if (!mounted) return;
      if (_rawContentCache.containsKey(index)) continue;
      if (_prefetching.contains(index)) continue;
      final Future<String> Function()? loader =
          widget.chapters[index].prefetchContent;
      if (loader == null) continue;
      _prefetching.add(index);
      try {
        final String raw = await loader();
        // 页面已经退出就不再往缓存里塞，直接丢弃
        if (!mounted) return;
        _cacheRawContent(index, raw);
      } catch (_) {
        // 预取失败不影响正常阅读，翻到该章时会重新加载
      } finally {
        _prefetching.remove(index);
      }
    }
  }

  /// 正文取失败后的重试入口：丢掉该章缓存重新加载
  Future<void> _reloadCurrentChapter() async {
    if (_loading) return;
    if (_chapterIndex < 0 || _chapterIndex >= widget.chapters.length) return;
    _rawContentCache.remove(_chapterIndex);
    _rawCacheOrder.remove(_chapterIndex);
    await _loadChapter(_chapterIndex);
  }

  /// 把某章原始正文加工成展示正文
  ///
  /// 没有 [ReaderChapter.localize] 的章节（本地书籍、编辑器正文）原样返回；
  /// 加工函数抛异常时退回原始正文，不能让一次加工失败把整章变成空白。
  String _localizeContent(int chapter, String raw) {
    final String Function(String content)? localize =
        widget.chapters[chapter].localize;
    if (localize == null) return raw;
    try {
      return localize(raw);
    } catch (_) {
      return raw;
    }
  }

  /// 正文内容版本变化（例如译文陆续就绪）
  ///
  /// 后台翻译按批通知，短时间内可能连着来几次，这里合并一次再重排，
  /// 避免章节在几秒内被反复分页、页面来回跳。
  void _onContentRevision() {
    if (!mounted) return;
    _contentRevisionTimer?.cancel();
    _contentRevisionTimer = Timer(const Duration(milliseconds: 700), () {
      _contentRevisionTimer = null;
      _refreshCurrentChapterContent();
    });
  }

  /// 用原始正文重新加工当前章：正文或标题真有变化才重排，并停回原来看的那一段
  ///
  /// 章标题与书名同样跟着译文刷新：在线翻译的标题往往比正文晚到，只更新正文的话
  /// 标题会一直停在进入阅读模式那一刻的日文快照上。
  void _refreshCurrentChapterContent() {
    if (!mounted || _loading) return;
    if (_chapterIndex < 0 || _chapterIndex >= widget.chapters.length) return;
    final String? raw = _rawContentCache[_chapterIndex];
    if (raw == null) return;
    final ReaderChapter chapter = widget.chapters[_chapterIndex];
    if (chapter.localize == null && chapter.localizeTitle == null) return;
    final String display = _localizeContent(_chapterIndex, raw);
    final String title = _resolveChapterTitle(_chapterIndex);
    final String bookTitle = _bookTitle;
    // 正文或章标题变了要重新分页（标题高度也占首屏）；书名只影响顶栏，重画即可
    final bool repaginate = display != _content || title != _lastPaginatedTitle;
    final bool translating = _translating;
    if (!repaginate &&
        bookTitle == _lastBookTitle &&
        translating == _lastTranslating) {
      return;
    }
    final int anchor = _pages.isEmpty ? 0 : _firstParagraphOfPage(_pageIndex);
    setState(() {
      if (repaginate) {
        _content = display;
        _pages = const <ReaderPageSlice>[];
        _paginationSignature = '';
        _pendingRevealParagraph = anchor;
      }
      _lastBookTitle = bookTitle;
      _lastTranslating = translating;
    });
  }

  /// 听书开关：首次开启时准备引擎并从当前页首段开始朗读
  Future<void> _toggleTts() async {
    if (_ttsEnabled) {
      await _stopTts();
      return;
    }
    final bool ready = await _tts.ensureReady();
    if (!mounted) return;
    if (!ready) {
      SnackBarService.show(context, '当前设备没有可用的语音朗读引擎');
      return;
    }
    _tts.onComplete = _onParagraphSpoken;
    _tts.onError = _onTtsError;
    setState(() {
      _ttsEnabled = true;
      // 开启后先把控制条摆出来，方便立即暂停或切换循环
      _chromeVisible = true;
    });
    _speakFrom(_speakingParagraph ?? _firstParagraphOfPage(_pageIndex));
  }

  /// 关闭听书
  Future<void> _stopTts() async {
    _tts.onComplete = null;
    _tts.onError = null;
    await _tts.stop();
    if (!mounted) return;
    setState(() {
      _ttsEnabled = false;
      _ttsPlaying = false;
      _speakingParagraph = null;
      _pendingRevealParagraph = null;
    });
  }

  /// 播放/暂停：暂停后再播放从当前段落重新读起
  Future<void> _toggleTtsPlay() async {
    if (!_ttsEnabled) return;
    if (_ttsPlaying) {
      await _tts.stop();
      if (!mounted) return;
      setState(() => _ttsPlaying = false);
      return;
    }
    final bool ready = await _tts.ensureReady();
    if (!mounted) return;
    if (!ready) {
      // 引擎重新准备失败（系统繁忙等临时故障）：必须给出反馈，
      // 否则点播放毫无反应，用户会误以为按钮失灵
      SnackBarService.show(context, '语音朗读引擎暂不可用，请稍后重试');
      return;
    }
    _tts.onComplete = _onParagraphSpoken;
    _tts.onError = _onTtsError;
    _speakFrom(_speakingParagraph ?? _firstParagraphOfPage(_pageIndex));
  }

  /// 手动切换朗读段落
  Future<void> _skipTtsParagraph(int delta) async {
    if (!_ttsEnabled || _paragraphs.isEmpty) return;
    await _tts.stop();
    if (!mounted) return;
    final int base = _speakingParagraph ?? _ttsCursor;
    final int target = (base + delta).clamp(0, _paragraphs.length - 1);
    if (delta < 0 && target == base) {
      // 已经在章首：再往前没有内容，停留在原段落重读。
      // 否则会走到章节结束逻辑，按「上一段」反而跳去下一章开头朗读
      _speakFrom(target);
      return;
    }
    _speakFrom(target, direction: delta < 0 ? -1 : 1);
  }

  /// 单章循环开关
  Future<void> _toggleTtsLoop() async {
    await _tts.setLoopChapter(!_tts.loopChapter);
    if (mounted) setState(() {});
  }

  /// 语速档位切换
  Future<void> _cycleTtsRate() async {
    await _tts.cycleRate();
    if (mounted) setState(() {});
  }

  void _onTtsError(Object error) {
    if (!mounted) return;
    SnackBarService.show(context, '语音朗读出错：$error');
    _stopTts();
  }

  /// 一段读完：接着读下一段，读完本章交给 [_onChapterSpokenOut]
  void _onParagraphSpoken() {
    if (!mounted || !_ttsEnabled || !_ttsPlaying) return;
    _speakFrom(_ttsCursor + 1);
  }

  /// 本章读完：单章循环回章首，否则续读下一章，已是最后一章则结束
  void _onChapterSpokenOut() {
    if (!mounted || !_ttsEnabled) return;
    // 听书听到章末等同读完本章：目录里的已读与阅读进度要跟着走，
    // 否则纯听书场景永远不会留下已读记录
    _markChapterRead(_chapterIndex);
    if (_tts.loopChapter) {
      _pendingRevealParagraph = 0;
      _speakFrom(0);
      return;
    }
    if (_chapterIndex + 1 >= widget.chapters.length) {
      _stopTts();
      SnackBarService.show(context, '全书已朗读完毕');
      return;
    }
    _continueToNextChapter();
  }

  /// 续读下一章：正文与分页在下一帧才可用，届时从章首开始
  Future<void> _continueToNextChapter() async {
    final int target = _chapterIndex + 1;
    await _loadChapter(target);
    if (!mounted || !_ttsEnabled) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_ttsEnabled) return;
      // 等待加载期间用户可能手动跳章，那次请求会让本次续读作废；
      // 若不校验章节仍然一致，就会在用户新选的章节里突然开口朗读
      if (_chapterIndex != target) return;
      _pendingRevealParagraph = 0;
      _speakFrom(0);
    });
  }

  /// 朗读指定段落（自动跳过空行），朗读前把该段落所在页翻到眼前
  void _speakFrom(int paragraphIndex, {int direction = 1}) {
    if (!_ttsEnabled) return;
    if (_paragraphs.isEmpty) {
      // 章节正文还没加载完，等这一帧过去再试，避免读到上一章的残留段落
      if (_content == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_ttsEnabled) return;
          _speakFrom(paragraphIndex, direction: direction);
        });
        return;
      }
      _onChapterSpokenOut();
      return;
    }
    if (paragraphIndex >= _paragraphs.length) {
      // 读到本章最后一段之后：若继续 clamp 回最后一段，会反复朗读同一段而
      // 永远进不了章节结束分支，这里直接交给章节结束处理
      _ttsCursor = _paragraphs.length;
      _onChapterSpokenOut();
      return;
    }
    final int? target = _nextSpeakable(
      paragraphIndex < 0 ? 0 : paragraphIndex,
      direction,
    );
    if (target == null) {
      _onChapterSpokenOut();
      return;
    }
    _ttsCursor = target;
    setState(() {
      _speakingParagraph = target;
      _ttsPlaying = true;
    });
    _revealParagraph(target);
    _tts.speak(_paragraphs[target]);
  }

  /// 从 [from] 起沿 [direction] 找到第一个非空段落
  int? _nextSpeakable(int from, int direction) {
    int cursor = from;
    while (cursor >= 0 && cursor < _paragraphs.length) {
      if (_paragraphs[cursor].trim().isNotEmpty) return cursor;
      cursor += direction;
    }
    return null;
  }

  /// 把指定段落所在的页翻到眼前
  ///
  /// 分页还没完成时（刚切章）先记下来，由 [_ensurePaginated] 落位。
  void _revealParagraph(int paragraphIndex) {
    final int pageIndex = _pageIndexForParagraph(paragraphIndex);
    if (pageIndex < 0) {
      _pendingRevealParagraph = paragraphIndex;
      return;
    }
    _pendingRevealParagraph = null;
    if (pageIndex == _pageIndex) return;
    _pageIndex = pageIndex;
    if (_pageController.hasClients) _pageController.jumpToPage(pageIndex);
  }

  /// 段落所属页序号，找不到返回 -1
  int _pageIndexForParagraph(int paragraphIndex) {
    for (int i = 0; i < _pages.length; i++) {
      for (final ReaderBlock block in _pages[i].blocks) {
        if (block.paragraphIndex == paragraphIndex) return i;
      }
    }
    return -1;
  }

  /// 段落所属页序号，找不到时返回序号最近段落所在的页；全书无正文返回 -1
  ///
  /// 段落被编辑成空行后不会再有 block，精确查找会落空，这时按就近原则落位，
  /// 保证重新分页后不会停在原来的页码上看到另一段内容。
  int _pageIndexForParagraphOrNearest(int paragraphIndex) {
    int nearestPage = -1;
    int nearestDistance = 1 << 30;
    for (int i = 0; i < _pages.length; i++) {
      for (final ReaderBlock block in _pages[i].blocks) {
        if (block.paragraphIndex == paragraphIndex) return i;
        final int distance = (block.paragraphIndex - paragraphIndex).abs();
        if (distance < nearestDistance) {
          nearestDistance = distance;
          nearestPage = i;
        }
      }
    }
    return nearestPage;
  }

  /// 某页首段序号，无正文时返回 0
  int _firstParagraphOfPage(int pageIndex) {
    if (pageIndex < 0 || pageIndex >= _pages.length) return 0;
    final int index = _pages[pageIndex].firstParagraphIndex;
    return index < 0 ? 0 : index;
  }

  /// 手动翻页时暂停朗读，朗读锚点交还给新的可见页
  void _pauseForManualTurn() {
    if (!_ttsEnabled || !_ttsPlaying) return;
    _tts.stop();
    setState(() {
      _ttsPlaying = false;
      _speakingParagraph = null;
    });
  }

  /// 阅读位置在本地偏好中的键：按书名区分，同一本书下次进入可续读
  String get _positionKey => 'reading_mode_position_${widget.bookTitle}';

  /// 读取上次阅读位置
  ///
  /// 章节与本轮进入的章节一致时只等分页落位；不一致则切到该章再落位。
  /// 位置只是便利信息，读写异常时按原本的章首页开始，不影响阅读。
  Future<void> _loadSavedPosition() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      _prefs = prefs;
      final String? raw = prefs.getString(_positionKey);
      if (raw == null || raw.isEmpty) return;
      final List<String> parts = raw.split('|');
      if (parts.length != 2) return;
      final int? chapter = int.tryParse(parts[0]);
      final int? paragraph = int.tryParse(parts[1]);
      if (chapter == null || paragraph == null) return;
      if (chapter < 0 || chapter >= widget.chapters.length) return;
      if (!mounted) return;
      if (chapter != _chapterIndex) {
        _restoreParagraph = paragraph;
        await _loadChapter(chapter);
        return;
      }
      setState(() => _restoreParagraph = paragraph);
      _applyPendingRestore();
    } catch (_) {
      // 偏好读不出来就从章首开始
    }
  }

  /// 已分页完成时立即把阅读位置落到目标页
  ///
  /// 首帧分页通常早于偏好读取返回，此时 [_ensurePaginated] 因指纹未变不会重排，
  /// 需要在这里主动跳一次；分页还没完成就留着，等重排时再落位。
  void _applyPendingRestore() {
    final int? restore = _restoreParagraph;
    if (restore == null || _pages.isEmpty) return;
    final int page = _pageIndexForParagraphOrNearest(restore);
    _restoreParagraph = null;
    if (page < 0 || page == _pageIndex) return;
    setState(() => _pageIndex = page);
    if (_pageController.hasClients) _pageController.jumpToPage(page);
  }

  /// 记住当前阅读位置：章节序号 + 当前页首段落在整章中的序号
  ///
  /// 记段落而不是页码，改字号或换行高重新分页后仍能落回同一段。
  void _savePosition() {
    if (!widget.restoreProgress) return;
    if (_pages.isEmpty) return;
    final String value = '$_chapterIndex|${_firstParagraphOfPage(_pageIndex)}';
    final SharedPreferences? prefs = _prefs;
    if (prefs != null) {
      prefs.setString(_positionKey, value);
      return;
    }
    // 续读是异步读的，刚进阅读页就换章时偏好实例可能还没拿到，
    // 这时补一次异步获取再写，别把这一次位置直接丢掉
    _writePositionLazily(value);
  }

  /// 偏好实例还没拿到时补写一次阅读位置
  ///
  /// 位置只是便利信息，读写异常一律吞掉，不影响正常阅读。
  Future<void> _writePositionLazily(String value) async {
    try {
      final SharedPreferences loaded = await SharedPreferences.getInstance();
      _prefs = loaded;
      await loaded.setString(_positionKey, value);
    } catch (_) {
      // 写不进去就当没存过，下次从章首开始
    }
  }

  /// 已读章节在本地偏好中的键：按书名区分，同一本书再打开仍能看出读过哪些章
  String get _readChaptersKey => 'reading_mode_read_${widget.bookTitle}';

  /// 读取已读章节记录
  ///
  /// 只影响目录里的标记，读不出来就当没读过，不影响阅读。
  Future<void> _loadReadChapters() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      _prefs = prefs;
      final String? raw = prefs.getString(_readChaptersKey);
      if (raw == null || raw.isEmpty) return;
      final Set<int> loaded = <int>{};
      for (final String part in raw.split(',')) {
        final int? index = int.tryParse(part.trim());
        if (index == null) continue;
        // 章节数变少后旧记录会越界，越界的一律丢掉
        if (index < 0 || index >= widget.chapters.length) continue;
        loaded.add(index);
      }
      if (!mounted || loaded.isEmpty) return;
      setState(() {
        _readChapters
          ..clear()
          ..addAll(loaded);
      });
    } catch (_) {
      // 读不出来就当没读过，不影响阅读
    }
  }

  /// 读到本章最后一页时把本章记为已读
  ///
  /// 只认最后一页：中途离开的章仍算没读完，目录里不会误报已读。
  void _markChapterReadIfFinished() {
    if (!mounted) return;
    if (_pages.isEmpty) return;
    if (_pageIndex < _pages.length - 1) return;
    _markChapterRead(_chapterIndex);
  }

  /// 把指定章节记为已读（重复调用无副作用）
  ///
  /// 翻页到末页与听书读到章末都会走到这里，集中一处判断已读，避免两套判定打架。
  void _markChapterRead(int chapter) {
    if (!mounted) return;
    if (chapter < 0 || chapter >= widget.chapters.length) return;
    if (_readChapters.contains(chapter)) return;
    setState(() => _readChapters.add(chapter));
    _persistReadChapters();
  }

  /// 落盘已读章节（升序拼接，便于人工排查）
  void _persistReadChapters() {
    final List<int> sorted = _readChapters.toList()..sort();
    final String value = sorted.join(',');
    final SharedPreferences? prefs = _prefs;
    if (prefs != null) {
      prefs.setString(_readChaptersKey, value);
      return;
    }
    // 偏好实例还没拿到时补一次异步写，别把这次已读丢掉
    _writeReadChaptersLazily(value);
  }

  /// 偏好实例还没拿到时补写一次已读记录，异常一律吞掉
  Future<void> _writeReadChaptersLazily(String value) async {
    try {
      final SharedPreferences loaded = await SharedPreferences.getInstance();
      _prefs = loaded;
      await loaded.setString(_readChaptersKey, value);
    } catch (_) {
      // 写不进去就当没记过，不影响阅读
    }
  }

  /// 打开全书进度跳转面板
  ///
  /// 其他章节还没加载，拿不到真实总页数，滑块按「章等权 + 章内比例」估算位置；
  /// 真正落到哪一段由分页流程按比例换算。
  Future<void> _openJumpSheet() async {
    final int chapterCount = math.max(1, widget.chapters.length);
    final int pageCount = _pages.isEmpty ? 1 : _pages.length;
    final Color background = ColorUtils.getEditorBackgroundColorForTheme(
      context,
    );
    final Color color = ColorUtils.getFontColorForTheme(context);
    final Color accent = Theme.of(context).colorScheme.primary;
    final String fontFamily = SettingsService.instance.fontFamily;
    // 当前位置折成全书的 0~1：每章等权，章内按当前页序比例
    double value =
        ((_chapterIndex + (_pageIndex + 1) / pageCount) / chapterCount).clamp(
          0.0,
          1.0,
        );
    _hideSelectionBar();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: background,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheetState) {
            final int targetChapter = (value * chapterCount)
                .floor()
                .clamp(0, chapterCount - 1);
            final double inChapter = (value * chapterCount - targetChapter)
                .clamp(0.0, 1.0);
            final int percent = (value * 100).round();
            // 只报章号看不出跳去哪，顺手把目标章标题带出来
            final String targetTitle = _resolveChapterTitle(targetChapter);
            return SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Text(
                          '跳转',
                          style: TextStyle(
                            fontFamily: fontFamily,
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                            color: color,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '第 ${targetChapter + 1}/$chapterCount 章 · $percent%',
                          style: TextStyle(
                            fontFamily: fontFamily,
                            fontSize: 13,
                            color: color.withValues(alpha: 0.7),
                          ),
                        ),
                      ],
                    ),
                    // 目标章标题单独一行：确认跳的是哪一章，而不是只看到一个章号
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          targetTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: fontFamily,
                            fontSize: 14,
                            color: color.withValues(alpha: 0.85),
                          ),
                        ),
                      ),
                    ),
                    Slider(
                      value: value,
                      // 刻度按章数放大但封顶：长篇给上万格会把滑块画成一整条刻度线
                      divisions: math.min(400, chapterCount * 20),
                      activeColor: accent,
                      onChanged: (double next) =>
                          setSheetState(() => value = next),
                    ),
                    Row(
                      children: <Widget>[
                        TextButton(
                          onPressed: targetChapter <= 0
                              ? null
                              : () => setSheetState(
                                  () => value = (targetChapter - 1) /
                                      chapterCount,
                                ),
                          child: const Text('上一章'),
                        ),
                        TextButton(
                          onPressed: targetChapter >= chapterCount - 1
                              ? null
                              : () => setSheetState(
                                  () => value = (targetChapter + 1) /
                                      chapterCount,
                                ),
                          child: const Text('下一章'),
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: () => Navigator.of(sheetContext).pop(),
                          child: const Text('取消'),
                        ),
                        TextButton(
                          onPressed: () {
                            Navigator.of(sheetContext).pop();
                            _jumpToProgress(targetChapter, inChapter);
                          },
                          child: Text(
                            '跳转',
                            style: TextStyle(color: accent),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// 跳到指定章节的指定比例位置
  ///
  /// 目标就是当前章时按已分好的页直接落页；换章则先记下比例，交给分页落位
  /// 流程换算成页码，避免在没有分页数据时算出错误页。
  Future<void> _jumpToProgress(int chapter, double inChapter) async {
    if (chapter < 0 || chapter >= widget.chapters.length) return;
    _pauseForManualTurn();
    _hideSelectionBar();
    final double ratio = inChapter.clamp(0.0, 1.0);
    if (chapter == _chapterIndex) {
      if (_pages.isEmpty) return;
      final int target = ((_pages.length - 1) * ratio)
          .round()
          .clamp(0, _pages.length - 1);
      if (target != _pageIndex) {
        setState(() => _pageIndex = target);
        if (_pageController.hasClients) _pageController.jumpToPage(target);
        _savePosition();
        _markChapterReadIfFinished();
      }
      return;
    }
    _restoreRatioChapter = chapter;
    _restoreRatio = ratio;
    await _loadChapter(chapter, keepJumpTarget: true);
  }

  /// 页码与全书进度：本章页序 + 按章节等权估算的全书百分比
  ///
  /// 其他章节尚未加载，拿不到真实总页数；用「已读章节数 + 本章页内比例」
  /// 除以总章数给出近似值，读得越靠后越接近真实进度。
  String get _progressLabel {
    final int total = _pages.isEmpty ? 1 : _pages.length;
    final int chapterCount = math.max(1, widget.chapters.length);
    final double inChapter = (_pageIndex + 1) / total;
    final double overall = ((_chapterIndex + inChapter) / chapterCount)
        .clamp(0.0, 1.0);
    return '${_pageIndex + 1}/$total · ${(overall * 100).round()}%';
  }

  /// 当前章正文是否为空
  ///
  /// 抓取失败时 [loadContent] 会兜底返回空串，正文区只剩页码，
  /// 需要给一句说明；加载中不算空，避免闪一下提示。
  bool get _contentEmpty {
    final String? content = _content;
    // 取失败另有提示与重试入口，这里只表示「这章确实没内容」
    return !_loading &&
        !_loadFailed &&
        content != null &&
        content.trim().isEmpty;
  }

  /// 重新分页（仅在章节、尺寸或排版设置变化时执行）
  ///
  /// 分页为纯计算，在 build 阶段同步完成，保证第一帧就能拿到正确的页数；
  /// 页码变化后于帧末把 PageView 定位到目标页。
  void _ensurePaginated(
    BuildContext context,
    double contentWidth,
    double contentHeight,
  ) {
    final String? content = _content;
    if (content == null) return;

    final SettingsService settings = SettingsService.instance;
    final TextStyle bodyStyle = _bodyStyle(context);
    final TextStyle titleStyle = _titleStyle(context);
    final String title = _chapterTitle;
    final String signature = <String>[
      '$_chapterIndex',
      // 章标题参与首屏排版：原文与译文字数不同，标题换了必须重排
      title,
      '${content.length}',
      '${content.hashCode}',
      '${contentWidth.round()}',
      '${contentHeight.round()}',
      '${settings.fontFamily}|${settings.fontSize}|${settings.lineHeight}|${settings.letterSpacing}',
      '${settings.isBold}|${settings.isItalic}|${settings.isUnderline}',
      '${settings.showChapterTitle}|${settings.chapterTitleFontSize}|${settings.chapterTitleFontFamily}',
      '${settings.chapterTitleTopMargin}|${settings.isChapterTitleLeftAligned}',
      '${settings.showLineSeparator}|${settings.lineSeparatorStyle}|${settings.lineSeparatorOpacity}',
      '${settings.dialogueHighlightEnabled}|${Theme.of(context).brightness}',
      // 关键词索引变化（新增、改色、删除）后需重新解析高亮再分页
      '${widget.outlineKeywordService?.revision ?? -1}',
      // 自定义高亮词库同样参与着色，版本变化必须重排，否则改完词条/配色不生效
      '${widget.customHighlightService?.revision ?? -1}',
      _firstLineIndent,
    ].join('#');
    if (signature == _paginationSignature) return;
    _paginationSignature = signature;
    _lastPaginatedTitle = title;

    _ranges = _resolveRanges(context, content);
    final List<ReaderPageSlice> pages = ReaderPaginator.paginate(
      chapterTitle: title,
      content: content,
      ranges: _ranges,
      bodyStyle: bodyStyle,
      titleStyle: titleStyle,
      titleTopMargin: settings.chapterTitleTopMargin,
      showTitle: settings.showChapterTitle,
      maxWidth: contentWidth,
      pageHeight: contentHeight,
      showSeparator: settings.showLineSeparator,
      separatorHeight: _separatorHeight,
      firstLineIndent: _firstLineIndent,
      onParagraphsResolved: (List<int> starts) {
        _paragraphs = content.split('\n');
        _paragraphStarts = starts;
      },
    );
    _pages = pages;
    if (_pages.isEmpty) {
      // 当前分页器对空正文也会强制产出一页，这里只是防御未来分页策略变更：
      // 没有页时 clamp 的上界是 -1，页码会被算成异常值，后面的翻页落位也没有目标页。
      // 与 _jumpToPage 一样先判空返回，不要带着空页去 jumpToPage
      _pageIndex = 0;
      _pendingChapterEnd = false;
      return;
    }
    if (_pendingChapterEnd) {
      // 由「上一章」触发：分页完成后停在最后一页正文，而不是章首
      _pendingChapterEnd = false;
      _pageIndex = math.max(0, _pages.length - 1);
    }
    _pageIndex = _pageIndex.clamp(0, _pages.length - 1);

    // 续读落位：同一段落在重新分页后可能换了页码，按段落找回
    final int? restore = _restoreParagraph;
    if (restore != null) {
      final int restoredPage = _pageIndexForParagraphOrNearest(restore);
      if (restoredPage >= 0) _pageIndex = restoredPage;
      _restoreParagraph = null;
    }

    // 进度跳转落位：跳转时目标章还没分页，只记了章内比例，
    // 分页完成后按段落数把比例换算成段落下标，再找回它所在的页
    if (_restoreRatioChapter == _chapterIndex) {
      final double? ratio = _restoreRatio;
      _restoreRatioChapter = null;
      _restoreRatio = null;
      if (ratio != null && _paragraphs.isNotEmpty) {
        final int paragraph = (ratio * (_paragraphs.length - 1))
            .round()
            .clamp(0, _paragraphs.length - 1);
        final int ratioPage = _pageIndexForParagraphOrNearest(paragraph);
        if (ratioPage >= 0) _pageIndex = ratioPage;
      }
    }

    // 听书切章、段落编辑保存后重排：把等待落位的段落所在页翻出来。
    // 段落可能因编辑被清空而查不到，这时退到序号最近的段落，避免停在旧页码上。
    final int? reveal = _pendingRevealParagraph;
    if (reveal != null) {
      final int revealPage = _pageIndexForParagraphOrNearest(reveal);
      if (revealPage >= 0) _pageIndex = revealPage;
    }

    final int target = _pageIndex;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 落位这一帧之后再清锚点：中途若因尺寸/关键词变化再次分页，还能重新对位
      if (_pendingRevealParagraph == reveal) _pendingRevealParagraph = null;
      // 分页落位后补存一次位置：换章（目录跳转、听书续章、翻到章末）后页码常
      // 直接停在 0，PageView 的 onPageChanged 不会触发，续读点会留在上一章
      _savePosition();
      if (_pageController.hasClients &&
          _pageController.page?.round() != target) {
        _pageController.jumpToPage(target);
      }
      // 落位后已经在本章最后一页，说明这一章读完了，目录里记一下
      _markChapterReadIfFinished();
    });
  }

  /// 解析整章高亮范围：对话高亮、自定义关键词与大纲节点关键词，与编辑器同源
  List<HighlightRange> _resolveRanges(BuildContext context, String text) {
    final SettingsService settings = SettingsService.instance;
    final List<HighlightRange> ranges = <HighlightRange>[];

    if (settings.dialogueHighlightEnabled) {
      ranges.addAll(
        HighlightRangeResolver.parseDialogueRanges(
          text,
          ColorUtils.getDialogueHighlightColorForTheme(context),
          fontWeight: settings.highlightBoldEnabled ? FontWeight.bold : null,
        ),
      );
    }

    final CustomHighlightService? service = widget.customHighlightService;
    if (service != null && service.enabled) {
      // 字面量词条合并成一次前缀树扫描，避免词库大时把整章文本反复扫多遍
      final List<CustomHighlightItem> items = service.items;
      final List<List<HighlightRange>> perItem =
          List<List<HighlightRange>>.generate(
            items.length,
            (_) => <HighlightRange>[],
          );
      final List<String> keywords = <String>[];
      final List<int> slots = <int>[];
      final List<Color> colors = <Color>[];
      for (int i = 0; i < items.length; i++) {
        final CustomHighlightItem item = items[i];
        final Color color = ColorUtils.parseHex(item.colorHex);
        if (item.isRegex) {
          final RegExp? regex = CustomHighlightRegex.tryCompile(item.keyword);
          if (regex == null) continue;
          perItem[i] = HighlightRangeResolver.parseRegexRanges(
            text,
            regex,
            color,
          );
        } else if (item.keyword.isNotEmpty) {
          keywords.add(item.keyword);
          slots.add(i);
          colors.add(color);
        }
      }
      if (keywords.isNotEmpty) {
        final KeywordMultiMatcher matcher = KeywordMultiMatcher(keywords);
        for (final KeywordHit hit in matcher.findMatches(text)) {
          final int index = hit.pattern;
          perItem[slots[index]].add(
            HighlightRange(
              hit.start,
              hit.end,
              colors[index],
              HighlightRangeResolver.customKeywordPriority,
              fontWeight: settings.highlightBoldEnabled
                  ? FontWeight.bold
                  : null,
            ),
          );
        }
      }
      for (final List<HighlightRange> itemRanges in perItem) {
        if (itemRanges.isNotEmpty) ranges.addAll(itemRanges);
      }
    }

    _addOutlineKeywordRanges(text, ranges);
    return HighlightRangeResolver.mergeRanges(ranges);
  }

  /// 叠加大纲节点关键词着色
  ///
  /// 与编辑器一致：长词优先，命中区间互不重叠，字重略加粗以示强调。
  void _addOutlineKeywordRanges(String text, List<HighlightRange> ranges) {
    final OutlineKeywordService? service = widget.outlineKeywordService;
    if (service == null) return;

    final List<String> keywords = service.keywords.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    final List<({int start, int end})> accepted = <({int start, int end})>[];

    for (final keyword in keywords) {
      final OutlineKeywordEntry? entry = service.entryForKeyword(keyword);
      if (entry == null) continue;
      OutlineKeyword? binding;
      for (final item in entry.keywords) {
        if (item.keyword == keyword) {
          binding = item;
          break;
        }
      }
      if (binding == null) continue;

      final List<HighlightRange> matches =
          HighlightRangeResolver.parseKeywordRanges(
            text,
            keyword,
            binding.color,
            priority: HighlightRangeResolver.outlineKeywordPriority,
          );
      for (final match in matches) {
        final bool overlapped = accepted.any(
          (segment) => match.start < segment.end && match.end > segment.start,
        );
        if (overlapped) continue;
        accepted.add((start: match.start, end: match.end));
        // 阅读模式只做底色高亮，不叠加字重：分页按基础样式测量行宽，
        // 若渲染时加粗会让关键词所在行更宽、多折一行，页面高度超过可容纳区域，
        // 导致末行被页面底部裁掉（表现为正文被遮挡）
        ranges.add(
          HighlightRange(
            match.start,
            match.end,
            binding.color,
            HighlightRangeResolver.outlineKeywordPriority,
          ),
        );
      }
    }
  }

  /// 段首缩进前缀
  ///
  /// 编辑器里首行缩进有两种实现：写入两个全角空格，或由排版绘制视觉缩进。
  /// 后者的字符不在正文中，阅读模式按同样宽度在段首补两个全角空格复现，
  /// 保证段落外观与写作时一致。
  String get _firstLineIndent {
    final SettingsService settings = SettingsService.instance;
    if (!settings.isFirstLineIndentEnabled) return '';
    if (settings.isFullWidthSpaceIndentEnabled) return '';
    return '\u3000\u3000';
  }

  /// 正文样式：与编辑器 CodeEditorStyle 使用同一批设置
  TextStyle _bodyStyle(BuildContext context) {
    final SettingsService settings = SettingsService.instance;
    final Color color = ColorUtils.getFontColorForTheme(context);
    return TextStyle(
      fontFamily: settings.fontFamily,
      fontSize: settings.fontSize,
      height: settings.lineHeight,
      letterSpacing: settings.letterSpacing,
      color: color,
      fontWeight: settings.isBold ? FontWeight.bold : FontWeight.normal,
      fontStyle: settings.isItalic ? FontStyle.italic : FontStyle.normal,
      decoration: settings.isUnderline
          ? TextDecoration.underline
          : TextDecoration.none,
      decorationColor: color,
    );
  }

  /// 章节标题样式：与编辑器章节标题使用同一批设置
  TextStyle _titleStyle(BuildContext context) {
    final SettingsService settings = SettingsService.instance;
    return TextStyle(
      fontFamily: settings.chapterTitleFontFamily,
      fontSize: settings.chapterTitleFontSize,
      color: ColorUtils.getChapterTitleColorForTheme(context),
    );
  }

  /// 正文区域
  Widget _buildPages(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTapUp: (TapUpDetails details) {
        // 段落浮动栏打开时，先收起浮层与选中态，不触发翻页
        if (_selectionBarVisible || _selectedParagraph != null) {
          _hideSelectionBar();
          return;
        }
        final double width = MediaQuery.sizeOf(context).width;
        final double x = details.globalPosition.dx;
        if (x < width / 3) {
          _turnBack();
        } else if (x > width * 2 / 3) {
          _turnForward();
        } else {
          // 显隐顶栏后把焦点交回根节点，保证方向键/翻页键仍然生效
          setState(() => _chromeVisible = !_chromeVisible);
          _rootFocusNode.requestFocus();
        }
      },
      child: PageView.builder(
        controller: _pageController,
        // 翻页只靠点击/按键触发，禁用拖动抢占
        physics: const NeverScrollableScrollPhysics(),
        itemCount: _pages.length,
        onPageChanged: (int index) {
          setState(() {
            _pageIndex = index;
            // 翻页时若已停止朗读，把待读游标交还给新的可见页：
            // 否则暂停后点「上一段/下一段」会以旧区域的段落为基准跳转，
            // 把页面翻回用户已经离开的位置
            if (!_ttsPlaying) _ttsCursor = _firstParagraphOfPage(index);
          });
          _savePosition();
          // 翻到本章最后一页即视为读完，目录里给个已读标记
          _markChapterReadIfFinished();
        },
        itemBuilder: (BuildContext context, int index) =>
            _buildPage(context, index),
      ),
    );
  }

  /// 单页内容
  Widget _buildPage(BuildContext context, int index) {
    final ReaderPageSlice page = _pages[index];

    final SettingsService settings = SettingsService.instance;
    final TextStyle bodyStyle = _bodyStyle(context);
    final TextStyle titleStyle = _titleStyle(context);
    final TextAlign titleAlign = settings.isChapterTitleLeftAligned
        ? TextAlign.left
        : TextAlign.center;

    return SingleChildScrollView(
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.only(
        left: _horizontalPadding,
        right: _horizontalPadding,
        top: _topPadding,
        bottom: _bottomPadding,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (page.hasTitle && settings.showChapterTitle)
            Padding(
              padding: EdgeInsets.only(top: settings.chapterTitleTopMargin),
              child: Text(
                _chapterTitle,
                style: titleStyle,
                textAlign: titleAlign,
              ),
            ),
          for (final ReaderBlock block in page.blocks)
            _buildBlock(context, block, bodyStyle),
        ],
      ),
    );
  }

  /// 单个文本块
  Widget _buildBlock(
    BuildContext context,
    ReaderBlock block,
    TextStyle bodyStyle,
  ) {
    final SettingsService settings = SettingsService.instance;
    final String paragraph = block.paragraphIndex < _paragraphs.length
        ? _paragraphs[block.paragraphIndex]
        : '';
    final int start = block.start.clamp(0, paragraph.length);
    final int end = block.end.clamp(start, paragraph.length);
    String text = paragraph.substring(start, end);
    if (text.isEmpty) text = ReaderPaginator.blankLine;
    final int startOffset =
        (block.paragraphIndex < _paragraphStarts.length
            ? _paragraphStarts[block.paragraphIndex]
            : 0) +
        start;

    final Widget textWidget = Text.rich(
      TextSpan(
        style: bodyStyle,
        children: ReaderPaginator.buildSpans(
          text: text,
          startOffset: startOffset,
          ranges: _ranges,
          baseStyle: bodyStyle,
          // 只有段落首块带首行缩进
          indentPrefix: block.start == 0 ? _firstLineIndent : '',
          // 块首紧跟在句读标点之后时，首字符依然是句首
          leadAtStart:
              start == 0 ||
              SentenceLeadStyle.isBreakCodeUnit(
                paragraph.codeUnitAt(start - 1),
              ),
        ),
      ),
    );

    // 听书时当前朗读段落铺一层底色作为选中态；长按选中的段落同样铺底色。
    // 只画背景、不加内外边距与描边，分页测量不受影响，多行段落也是一整条连续底。
    final bool speaking =
        _ttsEnabled && block.paragraphIndex == _speakingParagraph;
    final bool selected = block.paragraphIndex == _selectedParagraph;
    final Color accent = Theme.of(context).colorScheme.primary;
    Widget bodyWidget = textWidget;
    if (speaking || selected) {
      bodyWidget = DecoratedBox(
        decoration: BoxDecoration(
          color: accent.withValues(alpha: speaking ? 0.16 : 0.12),
          borderRadius: BorderRadius.circular(4),
        ),
        child: textWidget,
      );
    }

    // 长按整段：选中该段并弹出浮动栏（编辑 / 从此处读）
    bodyWidget = GestureDetector(
      behavior: HitTestBehavior.translucent,
      onLongPressStart: (LongPressStartDetails details) {
        _showSelectionBar(block.paragraphIndex, details.globalPosition);
      },
      child: bodyWidget,
    );

    // 分隔线属于段落之间的元素：段落被分页切开时，续块不再画分隔线，
    // 否则页内实际高度会比分页测量多出一条线，累积后把末行顶出页面。
    if (!settings.showLineSeparator || block.end < paragraph.length) {
      return bodyWidget;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[bodyWidget, _buildLineSeparator(context, settings)],
    );
  }

  /// 行分隔线：与编辑器一样支持实线与虚线，透明度沿用设置
  Widget _buildLineSeparator(BuildContext context, SettingsService settings) {
    final Color color = ColorUtils.getFontColorForTheme(
      context,
    ).withValues(alpha: settings.lineSeparatorOpacity);
    final Widget line = settings.lineSeparatorStyle == 'dashed'
        ? CustomPaint(painter: _DashedLinePainter(color: color))
        : ColoredBox(color: color);
    return SizedBox(height: _separatorHeight, child: line);
  }

  /// 长按段落：选中该段并在长按位置弹出浮动栏
  void _showSelectionBar(int paragraphIndex, Offset globalPosition) {
    final RenderBox? box =
        _rootKey.currentContext?.findRenderObject() as RenderBox?;
    final Offset local = box == null
        ? globalPosition
        : box.globalToLocal(globalPosition);
    setState(() {
      _selectedParagraph = paragraphIndex;
      _selectionAnchor = local;
      _selectionBarVisible = true;
    });
  }

  /// 收起段落浮动栏并清掉选中态
  void _hideSelectionBar() {
    if (!_selectionBarVisible && _selectedParagraph == null) return;
    setState(() {
      _selectionBarVisible = false;
      _selectedParagraph = null;
    });
  }

  /// 段落浮动栏：编辑、从此处读
  ///
  /// 以浮层贴在长按位置上方（上方空间不足时贴到下方），不参与正文排版。
  Widget _buildSelectionBar(BuildContext context, Color background) {
    if (!_selectionBarVisible) return const SizedBox.shrink();
    const double barWidth = 300;
    const double barHeight = 48;
    final Size size = MediaQuery.sizeOf(context);
    final double left = (_selectionAnchor.dx - barWidth / 2).clamp(
      8.0,
      math.max(8.0, size.width - barWidth - 8),
    );
    final double top = _selectionAnchor.dy - barHeight - 10 >= 8
        ? _selectionAnchor.dy - barHeight - 10
        : _selectionAnchor.dy + 22;
    final Color color = ColorUtils.getFontColorForTheme(context);
    final Color accent = Theme.of(context).colorScheme.primary;

    Widget action({
      required IconData icon,
      required String label,
      required VoidCallback onTap,
    }) {
      return Expanded(
        child: InkWell(
          onTap: onTap,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(icon, size: 20, color: accent),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontFamily: SettingsService.instance.fontFamily,
                  fontSize: 15.5,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      );
    }

    // 只读章节（在线小说正文、只读预览）没有写回函数，改完只会提示
    // 「段落已修改」而正文并没有落盘，退出就丢，所以干脆不给编辑入口
    final bool editable = _chapterIndex >= 0 &&
        _chapterIndex < widget.chapters.length &&
        widget.chapters[_chapterIndex].saveContent != null;

    return Positioned(
      left: left,
      top: top,
      child: Material(
        color: background,
        elevation: 4,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: barWidth,
          height: barHeight,
          child: Row(
            children: <Widget>[
              if (editable) ...<Widget>[
                action(
                  icon: Icons.edit_outlined,
                  label: '编辑',
                  onTap: _editSelectedParagraph,
                ),
                SizedBox(
                  width: 0.5,
                  height: 22,
                  child: ColoredBox(color: color.withValues(alpha: 0.2)),
                ),
              ],
              action(
                icon: Icons.copy_rounded,
                label: '复制',
                onTap: _copySelectedParagraph,
              ),
              SizedBox(
                width: 0.5,
                height: 22,
                child: ColoredBox(color: color.withValues(alpha: 0.2)),
              ),
              action(
                icon: Icons.volume_up_rounded,
                label: '从此处读',
                onTap: _readFromSelectedParagraph,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 复制选中的段落：复制屏幕上看到的那一段（译文就绪时复制的是译文）
  Future<void> _copySelectedParagraph() async {
    final int? index = _selectedParagraph;
    if (index == null || index < 0 || index >= _paragraphs.length) {
      _hideSelectionBar();
      return;
    }
    final String text = _paragraphs[index];
    await Clipboard.setData(ClipboardData(text: text));
    ClipboardStateCache.markHasContent();
    _hideSelectionBar();
    if (mounted) SnackBarService.show(context, '已复制该段');
  }

  /// 编辑选中的段落：面板改完写回正文与章节文件
  ///
  /// 不再锚定在长按点附近，统一走公共输入弹窗：移动端与随机取名面板同款
  /// （贴底浮出、四周留白、圆角 14、elevation 4、随输入法整体上移、淡入）；
  /// trimInput 置否，保留段落原有的首尾空白（如首行缩进）。
  Future<void> _editSelectedParagraph() async {
    final int? index = _selectedParagraph;
    _hideSelectionBar();
    if (index == null || index >= _paragraphs.length) return;
    String? edited;
    await showInputDialog(
      context: context,
      title: '编辑第 ${index + 1} 段',
      hintText: '请输入段落内容',
      confirmText: '保存',
      initialValue: _paragraphs[index],
      maxLines: 6,
      allowEmpty: true,
      trimInput: false,
      onConfirm: (String value) async {
        edited = value;
        return null;
      },
    );
    if (!mounted || edited == null) return;
    await _replaceParagraph(index, edited!);
  }

  /// 用 [text] 替换当前章第 [index] 段，并写回章节文件
  ///
  /// 按换行重新拼装整章正文：分页器同样以 `\n` 拆段，改完立刻重新分页，
  /// 并把编辑后的段落翻到眼前。
  Future<void> _replaceParagraph(int index, String text) async {
    final String? content = _content;
    if (content == null) return;
    // 保存是异步的，期间用户可能已切到别的章节：缓存键与写盘目标都要用
    // 发起编辑时的章节号，否则会把这一章的内容写进另一章或污染其缓存
    final int chapter = _chapterIndex;
    final List<String> lines = content.split('\n');
    if (index >= lines.length || lines[index] == text) return;
    lines[index] = text;
    final String updated = lines.join('\n');

    // 文本变了，朗读锚点与段落序号都会失效：先把朗读状态收干净再停引擎，
    // 避免停止时触发的完成回调按旧游标继续读
    final bool wasPlaying = _ttsPlaying;
    setState(() {
      _content = updated;
      // 编辑后的正文不再回落到原始正文：若保留原文缓存，后续译文通知会用
      // 原文重新加工，把用户刚改的内容整章覆盖掉
      _rawContentCache.remove(chapter);
      _pages = const <ReaderPageSlice>[];
      _paginationSignature = '';
      _pendingRevealParagraph = index;
      _ttsPlaying = false;
      _speakingParagraph = null;
      _selectedParagraph = null;
      _selectionBarVisible = false;
    });
    if (wasPlaying) await _tts.stop();

    final Future<bool> Function(String content)? save =
        widget.chapters[chapter].saveContent;
    if (save == null) {
      // 停止朗读是异步的，期间页面可能已被销毁，提示前需确认仍挂载
      if (mounted) SnackBarService.show(context, '段落已修改');
      return;
    }
    bool ok;
    try {
      ok = await save(updated);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    if (!ok) {
      // 落盘失败：本页仍显示新文本供用户继续修改，但必须撤掉原文缓存，
      // 否则切走再回来会命中这份"看起来已保存"的缓存、不再读文件，
      // 用户会误以为修改已经生效
      _rawContentCache.remove(chapter);
    }
    SnackBarService.show(context, ok ? '段落已保存' : '段落已修改，但写入章节失败');
  }

  /// 从此处读：开启听书后从选中段落开始朗读
  Future<void> _readFromSelectedParagraph() async {
    final int? index = _selectedParagraph;
    _hideSelectionBar();
    // 选中后若发生重排（改字号、换主题、编辑段落），段落数可能变少，
    // 旧序号已越界，直接朗读会误触发"读完本章"的跨章推进
    if (index == null || index >= _paragraphs.length) return;
    if (!_ttsEnabled) {
      final bool ready = await _tts.ensureReady();
      if (!mounted) return;
      if (!ready) {
        SnackBarService.show(context, '当前设备没有可用的语音朗读引擎');
        return;
      }
      _tts.onComplete = _onParagraphSpoken;
      _tts.onError = _onTtsError;
      setState(() {
        _ttsEnabled = true;
        // 开启后把控制条摆出来，方便立即暂停或切换循环
        _chromeVisible = true;
      });
    }
    _speakFrom(index);
  }

  /// 听书控制条：上一段、播放/暂停、下一段、语速、单章循环
  ///
  /// 只在听书开启且顶部栏可见时出现（点屏幕中间可显隐），
  /// 以浮层方式贴在底部，不参与正文排版，不会压住页面文字。
  Widget _buildTtsBar(BuildContext context, Color background) {
    final Color color = ColorUtils.getFontColorForTheme(context);
    final Color accent = Theme.of(context).colorScheme.primary;
    final bool visible = _ttsBarVisible;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: IgnorePointer(
        ignoring: !visible,
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: Duration.zero,
          child: Material(
            color: background,
            elevation: visible ? 3 : 0,
            child: SafeArea(
              top: false,
              child: SizedBox(
                height: 56,
                child: Row(
                  children: <Widget>[
                    const SizedBox(width: 4),
                    IconButton(
                      onPressed: () => _skipTtsParagraph(-1),
                      icon: const Icon(Icons.skip_previous_rounded),
                      iconSize: 32,
                      color: color,
                      visualDensity: VisualDensity.compact,
                      tooltip: '上一段',
                    ),
                    IconButton(
                      onPressed: _toggleTtsPlay,
                      icon: Icon(
                        _ttsPlaying
                            ? Icons.pause_circle_filled_rounded
                            : Icons.play_circle_fill_rounded,
                      ),
                      iconSize: 40,
                      color: accent,
                      visualDensity: VisualDensity.compact,
                      tooltip: _ttsPlaying ? '暂停朗读' : '继续朗读',
                    ),
                    IconButton(
                      onPressed: () => _skipTtsParagraph(1),
                      icon: const Icon(Icons.skip_next_rounded),
                      iconSize: 32,
                      color: color,
                      visualDensity: VisualDensity.compact,
                      tooltip: '下一段',
                    ),
                    const Spacer(),
                    // 听书时页码挪到控制条上，同样点一下可以按进度跳转
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _openJumpSheet,
                      child: Text(
                        '${_pageIndex + 1}/${_pages.isEmpty ? 1 : _pages.length}',
                        style: TextStyle(
                          fontFamily: SettingsService.instance.fontFamily,
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: color.withValues(alpha: 0.6),
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _cycleTtsRate,
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 36),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(
                        '语速 · ${_tts.rateLabel}',
                        style: TextStyle(
                          fontFamily: SettingsService.instance.fontFamily,
                          fontSize: 14,
                          color: color.withValues(alpha: 0.8),
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: _toggleTtsLoop,
                      icon: Icon(
                        Icons.repeat_one_rounded,
                        size: 32,
                        color: _tts.loopChapter
                            ? accent
                            : color.withValues(alpha: 0.55),
                      ),
                      visualDensity: VisualDensity.compact,
                      tooltip: _tts.loopChapter ? '单章循环：开' : '单章循环：关',
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 顶部栏：返回、书名与章名、目录
  Widget _buildTopBar(BuildContext context, Color background) {
    final Color color = ColorUtils.getFontColorForTheme(context);
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: IgnorePointer(
        ignoring: !_chromeVisible,
        child: AnimatedOpacity(
          opacity: _chromeVisible ? 1 : 0,
          duration: Duration.zero,
          child: Material(
            color: background,
            elevation: _chromeVisible ? 2 : 0,
            child: SafeArea(
              bottom: false,
              child: SizedBox(
                height: 56,
                child: Row(
                  children: <Widget>[
                    IconButton(
                      iconSize: 28,
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: const Icon(Icons.arrow_back_rounded),
                      color: color,
                      tooltip: '退出阅读',
                    ),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            _bookTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: SettingsService.instance.fontFamily,
                              fontSize: 15.5,
                              fontWeight: FontWeight.w600,
                              color: color,
                            ),
                          ),
                          // 顶栏不再显示章名：章名会挤占这一行，把待译状态压到
                          // 只剩几个字。章名在页内标题和目录里都能看到，
                          // 这里整行让给翻译状态。
                          if (_translating)
                            Row(
                              children: <Widget>[
                                Icon(
                                  Icons.translate_rounded,
                                  size: 12,
                                  color: color.withValues(alpha: 0.45),
                                ),
                                const SizedBox(width: 4),
                                // 状态文案会带待译段数与等待秒数，能占满整行
                                Expanded(
                                  child: Text(
                                    _translateStatusText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontFamily:
                                          SettingsService.instance.fontFamily,
                                      fontSize: 11.5,
                                      color: color.withValues(alpha: 0.55),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                    // 排版入口移到目录面板标题行，顶栏只留听书与目录
                    IconButton(
                      iconSize: 28,
                      onPressed: _toggleTts,
                      icon: Icon(
                        _ttsEnabled
                            ? Icons.headphones_rounded
                            : Icons.headphones_outlined,
                      ),
                      color: _ttsEnabled
                          ? Theme.of(context).colorScheme.primary
                          : color,
                      tooltip: _ttsEnabled ? '关闭听书' : '听书',
                    ),
                    IconButton(
                      iconSize: 28,
                      onPressed: _openCatalog,
                      icon: const Icon(Icons.list_rounded),
                      color: color,
                      tooltip: '目录',
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 阅读排版：字号与行距就地可调，与编辑器正文共用同一份设置
  ///
  /// 改完立刻重新分页（分页指纹含字号与行高），并按段落找回当前阅读位置，
  /// 不必退出阅读模式去设置页里调。
  Future<void> _openTypographySheet() async {
    _hideSelectionBar();
    final Color background = ColorUtils.getEditorBackgroundColorForTheme(
      context,
    );
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: background,
      sheetAnimationStyle: AnimationStyle.noAnimation,
      builder: (BuildContext sheetContext) => _ReaderTypographySheet(
        onChanged: () {
          // 阅读页重新分页由排版指纹变化触发，这里只负责让它重建一次
          if (mounted) setState(() {});
        },
      ),
    );
  }

  /// 目录：快速切换章节
  void _openCatalog() {
    _hideSelectionBar();
    final Color background = ColorUtils.getEditorBackgroundColorForTheme(
      context,
    );
    final Color color = ColorUtils.getFontColorForTheme(context);
    // 打开目录直接落到当前章：长篇几百话，每次都从第一话开始往下滚太费劲。
    // 章节条目不固定高（章名过长会换行），这里用与条目一致的字体逐条量文本
    // 高度累加成偏移；量偏了也只是初始位置差一点，照样能手动滚。
    final ScrollController catalogController = ScrollController();
    // 长篇目录动辄几百话，靠滚动找章太低效：这里按章名即时过滤
    final TextEditingController catalogSearch = TextEditingController();
    String catalogQueryCache = '';
    List<int> catalogFiltered = const <int>[];
    List<int> filterCatalog(String raw) {
      final String query = raw.trim().toLowerCase();
      if (query == catalogQueryCache) return catalogFiltered;
      catalogQueryCache = query;
      if (query.isEmpty) {
        catalogFiltered = List<int>.generate(
          widget.chapters.length,
          (int i) => i,
        );
        return catalogFiltered;
      }
      final List<int> hits = <int>[];
      for (int i = 0; i < widget.chapters.length; i++) {
        // 用与条目一致的动态解析器：搜得到的文字就是列表里看到的文字
        if (_resolveChapterTitle(i).toLowerCase().contains(query)) {
          hits.add(i);
        }
      }
      catalogFiltered = hits;
      return hits;
    }

    final double catalogOffset = _catalogOffsetFor(
      _chapterIndex,
      MediaQuery.sizeOf(context).width,
    );
    // 面板首帧后才拿得到滚动位置，落到当前章要在那一帧之后
    void positionToCurrentChapter() {
      if (!catalogController.hasClients) return;
      final double max = catalogController.position.maxScrollExtent;
      catalogController.jumpTo(catalogOffset.clamp(0.0, max));
    }

    bool catalogPositioned = false;
    showModalBottomSheet<void>(
      sheetAnimationStyle: AnimationStyle.noAnimation,
      context: context,
      backgroundColor: background,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        if (!catalogPositioned) {
          catalogPositioned = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            if (catalogController.hasClients) {
              positionToCurrentChapter();
              return;
            }
            // 列表还没挂载（极端布局时序）时再多等一帧，别让定位落空
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              positionToCurrentChapter();
            });
          });
        }
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.7,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          '目录 · 第 ${_chapterIndex + 1}/${widget.chapters.length} 章',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: SettingsService.instance.fontFamily,
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                            color: color,
                          ),
                        ),
                      ),
                      // 读到哪儿一眼可见：已读章数随阅读推进累加
                      if (_readChapters.isNotEmpty)
                        Text(
                          '已读 ${_readChapters.length} 章',
                          style: TextStyle(
                            fontFamily: SettingsService.instance.fontFamily,
                            fontSize: 13,
                            color: color.withValues(alpha: 0.6),
                          ),
                        ),
                      const SizedBox(width: 6),
                      // 排版从顶栏挪到这里：顶栏要留给待译状态
                      IconButton(
                        iconSize: 22,
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(),
                        onPressed: () {
                          Navigator.of(sheetContext).pop();
                          // 目录面板收起后再开排版，避免两个底部弹层叠着
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (!mounted) return;
                            _openTypographySheet();
                          });
                        },
                        icon: const Icon(Icons.text_fields_rounded),
                        color: color,
                        tooltip: '排版',
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                // 搜索框常驻：不用先点开某个开关，拉下目录就能直接找章
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                  child: ValueListenableBuilder<TextEditingValue>(
                    valueListenable: catalogSearch,
                    builder:
                        (
                          BuildContext context,
                          TextEditingValue value,
                          Widget? child,
                        ) {
                          return TextField(
                            controller: catalogSearch,
                            textInputAction: TextInputAction.search,
                            style: TextStyle(
                              fontFamily: SettingsService.instance.fontFamily,
                              fontSize: 14,
                              color: color,
                            ),
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: '搜索章节名',
                              hintStyle: TextStyle(
                                fontFamily:
                                    SettingsService.instance.fontFamily,
                                fontSize: 14,
                                color: color.withValues(alpha: 0.45),
                              ),
                              prefixIcon: Icon(
                                Icons.search_rounded,
                                size: 20,
                                color: color.withValues(alpha: 0.6),
                              ),
                              prefixIconConstraints: const BoxConstraints(
                                minWidth: 34,
                                minHeight: 34,
                              ),
                              suffixIcon: value.text.isEmpty
                                  ? null
                                  : IconButton(
                                      iconSize: 18,
                                      padding: EdgeInsets.zero,
                                      visualDensity: VisualDensity.compact,
                                      constraints: const BoxConstraints(),
                                      onPressed: catalogSearch.clear,
                                      icon: const Icon(Icons.close_rounded),
                                      color: color.withValues(alpha: 0.6),
                                      tooltip: '清除',
                                    ),
                              suffixIconConstraints: const BoxConstraints(
                                minWidth: 34,
                                minHeight: 34,
                              ),
                              filled: true,
                              fillColor: color.withValues(alpha: 0.06),
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 10,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(20),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          );
                        },
                  ),
                ),
                Flexible(
                  child: ValueListenableBuilder<TextEditingValue>(
                    valueListenable: catalogSearch,
                    builder:
                        (
                          BuildContext context,
                          TextEditingValue value,
                          Widget? child,
                        ) {
                          final List<int> indices = filterCatalog(value.text);
                          if (indices.isEmpty) {
                            // 搜不到就明确说搜不到，别让用户对着一片空白以为列表没加载
                            return Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: 28,
                                horizontal: 16,
                              ),
                              child: Text(
                                '没有匹配「${value.text.trim()}」的章节',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontFamily:
                                      SettingsService.instance.fontFamily,
                                  fontSize: 14,
                                  color: color.withValues(alpha: 0.55),
                                ),
                              ),
                            );
                          }
                          return ListView.builder(
                            controller: catalogController,
                            itemCount: indices.length,
                            itemBuilder: (BuildContext context, int position) {
                              final int index = indices[position];
                              final bool current = index == _chapterIndex;
                              final bool read = _readChapters.contains(index);
                              // 用 InkWell + 自适应高度的文本替代 ListTile：
                              // 章节名过长时自动换行显示多行，高度随行数增长，不再被固定行高裁剪
                              return InkWell(
                                onTap: () {
                                  _pauseForManualTurn();
                                  _hideSelectionBar();
                                  Navigator.of(sheetContext).pop();
                                  if (index == _chapterIndex) return;
                                  // 切章后回到纯阅读状态，顶部功能条一并收起
                                  setState(() => _chromeVisible = false);
                                  _loadChapter(index);
                                },
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 14,
                                  ),
                                  child: Text(
                                    _resolveChapterTitle(index),
                                    softWrap: true,
                                    style: TextStyle(
                                      height: 1.4,
                                      fontFamily:
                                          SettingsService.instance.fontFamily,
                                      fontSize: 15.5,
                                      // 读过的章标题淡一档，不用读完记不住读到哪
                                      color: current
                                          ? Theme.of(
                                              context,
                                            ).colorScheme.primary
                                          : read
                                          ? color.withValues(alpha: 0.55)
                                          : color,
                                      fontWeight: current
                                          ? FontWeight.w600
                                          : FontWeight.normal,
                                    ),
                                  ),
                                ),
                              );
                            },
                          );
                        },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ).whenComplete(() {
      // 面板关闭动画收尾时列表可能还在读滚动位置，下一帧再释放控制器
      Future<void>.delayed(const Duration(milliseconds: 16), () {
        catalogController.dispose();
        catalogSearch.dispose();
      });
    });
  }

  /// 估算目录中第 [index] 章之前的条目总高度
  ///
  /// 条目高度随章名换行数变化，用与条目一致的字体、行高逐条量文本高度，
  /// 加上上下各 14 的竖直内边距累加。只用于打开目录时的初始滚动位置。
  double _catalogOffsetFor(int index, double width) {
    if (index <= 0) return 0;
    final double textWidth = math.max(40.0, width - 32);
    final String fontFamily = SettingsService.instance.fontFamily;
    double offset = 0;
    final int end = math.min(index, widget.chapters.length);
    for (int i = 0; i < end; i++) {
      final TextPainter painter = TextPainter(
        text: TextSpan(
          text: _resolveChapterTitle(i),
          style: TextStyle(
            height: 1.4,
            fontFamily: fontFamily,
            fontSize: 15.5,
          ),
        ),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      )..layout(maxWidth: textWidth);
      offset += painter.height + 28;
      painter.dispose();
    }
    return offset;
  }

  /// 跳转到本章指定页
  ///
  /// 仅用于 Home / End 快速定位，不触发章节切换，供键盘操作使用。
  void _jumpToPage(int index) {
    if (_pages.isEmpty) return;
    _hideSelectionBar();
    _pauseForManualTurn();
    final int target = index.clamp(0, _pages.length - 1);
    _pageController.jumpToPage(target);
  }

  /// 上一页：首页时回到上一章的最后一页
  void _turnBack() {
    _hideSelectionBar();
    _pauseForManualTurn();
    if (_pageIndex > 0) {
      _pageController.jumpToPage(_pageIndex - 1);
      return;
    }
    if (_chapterIndex == 0) {
      SnackBarService.show(context, '已经是第一章');
      return;
    }
    _loadChapterWithEnd(_chapterIndex - 1);
  }

  /// 下一页：本章最后一页时直接进入下一章，无下一章则不翻页
  void _turnForward() {
    _hideSelectionBar();
    _pauseForManualTurn();
    if (_pageIndex < _pages.length - 1) {
      _pageController.jumpToPage(_pageIndex + 1);
      return;
    }
    if (_chapterIndex + 1 >= widget.chapters.length) {
      SnackBarService.show(context, '已经是最后一章');
      return;
    }
    _loadChapter(_chapterIndex + 1);
  }

  /// 加载上一章并停在最后一页正文
  ///
  /// 分页在下一帧的布局阶段完成，因此这里只置标记，由分页逻辑落位页码。
  Future<void> _loadChapterWithEnd(int index) async {
    _pendingChapterEnd = true;
    // _loadChapter 会把自己的序号作为最新请求号，所以本次请求号是它的下一个
    final int requestId = _loadRequestId + 1;
    await _loadChapter(index);
    if (!mounted || requestId != _loadRequestId) {
      // 这次回退已被新的换章请求取代：撤掉章末标记，
      // 否则之后任何一次重新分页都会把页码错误地落到最后一页
      _pendingChapterEnd = false;
    }
  }
}

/// 阅读排版面板：字号与行距的就地调节
///
/// 读写都落在 [SettingsService]，与编辑器正文、设置页外观分组共用同一份配置；
/// 每改一次都回调 [onChanged]，让阅读页立即按新排版重新分页。
class _ReaderTypographySheet extends StatefulWidget {
  const _ReaderTypographySheet({required this.onChanged});

  /// 排版变更回调（阅读页据此重建并重新分页）
  final VoidCallback onChanged;

  @override
  State<_ReaderTypographySheet> createState() => _ReaderTypographySheetState();
}

class _ReaderTypographySheetState extends State<_ReaderTypographySheet> {
  /// 字号可调范围（与编辑器字号下拉档位一致）
  static const double _minFontSize = 12;
  static const double _maxFontSize = 48;

  /// 行距可调范围（倍数）
  static const double _minLineHeight = 1.0;
  static const double _maxLineHeight = 3.0;

  /// 行距步长
  static const double _lineHeightStep = 0.1;

  SettingsService get _settings => SettingsService.instance;

  void _apply(VoidCallback change) {
    change();
    setState(() {});
    widget.onChanged();
  }

  void _changeFontSize(double delta) {
    final double next = (_settings.fontSize + delta)
        .clamp(_minFontSize, _maxFontSize)
        .toDouble();
    if (next == _settings.fontSize) return;
    _apply(() {
      unawaited(_settings.updateFontSize(next));
    });
  }

  void _changeLineHeight(double delta) {
    // 先按步长取一位小数，避免 1.8000000000000003 这类浮点尾巴越调越偏
    final double next = double.parse(
      (_settings.lineHeight + delta).toStringAsFixed(1),
    );
    if (next < _minLineHeight || next > _maxLineHeight) return;
    if (next == _settings.lineHeight) return;
    _apply(() {
      unawaited(_settings.updateLineHeight(next, debounce: true));
    });
  }

  void _restoreDefaults() {
    _apply(() {
      unawaited(_settings.updateFontSize(_settings.defaultFontSize));
      unawaited(_settings.updateLineHeight(_settings.defaultLineHeight));
    });
  }

  @override
  Widget build(BuildContext context) {
    final SettingsService settings = _settings;
    final Color color = ColorUtils.getFontColorForTheme(context);
    final Color accent = Theme.of(context).colorScheme.primary;
    final double fontSize = settings.fontSize;
    final double lineHeight = settings.lineHeight;
    final bool isDefault =
        fontSize == settings.defaultFontSize &&
        lineHeight == settings.defaultLineHeight;

    Widget stepper({
      required String label,
      required String value,
      required VoidCallback? onMinus,
      required VoidCallback? onPlus,
    }) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 56,
              child: Text(
                label,
                style: TextStyle(
                  fontFamily: settings.fontFamily,
                  fontSize: 14,
                  color: color,
                ),
              ),
            ),
            IconButton(
              onPressed: onMinus,
              icon: const Icon(Icons.remove_rounded),
              color: color,
              tooltip: '减小$label',
            ),
            Expanded(
              child: Text(
                value,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: settings.fontFamily,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w600,
                  color: accent,
                ),
              ),
            ),
            IconButton(
              onPressed: onPlus,
              icon: const Icon(Icons.add_rounded),
              color: color,
              tooltip: '增大$label',
            ),
          ],
        ),
      );
    }

    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text(
              '阅读排版',
              style: TextStyle(
                fontFamily: settings.fontFamily,
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
          stepper(
            label: '字号',
            value: '${fontSize.round()}',
            onMinus: fontSize <= _minFontSize ? null : () => _changeFontSize(-1),
            onPlus: fontSize >= _maxFontSize ? null : () => _changeFontSize(1),
          ),
          stepper(
            label: '行距',
            value: lineHeight.toStringAsFixed(1),
            onMinus: lineHeight <= _minLineHeight
                ? null
                : () => _changeLineHeight(-_lineHeightStep),
            onPlus: lineHeight >= _maxLineHeight
                ? null
                : () => _changeLineHeight(_lineHeightStep),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 12, 8),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '与编辑器正文设置共用，改完立即重排',
                    style: TextStyle(
                      fontFamily: settings.fontFamily,
                      fontSize: 12,
                      color: color.withValues(alpha: 0.6),
                    ),
                  ),
                ),
                TextButton(
                  onPressed: isDefault ? null : _restoreDefaults,
                  child: const Text('恢复默认'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 虚线分隔线画笔
class _DashedLinePainter extends CustomPainter {
  const _DashedLinePainter({required this.color});

  final Color color;

  /// 单段实线长度
  static const double _dashWidth = 4;

  /// 间隔长度
  static const double _gapWidth = 3;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    double x = 0;
    while (x < size.width) {
      canvas.drawLine(
        Offset(x, size.height / 2),
        Offset(math.min(x + _dashWidth, size.width), size.height / 2),
        paint,
      );
      x += _dashWidth + _gapWidth;
    }
  }

  @override
  bool shouldRepaint(covariant _DashedLinePainter oldDelegate) =>
      oldDelegate.color != color;
}
