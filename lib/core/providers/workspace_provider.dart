import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';
import 'package:yunmeng/core/constants/constants.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/utils/chapter_number_utils.dart';
import 'package:yunmeng/core/utils/editor_focus_keep.dart';
import 'package:uuid/uuid.dart';
import 'package:yunmeng/core/data/drift_store.dart';
import 'package:yunmeng/core/models/book.dart';
import 'package:yunmeng/core/models/chapter.dart';
import 'package:yunmeng/core/models/volume.dart';
import 'package:yunmeng/core/models/setting_group.dart';
import 'package:yunmeng/core/models/setting_item.dart';
import 'package:yunmeng/core/models/outline_keyword.dart';
import 'package:yunmeng/core/models/outline_link.dart';
import 'package:yunmeng/core/models/outline_note.dart';
import 'package:yunmeng/core/providers/writing_session_tracker.dart';
import 'package:yunmeng/core/services/app_paths.dart';
import 'package:yunmeng/core/services/backup_service.dart';
import 'package:yunmeng/core/services/cloud_sync/cloud_sync_service.dart';
import 'package:yunmeng/core/models/recycle_item.dart';
import 'package:yunmeng/core/services/recycle_item_service.dart';
import 'package:yunmeng/core/services/cache_services/chapter_cursor_cache_service.dart';
import 'package:yunmeng/core/services/cache_services/outline_last_edit_cache_service.dart';
import 'package:yunmeng/core/services/cache_services/workspace_session_cache_service.dart';
import 'package:yunmeng/core/models/cache_models/workspace_session_cache.dart';
import 'package:yunmeng/core/services/cache_services/window_cache_service.dart';
import 'package:yunmeng/core/services/workspace/book_folder_service.dart';
import 'package:yunmeng/core/services/workspace/custom_highlight_service.dart';
import 'package:yunmeng/core/services/workspace/outline_companion_store.dart';
import 'package:yunmeng/core/services/workspace/outline_keyword_service.dart';
import 'package:yunmeng/core/services/workspace/outline_note_service.dart';
import 'package:yunmeng/core/services/workspace/volume_migration_service.dart';
import 'package:yunmeng/core/utils/code_line_selection_utils.dart';
import 'package:yunmeng/core/utils/find_replace_target.dart';
import 'package:yunmeng/core/utils/outline_markdown_codec.dart';
import 'package:yunmeng/core/utils/re_editor_span_builder.dart';
import 'package:yunmeng/core/utils/relative_path_utils.dart';
import 'package:yunmeng/core/utils/reorder_index.dart';
import 'package:yunmeng/core/utils/search_query_parser.dart';
import 'package:yunmeng/core/utils/text_similarity.dart';
import 'package:yunmeng/core/utils/word_count_utils.dart';
import 'package:yunmeng/pages/workspace/editor/novel_editor.dart';
import 'package:yunmeng/pages/workspace/editor/outline_editor.dart';

part 'workspace/workspace_state_base.dart';
part 'workspace/book_data_mixin.dart';
part 'workspace/editor_mixin.dart';

