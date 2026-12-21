part of '../workspace_provider.dart';

/// 编辑器域 Mixin
///
/// 管理标签页、查找替换、全文搜索、自动保存、会话追踪、备份恢复等
/// 服务于小说编辑器与大纲编辑器的状态与操作。
///
/// 依赖 [BookDataMixin]：通过 `on WorkspaceStateBase, BookDataMixin` 约束，
/// 直接访问 currentBook / chapters / settingItems / saveChapterContent 等，
/// 并实现 [WorkspaceStateBase] 中声明的 [closeTab] 与
/// [saveChapterCursorPositionIfAny] 协调方法，供 [BookDataMixin] 反向调用。
mixin EditorMixin on WorkspaceStateBase, BookDataMixin {
  /// 已记录过的保存受阻原因（`标签页ID|原因`）
  ///
  /// 自动保存会周期性重试，同一标签的同一原因只记录一次，避免提示与日志被反复刷满
  final Set<String> _missingTargetReported = {};

  /// 最近一次保存被跳过时给用户的提示
  ///
  /// 保存被跳过（目标已删除、内容仍在载入、内容读取失败）时既不能写盘，
  /// 也不能清掉 isModified，只能把原因留给界面提示，否则用户会以为已经保存
  String? _saveBlockedNotice;

  /// 取出并清空保存被跳过的提示，避免同一条提示重复弹给用户
  String? consumeSaveBlockedNotice() {
    final notice = _saveBlockedNotice;
    _saveBlockedNotice = null;
    return notice;
  }

  /// 记录标签页对应的章节或设定项已不存在
  ///
  /// 该标签页的正文仍留在内存中，用户可手动复制；这里不写盘、也不清掉
  /// 未保存标记，避免界面上显示成「已保存」而让用户误以为内容已经落盘
  void _reportTabTargetMissing(EditorTab tab, String kind) {
    if (!_missingTargetReported.add('${tab.id}|$kind')) return;
    final message = '$kind已被删除，无法保存，内容仅保留在标签页「${tab.title}」中，请手动复制备份';
    _saveBlockedNotice = message;
    debugPrint('$message (${tab.id})');
  }

  /// 记录因内容尚未载入或读取失败而跳过的保存
  ///
  /// 这类原因是暂时状态，同一标签修好之前会反复命中：提示每次刷新，
  /// 但日志按「标签页 + 原因」去重，避免自动保存把日志刷满
  void _reportTabSaveBlocked(EditorTab tab, String reason) {
    final message = '「${tab.title}」$reason，本次未保存，内容仍保留在标签页中';
    _saveBlockedNotice = message;
    if (_missingTargetReported.add('${tab.id}|$reason')) {
      debugPrint('$message (${tab.id})');
    }
  }

  /// 判断标签页当前是否禁止保存，禁止时记录提示原因
  ///
  /// 内容仍在载入或读取失败时写盘会用空内容/半截内容覆盖原文件，
  /// 因此必须跳过，但跳过原因要交给界面提示用户
  bool _isTabSaveBlocked(EditorTab tab) {
    if (tab.isContentLoading) {
      _reportTabSaveBlocked(tab, '内容仍在载入');
      return true;
    }
    if (tab.loadErrorMessage != null) {
      _reportTabSaveBlocked(tab, '内容读取失败');
      return true;
    }
    return false;
  }

  // ================= 查找替换状态 =================

  /// 查找替换栏是否可见
  bool _isFindReplaceVisible = false;

  /// 查找文本
  String _findText = '';

  /// 替换文本
  String _replaceText = '';

  /// 大小写敏感
  bool _findCaseSensitive = false;

  /// 是否显示替换区域
  bool _showReplace = false;

  /// 匹配结果的数量上限
  ///
  /// 一个字的查找词在几十万字的书里能匹配出几万处，全部收进列表既吃内存，
  /// 又让编辑器每次刷新都去比对海量选区；保留前两万处已足够用户跳转定位
  static const int _maxFindMatches = 20000;

  /// 匹配结果列表（存储每个匹配的起始和结束偏移量）
  final List<TextSelection> _findMatches = [];

  /// 本次匹配是否因为命中上限而被截断
  bool _findMatchesTruncated = false;

  /// 当前匹配索引（在 _findMatches 中的位置，-1 表示无选中匹配）
  int _currentMatchIndex = -1;

  /// 查找起点（相对于文档全文的偏移量）
  ///
  /// 打开查找替换栏时记录编辑器光标位置，输入查找词后优先从该位置
  /// 向后定位首个匹配项，而不是每次都被拉回文件开头。
  int? _findAnchorOffset;

  /// 查找结果刷新的合并定时器
  ///
  /// 正文每敲一个字都会重建全部匹配；连续输入时把多次重建合并成一次，
  /// 避免每个按键都扫描一遍全文并触发整页重建。
  Timer? _findRefreshTimer;

  /// 挂起的查找更新是否来自关键词输入
  ///
  /// 关键词变化的合并刷新除了重算匹配，还要从查找起点重新定位并选中首个匹配；
  /// 而正文变化触发的合并刷新只重算匹配，靠该标记区分两种收尾动作。
  bool _pendingFindFromKeyword = false;

  // ================= 全文搜索状态 =================

  /// 全文搜索关键词
  String _globalSearchQuery = '';

  /// 全文搜索是否大小写敏感
  final bool _globalSearchCaseSensitive = false;

  /// 全文搜索是否同时搜索大纲文件
  bool _globalSearchIncludeOutlines = false;

  /// 全文搜索结果列表
  final List<GlobalSearchResult> _globalSearchResults = [];
  // 全文搜索结果可能上千条，getter 若每次 List.unmodifiable 都会整表复制，
  // 而列表项构建时会反复取值（每次 notifyListeners 重建 × 每个 item），开销是 O(n) 甚至 O(n²)；
  // 这里改为对同一个内部实例做零拷贝只读视图，赋值处改为 clear + addAll
  late final List<GlobalSearchResult> _globalSearchResultsView =
      UnmodifiableListView<GlobalSearchResult>(_globalSearchResults);

  /// 全文搜索是否正在进行
  bool _isGlobalSearching = false;

  /// 搜索结果修订号：命中列表与搜索状态变化的计数
  ///
  /// 命中列表原地 clear/addAll，且列表包装对象只创建一次、引用恒定，
  /// 切片订阅无法靠引用比较感知结果变化；需要跟随搜索结果的订阅方
  /// 把该值纳入切片，即可只在结果或搜索状态变化时重建
  int searchStamp = 0;
  // 全文搜索代际号：连续输入会并发触发多次搜索，
  // 旧搜索完成较晚时会把新结果覆盖成过期内容，这里用代际号丢弃过期结果
  int _globalSearchGeneration = 0;

  /// 等待内容加载完成的标签页（标签页ID -> 完成信号）
  ///
  /// 跳转到尚未加载内容的新标签页时，需等编辑器异步读取完章节内容后，
  /// 才能依据全文搜索记录的偏移量定位匹配位置，此表用于在加载完成时唤醒等待方。
  final Map<String, Completer<void>> _contentLoadWaiters = {};

  /// 等待内容就绪后再定位的搜索跳转
  ///
  /// 打开搜索结果时，若标签页内容尚未读取完成（超长章节读取或编辑器未挂载），
  /// 偏移量定位会落空，表现为点击结果"没反应"。这里记下待定位项，
  /// 在内容就绪回调中补做一次，标签页关闭时清理。
  final Map<String, ({GlobalSearchResult result, GlobalSearchMatchLine line})>
      _pendingSearchLocates = {};

  // ================= 多标签页状态 =================

  /// 当前选中的标签页索引
  int _currentTabIndex = -1;

  // ================= 自动保存状态 =================

  /// 自动保存防抖定时器
  Timer? _autoSaveTimer;

  // ================= 码字会话追踪器 =================

  /// 当前会话的字数统计追踪器，工作台初始化时创建
  WritingSessionTracker? _sessionTracker;

  /// 获取码字会话追踪器
  WritingSessionTracker? get sessionTracker => _sessionTracker;

  // ================= 字数统计通知 =================

  /// 字数/统计更新通知器
  ///
  /// 独立于 WorkspaceProvider 的全局 notifyListeners，编辑器内容变化时
  /// 仅通知底部状态栏等依赖字数的局部 UI 刷新，避免打字时高频触发
  /// 整棵工作台组件树重建。
  final ValueNotifier<int> wordCountNotifier = ValueNotifier<int>(0);

  /// 撤销/恢复可用状态通知器
  ///
  /// 与 [wordCountNotifier] 同理，独立于全局 notifyListeners，
  /// 仅通知顶部操作栏刷新撤销与恢复按钮的禁用态。
  final ValueNotifier<int> editHistoryNotifier = ValueNotifier<int>(0);

  /// 标签页保存状态通知器
  ///
  /// 自动保存每秒都会完成一次，把「未保存 → 已保存」的标记变化连同
  /// 章节字数一起刷新即可；若走全局 notifyListeners，编辑器会随之
  /// 每秒重建一次。这里改用独立通知器，只让状态栏与同步图标重建。
  final ValueNotifier<int> tabSavedStateNotifier = ValueNotifier<int>(0);

  // ================= Getters =================

  bool get isFindReplaceVisible => _isFindReplaceVisible;
  String get findText => _findText;
  String get replaceText => _replaceText;
  bool get findCaseSensitive => _findCaseSensitive;
  bool get showReplace => _showReplace;
  /// 对外只读视图：该 getter 在 build 与重绘判定中会被多次读取，
  /// 原先每次 List.unmodifiable 都会完整复制列表，这里改为零拷贝视图
  List<TextSelection> get findMatches => _findMatchesView;

  late final List<TextSelection> _findMatchesView =
      UnmodifiableListView<TextSelection>(_findMatches);

  int get currentMatchIndex => _currentMatchIndex;
  String get globalSearchQuery => _globalSearchQuery;
  bool get globalSearchIncludeOutlines => _globalSearchIncludeOutlines;
  List<GlobalSearchResult> get globalSearchResults => _globalSearchResultsView;
  bool get isGlobalSearching => _isGlobalSearching;

  /// 通知搜索结果已变化（命中列表或搜索状态更新后派发）
  ///
  /// 与 notifyDataChanged 区分：搜索结果不属于书籍数据，
  /// 不能让数据修订号跟着变化，否则每批命中到达都会重建目录与设定列表
  void notifySearchChanged() {
    searchStamp++;
    notifyChanged();
  }

  /// 查找替换栏显示时，编辑器需要预留的顶边距高度
  double get findReplaceBarPadding {
    if (!_isFindReplaceVisible) return 0.0;
    // 替换区域展开时高度更大（两行），收起时仅查找行（单行）
    return _showReplace ? 88.0 : 48.0;
  }

  /// 当前匹配的序号（从1开始，0表示尚未定位，显示为?）
  int get currentMatchDisplayIndex =>
      _findMatches.isEmpty || _currentMatchIndex < 0 ? 0 : _currentMatchIndex + 1;

  /// 总匹配数
  int get totalMatchCount => _findMatches.length;

  /// 匹配数量是否已达上限并被截断（界面可据此提示结果未列全）
  bool get findMatchesTruncated => _findMatchesTruncated;

  List<EditorTab> get openedTabs => _openedTabsView;

  late final List<EditorTab> _openedTabsView =
      UnmodifiableListView<EditorTab>(_openedTabs);

  int get currentTabIndex => _currentTabIndex;

  /// 获取当前选中的标签页
  EditorTab? get currentTab {
    if (_currentTabIndex >= 0 && _currentTabIndex < _openedTabs.length) {
      return _openedTabs[_currentTabIndex];
    }
    return null;
  }

  /// 是否有打开的标签页
  bool get hasOpenedTabs => _openedTabs.isNotEmpty;

  // ================= 查找替换方法 =================

  /// 获取当前标签页对应的查找替换目标
  ///
  /// 大纲编辑器标签页返回 [OutlineEditorState]（直接实现 [FindReplaceTarget]）；
  /// 小说编辑器标签页返回 [CodeLineFindReplaceTarget]（包装行编辑控制器）。
  FindReplaceTarget? get _currentFindReplaceTarget {
    final tab = currentTab;
    if (tab == null) return null;

    // 大纲编辑器标签页：直接使用编辑器状态作为查找替换目标
    if (tab.usesOutlineEditor) {
      final state = tab.editorKey.currentState;
      if (state is OutlineEditorState) return state;
      return null;
    }

    // 小说编辑器标签页：用适配器包装文本控制器
    if (tab.textController == null) return null;
    return CodeLineFindReplaceTarget(
      controller: tab.textController!,
      onScrollToSelection: () {
        final editorState = tab.editorKey.currentState;
        if (editorState is NovelEditorState) editorState.scrollToCursor();
      },
      onRequestFocus: () {
        final editorState = tab.editorKey.currentState;
        if (editorState is NovelEditorState) editorState.requestEditorFocus();
      },
    );
  }

  /// 当前编辑器是否持有输入焦点
  ///
  /// 用于在打开弹窗、切走焦点之前记录编辑器是否处于可插入状态。
  bool get currentEditorHasFocus {
    final state = currentTab?.editorKey.currentState;
    if (state is NovelEditorState) return state.hasEditorFocus;
    if (state is OutlineEditorState) return state.hasEditorFocus;
    return false;
  }

  /// 当前是否有可回插文本的输入位置
  ///
  /// 工具面板打开时会先抢走焦点，故不能只看「此刻是否聚焦」：
  /// 标题输入框与编辑器正文都登记过最近聚焦记录。
  bool get hasRecentEditorInput =>
      currentEditorHasFocus ||
      EditorFocusKeep.lastTitleFocus != null ||
      EditorFocusKeep.lastEditorFocus != null;

  /// 把输入焦点还给当前编辑器
  ///
  /// 用于顶部快捷键、左右抽屉等操作结束后恢复光标：
  /// 优先按最近一次聚焦的输入节点归还（标题优先于正文），
  /// 节点已卸载时退回编辑器自身的焦点入口。
  bool restoreEditorFocus() {
    if (EditorFocusKeep.titleIsMostRecent && EditorFocusKeep.restoreLastTitleFocus()) {
      return true;
    }
    if (EditorFocusKeep.restoreLastEditorFocus()) return true;
    final state = currentTab?.editorKey.currentState;
    if (state is NovelEditorState) {
      state.requestEditorFocus();
      return true;
    }
    if (state is OutlineEditorState) {
      state.requestEditorFocus();
      return true;
    }
    return false;
  }

  /// 把文本插入当前编辑器并恢复编辑器光标
  ///
  /// 用于弹窗关闭后回插正文：先写入文本再请求编辑器焦点，
  /// 没有可编辑的标签页时返回 false。
  bool insertTextToCurrentEditor(String text) {
    if (text.isEmpty) return false;
    final tab = currentTab;
    if (tab == null) return false;

    final state = tab.editorKey.currentState;
    if (state is NovelEditorState) {
      state.insertText(text);
      state.requestEditorFocus();
      return true;
    }
    if (state is OutlineEditorState) {
      state.insertPlainText(text);
      state.requestFocus();
      return true;
    }
    return false;
  }

  /// 把文本插入最近的输入位置（标题或正文）
  ///
  /// 工具面板弹层会先夺走焦点，此时判断插入目标要依据「最近一次聚焦」：
  /// 最近聚焦的是章节标题或大纲标题时写入标题，否则写入正文，
  /// 返回是否插入成功。
  bool insertTextToRecentInput(String text) {
    if (text.isEmpty) return false;
    final tab = currentTab;
    if (tab == null) return false;

    final state = tab.editorKey.currentState;
    if (EditorFocusKeep.titleIsMostRecent) {
      if (state is NovelEditorState && state.insertTextToTitle(text)) return true;
      if (state is OutlineEditorState && state.insertTextToTitle(text)) return true;
    }
    return insertTextToCurrentEditor(text);
  }

  /// 对小说编辑器标签页应用修改标记和字数统计更新
  ///
  /// 大纲编辑器标签页的修改标记和字数统计由 [OutlineEditorState.notifyContentChanged] 通过回调链处理，
  /// 此方法仅对拥有 textController 的标签页（小说编辑器）生效。
  void _applyTabModificationAndWordCount() {
    final tab = currentTab;
    if (tab == null || tab.textController == null) return;
    if (!tab.isModified) {
      tab.isModified = true;
      notifyTabModified(tab.id);
    }
    tab.updateWordCount();
    notifyWordCountUpdated();
  }

  /// 记录当前编辑器的光标位置作为查找起点
  ///
  /// 无可用选区时清空起点，后续匹配将回退到从文档开头查找。
  void _captureFindAnchor() {
    final selection = _currentFindReplaceTarget?.selection;
    _findAnchorOffset =
        selection != null && selection.isValid ? selection.extentOffset : null;
  }

  /// 打开查找替换栏
  /// [initialText] 初始查找文本（可选，如选中文字后打开）
  /// [showReplace] 是否展开替换区域（Ctrl+H 时为 true）
  void openFindReplace({String? initialText, bool showReplace = false}) {
    // 没有打开的标签页时，不打开查找面板
    if (!hasOpenedTabs) return;

    _isFindReplaceVisible = true;
    _showReplace = showReplace;

    final target = _currentFindReplaceTarget;

    // 记录打开面板时的光标位置，作为优先匹配的起点
    _captureFindAnchor();

    // 如果没有显式传入初始文本，尝试从编辑器选中区域获取
    String? searchText = initialText;
    if (target != null && (searchText == null || searchText.isEmpty)) {
      final sel = target.selection;
      // 选区偏移取自编辑器控制器，而文本可能刚被程序化改写（查找替换、备份恢复），
      // 旧偏移会越界取子串并抛 RangeError，先收敛到当前文本长度
      final int selStart = sel.start.clamp(0, target.text.length);
      final int selEnd = sel.end.clamp(0, target.text.length);
      if (sel.isValid && !sel.isCollapsed && selStart < selEnd) {
        // 仅处理单行选中（不包含换行符）
        final selectedText = target.text.substring(selStart, selEnd);
        if (!selectedText.contains('\n')) {
          searchText = selectedText;
        }
      }
    }

    if (searchText != null && searchText.isNotEmpty) {
      _findText = searchText;
      _performFind();
      // 如果是从编辑器选中区域获取的文本，定位到对应的匹配项索引
      if (initialText == null && _findMatches.isNotEmpty && target != null) {
        final sel = target.selection;
        if (sel.isValid && !sel.isCollapsed) {
          for (int i = 0; i < _findMatches.length; i++) {
            if (_findMatches[i].start == sel.start &&
                _findMatches[i].end == sel.end) {
              _currentMatchIndex = i;
              break;
            }
          }
        }
      }
    } else if (_findText.isNotEmpty) {
      _performFind();
    }

    // 已有查找词但尚未定位到匹配项时，从查找起点向后选中最近的匹配
    if (_currentMatchIndex < 0 && _findMatches.isNotEmpty) {
      _currentMatchIndex = _findFirstMatchIndexFromAnchor();
      _selectCurrentMatch();
    }

    notifyChanged();
  }

  /// 关闭查找替换栏
  void closeFindReplace() {
    _isFindReplaceVisible = false;
    // 关掉挂起的合并刷新，避免栏已关闭后仍白跑一次全文扫描
    _cancelFindRefreshTimer();
    _clearFindMatches();
    _findAnchorOffset = null;
    // 关闭后将焦点归还给编辑器
    requestEditorFocus();
    notifyChanged();
  }

  /// 刷新当前标签页的查找结果
  ///
  /// [resetIndex] 为 true 时重置索引为 -1（显示 ?），
  /// 用于标签页切换/打开等场景；false 时保留并校准索引，
  /// 用于文本内容变化（输入、粘贴、撤销等）
  void refreshFindIfVisible({bool resetIndex = false}) {
    if (!_isFindReplaceVisible || _findText.isEmpty) return;
    if (resetIndex) {
      // 低频场景（标签页切换、内容重新载入）：丢弃挂起的合并刷新，立即重算
      _cancelFindRefreshTimer();
      // 标签页切换或内容重新加载后，以当前光标位置重新确定查找起点
      _captureFindAnchor();
      _performFind();
      notifyChanged();
      return;
    }

    // 高频场景：正文每次变化都会走到这里（逐字输入、长按删除、撤销）。
    // 合并 120ms 内的多次请求，定时器到期时读取的是最新正文，
    // 结果与逐次重建一致，但把「全文扫描 + 整页重建」的次数
    // 从每键一次降到每 120ms 一次。
    if (_findRefreshTimer != null) return;
    // 正文变化只重算匹配，不再执行「选中首个匹配」那一步
    _pendingFindFromKeyword = false;
    _findRefreshTimer = Timer(const Duration(milliseconds: 120), () {
      _findRefreshTimer = null;
      if (!_isFindReplaceVisible || _findText.isEmpty) return;
      _rebuildMatches();
      notifyChanged();
    });
  }

  /// 立即应用尚未执行的合并刷新
  ///
  /// 查找导航与替换都基于当前的匹配列表工作，若此时仍有挂起的刷新，
  /// 必须先执行，否则会按旧正文的偏移量定位或替换。
  void _flushFindRefresh() {
    if (_findRefreshTimer == null) return;
    // 关键词挂起的刷新还带着「从查找起点选中首个匹配」的收尾动作，
    // 必须在定时器取消前记下来，否则导航会落在未选中的匹配列表上。
    final fromKeyword = _pendingFindFromKeyword;
    _cancelFindRefreshTimer();
    _pendingFindFromKeyword = false;
    if (!_isFindReplaceVisible || _findText.isEmpty) return;
    if (fromKeyword) {
      _performFind();
      if (_findMatches.isNotEmpty) {
        _currentMatchIndex = _findFirstMatchIndexFromAnchor();
        _selectCurrentMatch();
      }
      return;
    }
    _rebuildMatches();
  }

  /// 取消挂起的合并刷新
  void _cancelFindRefreshTimer() {
    _findRefreshTimer?.cancel();
    _findRefreshTimer = null;
  }

  /// 切换查找替换栏显示/隐藏
  void toggleFindReplace() {
    if (_isFindReplaceVisible) {
      closeFindReplace();
    } else {
      openFindReplace();
    }
  }

  /// 更新查找文本并执行搜索
  void updateFindText(String text) {
    // 从空文本开始输入时，以当前光标位置作为查找起点
    if (_findText.isEmpty && text.isNotEmpty) {
      _captureFindAnchor();
    }

    _findText = text;

    // 关键词被清空：立刻清掉旧匹配，无需再等合并窗口
    if (text.isEmpty) {
      _cancelFindRefreshTimer();
      _pendingFindFromKeyword = false;
      _findMatches.clear();
      _currentMatchIndex = -1;
      notifyChanged();
      return;
    }

    // 逐字输入关键词时，若每个按键都全文扫描一遍，
    // 长文档下的扫描开销会直接压在输入帧上。
    // 这里合并 120ms 内的连续输入，只按最终关键词扫描一次。
    _scheduleKeywordSearch();
    notifyChanged();
  }

  /// 关键词变化后的合并查找
  ///
  /// 到期时重算全部匹配，并从查找起点向后选中最近的匹配项，
  /// 避免每次都把视图拉回文件开头。
  void _scheduleKeywordSearch() {
    _cancelFindRefreshTimer();
    _pendingFindFromKeyword = true;
    _findRefreshTimer = Timer(const Duration(milliseconds: 120), () {
      _findRefreshTimer = null;
      _pendingFindFromKeyword = false;
      if (!_isFindReplaceVisible || _findText.isEmpty) return;
      _performFind();
      if (_findMatches.isNotEmpty) {
        _currentMatchIndex = _findFirstMatchIndexFromAnchor();
        _selectCurrentMatch();
      }
      notifyChanged();
    });
  }

  /// 更新替换文本
  void updateReplaceText(String text) {
    _replaceText = text;
  }

  /// 设置大小写敏感
  void setFindCaseSensitive(bool value) {
    // 切换后立即全量重算，挂起的合并刷新已无意义
    _cancelFindRefreshTimer();
    _pendingFindFromKeyword = false;
    _findCaseSensitive = value;
    _performFind();
    notifyChanged();
  }

  /// 设置替换区域显示状态
  void setShowReplace(bool value) {
    _showReplace = value;
    notifyChanged();
  }

  /// 根据查找起点，找到应优先选中的匹配项索引
  ///
  /// 返回包含查找起点或位于其后的第一个匹配的索引；
  /// 查找起点在所有匹配之后时循环回第一个。
  int _findFirstMatchIndexFromAnchor() {
    final anchor = _findAnchorOffset;
    if (anchor == null) return 0;

    for (int i = 0; i < _findMatches.length; i++) {
      if (_findMatches[i].end > anchor) {
        return i;
      }
    }
    // 查找起点在所有匹配之后，循环回第一个
    return 0;
  }

  /// 根据当前光标位置，找到最近的匹配项索引
  ///
  /// 返回光标位置之后第一个匹配的索引；如果光标在所有匹配之后，则循环回第一个
  int _findNextMatchIndexFromCursor() {
    final target = _currentFindReplaceTarget;
    if (target == null) return 0;

    final cursorEnd = target.selection.extentOffset;

    for (int i = 0; i < _findMatches.length; i++) {
      if (_findMatches[i].baseOffset >= cursorEnd) {
        return i;
      }
    }
    // 光标在所有匹配之后，循环回第一个
    return 0;
  }

  /// 根据当前光标位置，找到之前最近的匹配项索引
  ///
  /// 返回光标位置之前最后一个匹配的索引；如果光标在所有匹配之前，则循环回最后一个
  int _findPreviousMatchIndexFromCursor() {
    final target = _currentFindReplaceTarget;
    if (target == null) return _findMatches.length - 1;

    final cursorStart = target.selection.baseOffset;

    for (int i = _findMatches.length - 1; i >= 0; i--) {
      if (_findMatches[i].extentOffset <= cursorStart) {
        return i;
      }
    }
    // 光标在所有匹配之前，循环回最后一个
    return _findMatches.length - 1;
  }

  /// 查找下一个匹配
  void findNext() {
    _flushFindRefresh();
    if (_findMatches.isEmpty) return;
    _currentMatchIndex = _findNextMatchIndexFromCursor();
    _selectCurrentMatch();
    notifyChanged();
  }

  /// 查找上一个匹配
  void findPrevious() {
    _flushFindRefresh();
    if (_findMatches.isEmpty) return;
    _currentMatchIndex = _findPreviousMatchIndexFromCursor();
    _selectCurrentMatch();
    notifyChanged();
  }

  /// 替换当前匹配项
  ///
  /// 判断当前光标是否正好选中了某个查找匹配项
  /// - 是（selection 非空且与某个 match 完全一致）：直接替换该 match，然后定位到下一个
  /// - 否（selection 为空 / collapsed / 选中的不是查找项）：仅执行"查找下一个"来定位，不替换
  void replaceCurrentMatch() {
    _flushFindRefresh();
    final target = _currentFindReplaceTarget;
    if (target == null) return;

    final sel = target.selection;

    // 判断当前 selection 是否恰好选中了某个查找匹配项
    int? matchedIndex;
    for (int i = 0; i < _findMatches.length; i++) {
      if (sel.baseOffset == _findMatches[i].start &&
          sel.extentOffset == _findMatches[i].end) {
        matchedIndex = i;
        break;
      }
    }

    // 未选中任何查找匹配项，先执行"查找下一个"来定位，不替换
    if (matchedIndex == null) {
      findNext();
      return;
    }

    // 已选中某个匹配项，直接替换它
    _currentMatchIndex = matchedIndex;
    final match = _findMatches[matchedIndex];
    final text = target.text;

    if (match.start < 0 || match.end > text.length) return;

    target.replaceRange(match.start, match.end, _replaceText);

    // 将光标定位到替换文本之后，确保后续 _findNextMatchIndexFromCursor 从正确位置开始查找
    final cursorAfterReplace = match.start + _replaceText.length;
    target.selection = TextSelection.collapsed(offset: cursorAfterReplace);

    // 通知内容变化（大纲编辑器由此触发自动保存和字数统计）
    target.notifyContentChanged();
    // 小说编辑器标签页的修改标记和字数统计由 Provider 处理
    _applyTabModificationAndWordCount();

    // 重新搜索（文本已变化）
    _performFind();

    // 定位到下一个匹配项
    if (_findMatches.isNotEmpty) {
      _currentMatchIndex = _findNextMatchIndexFromCursor();
      _selectCurrentMatch();
    }

    notifyDataChanged();
  }

  /// 替换所有匹配项
  void replaceAllMatches() {
    _flushFindRefresh();
    final target = _currentFindReplaceTarget;
    if (target == null) return;
    if (_findMatches.isEmpty || _findText.isEmpty) return;

    final cursorBeforeReplace = target.selection.isValid
        ? target.selection.extentOffset
        : -1;
    target.replaceAll(_findMatches, _replaceText);

    // 替换全部会重建编辑器文本，直接赋值 text 会把光标重置为 -1，
    // 此处按替换前光标位置夹取后恢复，避免替换后光标消失、后续输入落点异常
    if (cursorBeforeReplace >= 0) {
      final textLength = target.text.length;
      final restoredOffset =
          cursorBeforeReplace > textLength ? textLength : cursorBeforeReplace;
      target.selection = TextSelection.collapsed(offset: restoredOffset);
    }

    // 通知内容变化（大纲编辑器由此触发自动保存和字数统计）
    target.notifyContentChanged();
    // 小说编辑器标签页的修改标记和字数统计由 Provider 处理
    _applyTabModificationAndWordCount();

    // 重新搜索
    _performFind();
    notifyDataChanged();
  }

  /// 仅重建匹配列表，不重置 _currentMatchIndex
  ///
  /// 用于文本内容变化（输入、粘贴、撤销等）后刷新匹配结果，
  /// 保持用户当前的导航位置不变；仅在索引超出范围时做边界修正
  void _rebuildMatches() {
    if (_findText.isEmpty) {
      _findMatches.clear();
      _currentMatchIndex = -1;
      return;
    }

    final target = _currentFindReplaceTarget;
    if (target == null) {
      _findMatches.clear();
      _currentMatchIndex = -1;
      return;
    }

    final text = target.text;

    // 保存旧索引和旧匹配项位置（用于校准）
    final oldIndex = _currentMatchIndex;
    int? oldMatchStart;

    if (oldIndex >= 0 && oldIndex < _findMatches.length) {
      oldMatchStart = _findMatches[oldIndex].baseOffset;
    }

    _findMatches.clear();
    _findMatchesTruncated = false;

    if (text.isEmpty) {
      _currentMatchIndex = -1;
      return;
    }

    try {
      final searchText =
          _findCaseSensitive ? _findText : _findText.toLowerCase();
      // 长度取实际参与匹配的字符串：少数文字（如土耳其语 İ）转小写后
      // 长度会变化，若用原文长度会让选中区间偏移甚至越出正文末尾。
      final searchTextLength = searchText.length;
      final sourceText = _findCaseSensitive ? text : text.toLowerCase();

      int startIndex = 0;
      while (startIndex < sourceText.length) {
        final index = sourceText.indexOf(searchText, startIndex);
        if (index == -1) break;
        if (_findMatches.length >= _maxFindMatches) {
          // 到顶就停：继续扫只是把时间和内存耗在用户翻不到底的列表上
          _findMatchesTruncated = true;
          break;
        }
        // 结尾偏移必须夹在正文长度内，否则会给编辑器一个非法的选区
        final matchEnd = (index + searchTextLength).clamp(index, text.length);
        _findMatches.add(TextSelection(
          baseOffset: index,
          extentOffset: matchEnd,
        ));
        startIndex = matchEnd > index ? matchEnd : index + 1;
      }
    } catch (e) {
      _findMatches.clear();
      _currentMatchIndex = -1;
      return;
    }

    // 校准索引：尝试在新的匹配列表中找到与旧索引最接近的匹配项
    if (_findMatches.isEmpty) {
      _currentMatchIndex = -1;
    } else if (oldMatchStart != null && oldIndex >= 0) {
      // 优先找到起始位置最接近旧位置的匹配项
      int bestIndex = 0;
      int bestDiff = (_findMatches[0].baseOffset - oldMatchStart).abs();
      for (int i = 1; i < _findMatches.length; i++) {
        final diff = (_findMatches[i].baseOffset - oldMatchStart).abs();
        if (diff < bestDiff) {
          bestDiff = diff;
          bestIndex = i;
        }
      }
      _currentMatchIndex = bestIndex;
    } else if (_currentMatchIndex >= _findMatches.length) {
      _currentMatchIndex = _findMatches.length - 1;
    } else if (_currentMatchIndex < 0) {
      _currentMatchIndex = 0;
    }
  }

  /// 执行查找并重置索引
  ///
  /// 用于用户主动触发查找（输入关键词、切换标签页等），
  /// 会将 _currentMatchIndex 重置为 -1
  void _performFind() {
    _findMatches.clear();
    _currentMatchIndex = -1;

    if (_findText.isEmpty) return;

    final target = _currentFindReplaceTarget;
    if (target == null) return;

    final text = target.text;
    if (text.isEmpty) return;

    try {
      // 普通文本匹配
      final searchText =
          _findCaseSensitive ? _findText : _findText.toLowerCase();
      // 长度取实际参与匹配的字符串：少数文字（如土耳其语 İ）转小写后
      // 长度会变化，若用原文长度会让选中区间偏移甚至越出正文末尾。
      final searchTextLength = searchText.length;
      final sourceText = _findCaseSensitive ? text : text.toLowerCase();

      int startIndex = 0;
      while (startIndex < sourceText.length) {
        final index = sourceText.indexOf(searchText, startIndex);
        if (index == -1) break;
        // 结尾偏移必须夹在正文长度内，否则会给编辑器一个非法的选区
        final matchEnd = (index + searchTextLength).clamp(index, text.length);
        _findMatches.add(TextSelection(
          baseOffset: index,
          extentOffset: matchEnd,
        ));
        startIndex = matchEnd > index ? matchEnd : index + 1;
      }
    } catch (e) {
      // 匹配失败时，清空匹配结果
      _findMatches.clear();
    }
  }

  /// 清空匹配结果
  void _clearFindMatches() {
    _findMatches.clear();
    _currentMatchIndex = -1;
  }

  /// 选中当前匹配项
  void _selectCurrentMatch() {
    final target = _currentFindReplaceTarget;
    if (target == null) return;
    if (_currentMatchIndex < 0 || _currentMatchIndex >= _findMatches.length) {
      return;
    }

    final match = _findMatches[_currentMatchIndex];
    target.selection = match;

    // 通知编辑器滚动到选区位置
    target.scrollToSelection();
  }

  /// 请求当前标签页的编辑器获取焦点
  ///
  /// 无打开标签页或编辑器尚未挂载时不作处理。
  void requestEditorFocus() {
    final target = _currentFindReplaceTarget;
    if (target == null) return;
    target.requestFocus();
  }

  // ================= 全文搜索方法 =================

  /// 更新全文搜索关键词并执行搜索
  Future<void> updateGlobalSearchQuery(String query) async {
    _globalSearchQuery = query;
    if (query.isEmpty) {
      // 关键词被清空时同步作废在途搜索，避免旧结果回灌到空列表上
      _globalSearchGeneration++;
      _globalSearchResults.clear();
      notifySearchChanged();
      return;
    }
    await _performGlobalSearch();
  }

  /// 设置全文搜索是否同时搜索大纲文件
  Future<void> setGlobalSearchIncludeOutlines(bool value) async {
    _globalSearchIncludeOutlines = value;
    if (_globalSearchQuery.isNotEmpty) {
      await _performGlobalSearch();
    } else {
      // 无关键词时仅切换搜索范围，直接通知 UI 刷新复选框状态
      notifySearchChanged();
    }
  }

  /// 执行全文搜索
  /// 遍历当前书籍的所有章节文件，以及可选的大纲文件，搜索关键词
  /// 勾选包含大纲时，大纲文件的搜索结果排在正文之前
  ///
  /// 支持使用 "&&" 连接多个关键词进行交集搜索：
  /// 文件级筛选要求同时包含所有关键词，行级匹配则展示任意关键词的命中位置，
  /// 便于用户在通过交集筛选的文件内查看每个关键词的具体出现位置。
  Future<void> _performGlobalSearch() async {
    if (_globalSearchQuery.isEmpty || _currentBook == null) return;

    // 解析多关键词，若解析后为空（如仅输入了分隔符）则清空结果
    final keywords = SearchQueryParser.parse(_globalSearchQuery);
    if (keywords.isEmpty) {
      _globalSearchGeneration++;
      _globalSearchResults.clear();
      _isGlobalSearching = false;
      notifySearchChanged();
      return;
    }

    final int generation = ++_globalSearchGeneration;
    _isGlobalSearching = true;
    notifySearchChanged();

    final results = <GlobalSearchResult>[];
    // 已处理文件计数：按批把中间结果推给界面，避免长书搜索长时间无反馈
    int scanned = 0;
    const int batchSize = 8;

    // 同步已收集结果到界面；返回 false 表示本次搜索已被更新的搜索取代
    bool flush({required bool finished}) {
      if (generation != _globalSearchGeneration) return false;
      _globalSearchResults
        ..clear()
        ..addAll(results);
      _isGlobalSearching = !finished;
      // 搜索结果分批到达属于搜索面板自身状态，不改变目录与设定数据，
      // 递增搜索修订号后派发界面通知，只推动搜索面板重建
      notifySearchChanged();
      return true;
    }

    // 搜索大纲文件（设定项），结果显示在正文之前
    if (_globalSearchIncludeOutlines) {
      for (final item in _settingItems) {
        try {
          final content = await readSettingItemContent(item);
          // 大纲文件为 Markdown 序列化文本，转为节点纯文本行后再匹配，
          // 使行内容与偏移量与大纲编辑器中的文本保持一致，便于跳转定位
          final result = _matchGlobalSearchContent(
            content: OutlineMarkdownCodec.parseContentLines(content).join('\n'),
            keywords: keywords,
            targetUuid: item.uuid,
            title: item.title,
            groupName: getSettingGroupName(item.groupUuid),
            isOutline: true,
          );
          if (result != null) results.add(result);
        } catch (e) {
          debugPrint('全文搜索读取大纲文件失败: ${item.title}, $e');
        }
        if (++scanned % batchSize == 0 && !flush(finished: false)) return;
      }
    }

    // 搜索正文文件（章节）
    for (final chapter in _chapters) {
      try {
        final content = await _chapterTextForSearch(chapter);
        final result = _matchGlobalSearchContent(
          content: content,
          keywords: keywords,
          targetUuid: chapter.uuid,
          title: chapter.title,
          groupName: getVolumeName(chapter.volumeUuid),
          isOutline: false,
        );
        if (result != null) results.add(result);
      } catch (e) {
        debugPrint('全文搜索读取章节失败: ${chapter.title}, $e');
      }
      if (++scanned % batchSize == 0 && !flush(finished: false)) return;
    }

    flush(finished: true);
  }

  /// 在单个文件内容中匹配关键词
  ///
  /// 先做文件级交集过滤（必须同时包含所有关键词），再收集行级命中；
  /// 无匹配时返回 null。[content] 的行结构需与目标编辑器中的文本保持一致，
  /// 以便按行偏移量跳转定位。
  GlobalSearchResult? _matchGlobalSearchContent({
    required String content,
    required List<String> keywords,
    required String targetUuid,
    required String title,
    required String groupName,
    required bool isOutline,
  }) {
    if (content.isEmpty) return null;

    // 文件级交集过滤：必须同时包含所有关键词
    if (!SearchQueryParser.containsAll(
      content,
      keywords,
      caseSensitive: _globalSearchCaseSensitive,
    )) {
      return null;
    }

    // 收集行级匹配（任意关键词命中即记录该行）
    final matchLines = <GlobalSearchMatchLine>[];
    final lines = content.split('\n');
    int lineStartOffset = 0;

    for (int lineIndex = 0; lineIndex < lines.length; lineIndex++) {
      final line = lines[lineIndex];
      final matchCountInLine = SearchQueryParser.countMatches(
        line,
        keywords,
        caseSensitive: _globalSearchCaseSensitive,
      );

      if (matchCountInLine > 0) {
        matchLines.add(GlobalSearchMatchLine(
          lineNumber: lineIndex + 1,
          lineContent: line,
          matchCount: matchCountInLine,
          startOffset: lineStartOffset,
        ));
      }

      lineStartOffset += line.length + 1;
    }

    if (matchLines.isEmpty) return null;

    return GlobalSearchResult(
      targetUuid: targetUuid,
      title: title,
      groupName: groupName,
      isOutline: isOutline,
      totalMatches: matchLines.fold<int>(0, (sum, m) => sum + m.matchCount),
      matchLines: matchLines,
    );
  }

  /// 取章节全文供全文搜索使用
  ///
  /// 已打开的标签页文本可能比磁盘更新（自动保存有节流窗口），优先采用；
  /// 未打开或尚未载入完成时走带缓存的磁盘读取，避免每次改关键词都重复 IO。
  Future<String> _chapterTextForSearch(ChapterModel chapter) async {
    for (final tab in _openedTabs) {
      if (tab.type != EditorTabType.chapter || tab.id != chapter.uuid) continue;
      final controller = tab.textController;
      if (controller != null &&
          !tab.isContentLoading &&
          tab.loadErrorMessage == null) {
        return controller.text;
      }
      break;
    }
    return readChapterContentForSearch(chapter);
  }

  /// 点击全文搜索结果，打开对应文件并定位
  Future<void> navigateToGlobalSearchResult(
      GlobalSearchResult result, GlobalSearchMatchLine matchLine) async {
    final existingIndex =
        _openedTabs.indexWhere((t) => t.id == result.targetUuid);

    if (existingIndex != -1) {
      // 目标文件已打开，直接切换标签页
      _currentTabIndex = existingIndex;
    } else {
      // 查找搜索结果对应的章节或设定项；目标已不存在时不跳转
      final EditorTab? tab;
      if (result.isOutline) {
        final item =
            _settingItems.where((i) => i.uuid == result.targetUuid).firstOrNull;
        tab = item == null
            ? null
            : EditorTab(
                id: item.uuid,
                title: item.title,
                type: EditorTabType.settings,
                isPreview: true,
              );
      } else {
        final chapter =
            _chapters.where((c) => c.uuid == result.targetUuid).firstOrNull;
        tab = chapter == null
            ? null
            : EditorTab(
                id: chapter.uuid,
                title: chapter.title,
                type: EditorTabType.chapter,
                isPreview: true,
              );
      }
      if (tab == null) return;

      await _openSearchResultTab(tab);
    }

    if (!_locateSearchMatchInTab(result, matchLine)) {
      // 内容还没就绪，登记补偿定位，避免点击后面板毫无反应
      _pendingSearchLocates[result.targetUuid] = (
        result: result,
        line: matchLine,
      );
      // 标签页内容加载完成时未必还会再触发通知（例如早已加载完的标签页），
      // 这里补几次延时重试兜底
      unawaited(_schedulePendingLocateRetry(result.targetUuid));
    } else {
      _pendingSearchLocates.remove(result.targetUuid);
    }
    notifyChanged();
  }

  /// 打开搜索结果的标签页，并等待其内容加载完成
  ///
  /// 新标签页的内容由编辑器异步读取，注册完成信号后等待内容就绪，
  /// 以便随后依据搜索记录的偏移量定位；超时兜底，避免标签页被中途切换导致永久等待。
  Future<void> _openSearchResultTab(EditorTab tab) async {
    final completer = Completer<void>();
    _contentLoadWaiters[tab.id] = completer;

    openTab(tab, isPreview: true);

    try {
      await completer.future.timeout(const Duration(seconds: 2));
    } on TimeoutException {
      _contentLoadWaiters.remove(tab.id);
    }
  }

  /// 在已打开的标签页中定位搜索匹配行
  ///
  /// 章节标签页通过文本控制器设置选区，大纲标签页通过大纲编辑器设置选区，
  /// 两者使用相同的全局偏移量（所有文本行以换行拼接后的位置）。
  bool _locateSearchMatchInTab(
      GlobalSearchResult result, GlobalSearchMatchLine matchLine) {
    final tab =
        _openedTabs.where((t) => t.id == result.targetUuid).firstOrNull;
    if (tab == null) return false;

    final text = _searchableTextOf(tab);
    if (text == null || text.isEmpty) return false;

    final keywords = SearchQueryParser.parse(_globalSearchQuery);
    final sourceText = _globalSearchCaseSensitive ? text : text.toLowerCase();

    // 在匹配行范围内查找最早出现的关键词位置
    final lineStart = matchLine.startOffset;
    final lineEnd = lineStart + matchLine.lineContent.length;
    final match = SearchQueryParser.findFirstMatch(
      sourceText,
      keywords,
      start: lineStart,
      caseSensitive: _globalSearchCaseSensitive,
    );
    if (match == null || match.start >= lineEnd) return false;

    // 按编辑器类型写入选区
    final controller = tab.textController;
    final editorState = tab.editorKey.currentState;
    if (controller != null) {
      controller.selection = CodeLineSelectionUtils.selectionFromFlat(
        controller.text,
        match.start,
        match.start + match.length,
      );
    } else if (editorState is OutlineEditorState) {
      editorState.selection = TextSelection(
        baseOffset: match.start,
        extentOffset: match.start + match.length,
      );
    }

    // 通知编辑器滚动到新选区位置（编辑器尚未挂载时延后至挂载完成）
    _scrollToSelectionWhenReady(tab, 10);
    return true;
  }

  /// 取标签页编辑器可搜索的完整文本
  ///
  /// 章节标签页取文本控制器内容；大纲标签页取所有节点文本按换行拼接的结果。
  /// 编辑器尚未加载完成时返回 null。
  String? _searchableTextOf(EditorTab tab) {
    final controller = tab.textController;
    if (controller != null) return controller.text;

    final editorState = tab.editorKey.currentState;
    if (editorState is OutlineEditorState) return editorState.text;
    return null;
  }

  /// 在编辑器挂载完成后滚动到当前选区
  ///
  /// 新建标签页的内容加载完成时，编辑器组件要到随后的一帧才创建，
  /// 此时其状态尚不可用，直接滚动不会生效；此处逐帧等待挂载完成后再滚动定位。
  /// [maxFrames] 限制最大等待帧数，避免标签页被关闭等情况下无限等待。
  void _scrollToSelectionWhenReady(EditorTab tab, int maxFrames) {
    final editorState = tab.editorKey.currentState;
    if (editorState is NovelEditorState) {
      editorState.scrollToCursor();
      return;
    }
    if (editorState is OutlineEditorState) {
      editorState.scrollToSelection();
      return;
    }
    if (maxFrames <= 0 || !_openedTabs.contains(tab)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToSelectionWhenReady(tab, maxFrames - 1);
    });
  }

  // ================= 敏感词检测 =================

  /// 扫描全部章节，列出含有敏感词的章节与命中行
  ///
  /// [words] 为当前词库；每个章节读取一次正文，按行收集命中，
  /// 结果顺序与章节顺序一致，便于用户按目录顺序逐章检查。
  Future<List<SensitiveWordScanResult>> scanSensitiveWords(List<String> words) async {
    if (words.isEmpty || _currentBook == null) return const [];

    final results = <SensitiveWordScanResult>[];
    for (final chapter in _chapters) {
      try {
        final String content = await readChapterContent(chapter);
        final result = _matchSensitiveWordContent(content, words, chapter);
        if (result != null) results.add(result);
      } catch (e) {
        debugPrint('敏感词检测读取章节失败: ${chapter.title}, $e');
      }
    }
    return results;
  }

  /// 在单个章节内容中收集敏感词命中行
  ///
  /// 无命中时返回 null；行偏移量与编辑器文本保持一致，供跳转定位使用。
  SensitiveWordScanResult? _matchSensitiveWordContent(
    String content,
    List<String> words,
    ChapterModel chapter,
  ) {
    if (content.isEmpty) return null;

    final matchLines = <GlobalSearchMatchLine>[];
    final lines = content.split('\n');
    int lineStartOffset = 0;

    for (int lineIndex = 0; lineIndex < lines.length; lineIndex++) {
      final line = lines[lineIndex];
      final matchCount = _countSensitiveWordsInLine(line, words);
      if (matchCount > 0) {
        matchLines.add(GlobalSearchMatchLine(
          lineNumber: lineIndex + 1,
          lineContent: line,
          matchCount: matchCount,
          startOffset: lineStartOffset,
        ));
      }
      lineStartOffset += line.length + 1;
    }

    if (matchLines.isEmpty) return null;

    return SensitiveWordScanResult(
      chapterUuid: chapter.uuid,
      title: chapter.title,
      groupName: getVolumeName(chapter.volumeUuid),
      totalMatches: matchLines.fold<int>(0, (sum, m) => sum + m.matchCount),
      matchLines: matchLines,
    );
  }

  /// 统计一行文本中的敏感词命中次数（不区分大小写）
  int _countSensitiveWordsInLine(String line, List<String> words) {
    if (line.isEmpty) return 0;
    final lowerLine = line.toLowerCase();
    int total = 0;
    for (final word in words) {
      final keyword = word.toLowerCase();
      if (keyword.isEmpty) continue;
      int start = 0;
      while (true) {
        final index = lowerLine.indexOf(keyword, start);
        if (index == -1) break;
        total++;
        start = index + keyword.length;
      }
    }
    return total;
  }

  /// 跳转到敏感词检测结果：打开章节并选中命中的敏感词
  Future<void> navigateToSensitiveWordResult(
    SensitiveWordScanResult result,
    GlobalSearchMatchLine matchLine,
    List<String> words,
  ) async {
    final existingIndex =
        _openedTabs.indexWhere((t) => t.id == result.chapterUuid);

    if (existingIndex != -1) {
      _currentTabIndex = existingIndex;
    } else {
      // 目标章节已被删除时不跳转
      final chapter =
          _chapters.where((c) => c.uuid == result.chapterUuid).firstOrNull;
      if (chapter == null) return;
      await _openSearchResultTab(EditorTab(
        id: chapter.uuid,
        title: chapter.title,
        type: EditorTabType.chapter,
        isPreview: true,
      ));
    }

    _locateSensitiveWordInTab(result.chapterUuid, matchLine, words);
    notifyChanged();
  }

  /// 在已打开的章节标签页中选中指定行内的第一个敏感词
  void _locateSensitiveWordInTab(
    String chapterUuid,
    GlobalSearchMatchLine matchLine,
    List<String> words,
  ) {
    final tab = _openedTabs.where((t) => t.id == chapterUuid).firstOrNull;
    if (tab == null) return;

    final text = _searchableTextOf(tab);
    final controller = tab.textController;
    if (text == null || controller == null) return;

    final match = SearchQueryParser.findFirstMatch(
      text,
      words,
      start: matchLine.startOffset,
    );
    final lineEnd = matchLine.startOffset + matchLine.lineContent.length;
    if (match == null || match.start >= lineEnd) return;

    controller.selection = CodeLineSelectionUtils.selectionFromFlat(
      text,
      match.start,
      match.start + match.length,
    );
    _scrollToSelectionWhenReady(tab, 10);
  }

  // ================= 大纲关键词跳转 =================

  /// 目标节点的稳定键，老记录回退到层级路径
  String _outlineNodeKey(String nodeId, String nodePath) =>
      nodeId.isNotEmpty ? nodeId : nodePath;

  /// 跳转到大纲关键词绑定的节点
  ///
  /// 目标设定项未打开时以预览标签页打开并等待内容加载完成；
  /// 随后逐帧等待大纲编辑器就绪，定位并聚焦对应节点。
  Future<void> navigateToOutlineKeyword(OutlineKeywordEntry entry) async {
    final int existingIndex = _openedTabs.indexWhere((t) => t.id == entry.settingItemUuid);
    if (existingIndex != -1) {
      _currentTabIndex = existingIndex;
      notifyChanged();
      _revealOutlineNodeWhenReady(
        _openedTabs[existingIndex],
        _outlineNodeKey(entry.nodeId, entry.nodePath),
        10,
      );
      return;
    }

    // 目标设定项已被删除时不跳转
    final item = _settingItems.where((i) => i.uuid == entry.settingItemUuid).firstOrNull;
    if (item == null) return;

    final EditorTab tab = EditorTab(
      id: item.uuid,
      title: item.title,
      type: EditorTabType.settings,
      isPreview: true,
    );
    await _openSearchResultTab(tab);
    notifyChanged();

    final EditorTab? openedTab = _openedTabs.where((t) => t.id == entry.settingItemUuid).firstOrNull;
    if (openedTab == null) return;
    _revealOutlineNodeWhenReady(
      openedTab,
      _outlineNodeKey(entry.nodeId, entry.nodePath),
      10,
    );
  }

  /// 在大纲编辑器就绪后定位并聚焦指定节点
  ///
  /// 编辑器尚未挂载或内容尚未解析完成时逐帧重试，
  /// [maxFrames] 用尽后放弃，避免标签页被切换等情况导致无限等待。
  /// [fallbackText] 为节点定位失效时用于兜底匹配的节点文本。
  /// [onResult] 在定位结束（成功或失败）时回调，供跳转入口提示用户。
  void _revealOutlineNodeWhenReady(
    EditorTab tab,
    String nodeKey,
    int maxFrames, {
    String? fallbackText,
    void Function(bool)? onResult,
  }) {
    final editorState = tab.editorKey.currentState;
    if (editorState is OutlineEditorState) {
      // 有关联文本时同时校验目标节点文本，兼容节点被移动或文字被修改的情况
      final bool revealed = fallbackText == null
          ? editorState.revealNodeByKey(nodeKey)
          : editorState.revealLinkedNode(nodeKey: nodeKey, text: fallbackText);
      if (revealed) {
        onResult?.call(true);
        return;
      }
      // 内容已加载完成仍找不到目标，说明节点已被删除或结构变化过大，无需继续重试
      if (editorState.canSave) {
        onResult?.call(false);
        return;
      }
    }
    if (maxFrames <= 0 || !_openedTabs.contains(tab)) {
      onResult?.call(false);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealOutlineNodeWhenReady(
        tab,
        nodeKey,
        maxFrames - 1,
        fallbackText: fallbackText,
        onResult: onResult,
      );
    });
  }

  // ================= 大纲关联跳转 =================

  /// 跳转到大纲关联的目标位置
  ///
  /// 正文目标打开章节标签页并按段落定位，设定目标打开设定标签页并定位节点。
  /// 返回 false 表示目标已被删除或无法定位，供调用方提示用户。
  Future<bool> navigateToOutlineLink(OutlineLinkTarget target) async {
    if (target.type == OutlineLinkTargetType.setting) {
      return _navigateToLinkedSetting(target);
    }
    return _navigateToLinkedChapter(target);
  }

  /// 跳转到关联的设定文件节点
  Future<bool> _navigateToLinkedSetting(OutlineLinkTarget target) async {
    final int existingIndex = _openedTabs.indexWhere((t) => t.id == target.targetUuid);
    if (existingIndex != -1) {
      _currentTabIndex = existingIndex;
      notifyChanged();
      final completer = Completer<bool>();
      _revealOutlineNodeWhenReady(
        _openedTabs[existingIndex],
        _outlineNodeKey(target.nodeId, target.nodePath),
        10,
        fallbackText: target.anchorText,
        onResult: (result) {
          if (!completer.isCompleted) completer.complete(result);
        },
      );
      return completer.future;
    }

    // 目标设定项已被删除时不跳转
    final item = _settingItems.where((i) => i.uuid == target.targetUuid).firstOrNull;
    if (item == null) return false;

    final EditorTab tab = EditorTab(
      id: item.uuid,
      title: item.title,
      type: EditorTabType.settings,
      isPreview: true,
    );
    await _openSearchResultTab(tab);
    notifyChanged();

    final EditorTab? openedTab = _openedTabs.where((t) => t.id == target.targetUuid).firstOrNull;
    if (openedTab == null) return false;

    final completer = Completer<bool>();
    _revealOutlineNodeWhenReady(
      openedTab,
      _outlineNodeKey(target.nodeId, target.nodePath),
      10,
      fallbackText: target.anchorText,
      onResult: (result) {
        if (!completer.isCompleted) completer.complete(result);
      },
    );
    return completer.future;
  }

  /// 跳转到关联的正文文件段落
  Future<bool> _navigateToLinkedChapter(OutlineLinkTarget target) async {
    final int existingIndex = _openedTabs.indexWhere((t) => t.id == target.targetUuid);
    if (existingIndex != -1) {
      _currentTabIndex = existingIndex;
      notifyChanged();
    } else {
      // 目标章节已被删除时不跳转
      final chapter = _chapters.where((c) => c.uuid == target.targetUuid).firstOrNull;
      if (chapter == null) return false;

      final EditorTab tab = EditorTab(
        id: chapter.uuid,
        title: chapter.title,
        type: EditorTabType.chapter,
        isPreview: true,
      );
      await _openSearchResultTab(tab);
      notifyChanged();
    }

    final EditorTab? tab = _openedTabs.where((t) => t.id == target.targetUuid).firstOrNull;
    if (tab == null) return false;

    final completer = Completer<bool>();
    _revealChapterParagraphWhenReady(tab, target, 30, (result) {
      if (!completer.isCompleted) completer.complete(result);
    });
    return completer.future;
  }

  /// 在章节内容就绪后定位到关联段落
  ///
  /// 内容尚未载入完成时逐帧重试，[maxFrames] 用尽后放弃；
  /// 内容已就绪但找不到目标段落时立即回调失败，无需继续等待。
  void _revealChapterParagraphWhenReady(
    EditorTab tab,
    OutlineLinkTarget target,
    int maxFrames,
    void Function(bool) onResult,
  ) {
    final bool contentReady = tab.textController != null && !tab.isContentLoading;
    if (contentReady) {
      if (tab.loadErrorMessage != null || !_locateChapterParagraph(tab, target)) {
        onResult(false);
        return;
      }
      _scrollToSelectionWhenReady(tab, 10);
      onResult(true);
      return;
    }

    if (maxFrames <= 0 || !_openedTabs.contains(tab)) {
      onResult(false);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealChapterParagraphWhenReady(tab, target, maxFrames - 1, onResult);
    });
  }

  /// 在章节正文中选中关联段落
  ///
  /// 返回 false 表示章节内容尚未载入完成或未能定位到目标段落。
  bool _locateChapterParagraph(EditorTab tab, OutlineLinkTarget target) {
    final controller = tab.textController;
    if (controller == null || tab.isContentLoading) return false;

    final String text = controller.text;
    if (text.isEmpty) return false;

    final ({int start, int end})? range = _resolveChapterParagraphRange(text, target);
    if (range == null) return false;

    controller.selection = CodeLineSelectionUtils.selectionFromFlat(text, range.start, range.end);
    return true;
  }

  /// 计算关联段落在章节正文中的范围
  ///
  /// 依次尝试：记录段落序号处的精确文本匹配、全文精确文本匹配、
  /// 文本相似度模糊匹配，最后回退到记录段落序号。
  /// 目标段落已被大幅改写且段落序号也失效时返回 null。
  ({int start, int end})? _resolveChapterParagraphRange(String text, OutlineLinkTarget target) {
    final List<({int start, int end})> spans = _chapterParagraphSpans(text);
    if (spans.isEmpty) return null;

    final String anchor = target.anchorText.trim();
    final int paragraphIndex = target.paragraphIndex;

    // 记录段落序号处的文本与锚点一致时直接命中
    if (paragraphIndex >= 0 && paragraphIndex < spans.length) {
      final span = spans[paragraphIndex];
      final String paragraph = text.substring(span.start, span.end).trim();
      if (anchor.isEmpty || paragraph == anchor) {
        if (anchor.isEmpty) return (start: span.start, end: span.end);
        final int anchorStart = text.indexOf(anchor, span.start);
        if (anchorStart >= 0 && anchorStart < span.end) {
          final int anchorEnd = anchorStart + anchor.length > span.end ? span.end : anchorStart + anchor.length;
          return (start: anchorStart, end: anchorEnd);
        }
      }
    }

    // 全文匹配锚点，取与记录段落序号最近的一次命中
    if (anchor.isNotEmpty) {
      int? bestStart;
      int bestDistance = 1 << 30;
      int searchStart = 0;
      while (searchStart < text.length) {
        final int index = text.indexOf(anchor, searchStart);
        if (index < 0) break;

        int matchParagraphIndex = 0;
        for (int i = 0; i < spans.length; i++) {
          if (index >= spans[i].start && index < spans[i].end) {
            matchParagraphIndex = i;
            break;
          }
        }

        final int distance = (matchParagraphIndex - paragraphIndex).abs();
        if (distance < bestDistance) {
          bestDistance = distance;
          bestStart = index;
        }
        searchStart = index + anchor.length;
      }
      if (bestStart != null) return (start: bestStart, end: bestStart + anchor.length);
    }

    // 段落被局部修改导致文本无法精确匹配时，按相似度寻找最接近的段落
    // 过短的文本相似度不可靠，不做模糊匹配，直接进入序号兜底判断
    if (anchor.length >= 4) {
      final List<double> scores = [
        for (final span in spans)
          TextSimilarity.similarity(anchor, text.substring(span.start, span.end)),
      ];
      int? bestIndex;
      double bestScore = 0;
      for (int i = 0; i < scores.length; i++) {
        if (scores[i] > bestScore) {
          bestScore = scores[i];
          bestIndex = i;
        }
      }

      if (bestIndex != null && bestScore >= TextSimilarity.matchThreshold) {
        // 分数接近时优先选择与记录段落序号更近的段落
        int chosen = bestIndex;
        int chosenDistance = (bestIndex - paragraphIndex).abs();
        for (int i = 0; i < scores.length; i++) {
          if (scores[i] < bestScore - 0.05) continue;
          final int distance = (i - paragraphIndex).abs();
          if (distance < chosenDistance) {
            chosen = i;
            chosenDistance = distance;
          }
        }
        final span = spans[chosen];
        return (start: span.start, end: span.end);
      }
    }

    // 文本与相似度均未命中时，仅在段落数量未变化的情况下按记录序号兜底：
    // 段落数量变化说明序号可能整体偏移，此时宁可不跳转也不跳到错误段落
    final bool paragraphCountUnchanged =
        target.paragraphCount <= 0 || target.paragraphCount == spans.length;
    if (paragraphCountUnchanged && paragraphIndex >= 0 && paragraphIndex < spans.length) {
      final span = spans[paragraphIndex];
      return (start: span.start, end: span.end);
    }
    return null;
  }

  /// 将章节正文按行拆分为非空段落范围
  ///
  /// 段落范围不含换行符，空行不产生段落，与关联弹窗中的段落序号保持一致。
  List<({int start, int end})> _chapterParagraphSpans(String text) {
    final spans = <({int start, int end})>[];
    int lineStart = 0;
    for (int i = 0; i <= text.length; i++) {
      final bool isTextEnd = i == text.length;
      if (!isTextEnd && text.codeUnitAt(i) != 0x0A) continue;
      if (i > lineStart && text.substring(lineStart, i).trim().isNotEmpty) {
        spans.add((start: lineStart, end: i));
      }
      lineStart = i + 1;
    }
    return spans;
  }

  /// 对待定位的搜索跳转做若干次延时重试
  ///
  /// 超长章节的内容读取耗时不确定，内容就绪通知也可能在登记之前就已经发出，
  /// 因此延时重试几次，任一时刻定位成功即结束。
  Future<void> _schedulePendingLocateRetry(String tabId) async {
    for (final int delayMs in const [300, 800, 2000]) {
      await Future<void>.delayed(Duration(milliseconds: delayMs));
      final pending = _pendingSearchLocates[tabId];
      if (pending == null) return;
      if (_locateSearchMatchInTab(pending.result, pending.line)) {
        _pendingSearchLocates.remove(tabId);
        notifyChanged();
        return;
      }
    }
  }

  /// 通知指定标签页的内容已加载完成
  ///
  /// 由编辑器完成异步内容读取后调用，用于唤醒等待该标签页内容就绪的调用方
  /// （如全文搜索跳转）。
  void notifyTabContentLoaded(String tabId) {
    _contentLoadWaiters.remove(tabId)?.complete();

    // 打开结果时内容未就绪的跳转在此补做定位
    final pending = _pendingSearchLocates[tabId];
    if (pending == null) return;
    if (_locateSearchMatchInTab(pending.result, pending.line)) {
      _pendingSearchLocates.remove(tabId);
      notifyDataChanged();
    }
  }

  // ================= 编辑操作 =================

  /// 当前标签页是否可以撤销
  ///
  /// 按当前标签页的编辑器类型向对应编辑器查询；无标签页时不可撤销。
  bool get canUndo {
    final tab = currentTab;
    if (tab == null) return false;
    final editorState = tab.editorKey.currentState;
    if (editorState is NovelEditorState) return editorState.canUndo;
    return false;
  }

  /// 当前标签页是否可以重做
  ///
  /// 与 [canUndo] 同理，按当前标签页的编辑器类型向对应编辑器查询。
  bool get canRedo {
    final tab = currentTab;
    if (tab == null) return false;
    final editorState = tab.editorKey.currentState;
    if (editorState is NovelEditorState) return editorState.canRedo;
    return false;
  }

  /// 撤销当前标签页的编辑
  ///
  /// 按当前标签页的编辑器类型分派到小说编辑器的撤销。大纲编辑器不提供撤销，
  /// 因此切到大纲标签页时不做任何处理。供顶部工具栏等外部入口调用。
  void undo() {
    final tab = currentTab;
    if (tab == null) return;
    if (tab.usesOutlineEditor) return;
    final editorState = tab.editorKey.currentState;
    if (editorState is NovelEditorState) {
      editorState.undo();
      notifyEditHistoryChanged();
    }
  }

  /// 重做当前标签页的编辑
  ///
  /// 与 [undo] 同理，按当前标签页的编辑器类型分派到小说编辑器的重做。
  void redo() {
    final tab = currentTab;
    if (tab == null) return;
    if (tab.usesOutlineEditor) return;
    final editorState = tab.editorKey.currentState;
    if (editorState is NovelEditorState) {
      editorState.redo();
      notifyEditHistoryChanged();
    }
  }

  // ================= 标签页管理 =================

  /// 打开新标签页
  /// 如果标签页已存在，则切换到该标签页
  /// [isPreview] 是否以预览模式打开（默认 true）
  /// 预览模式下，已有预览标签页会被替换为新标签页
  void openTab(EditorTab tab, {bool isPreview = true}) {
    // 如果全局设置关闭了预览模式，则始终以固定模式打开
    if (isPreview && !SettingsService.instance.previewModeEnabled) {
      isPreview = false;
      tab.isPreview = false;
    }

    // 章节与设定各自最多保留一个标签页：打开同类新文档时，先关闭之前那个
    _closeSiblingTabOfSameType(tab);
    // 检查是否已存在相同ID的标签页
    final existingIndex = _openedTabs.indexWhere((t) => t.id == tab.id);
    if (existingIndex != -1) {
      // 已存在，切换到该标签页
      _currentTabIndex = existingIndex;
      // 切换到已加载过的标签页，尝试刷新查找结果
      refreshFindIfVisible(resetIndex: true);
    } else if (isPreview) {
      // 预览模式：查找当前已有的同类预览标签页并替换（章节与设定互不顶替）
      final previewIndex = _openedTabs.indexWhere(
        (t) => t.isPreview && t.type == tab.type,
      );
      if (previewIndex != -1) {
        // 释放被替换的预览标签页资源
        final oldTab = _openedTabs[previewIndex];
        // 替换前先把旧预览标签未保存的修改落盘
        // 正文在调用瞬间已同步取出，随后释放控制器不影响这次写入
        if (!oldTab.isModified) {
          // 没有待落盘的内容，直接替换，保持切换的即时手感
          _disposeTabResources(oldTab);
          // 替换预览标签页
          _openedTabs[previewIndex] = tab;
          _currentTabIndex = previewIndex;
        } else {
          // 有未保存内容：必须先落盘再替换。保存失败时保留旧标签页，
          // 否则控制器被释放后，未写入文件的内容就再也找不回来
          unawaited(_replacePreviewTab(oldTab: oldTab, newTab: tab));
        }
      } else {
        // 没有预览标签页，添加新标签页
        _openedTabs.add(tab);
        _currentTabIndex = _openedTabs.length - 1;
      }
    } else {
      // 非预览模式，直接添加新标签页
      _openedTabs.add(tab);
      _currentTabIndex = _openedTabs.length - 1;
    }

    notifyDataChanged();
  }

  /// 打开备份预览标签页
  ///
  /// 历史备份不再单独多开：章节的备份占用「章节」标签位，设定的备份占用「设定」标签位，
  /// 打开时先关闭该标签位上原有的标签（关闭前尽力保存未保存内容）。
  /// 同一备份文件已打开时只切回，不重复创建。
  /// 标签页标题格式：章节名 - 备份时间
  void openBackupPreviewTab({
    required String backupFilePath,
    required String chapterTitle,
    required String formattedTime,
    required String bookUuid,
    required String volumeName,
    bool isPreview = true,
    bool originalIsSetting = false,
    String? originalSettingItemFilePath,
  }) {
    // 同一备份文件已打开，直接切回
    final existingIndex = _openedTabs.indexWhere(
      (t) =>
          t.type == EditorTabType.backupPreview &&
          t.backupFilePath == backupFilePath,
    );
    if (existingIndex != -1) {
      _currentTabIndex = existingIndex;
      refreshFindIfVisible(resetIndex: true);
      notifyDataChanged();
      return;
    }

    // 全局关闭预览模式时，一律以固定模式打开
    final bool previewMode =
        isPreview && SettingsService.instance.previewModeEnabled;

    final tab = EditorTab(
      id: 'backup_${DateTime.now().millisecondsSinceEpoch}',
      title: '$chapterTitle - $formattedTime',
      type: EditorTabType.backupPreview,
      isPreview: previewMode,
      backupFilePath: backupFilePath,
      originalChapterTitle: chapterTitle,
      originalBookUuid: bookUuid,
      originalVolumeName: volumeName,
      originalIsSetting: originalIsSetting,
      originalSettingItemFilePath: originalSettingItemFilePath,
    );

    // 归入对应主标签位：章节备份进章节位，设定备份进设定位
    _closeSiblingTabOfSameType(tab);

    _openedTabs.add(tab);
    _currentTabIndex = _openedTabs.length - 1;
    refreshFindIfVisible(resetIndex: true);
    notifyDataChanged();
  }

  /// 章节槽位当前标签（含章节历史备份预览）
  ///
  /// 标签栏左栏固定展示该标签，没有时左栏留空
  EditorTab? get chapterSlotTab {
    for (final tab in _openedTabs) {
      if (_slotOfTab(tab) == EditorTabType.chapter) return tab;
    }
    return null;
  }

  /// 大纲设定槽位当前标签（含设定项历史备份预览）
  ///
  /// 标签栏右栏固定展示该标签，没有时右栏留空
  EditorTab? get settingSlotTab {
    for (final tab in _openedTabs) {
      if (_slotOfTab(tab) == EditorTabType.settings) return tab;
    }
    return null;
  }

  /// 标签页所属的主标签位：章节与设定各占一位，历史备份按来源归入对应位
  EditorTabType _slotOfTab(EditorTab tab) {
    if (tab.type == EditorTabType.backupPreview) {
      return tab.originalIsSetting
          ? EditorTabType.settings
          : EditorTabType.chapter;
    }
    return tab.type;
  }

  /// 关闭同一主标签位上的其它标签页
  ///
  /// 章节、设定各自只保留一个标签；历史备份与该位的正文/设定标签同样互斥
  void _closeSiblingTabOfSameType(EditorTab tab) {
    final slot = _slotOfTab(tab);
    if (slot != EditorTabType.chapter && slot != EditorTabType.settings) {
      return;
    }
    final siblings = <EditorTab>[
      for (final t in _openedTabs)
        if (t.id != tab.id && _slotOfTab(t) == slot) t,
    ];
    if (siblings.isEmpty) return;

    // 关闭前把未保存的修改落盘，避免切换同类文档时丢失内容。
    // 同槽位只应留一个标签，但保存失败时旧标签会被保留、新标签追加到列表末尾，
    // 残留标签不会自行消失：只关掉第一个会让其余旧标签一直占着槽位，
    // 顶栏取到的章节/设定可能仍是早已被顶替的那一份，故一次收齐全部兄弟逐个关闭
    for (final sibling in siblings) {
      unawaited(_flushAndCloseSibling(sibling));
    }
  }


  /// 先落盘再关闭被顶替的同类标签页
  ///
  /// 保存失败时保留该标签页，避免切换文档时把未落盘的正文直接丢掉
  Future<void> _flushAndCloseSibling(EditorTab tab) async {
    final saved = await _flushTabBeforeClosing(tab);
    if (!saved) return;
    // 期间标签可能已被用户手动关闭，closeTab 内部按下标查找，找不到会直接返回
    closeTab(tab.id);
  }

  /// 用新标签页替换旧的预览标签页
  ///
  /// 替换意味着旧标签的控制器会被释放，因此必须先确认内容已落盘：
  /// 保存失败（内容仍在载入、读取失败、写盘失败）时保留旧标签页，
  /// 把新文档追加到列表末尾，避免未落盘的正文随控制器一起被丢掉。
  Future<void> _replacePreviewTab({
    required EditorTab oldTab,
    required EditorTab newTab,
  }) async {
    final saved = await _flushTabBeforeClosing(oldTab);

    // 等待期间用户可能已经关掉旧标签或新标签已被打开，按 id 重新定位
    final oldIndex = _openedTabs.indexOf(oldTab);
    final bool newTabOpened = _openedTabs.any((t) => t.id == newTab.id);

    if (saved && oldIndex != -1) {
      _disposeTabResources(oldTab);
      _openedTabs[oldIndex] = newTab;
      _currentTabIndex = oldIndex;
      refreshFindIfVisible(resetIndex: true);
      notifyDataChanged();
      return;
    }

    // 旧标签没能落盘：保留它，新文档追加为独立标签页
    if (!newTabOpened) {
      _openedTabs.add(newTab);
      _currentTabIndex = _openedTabs.length - 1;
    }
    notifyDataChanged();
  }

  /// 关闭标签页前把未保存的修改落盘
  ///
  /// 返回是否保存成功：关闭流程据此决定能否安全丢掉这个标签页。
  /// 正文与标题都在第一个 await 之前同步取出，调用方即便随后释放文本控制器，
  /// 也不影响这次写入的内容。
  Future<bool> _flushTabBeforeClosing(EditorTab tab) async {
    // 历史备份是只读标签，没有需要落盘的内容
    if (!tab.isModified || tab.type == EditorTabType.backupPreview) return true;

    // 内容仍在载入或读取失败时写盘会用空内容/半截内容覆盖原文件
    if (_isTabSaveBlocked(tab)) return false;

    final String? chapterContent =
        tab.type == EditorTabType.chapter ? tab.textController?.text : null;

    OutlineEditorState? outlineState;
    String? settingContent;
    if (tab.type == EditorTabType.settings) {
      final state = tab.editorKey.currentState;
      if (state is OutlineEditorState && state.canSave) {
        outlineState = state;
        settingContent = state.serializeToText();
      }
    }

    try {
      if (tab.type == EditorTabType.chapter) {
        final chapter = _chapters.where((c) => c.uuid == tab.id).firstOrNull;
        if (chapter == null) {
          _reportTabTargetMissing(tab, '章节');
          return false;
        }
        if (chapterContent == null) {
          _reportTabSaveBlocked(tab, '正文尚未就绪');
          return false;
        }
        // 标题改动同样要落盘：只写正文会让关闭后的标题退回旧值
        if (!await _updateChapterTitle(chapter, tab.title)) {
          _reportTabSaveBlocked(tab, '标题更新失败');
          return false;
        }
        if (!await saveChapterContent(chapter, chapterContent)) {
          _reportTabSaveBlocked(tab, '保存失败');
          return false;
        }
        // 写盘期间用户可能仍在输入：按「本次写入的内容是否仍是当前内容」
        // 决定标记，避免把这段新输入当成已保存、随标签销毁一起丢失
        _markTabSavedIfUnchanged(tab, chapterContent);
        return true;
      }

      if (tab.type == EditorTabType.settings) {
        final item = _settingItems.where((i) => i.uuid == tab.id).firstOrNull;
        if (item == null) {
          _reportTabTargetMissing(tab, '设定项');
          return false;
        }
        if (outlineState == null || settingContent == null) {
          _reportTabSaveBlocked(tab, '编辑区尚未就绪');
          return false;
        }
        if (!await renameSettingItem(itemUuid: item.uuid, newTitle: tab.title)) {
          _reportTabSaveBlocked(tab, '标题更新失败');
          return false;
        }
        if (!await saveSettingItemContent(item, settingContent)) {
          _reportTabSaveBlocked(tab, '保存失败');
          return false;
        }
        // 关键词、关联、备注与图片等伴生数据不在正文文件里，批量保存会随
        // 设定项内容一同落盘；关闭标签这条路径同样要写，否则仅改动备注或
        // 关键词后直接关闭标签会随标签销毁一起丢失
        await outlineState.saveCompanionData();
        // 写盘期间用户可能仍在输入：按「本次写入的内容是否仍是当前内容」
        // 决定标记，避免把这段新输入当成已保存、随标签销毁一起丢失
        _markTabSavedIfUnchanged(tab, settingContent);
        return true;
      }

      return true;
    } catch (e) {
      debugPrint('关闭标签页前保存失败: $e');
      _reportTabSaveBlocked(tab, '保存异常');
      return false;
    }
  }

  /// 释放标签页资源（停止备份计时器、保存光标位置、释放控制器）
  void _disposeTabResources(EditorTab tab) {
    // 停止备份计时器
    BackupService.instance.stopTabBackupTimer(tab.id);

    // 如果是章节标签页，保存光标位置到缓存
    if (tab.type == EditorTabType.chapter &&
        _currentBook != null &&
        tab.cursorPosition != null) {
      _saveChapterCursorPosition(tab);
    }

    // 释放资源
    tab.textController?.dispose();
    tab.chapterTitleController?.dispose();
  }

  /// 关闭标签页
  ///
  /// 实现 [WorkspaceStateBase] 声明的协调方法，
  /// 供 [BookDataMixin] 在删除章节/设定时反向调用。
  @override
  void closeTab(String tabId) {
    final index = _openedTabs.indexWhere((t) => t.id == tabId);
    if (index == -1) return;

    final tab = _openedTabs.removeAt(index);

    // 释放标签页资源
    _disposeTabResources(tab);

    // 标签页已关闭，其待定位的搜索跳转没有意义，避免残留到下次打开同一文件
    _pendingSearchLocates.remove(tabId);

    // 调整当前选中的标签页索引
    if (_openedTabs.isEmpty) {
      _currentTabIndex = -1;
    } else if (_currentTabIndex >= _openedTabs.length) {
      _currentTabIndex = _openedTabs.length - 1;
    } else if (_currentTabIndex > index) {
      _currentTabIndex--;
    }

    // 关闭标签页后，如果查找替换栏处于打开状态，在当前激活的标签页上刷新查找结果
    refreshFindIfVisible(resetIndex: true);

    notifyDataChanged();
  }

  /// 关闭标签页，关闭前把未保存的修改写回文件
  ///
  /// 标签栏隐藏后顶栏槽位图标只做标签切换，界面上没有独立的「保存并关闭」入口；
  /// 直接调用 [closeTab] 会释放控制器，未落盘的内容再也找不回来，
  /// 因此需要显式关闭标签的流程（含后续新增的入口）一律走这里。
  Future<void> closeTabWithFlush(String tabId) async {
    final tab = _openedTabs.where((t) => t.id == tabId).firstOrNull;
    if (tab == null) return;

    final saved = await _flushTabBeforeClosing(tab);
    // 保存失败时不关闭：标签关掉后控制器被释放，未落盘的内容就再也找不回来
    if (!saved) {
      notifyDataChanged();
      return;
    }
    closeTab(tabId);
  }

  /// 切换到指定 ID 的标签页
  ///
  /// 顶栏图标只知道要切到哪个槽位的标签，不知道它在标签列表里的下标，
  /// 由这里按 ID 反查后复用 [switchToTab] 的既有逻辑（含光标位置保存）。
  void switchToTabById(String tabId) {
    final index = _openedTabs.indexWhere((t) => t.id == tabId);
    if (index != -1) switchToTab(index);
  }

  /// 关闭某个章节/设定项对应的历史备份预览标签
  ///
  /// 备份预览标签只记录来源的标题、卷名与是否为设定项，没有来源 uuid
  /// （备份目录按标题与卷名落盘）。因此匹配键为「书籍 + 类型 + 标题 + 卷名」：
  /// 章节靠卷名区分同名章节，设定项优先用设定文件路径精确匹配。
  /// 来源实体被删除后，这些预览已没有对应内容，继续保留只会得到一个指向已删除项的空壳标签。
  @override
  void closeBackupPreviewTabsOfSource({
    required String bookUuid,
    required String sourceTitle,
    required String volumeName,
    required bool isSetting,
    String? settingItemFilePath,
  }) {
    final targets = <String>[];
    for (final tab in _openedTabs) {
      if (tab.type != EditorTabType.backupPreview) continue;
      if (tab.originalBookUuid != bookUuid) continue;
      if (tab.originalIsSetting != isSetting) continue;

      final bool matched;
      if (isSetting) {
        // 设定项：路径可用时按路径比对，老标签没有路径时退回标题比对
        matched = settingItemFilePath != null
            ? tab.originalSettingItemFilePath == settingItemFilePath
            : (tab.originalChapterTitle ?? '') == sourceTitle;
      } else {
        matched = (tab.originalChapterTitle ?? '') == sourceTitle &&
            (tab.originalVolumeName ?? '') == volumeName;
      }
      if (matched) targets.add(tab.id);
    }

    for (final id in targets) {
      closeTab(id);
    }
  }

  /// 关闭指向指定备份文件的预览标签
  ///
  /// 备份文件被删除后其内容已不存在，预览标签继续保留只会呈现一个读不到内容的只读页。
  @override
  void closeBackupPreviewTabByPath(String backupFilePath) {
    final targets = _openedTabs
        .where((t) => t.type == EditorTabType.backupPreview && t.backupFilePath == backupFilePath)
        .map((t) => t.id)
        .toList(growable: false);

    for (final id in targets) {
      closeTab(id);
    }
  }

  /// 保存章节光标位置到缓存
  ///
  /// 在关闭章节标签页时调用，将当前光标位置保存到缓存文件
  Future<void> _saveChapterCursorPosition(EditorTab tab) async {
    if (_currentBook == null || tab.cursorPosition == null) return;

    try {
      await ChapterCursorCacheService.instance.saveCursorPosition(
        bookUuid: _currentBook!.uuid,
        chapterUuid: tab.id,
        offset: tab.cursorPosition!.baseOffset,
      );
    } catch (e) {
      debugPrint('保存章节光标位置失败: $e');
    }
  }

  /// 保存指定章节对应的标签页光标位置（若该标签页已打开）
  ///
  /// 实现 [WorkspaceStateBase] 声明的协调方法，
  /// 供 [BookDataMixin] 在保存章节内容后反向调用，
  /// 确保无论是手动保存还是自动保存都能持久化光标位置。
  @override
  Future<void> saveChapterCursorPositionIfAny(String chapterUuid) async {
    final tab =
        _openedTabs.where((t) => t.id == chapterUuid).firstOrNull;
    if (tab != null && tab.cursorPosition != null) {
      await _saveChapterCursorPosition(tab);
    }
  }

  /// 切换到指定标签页
  void switchToTab(int index) {
    if (index >= 0 && index < _openedTabs.length && _currentTabIndex != index) {
      // 在切换标签页之前，保存当前标签页的光标位置
      final currentTab = this.currentTab;
      if (currentTab != null &&
          currentTab.type == EditorTabType.chapter &&
          _currentBook != null &&
          currentTab.cursorPosition != null) {
        _saveChapterCursorPosition(currentTab);
      }

      _currentTabIndex = index;

      // 如果查找替换栏处于打开状态，尝试刷新查找结果
      refreshFindIfVisible(resetIndex: true);

      // 切换标签只改变当前标签身份，跟踪 currentTab.id 的切片已能感知，
      // 无需自增数据修订号惊动目录与设定列表
      notifyChanged();
    }
  }

  /// 将预览模式的标签页转为固定状态（退出预览模式）
  void pinTab(String tabId) {
    final tab = _openedTabs.where((t) => t.id == tabId).firstOrNull;
    if (tab != null && tab.isPreview) {
      tab.isPreview = false;
      notifyDataChanged();
    }
  }

  /// 异步保存所有章节光标位置（主要用于应用关闭前）
  Future<void> saveAllCursorPositions() async {
    if (_currentBook == null) return;

    for (final tab in _openedTabs) {
      if (tab.type == EditorTabType.chapter && tab.cursorPosition != null) {
        await _saveChapterCursorPosition(tab);
      }
    }
  }

  /// 关闭所有标签页
  void closeAllTabs() {
    // 停止所有备份计时器
    BackupService.instance.stopAllBackupTimers();

    // 保存所有章节标签页的光标位置
    if (_currentBook != null) {
      for (final tab in _openedTabs) {
        if (tab.type == EditorTabType.chapter && tab.cursorPosition != null) {
          _saveChapterCursorPosition(tab);
        }
      }
    }

    for (final tab in _openedTabs) {
      tab.textController?.dispose();
    }
    _openedTabs.clear();
    _currentTabIndex = -1;
    notifyDataChanged();
  }

  /// 关闭其他标签页
  void closeOtherTabs(String tabId) {
    final tabsToRemove = _openedTabs.where((t) => t.id != tabId).toList();

    // 停止被关闭标签页的备份计时器
    for (final tab in tabsToRemove) {
      BackupService.instance.stopTabBackupTimer(tab.id);
    }

    // 保存要关闭的章节标签页的光标位置
    if (_currentBook != null) {
      for (final tab in tabsToRemove) {
        if (tab.type == EditorTabType.chapter && tab.cursorPosition != null) {
          _saveChapterCursorPosition(tab);
        }
      }
    }

    for (final tab in tabsToRemove) {
      tab.textController?.dispose();
    }
    _openedTabs.removeWhere((t) => t.id != tabId);
    _currentTabIndex = _openedTabs.isEmpty ? -1 : 0;
    notifyDataChanged();
  }

  /// 关闭已保存的标签页
  void closeSavedTabs() {
    final tabsToRemove = _openedTabs.where((t) => !t.isModified).toList();

    // 停止被关闭标签页的备份计时器
    for (final tab in tabsToRemove) {
      BackupService.instance.stopTabBackupTimer(tab.id);
    }

    // 保存要关闭的章节标签页的光标位置
    if (_currentBook != null) {
      for (final tab in tabsToRemove) {
        if (tab.type == EditorTabType.chapter && tab.cursorPosition != null) {
          _saveChapterCursorPosition(tab);
        }
      }
    }

    for (final tab in tabsToRemove) {
      tab.textController?.dispose();
    }
    _openedTabs.removeWhere((t) => !t.isModified);
    if (_currentTabIndex >= _openedTabs.length) {
      _currentTabIndex = _openedTabs.isEmpty ? -1 : _openedTabs.length - 1;
    }
    notifyDataChanged();
  }

  /// 关闭指定标签页右侧的所有标签页
  void closeRightTabs(String tabId) {
    final index = _openedTabs.indexWhere((t) => t.id == tabId);
    if (index == -1) return;

    final tabsToRemove = _openedTabs.sublist(index + 1);

    // 停止被关闭标签页的备份计时器
    for (final tab in tabsToRemove) {
      BackupService.instance.stopTabBackupTimer(tab.id);
    }

    // 保存要关闭的章节标签页的光标位置
    if (_currentBook != null) {
      for (final tab in tabsToRemove) {
        if (tab.type == EditorTabType.chapter && tab.cursorPosition != null) {
          _saveChapterCursorPosition(tab);
        }
      }
    }

    for (final tab in tabsToRemove) {
      tab.textController?.dispose();
    }
    _openedTabs.removeRange(index + 1, _openedTabs.length);
    // 如果当前选中的标签页被关闭了，调整索引
    if (_currentTabIndex > index) {
      _currentTabIndex = index;
    }
    notifyDataChanged();
  }

  /// 检查是否有未保存的标签页
  bool hasUnsavedTabs() {
    return _openedTabs.any((t) => t.isModified);
  }

  /// 获取未保存标签页的数量
  int unsavedTabsCount() {
    return _openedTabs.where((t) => t.isModified).length;
  }

  /// 通知标签页已修改（用于更新 UI）
  void notifyTabModified(String tabId) {
    // 首次修改时启动备份计时器
    _startBackupTimerIfNeeded(tabId);
    // 保存状态相关 UI 走独立通知器（状态栏、同步图标、章节列表字数）
    tabSavedStateNotifier.value++;
    // 首次修改只发生一次，仍需整树通知以同步标签栏标题等依赖项；
    // 但未保存标记本身走 tabSavedStateNotifier，且自动保存回写后每次输入
    // 都会再次触发，不能自增数据修订号，否则目录树会按输入节奏反复重建
    notifyChanged();
  }

  /// 为指定标签页启动备份计时器
  ///
  /// 仅对章节和大纲类型的标签页生效，且仅在自动备份开启时启动
  void _startBackupTimerIfNeeded(String tabId) {
    if (!SettingsService.instance.autoBackupEnabled) return;
    if (_currentBook == null) return;

    final tab = _openedTabs.where((t) => t.id == tabId).firstOrNull;
    if (tab == null) return;

    // 章节类型：通过文本控制器获取内容
    if (tab.type == EditorTabType.chapter) {
      if (tab.textController == null) return;

      // 查找章节的分卷名
      final chapter = _chapters.where((c) => c.uuid == tab.id).firstOrNull;
      final volumeName = getVolumeName(chapter?.volumeUuid ?? '');

      BackupService.instance.startTabBackupTimer(
        tabId: tabId,
        bookUuid: _currentBook!.uuid,
        chapterTitle: tab.title,
        volumeName: volumeName,
        contentGetter: () => tab.textController!.text,
      );
      return;
    }

    // 设定类型：通过大纲编辑器状态获取序列化内容
    if (tab.type == EditorTabType.settings) {
      BackupService.instance.startTabBackupTimer(
        tabId: tabId,
        bookUuid: _currentBook!.uuid,
        chapterTitle: tab.title,
        volumeName: '',
        contentGetter: () {
          final state = tab.editorKey.currentState;
          if (state is OutlineEditorState) {
            return state.serializeToText();
          }
          return '';
        },
        isSetting: true,
        // 直接读取内存中的伴生数据，未保存的改动也能进入备份
        companionGetter: () {
          final state = tab.editorKey.currentState;
          if (state is OutlineEditorState) {
            return state.serializeCompanionData();
          }
          return '';
        },
      );
    }
  }

  /// 通知字数统计更新
  ///
  /// 当编辑器内容变化时调用，通过 [wordCountNotifier] 局部通知底部状态栏
  /// 刷新字数显示，不触发全局 notifyListeners。
  /// 内容变化同样会改变撤销/恢复的可用状态，故一并刷新顶部操作栏。
  void notifyWordCountUpdated() {
    if (_isDisposed) return;
    wordCountNotifier.value++;
    notifyEditHistoryChanged();
  }

  /// 通知撤销/恢复可用状态变化
  ///
  /// 通过 [editHistoryNotifier] 局部通知顶部操作栏刷新撤销与恢复按钮的
  /// 禁用态，不触发全局 notifyListeners。
  void notifyEditHistoryChanged() {
    if (_isDisposed) return;
    editHistoryNotifier.value++;
  }

  // ================= 标签页会话持久化 =================

  /// 保存当前打开的标签页会话到缓存
  ///
  /// 仅保存可恢复的章节与设定标签页（跳过只读的备份预览标签页），
  /// 同时记录当前选中的标签页与每个标签页的光标位置，
  /// 供下次打开作品时回到上次的工作位置
  Future<void> saveTabSession() async {
    if (_currentBook == null) return;

    final entries = <TabSessionEntry>[];
    for (final tab in _openedTabs) {
      if (tab.type == EditorTabType.backupPreview) continue;
      entries.add(TabSessionEntry(
        id: tab.id,
        title: tab.title,
        type: tab.type.name,
        cursorOffset: tab.cursorPosition?.baseOffset,
      ));
    }

    // 计算保存列表中被选中的标签页索引（跳过备份预览后按标识重新定位）
    int currentIndex = -1;
    if (_currentTabIndex >= 0 && _currentTabIndex < _openedTabs.length) {
      final currentId = _openedTabs[_currentTabIndex].id;
      currentIndex = entries.indexWhere((e) => e.id == currentId);
    }

    await WorkspaceSessionCacheService.instance.saveSession(
      bookUuid: _currentBook!.uuid,
      tabs: entries,
      currentIndex: currentIndex,
    );
  }

  /// 按设置恢复上次退出时打开的标签页
  ///
  /// 在书籍数据加载完成后调用：读取缓存中的标签页会话，
  /// 过滤掉已被删除的章节/设定后重建标签页，并恢复退出时选中的标签页，
  /// 同时带入每个标签页退出时的光标位置；大纲标签页标记为恢复上次编辑节点，
  /// 使其内容加载后回到关闭前的编辑位置。
  /// 由 [WorkspaceProvider.initialize] 在初始化末尾调用。
  void _restoreTabSessionIfEnabled() {
    if (!SettingsService.instance.restoreTabsOnOpenWork) return;
    if (_currentBook == null) return;

    final session =
        WorkspaceSessionCacheService.instance.getSession(_currentBook!.uuid);
    if (session == null || session.tabs.isEmpty) return;

    // 记录退出时选中的标签页标识，过滤失效标签页后据此重新定位
    final savedCurrentId =
        session.currentIndex >= 0 && session.currentIndex < session.tabs.length
            ? session.tabs[session.currentIndex].id
            : null;

    for (final entry in session.tabs) {
      final type = _parseEditorTabType(entry.type);
      if (type == EditorTabType.chapter) {
        final chapter = _chapters.where((c) => c.uuid == entry.id).firstOrNull;
        if (chapter == null) continue;
        _openedTabs.add(EditorTab(
          id: chapter.uuid,
          title: chapter.title,
          type: EditorTabType.chapter,
          cursorPosition: _restoredCursorPosition(entry),
        ));
      } else if (type == EditorTabType.settings) {
        final item = _settingItems.where((i) => i.uuid == entry.id).firstOrNull;
        if (item == null) continue;
        _openedTabs.add(EditorTab(
          id: item.uuid,
          title: item.title,
          type: EditorTabType.settings,
          // 恢复出的设定标签页回到关闭前的编辑节点
          restoreLastEditPosition: true,
        ));
      }
    }

    if (_openedTabs.isEmpty) return;

    _currentTabIndex = savedCurrentId == null
        ? 0
        : _openedTabs.indexWhere((t) => t.id == savedCurrentId);
    if (_currentTabIndex < 0) _currentTabIndex = 0;
  }

  /// 计算恢复标签页时应带入的光标位置
  ///
  /// 优先取会话条目中记录的光标偏移量；旧版本缓存未记录该字段时，
  /// 回退到章节光标缓存（该缓存在切换、关闭与保存章节时都会写入）。
  /// 均无记录时返回 null，由「打开文件时」的设置决定定位位置。
  TextSelection? _restoredCursorPosition(TabSessionEntry entry) {
    final int? offset = entry.cursorOffset ??
        ChapterCursorCacheService.instance
            .getCursorPosition(
              bookUuid: _currentBook!.uuid,
              chapterUuid: entry.id,
            )
            ?.offset;
    if (offset == null || offset < 0) return null;
    return TextSelection.collapsed(offset: offset);
  }

  /// 将缓存的标签页类型名称解析为枚举值
  EditorTabType _parseEditorTabType(String name) {
    return EditorTabType.values.firstWhere(
      (type) => type.name == name,
      orElse: () => EditorTabType.chapter,
    );
  }

  // ================= 标签页保存方法 =================

  /// 保存当前标签页的内容
  ///
  /// 返回是否保存成功
  Future<bool> saveCurrentTab() async {
    // 每轮保存重新收集跳过原因，避免把上一次的提示当成本次结果
    _saveBlockedNotice = null;
    final tab = currentTab;
    if (tab == null) return false;
    // 内容尚未载入或读取失败时禁止保存，避免空内容覆盖原文件
    if (_isTabSaveBlocked(tab)) return false;
    // 章节类型需要文本控制器；大纲类型使用编辑器状态，无需文本控制器
    if (tab.type == EditorTabType.chapter && tab.textController == null) {
      return false;
    }

    // 章节类型保存到文件
    if (tab.type == EditorTabType.chapter) {
      final chapter = _chapters.where((c) => c.uuid == tab.id).firstOrNull;
      if (chapter == null) {
        // 章节已被云同步删除：与批量保存保持一致，不写盘并提示用户，
        // 原先直接抛异常会被上层当成普通失败吞掉，用户看不到任何原因
        _reportTabTargetMissing(tab, '章节');
        return false;
      }

      // 更新章节标题
      final titleUpdated = await _updateChapterTitle(chapter, tab.title);
      if (!titleUpdated) return false;

      final content = tab.textController!.text;
      // 字数交给保存路径按本次写入的文本统计：tab.wordCount 由编辑事件回写，
      // 程序化改写（替换、恢复、撤销栈操作）后可能与文本不同步，
      // 沿用旧值会把错误字数写库并带偏书籍总字数
      final success = await saveChapterContent(chapter, content);

      if (success) {
        _markTabSavedIfUnchanged(tab, content);
        notifyDataChanged();
      }

      return success;
    }

    // 设定项类型保存到文件
    if (tab.type == EditorTabType.settings) {
      final item = _settingItems.where((i) => i.uuid == tab.id).firstOrNull;
      if (item == null) {
        _reportTabTargetMissing(tab, '设定项');
        return false;
      }

      // 从大纲编辑器状态获取序列化后的纯文本内容
      final outlineState = tab.editorKey.currentState;
      if (outlineState == null || outlineState is! OutlineEditorState) {
        _reportTabSaveBlocked(tab, '编辑区尚未就绪');
        return false;
      }
      // 大纲仍在载入或读取失败时禁止保存，避免空内容覆盖原文件
      if (!outlineState.canSave) {
        _reportTabSaveBlocked(tab, '大纲内容仍在载入或读取失败');
        return false;
      }
      final content = outlineState.serializeToText();

      // 更新设定项标题
      final titleUpdated =
          await renameSettingItem(itemUuid: item.uuid, newTitle: tab.title);
      if (!titleUpdated) return false;

      final success = await saveSettingItemContent(item, content);

      if (success) {
        // 关键词、关联、备注与图片等伴生数据随设定文件一同落盘
        await outlineState.saveCompanionData();
        _markTabSavedIfUnchanged(tab, content);
        notifyDataChanged();
      }

      return success;
    }

    // 其他类型的标签页不支持保存
    return false;
  }

  /// 保存所有已修改的标签页
  ///
  /// 返回保存成功的数量
  Future<int> saveAllTabs() async {
    // 每轮保存重新收集跳过原因，保证提示反映的是本次保存的结果
    _saveBlockedNotice = null;
    int savedCount = 0;
    // 是否有章节内容被写入，用于在循环结束后统一刷新一次章节列表
    bool chaptersSaved = false;

    for (final tab in _openedTabs) {
      if (!tab.isModified) continue;
      // 跳过内容仍在载入或读取失败的标签页，避免把空内容写回文件；
      // 跳过原因同样要落到提示上，否则批量保存后用户会以为已经全部保存
      if (_isTabSaveBlocked(tab)) continue;

      // 章节类型保存
      if (tab.type == EditorTabType.chapter && tab.textController != null) {
        try {
          final chapter = _chapters.where((c) => c.uuid == tab.id).firstOrNull;
          if (chapter == null) {
            // 章节已被云同步删除：标签仍停留在旧内容上，此处不再尝试写盘，
            // 并明确记录一次，避免异常被 catch 吞掉后用户以为已经保存
            _reportTabTargetMissing(tab, '章节');
            continue;
          }

          // 更新章节标题
          final titleUpdated = await _updateChapterTitle(chapter, tab.title);
          if (!titleUpdated) {
            _reportTabSaveBlocked(tab, '标题更新失败');
            continue;
          }

          final content = tab.textController!.text;
          // 同自动保存：字数以本次写入文本的统计结果为准，
          // 不复用可能滞后于文本的 tab.wordCount
          final success = await saveChapterContent(
            chapter,
            content,
            reloadChapters: false,
          );

          if (success) {
            chaptersSaved = true;
            _markTabSavedIfUnchanged(tab, content);
            savedCount++;
          } else {
            // 写盘失败不能静默跳过：批量保存后界面不会再提示，
            // 用户会误以为已经存好，实际上修改还只存在内存里
            _reportTabSaveBlocked(tab, '保存失败');
          }
        } catch (e) {
          debugPrint('保存标签页失败: ${tab.title}, 错误: $e');
        }
      }

      // 大纲类型保存
      if (tab.type == EditorTabType.settings) {
        try {
          final item = _settingItems.where((i) => i.uuid == tab.id).firstOrNull;
          if (item == null) {
            // 设定项已被云同步删除，同样跳过并记录，不把内存内容当成已保存
            _reportTabTargetMissing(tab, '设定项');
            continue;
          }

          // 从大纲编辑器状态获取序列化后的纯文本内容
          final outlineState = tab.editorKey.currentState;
          if (outlineState == null || outlineState is! OutlineEditorState) {
            _reportTabSaveBlocked(tab, '编辑区尚未就绪');
            continue;
          }
          // 大纲仍在载入或读取失败时跳过，避免空内容覆盖原文件
          if (!outlineState.canSave) {
            _reportTabSaveBlocked(tab, '大纲内容仍在载入或读取失败');
            continue;
          }
          final content = outlineState.serializeToText();

          // 更新设定项标题
          final titleUpdated =
              await renameSettingItem(itemUuid: item.uuid, newTitle: tab.title);
          if (!titleUpdated) {
            _reportTabSaveBlocked(tab, '标题更新失败');
            continue;
          }

          final success = await saveSettingItemContent(item, content);
          if (success) {
            // 关键词、关联、备注与图片等伴生数据随设定文件一同落盘
            await outlineState.saveCompanionData();
            _markTabSavedIfUnchanged(tab, content);
            savedCount++;
          } else {
            _reportTabSaveBlocked(tab, '保存失败');
          }
        } catch (e) {
          debugPrint('保存大纲标签页失败: ${tab.title}, 错误: $e');
        }
      }
    }

    // 章节内容已落盘，统一刷新一次章节列表（批量保存只查一次库）
    if (chaptersSaved) {
      await _loadChapters();
    }

    if (savedCount > 0) {
      notifyDataChanged();
    }

    return savedCount;
  }

  /// 保存成功后回写「未修改」标记
  ///
  /// 写盘是异步的，期间用户可能继续输入。若无条件清掉 isModified，
  /// 这段在写盘过程中新输入的内容就会被当成已保存：既不会触发下一次
  /// 自动保存，关闭时也不会提示，进程被杀即丢失。这里按「本次写入的内容
  /// 是否仍是当前内容」决定标记，发现已经变了就保留已修改状态并重新安排保存。
  void _markTabSavedIfUnchanged(EditorTab tab, String savedContent) {
    String? current;
    try {
      if (tab.type == EditorTabType.chapter) {
        current = tab.textController?.text;
      } else {
        final state = tab.editorKey.currentState;
        if (state is OutlineEditorState) current = state.serializeToText();
      }
    } catch (_) {
      // 控制器已释放等情况无法比对，按原行为视为已保存
      current = null;
    }
    if (current == null || current == savedContent) {
      tab.isModified = false;
      return;
    }
    // 写盘期间又有新输入：保留已修改标记，并重新安排一次自动保存
    tab.isModified = true;
    triggerAutoSave(recordActivity: false);
  }

  // ================= 自动保存方法 =================

  /// 触发自动保存
  ///
  /// 在编辑器内容变化时调用，使用防抖机制避免频繁保存：
  /// 每次输入重置定时器，停止输入 1 秒后执行保存
  ///
  /// [recordActivity] 为 false 时不刷新会话追踪器的活动时间，
  /// 用于不计入码字时长的编辑场景
  void triggerAutoSave({bool recordActivity = true}) {
    // 同步更新会话追踪器的活动时间（用于码字时长活跃判定）
    if (recordActivity) _sessionTracker?.onActivity();

    if (!SettingsService.instance.autoSaveEnabled) return;

    _autoSaveTimer?.cancel();
    _autoSaveTimer = Timer(const Duration(seconds: 1), () {
      _performAutoSave();
    });
  }

  /// 执行自动保存
  ///
  /// 保存所有已修改的标签页
  Future<void> _performAutoSave() async {
    if (_isDisposed) return;
    if (!SettingsService.instance.autoSaveEnabled) return;

    // 不再在此处过滤「载入中/读取失败」的标签页：过滤掉就没人记录原因，
    // 用户点保存后看不到任何反馈；统一交给循环里的 _isTabSaveBlocked 判断
    final modifiedTabs = _openedTabs.where((t) => t.isModified).toList();
    if (modifiedTabs.isEmpty) return;

    // 标题被改动后标签栏需要同步新标题，此时不能只走轻量通知
    bool titleChanged = false;

    for (final tab in modifiedTabs) {
      // 内容仍在载入或读取失败时跳过写盘，并记录跳过原因
      if (_isTabSaveBlocked(tab)) continue;

      // 章节类型自动保存
      if (tab.textController != null && tab.type == EditorTabType.chapter) {
        try {
          final chapter = _chapters.where((c) => c.uuid == tab.id).firstOrNull;
          if (chapter == null) {
            _reportTabTargetMissing(tab, '章节');
            continue;
          }
          if (chapter.title != tab.title) titleChanged = true;
          await _updateChapterTitle(chapter, tab.title);
          final content = tab.textController!.text;
          // 不传 knownWordCount：tab.wordCount 依赖编辑事件回写，
          // 查找替换、程序化改写等路径未必同步刷新，一旦沿用就会把滞后字数
          // 写进数据库并连带把书籍总字数带偏。保存路径按本次写入的文本统计
          // 一次（单遍扫描，几万字约 1ms 量级），以正确性优先。
          final success = await saveChapterContent(
            chapter,
            content,
            reloadChapters: false,
          );
          if (success) {
            _markTabSavedIfUnchanged(tab, content);
          }
        } catch (e) {
          debugPrint('自动保存失败: ${tab.title}, 错误: $e');
        }
      }

      // 大纲类型自动保存
      if (tab.type == EditorTabType.settings) {
        try {
          final item = _settingItems.where((i) => i.uuid == tab.id).firstOrNull;
          if (item == null) {
            // 设定项已被云同步删除，同样跳过并记录，不把内存内容当成已保存
            _reportTabTargetMissing(tab, '设定项');
            continue;
          }

          // 从大纲编辑器状态获取序列化后的纯文本内容
          final outlineState = tab.editorKey.currentState;
          if (outlineState == null || outlineState is! OutlineEditorState) {
            _reportTabSaveBlocked(tab, '编辑区尚未就绪');
            continue;
          }
          // 大纲仍在载入或读取失败时跳过，避免空内容覆盖原文件
          if (!outlineState.canSave) {
            _reportTabSaveBlocked(tab, '大纲内容仍在载入或读取失败');
            continue;
          }
          final content = outlineState.serializeToText();

          // 更新设定项标题
          if (item.title != tab.title) titleChanged = true;
          await renameSettingItem(itemUuid: item.uuid, newTitle: tab.title);

          final success = await saveSettingItemContent(item, content);
          if (success) {
            // 关键词、关联、备注与图片等伴生数据随设定文件一同落盘
            await outlineState.saveCompanionData();
            _markTabSavedIfUnchanged(tab, content);
          }
        } catch (e) {
          debugPrint('自动保存大纲失败: ${tab.title}, 错误: $e');
        }
      }
    }

    // 章节内容已落盘后不再整表重查章节列表：
    //
    // 保存用的 chapter 就是 _chapters 中的同一个模型实例，字数与修改时间
    // 在 saveChapterContent 里已就地更新，章节集合本身没有增删，
    // 因此无需重新查库；同时避免了整表重查所附带的搜索文本缓存整体作废，
    // 否则持续输入时每秒都会清空一次全书搜索缓存，下次搜索全部重新读盘。
    // （写入的正是该章最新内容，缓存条目已由 saveChapterContent 同步更新。）

    // 自动保存是高频路径（持续输入时每秒一次）：
    // 常态只有「未保存 → 已保存」标记与章节字数变化，
    // 走独立通知器刷新状态栏/同步图标/章节列表字数即可，
    // 避免整棵工作台（含编辑器）每秒重建一次。
    tabSavedStateNotifier.value++;

    // 标题被改名时标签栏、侧边栏的标题需要同步，这类变化频率极低，
    // 仍走整树通知以保证显示正确。
    if (titleChanged) notifyDataChanged();
  }

  /// 立即执行自动保存（用于窗口关闭前、应用切到后台等可能被系统回收的场景）
  ///
  /// 取消防抖定时器，直接执行保存
  Future<void> flushAutoSave() async {
    _autoSaveTimer?.cancel();
    await _performAutoSave();
  }

  // ================= 码字会话回调方法 =================

  /// 跨天回调：重置所有章节与设定项标签页的码字基线
  ///
  /// 新一天开始后，已打开标签页的旧基线失效（昨日内容已成"旧内容"），
  /// 以当前字数重新作为基线，避免删除昨日内容被错误计入今日码字。
  void _onSessionDayChanged() {
    for (final tab in _openedTabs) {
      if (tab.type == EditorTabType.chapter) {
        tab.updateWordCount();
        tab.sessionBaselineWordCount = tab.wordCount;
        tab.recordedSessionWords = 0;
      } else if (tab.type == EditorTabType.settings && tab.sessionBaselineInitialized) {
        // 设定项字数由大纲编辑器持续上报，直接以当前字数重置基线
        tab.sessionBaselineWordCount = tab.wordCount;
        tab.recordedSessionWords = 0;
      }
    }
  }

  /// 持久化完成回调：统计写入数据库后通知首页/书架刷新
  ///
  /// 由 WritingSessionTracker 在字数或时长落库后触发。
  /// 这里只是统计数据变化，正文并未改动，因此不触发云同步
  void _onSessionFlushed() {
    _notifyBookshelfRefresh(contentChanged: false);
  }

  /// 初始化码字会话追踪器
  ///
  /// 由 [WorkspaceProvider.initialize] 在书籍加载完成后调用，
  /// 加载今日码字数据并注册跨天与持久化回调。
  Future<void> _initSessionTracker() async {
    if (_currentBook == null) return;

    _sessionTracker = WritingSessionTracker();
    await _sessionTracker!.init(_currentBook!.uuid);
    // 注册跨天与持久化回调
    _sessionTracker!.onDayChanged = _onSessionDayChanged;
    _sessionTracker!.onFlushed = _onSessionFlushed;
  }

  // ================= 备份恢复方法 =================

  /// 从备份内容恢复当前标签页
  ///
  /// 章节类型：将内容写入文本控制器
  /// 大纲类型：恢复正文，并还原备份中的关键词、关联、备注、图片与表格
  /// [backupFilePath] 备份文件路径，用于定位伴生数据
  /// 标记为已修改
  Future<void> restoreFromBackup(String content, {String? backupFilePath}) async {
    final tab = currentTab;
    if (tab == null) return;

    // 章节类型：通过文本控制器恢复
    if (tab.type == EditorTabType.chapter && tab.textController != null) {
      // 整篇替换前丢弃旧字数基线，避免沿用上一份文本的快照
      tab.resetWordCountBaseline();
      // 程序化改写全文，不产生编辑事件
      NovelEditorState.runSilently(() {
        tab.textController!.text = content;
        tab.textController!.selection =
            CodeLineSelectionUtils.collapsedSelection(content, content.length);
      });
      tab.isModified = true;
      tab.updateWordCount();
      // 恢复后内容已变化，触发自动保存
      triggerAutoSave();
      notifyDataChanged();
      return;
    }

    // 大纲类型：恢复伴生文件后解析正文，并重新加载伴生数据
    if (tab.type == EditorTabType.settings) {
      final state = tab.editorKey.currentState;
      if (state is OutlineEditorState) {
        if (backupFilePath != null) {
          await BackupService.instance.restoreBackupCompanion(
            backupFilePath: backupFilePath,
            settingItemFilePath: getTabFilePath(tab),
          );
        }
        state.parseFromText(content);
        await state.reloadCompanionData();
        tab.isModified = true;
        // 恢复后内容已变化，触发自动保存
        triggerAutoSave();
        notifyDataChanged();
      }
    }
  }

  /// 从备份恢复到指定章节/大纲（用于备份预览标签页的恢复操作）
  ///
  /// 查找原始章节或大纲标签页并替换其内容，如果标签页未打开则不执行操作；
  /// 大纲类型会连同备份中的伴生数据一起还原。
  Future<void> restoreBackupToChapter(
    String content,
    String chapterTitle, {
    String? backupFilePath,
  }) async {
    // 优先查找匹配标题的章节标签页
    final chapterIndex = _openedTabs.indexWhere(
      (t) => t.type == EditorTabType.chapter && t.title == chapterTitle,
    );

    if (chapterIndex != -1) {
      final chapterTab = _openedTabs[chapterIndex];
      if (chapterTab.textController != null) {
        // 整篇替换前丢弃旧字数基线，避免沿用上一份文本的快照
        chapterTab.resetWordCountBaseline();
        // 程序化改写全文，不产生编辑事件
        NovelEditorState.runSilently(() {
          chapterTab.textController!.text = content;
          chapterTab.textController!.selection =
              CodeLineSelectionUtils.collapsedSelection(content, content.length);
        });
        chapterTab.isModified = true;
        chapterTab.updateWordCount();
      }

      // 恢复后内容已变化，触发自动保存
      triggerAutoSave();

      // 如果当前标签页不是被恢复的章节，跳转到该标签页
      if (_currentTabIndex != chapterIndex) {
        _currentTabIndex = chapterIndex;
        refreshFindIfVisible(resetIndex: true);
      }
      notifyDataChanged();
      return;
    }

    // 未找到章节标签页时，查找匹配标题的大纲标签页
    final outlineIndex = _openedTabs.indexWhere(
      (t) => t.type == EditorTabType.settings && t.title == chapterTitle,
    );

    if (outlineIndex == -1) return;

    final outlineTab = _openedTabs[outlineIndex];
    final state = outlineTab.editorKey.currentState;
    if (state is OutlineEditorState) {
      if (backupFilePath != null) {
        await BackupService.instance.restoreBackupCompanion(
          backupFilePath: backupFilePath,
          settingItemFilePath: getTabFilePath(outlineTab),
        );
      }
      state.parseFromText(content);
      await state.reloadCompanionData();
      outlineTab.isModified = true;
    }

    // 恢复后内容已变化，触发自动保存
    triggerAutoSave();

    // 如果当前标签页不是被恢复的大纲，跳转到该标签页
    if (_currentTabIndex != outlineIndex) {
      _currentTabIndex = outlineIndex;
      refreshFindIfVisible(resetIndex: true);
    }

    notifyDataChanged();
  }

  // ================= 资源释放 =================

  /// 释放编辑器域持有的资源
  ///
  /// 由 [WorkspaceProvider.dispose] 调用，释放自动保存定时器、
  /// 会话追踪器、备份计时器与所有标签页资源。
  void disposeEditorResources() {
    // 取消自动保存定时器
    _autoSaveTimer?.cancel();

    // 取消查找结果合并刷新定时器，避免释放后回调继续访问已清理的状态
    _cancelFindRefreshTimer();

    // 释放码字会话追踪器（内部会 flush 剩余字数与时长）
    _sessionTracker?.dispose();

    // 停止所有备份计时器
    BackupService.instance.stopAllBackupTimers();

    // 释放所有标签页的资源（文本控制器、撤销管理器等）
    for (final tab in _openedTabs) {
      tab.textController?.dispose();
    }
    _openedTabs.clear();

    // 释放字数统计通知器与撤销/恢复可用状态通知器
    wordCountNotifier.dispose();
    editHistoryNotifier.dispose();
    tabSavedStateNotifier.dispose();
  }
}