/// 工作台状态管理 Provider
///
/// 通过组合 [BookDataMixin] 与 [EditorMixin] 实现职责分离，
/// 自身仅负责左右边栏、工具栏、窗口宽度等 UI 布局状态，
/// 以及初始化编排与统一资源释放。
class WorkspaceProvider extends WorkspaceStateBase
    with BookDataMixin, EditorMixin {
  // ================= 左侧边栏状态 =================

  /// 左侧边栏是否展开，从缓存文件读取
  bool _isLeftSidebarExpanded =
      WindowCacheService.instance.workspaceLeftSidebarExpanded;

  /// 左侧边栏当前选中的面板索引（0: 章节目录, 1: 设定）
  int _leftSidebarSelectedIndex = 0;

  /// 左侧边栏宽度，从缓存文件读取
  double _leftSidebarWidth =
      WindowCacheService.instance.workspaceLeftSidebarWidth;

  // ================= 右侧边栏状态 =================

  /// 右侧边栏是否展开（从缓存索引派生：-1 为关闭，否则为展开）
  bool _isRightSidebarExpanded =
      WindowCacheService.instance.workspaceRightSidebarTypeIndex >= 0;

  /// 右侧边栏宽度，从缓存文件读取
  double _rightSidebarWidth =
      WindowCacheService.instance.workspaceRightSidebarWidth;

  /// 右侧边栏当前显示的面板类型（从缓存索引恢复，越界时回退为排版设置）
  RightSidebarType _rightSidebarType =
      WindowCacheService.instance.workspaceRightSidebarTypeIndex >= 0 &&
              WindowCacheService.instance.workspaceRightSidebarTypeIndex <
                  RightSidebarType.values.length
          ? RightSidebarType
              .values[WindowCacheService.instance.workspaceRightSidebarTypeIndex]
          : RightSidebarType.other;

  // ================= 窗口宽度状态 =================

  /// 当前可用宽度（用于按比例限制边栏宽度，避免溢出）
  double _availableWidth = 1080.0;

  // ================= 上方工具栏状态 =================

  /// 上方工具栏是否展开，默认展开
  bool _isToolbarExpanded = true;

  // ================= 编辑区全屏状态 =================

  /// 编辑区是否处于全屏模式
  ///
  /// 全屏时仅显示编辑区域，隐藏标题栏、侧边栏、工具栏与状态栏
  bool _isEditorFullscreen = false;

  // ================= 自定义高亮配置 =================

  /// 自定义高亮服务（按书籍独立加载，配置持久化到书籍根目录）
  final CustomHighlightService _customHighlightService = CustomHighlightService();

  /// 大纲关键词服务（按书籍独立加载，聚合全部设定项的关键词绑定）
  final OutlineKeywordService _outlineKeywordService = OutlineKeywordService();

  // ================= Getters =================

  bool get isLeftSidebarExpanded => _isLeftSidebarExpanded;
  int get leftSidebarSelectedIndex => _leftSidebarSelectedIndex;
  double get leftSidebarWidth => _leftSidebarWidth;
  bool get isRightSidebarExpanded => _isRightSidebarExpanded;
  double get rightSidebarWidth => _rightSidebarWidth;
  RightSidebarType get rightSidebarType => _rightSidebarType;
  bool get isToolbarExpanded => _isToolbarExpanded;

  /// 编辑区是否处于全屏模式
  bool get isEditorFullscreen => _isEditorFullscreen;

  /// 纸张相对整个窗口水平居中所需的横向偏移量（像素）
  ///
  /// 历史上编辑区夹在左右边栏之间，两侧边栏宽度不等时编辑区中心会偏离窗口中心，
  /// 纸张需沿偏差的反方向平移才能相对整个窗口居中。
  /// 安卓端没有常驻侧边栏参与布局，编辑区本身就占满窗口，纸张天然居中，
  /// 因此该偏移恒为 0；保留 getter 是为了让编辑器的绘制代码维持同一套接口。
  double get paperCenterOffset => 0.0;

  /// 获取自定义高亮服务
  CustomHighlightService get customHighlightService => _customHighlightService;

  /// 获取大纲关键词服务
  OutlineKeywordService get outlineKeywordService => _outlineKeywordService;


  @override
  void purgeSettingItemKeywords(Iterable<String> settingItemUuids) {
    _outlineKeywordService.removeSettingItems(settingItemUuids);
  }

  // ================= 初始化方法 =================

  /// 初始化工作台
  /// [bookId] 书籍的 UUID
  /// [onBookSaved] 同窗口模式下的书籍保存回调（保存章节后通知书架刷新）
  Future<void> initialize(String bookId, {VoidCallback? onBookSaved}) async {
    if (_isInitialized) return;

    // 保存书籍保存回调
    _onBookSaved = onBookSaved;

    // 确保 AppPaths 已初始化
    if (!AppPaths.instance.isInitialized) {
      await AppPaths.instance.initialize();
    }
    // 初始化分卷数据迁移服务
    _volumeMigrationService = VolumeMigrationService(_bookFolderService);

    // 根据 UUID 查询书籍（书籍域已切到 drift）
    _currentBook = await DriftStore.instance.bookByUuid(bookId);

    // 加载书籍数据（章节、分卷、设定分组、设定项）
    await _loadChapters();
    await _loadVolumes();
    await _loadSettingGroups();
    await _loadSettingItems();

    // 首次迁移：将文件系统中的分卷目录迁移为数据库记录
    // 若执行了迁移，需重新加载分卷与章节数据
    if (await _volumeMigrationService.runIfNeeded(
      book: _currentBook!,
      volumes: _volumes,
      chapters: _chapters,
    )) {
      await _loadVolumes();
      await _loadChapters();
    }

    // 确保书籍文件夹结构完整（包括设定文件夹）
    await _bookFolderService.ensureBookFolderStructure(_currentBook!);

    // 加载自定义高亮配置（持久化在书籍根目录下）
    await _customHighlightService.load(bookFolderPath);

    // 聚合全部设定项的大纲关键词绑定，供正文编辑器高亮与跳转
    await _outlineKeywordService.load(
      bookFolderPath: bookFolderPath,
      settingItems: _settingItems,
    );

    // 按设置恢复上次退出时打开的标签页
    _restoreTabSessionIfEnabled();

    _isInitialized = true;
    notifyDataChanged();

    // 初始化码字会话追踪器（加载今日码字数据，启动会话计时与时长追踪）
    await _initSessionTracker();

  }

  // ================= 左侧边栏方法 =================

  /// 切换左侧边栏展开/收起
  void toggleLeftSidebar() {
    _isLeftSidebarExpanded = !_isLeftSidebarExpanded;
    _saveLeftSidebarExpandedState();
    notifyDataChanged();
  }

  /// 设置左侧边栏展开状态
  void setLeftSidebarExpanded(bool expanded) {
    if (_isLeftSidebarExpanded != expanded) {
      _isLeftSidebarExpanded = expanded;
      _saveLeftSidebarExpandedState();
      notifyDataChanged();
    }
  }

  /// 将左侧边栏展开状态保存到缓存文件
  void _saveLeftSidebarExpandedState() {
    WindowCacheService.instance
        .updateSidebarState(workspaceExpanded: _isLeftSidebarExpanded);
  }

  /// 设置左侧边栏选中的面板
  void setLeftSidebarSelectedIndex(int index) {
    if (_leftSidebarSelectedIndex != index) {
      _leftSidebarSelectedIndex = index;
      notifyDataChanged();
    }
  }

  /// 设置左侧边栏宽度
  void setLeftSidebarWidth(double width) {
    const minWidth = 240.0;
    final maxWidth = (_availableWidth * 0.4).clamp(minWidth, 500.0);
    final clampedWidth = width.clamp(minWidth, maxWidth);
    if (_leftSidebarWidth != clampedWidth) {
      _leftSidebarWidth = clampedWidth;
      _saveLeftSidebarWidth();
      notifyDataChanged();
    }
  }

  /// 将左侧边栏宽度保存到缓存文件
  void _saveLeftSidebarWidth() {
    WindowCacheService.instance.updateSidebarWidth(leftWidth: _leftSidebarWidth);
  }

  // ================= 右侧边栏方法 =================

  /// 设置右侧边栏类型并打开
  void openRightSidebar(RightSidebarType type) {
    _rightSidebarType = type;
    _isRightSidebarExpanded = true;
    _saveRightSidebarState();
    notifyDataChanged();
  }

  /// 关闭右侧边栏
  void closeRightSidebar() {
    _isRightSidebarExpanded = false;
    _saveRightSidebarState();
    notifyDataChanged();
  }

  /// 切换右侧边栏（如果已打开且类型相同则关闭，否则打开指定类型）
  void toggleRightSidebar(RightSidebarType type) {
    if (_isRightSidebarExpanded && _rightSidebarType == type) {
      // 当前已打开且类型相同，关闭侧边栏
      _isRightSidebarExpanded = false;
    } else {
      // 打开或切换到指定类型
      _rightSidebarType = type;
      _isRightSidebarExpanded = true;
    }
    _saveRightSidebarState();
    notifyDataChanged();
  }

  /// 将右侧边栏状态保存到缓存文件
  ///
  /// 展开时写入当前面板类型的枚举索引，关闭时写入 -1
  void _saveRightSidebarState() {
    final index = _isRightSidebarExpanded ? _rightSidebarType.index : -1;
    WindowCacheService.instance
        .updateSidebarState(workspaceRightSidebarTypeIndex: index);
  }

  /// 设置右侧边栏宽度
  void setRightSidebarWidth(double width) {
    const minWidth = 240.0;
    final maxWidth = (_availableWidth * 0.4).clamp(minWidth, 600.0);
    final clampedWidth = width.clamp(minWidth, maxWidth);
    if (_rightSidebarWidth != clampedWidth) {
      _rightSidebarWidth = clampedWidth;
      _saveRightSidebarWidth();
      notifyDataChanged();
    }
  }

  /// 将右侧边栏宽度保存到缓存文件
  void _saveRightSidebarWidth() {
    WindowCacheService.instance
        .updateSidebarWidth(rightWidth: _rightSidebarWidth);
  }

  // ================= 边栏宽度比例限制方法 =================

  /// 更新当前可用宽度，并在边栏超出比例限制时自动调整
  void updateAvailableWidth(double width) {
    if (_availableWidth == width) return;
    _availableWidth = width;
    _clampSidebarsIfNeeded();
  }

  /// 将边栏宽度限制到指定窗口宽度的 40% 以内
  /// 用于窗口取消最大化前，提前将边栏宽度调整到恢复后窗口的安全范围内
  void clampSidebarsToWidth(double windowWidth) {
    final maxSidebarWidth = windowWidth * 0.4;
    bool changed = false;

    _availableWidth = windowWidth;

    if (_leftSidebarWidth > maxSidebarWidth) {
      _leftSidebarWidth = maxSidebarWidth.clamp(240.0, maxSidebarWidth);
      _saveLeftSidebarWidth();
      changed = true;
    }

    if (_rightSidebarWidth > maxSidebarWidth) {
      _rightSidebarWidth = maxSidebarWidth.clamp(240.0, maxSidebarWidth);
      _saveRightSidebarWidth();
      changed = true;
    }

    if (changed) notifyDataChanged();
  }

  /// 内部方法：根据当前可用宽度检查并调整边栏
  void _clampSidebarsIfNeeded() {
    final maxSidebarWidth = _availableWidth * 0.4;
    bool changed = false;

    if (_leftSidebarWidth > maxSidebarWidth) {
      _leftSidebarWidth = maxSidebarWidth.clamp(240.0, double.infinity);
      _saveLeftSidebarWidth();
      changed = true;
    }

    if (_rightSidebarWidth > maxSidebarWidth) {
      _rightSidebarWidth = maxSidebarWidth.clamp(240.0, double.infinity);
      _saveRightSidebarWidth();
      changed = true;
    }

    if (changed) notifyDataChanged();
  }

  // ================= 工具栏方法 =================

  /// 切换工具栏展开/收起
  void toggleToolbar() {
    _isToolbarExpanded = !_isToolbarExpanded;
    notifyDataChanged();
  }

  /// 设置工具栏展开状态
  void setToolbarExpanded(bool expanded) {
    if (_isToolbarExpanded != expanded) {
      _isToolbarExpanded = expanded;
      notifyDataChanged();
    }
  }

  /// 设置编辑区全屏模式
  ///
  /// 全屏时仅保留编辑区域，退出后恢复全部界面元素
  void setEditorFullscreen(bool fullscreen) {
    if (_isEditorFullscreen == fullscreen) return;
    _isEditorFullscreen = fullscreen;
    notifyDataChanged();
  }

  // ================= 资源释放 =================

  /// 释放资源
  ///
  /// 标记为已释放状态后，统一清理编辑器域持有的资源（自动保存定时器、
  /// 会话追踪器、备份计时器、所有标签页控制器），最后调用父类 dispose。
  @override
  void dispose() {
    // 退出工作台前把尚未推送的书架刷新补齐，避免最近编辑时间/字数滞后
    // （必须在 _isDisposed 置位之前调用，否则会被通知保护拦掉）
    flushBookshelfRefresh();

    // 摘除变更回调，防止释放过程中再向控制器派发刷新
    onChanged = null;

    // 标记为已释放，防止后续操作
    _isDisposed = true;

    // 释放编辑器域资源（含自动保存定时器、会话追踪器、备份计时器、标签页资源）
    disposeEditorResources();

    // 释放自定义高亮服务
    _customHighlightService.dispose();

    // 释放大纲关键词服务
    _outlineKeywordService.dispose();

    // 调用父类的 dispose 方法
    super.dispose();
  }
}

// ================= 工作台专属辅助类型 =================
//
// 以下类型仅服务于工作台（标签页、右侧边栏面板、全文搜索结果），
// 所有消费方都已 import workspace_provider.dart，故集中在此库内统一导出，
// 避免拆成零散小文件增加导航成本。

/// 编辑器标签页类型定义
///
/// 区分工作台中打开的不同标签页类型，决定标签页对应的编辑器与可执行操作。
enum EditorTabType {
  chapter,       // 章节正文
  settings,       // 设定（大纲、角色、其他设定等）
  backupPreview, // 备份预览（只读）
}

/// 编辑器标签页数据模型
///
/// 描述工作台多标签页中单个标签页的完整状态，包括标识、标题、
/// 编辑器控制器、字数统计、备份预览元数据等。
class EditorTab {
  /// 标签页唯一标识（章节ID或设定ID）
  final String id;

  // 为每个标签页创建一个专属的 GlobalKey
  final GlobalKey editorKey = GlobalKey();

  /// 标签页标题
  String title;

  /// 标签页类型（章节、大纲、角色设定等）
  final EditorTabType type;

  /// 标签页图标
  final IconData? icon;

  /// 是否已修改（用于显示未保存标记）
  bool isModified;

  /// 内容是否正在从磁盘载入
  ///
  /// 载入期间禁止保存，避免把尚未读入的空内容写回文件
  bool isContentLoading = false;

  /// 内容读取失败时的错误说明（null 表示读取成功或尚未读取）
  ///
  /// 读取失败时编辑器显示错误占位并提供重试入口，重试成功前禁止保存，
  /// 避免空内容覆盖磁盘上的原文件
  String? loadErrorMessage;

  /// 是否为预览模式标签页
  /// 预览模式下，再次单击其他章节/设定/备份预览会替换当前预览标签页
  /// 双击或编辑内容后退出预览模式，标签页转为固定状态
  bool isPreview;

  /// 内容加载完成后是否自动聚焦第一个节点
  ///
  /// 新建设定文件时置为 true，使光标直接落在首个节点上便于立即输入；
  /// 打开已有文件时保持 false，避免打开时抢占焦点。
  bool autoFocusFirstNode;

  /// 内容加载完成后是否优先定位到上一次编辑的节点
  ///
  /// 会话恢复的大纲标签页置为 true，使其回到关闭前的编辑位置，
  /// 不受「打开文件时」设置影响。
  bool restoreLastEditPosition;

  /// 是否被鼠标悬停
  bool isHovered;

  /// 光标位置（用于切换标签页时恢复光标）
  TextSelection? cursorPosition;

  /// 文本编辑控制器（保存光标位置、文本内容）
  ///
  /// 使用 re_editor 的行编辑控制器；对外交互通过扁平偏移量表示的选区进行，
  /// 由编辑器在选区变化时完成行模型与扁平偏移量之间的换算。
  CodeLineEditingController? textController;

  /// 章节标题编辑控制器
  TextEditingController? chapterTitleController;

  /// 行样式构建器（负责排版注入与高亮着色）
  ///
  /// 与 [textController] 一同创建，编辑器在构建时刷新其缓存并注入查找匹配。
  ReEditorSpanBuilder? spanBuilder;

  /// 当前字数
  int wordCount;

  /// 字数统计基线字数（章节加载完成时的字数，跨天时由工作台重置）
  ///
  /// 用于区分"今日新输入的内容"与"打开文件时已存在的旧内容"：
  /// 删除旧内容不会让今日码字为负，仅删除今日新输入的字才扣减。
  int sessionBaselineWordCount = 0;

  /// 已计入字数统计的 currentNet 值
  ///
  /// currentNet = max(0, wordCount - sessionBaselineWordCount)
  /// 每次编辑事件后同步更新为最新 currentNet，撤销/恢复时也同步以保持基线一致性。
  int recordedSessionWords = 0;

  /// 字数统计基线是否已初始化（仅大纲编辑器标签页使用）
  ///
  /// 设定项内容由大纲编辑器异步加载，加载期间上报的字数属于文件原始内容，
  /// 需在内容加载完成后才标记基线就绪，此前的字数变化不计入字数统计。
  bool sessionBaselineInitialized = false;

  /// 大纲主题数（仅大纲类型标签页使用，所有节点总数）
  int topicCount;

  /// 选中字数变化通知器
  ///
  /// 独立于 WorkspaceProvider 的全局 notifyListeners，
  /// 选区变化时只通知底部状态栏的字数显示局部重建，避免 EditorContainer 整体重建。
  final ValueNotifier<int> selectedWordCountNotifier = ValueNotifier<int>(0);

  /// 选中字数（读取通知器当前值，保留以兼容弹窗等读取场景）
  int get selectedWordCount => selectedWordCountNotifier.value;

  /// 选区字数统计防抖定时器（拖动选区时高频触发，合并计算避免阻塞 UI）
  Timer? _selectedWordCountTimer;

  /// 上次整章字数统计所依据的文本快照与结果
  ///
  /// 每次按键都会统计整章字数，长章节下是 O(全文) 的重复扫描。
  /// 记下上次统计的文本与结果后，只需比较新旧文本的公共前缀/后缀，
  /// 对变化片段单独计数再加减，结果与全量统计完全一致。
  String? _wordCountBaseText;
  int _wordCountBaseValue = 0;

  /// 备份文件路径（仅备份预览类型使用）
  /// 同时也作为备份预览标签页的唯一标识依据
  final String? backupFilePath;

  /// 备份预览标签页对应的原始章节标题（不含时间后缀）
  final String? originalChapterTitle;

  /// 备份预览标签页对应的原始书籍 UUID
  final String? originalBookUuid;

  /// 备份预览标签页对应的原始分卷名
  final String? originalVolumeName;

  /// 备份预览标签页对应的原始内容是否为设定类型
  /// true 表示原始标签页是设定，false 表示章节
  final bool originalIsSetting;

  /// 备份预览标签页对应的原始设定项文件路径
  ///
  /// 备份不保存图片副本，预览时据此从设定项目录的 image 文件夹读取图片；
  /// 章节备份或路径未知时为空。
  final String? originalSettingItemFilePath;

  EditorTab({
    required this.id,
    required this.title,
    required this.type,
    this.icon,
    this.isModified = false,
    this.isPreview = false,
    this.autoFocusFirstNode = false,
    this.restoreLastEditPosition = false,
    this.isHovered = false,
    this.cursorPosition,
    this.textController,
    this.chapterTitleController,
    this.spanBuilder,
    this.wordCount = 0,
    this.topicCount = 0,
    this.backupFilePath,
    this.originalChapterTitle,
    this.originalBookUuid,
    this.originalVolumeName,
    this.originalIsSetting = false,
    this.originalSettingItemFilePath,
  });

  /// 是否为只读标签页
  bool get isReadOnly => type == EditorTabType.backupPreview;

  /// 是否支持查找替换（只读标签页只支持查找，不支持替换）
  bool get canReplace => type != EditorTabType.backupPreview;

  /// 是否使用大纲编辑器（设定项或大纲备份预览）
  bool get usesOutlineEditor =>
      type == EditorTabType.settings ||
      (type == EditorTabType.backupPreview && originalIsSetting);

  /// 更新字数统计
  ///
  /// 与上次统计的文本比较公共前缀与公共后缀，只对中间变化片段重新计数，
  /// 长章节连续输入时由 O(全文) 降为 O(变化量 + 前后缀比较)。
  /// 结果与 `WordCountUtils.countWords(全文)` 逐字等价。
  void updateWordCount() {
    final controller = textController;
    if (controller == null) return;

    final String text = controller.text;
    final String? base = _wordCountBaseText;

    // 文本未变（重复触发）时直接复用上次结果
    // 不能用 identical 判定：同一内容可能是不同实例，会白跑一遍前后缀扫描
    if (base != null && base.length == text.length && base == text) return;

    if (base != null) {
      final int oldLen = base.length;
      final int newLen = text.length;
      final int minLen = oldLen < newLen ? oldLen : newLen;

      int prefix = 0;
      while (prefix < minLen && base.codeUnitAt(prefix) == text.codeUnitAt(prefix)) {
        prefix++;
      }

      // 公共后缀不与公共前缀重叠
      int suffix = 0;
      final int maxSuffix = minLen - prefix;
      while (suffix < maxSuffix &&
          base.codeUnitAt(oldLen - 1 - suffix) == text.codeUnitAt(newLen - 1 - suffix)) {
        suffix++;
      }

      // 按码元区间统计变化片段，不用 substring：文首编辑时变化片段接近全文，
      // substring 会复制整章文本，比全量统计更重
      final int removed = WordCountUtils.countWordsRange(base, prefix, oldLen - suffix);
      final int added = WordCountUtils.countWordsRange(text, prefix, newLen - suffix);
      wordCount = _wordCountBaseValue - removed + added;
      _wordCountBaseText = text;
      _wordCountBaseValue = wordCount;
      return;
    }

    wordCount = WordCountUtils.countWords(text);
    _wordCountBaseText = text;
    _wordCountBaseValue = wordCount;
  }

  /// 清空字数统计基线
  ///
  /// 基线是「上一份文本 + 该文本的字数」这一对快照，两者必须成对更新。
  /// 文本被程序化整体替换（备份恢复、内容重载等）后调用本方法丢弃快照，
  /// 下一次 [updateWordCount] 会退化为全量统计，避免基线指向已不存在的文本。
  void resetWordCountBaseline() {
    _wordCountBaseText = null;
    _wordCountBaseValue = 0;
  }

  /// 更新选中字数统计（防抖）
  ///
  /// 拖动选区时该回调高频触发，延迟 10ms 合并计算：
  /// 选区在 10ms 内持续变化则不断推迟计算，直至稳定后才执行一次字数统计，
  /// 并通过 [selectedWordCountNotifier] 通知底部状态栏局部刷新。
  void updateSelectedWordCountDebounced() {
    if (textController == null) return;
    _selectedWordCountTimer?.cancel();
    _selectedWordCountTimer = Timer(const Duration(milliseconds: 10), () {
      final controller = textController!;
      final selection = CodeLineSelectionUtils.flatSelectionOf(controller.text, controller.selection);
      if (selection.baseOffset != selection.extentOffset) {
        // 有选中内容：统计选区文本字数
        final selectedText = controller.text.substring(
          selection.start,
          selection.end,
        );
        selectedWordCountNotifier.value = WordCountUtils.countWords(selectedText);
      } else {
        // 没有选中内容：清零
        selectedWordCountNotifier.value = 0;
      }
    });
  }

  /// 获取默认图标
  IconData get defaultIcon {
    switch (type) {
      case EditorTabType.chapter:
        return Icons.description_outlined;
      case EditorTabType.settings:
        return Icons.format_list_bulleted;
      case EditorTabType.backupPreview:
        return Icons.history_outlined;
    }
  }

  /// 释放资源
  void dispose() {
    textController?.dispose();
    chapterTitleController?.dispose();
    _selectedWordCountTimer?.cancel();
    selectedWordCountNotifier.dispose();
  }
}

/// 右侧边栏面板类型定义
///
/// 标识右侧边栏当前展示的面板类型，用于面板切换与缓存恢复。
enum RightSidebarType {
  // 排版设置面板已撤销：其全部功能并入章节编辑器的格式设置卡片
  other,     // 其他设置
  search,    // 全文搜索
  history,   // 历史版本
  tools,     // 工具
  backup,    // 备份设置（移动端独立入口，仅展示备份相关区块）
  stats,     // 字数统计（移动端独立入口，仅展示统计区块）
}

/// 全文搜索匹配行信息
class GlobalSearchMatchLine {
  /// 行号（从1开始）
  final int lineNumber;

  /// 行内容
  final String lineContent;

  /// 该行中的匹配次数
  final int matchCount;

  /// 该行在全文中的起始偏移量
  final int startOffset;

  const GlobalSearchMatchLine({
    required this.lineNumber,
    required this.lineContent,
    required this.matchCount,
    required this.startOffset,
  });
}

/// 全文搜索结果（按文件分组）
///
/// 一个结果对应一个章节或一个大纲文件（设定项）
class GlobalSearchResult {
  /// 目标文件 UUID（章节 UUID 或设定项 UUID）
  final String targetUuid;

  /// 目标文件标题
  final String title;

  /// 卷名（章节所属分卷）或分组名（大纲所属设定分组）
  final String groupName;

  /// 是否为大纲文件的搜索结果
  final bool isOutline;

  /// 该文件中的总匹配数
  final int totalMatches;

  /// 匹配行列表
  final List<GlobalSearchMatchLine> matchLines;

  const GlobalSearchResult({
    required this.targetUuid,
    required this.title,
    required this.groupName,
    required this.isOutline,
    required this.totalMatches,
    required this.matchLines,
  });
}

/// 敏感词检测结果（按章节分组）
///
/// 一个结果对应一个含有敏感词的章节，匹配行复用全文搜索的行结构，
/// 使结果列表与跳转定位共用同一套行偏移量。
class SensitiveWordScanResult {
  /// 章节 UUID
  final String chapterUuid;

  /// 章节标题
  final String title;

  /// 章节所属分卷名
  final String groupName;

  /// 该章节中的敏感词命中总数
  final int totalMatches;

  /// 命中行列表
  final List<GlobalSearchMatchLine> matchLines;

  const SensitiveWordScanResult({
    required this.chapterUuid,
    required this.title,
    required this.groupName,
    required this.totalMatches,
    required this.matchLines,
  });
}