part of '../workspace_provider.dart';

/// 目录列表域 Mixin
///
/// 管理左侧边栏的章节、分卷、设定分组、设定项数据状态与 CRUD 操作，
/// 以及章节/设定项文件的读写。通过 [WorkspaceStateBase] 的协调接口
/// 与 [EditorMixin]（Phase 4 引入）交互，如删除数据时关闭对应标签页。
mixin BookDataMixin on WorkspaceStateBase {
  // ================= 书籍数据 =================

  /// 当前书籍
  BookModel? _currentBook;

  /// 当前书籍的章节列表
  List<ChapterModel> _chapters = [];

  /// 当前书籍的分卷列表
  List<VolumeModel> _volumes = [];

  /// 当前书籍的设定分组列表
  List<SettingGroupModel> _settingGroups = [];

  /// 当前书籍的设定项列表
  List<SettingItemModel> _settingItems = [];

  /// 获取当前书籍
  BookModel? get currentBook => _currentBook;

  /// 获取当前书籍标题
  String get bookTitle => _currentBook?.title ?? '未知书籍';

  /// 获取章节列表
  ///
  /// 使用 [UnmodifiableListView] 提供只读视图而不是复制一份列表：
  /// 这些 getter 会在 build 阶段被高频访问，列表长度可达数千，
  /// 复制会带来每次 O(n) 的分配开销，只读视图是 O(1) 包装。
  List<ChapterModel> get chapters => UnmodifiableListView(_chapters);

  /// 获取分卷列表（按 orderIndex 排序）
  List<VolumeModel> get volumes => UnmodifiableListView(_volumes);

  /// 获取设定分组列表（按 orderIndex 排序）
  List<SettingGroupModel> get settingGroups => UnmodifiableListView(_settingGroups);

  /// 获取设定项列表
  List<SettingItemModel> get settingItems => UnmodifiableListView(_settingItems);

  // ================= 数据加载 =================

  /// 加载当前书籍的章节列表
  Future<void> _loadChapters() async {
    if (_currentBook == null) return;

    _chapters = await DriftStore.instance.chaptersByBook(_currentBook!.uuid);
    // 章节列表重载意味着可能出现外部改动（云同步、导入、恢复、删除），
    // 搜索缓存一律作废，宁可重新读盘也不返回过期文本
    _clearSearchTextCache();
  }

  /// 加载当前书籍的分卷列表
  Future<void> _loadVolumes() async {
    if (_currentBook == null) return;

    _volumes = await DriftStore.instance.volumesByBook(_currentBook!.uuid);
  }

  /// 加载当前书籍的设定分组列表
  Future<void> _loadSettingGroups() async {
    if (_currentBook == null) return;

    _settingGroups = await DriftStore.instance.settingGroupsByBook(_currentBook!.uuid);
  }

  /// 加载当前书籍的设定项列表
  Future<void> _loadSettingItems() async {
    if (_currentBook == null) return;

    _settingItems = await DriftStore.instance.settingItemsByBook(_currentBook!.uuid);
  }

  // ================= 路径辅助 =================

  /// 获取书籍文件夹路径
  String get bookFolderPath {
    if (_currentBook == null) return '';
    return _bookFolderService.bookFolderPath(_currentBook!);
  }

  /// 获取章节文件的完整路径
  String getChapterFilePath(ChapterModel chapter) {
    if (_currentBook == null) return '';
    return _bookFolderService.chapterFilePath(_currentBook!, chapter);
  }

  /// 获取设定项文件的完整路径
  String getSettingItemFilePath(SettingItemModel item) {
    if (_currentBook == null) return '';
    return _bookFolderService.settingItemFilePath(_currentBook!, item);
  }

  /// 获取标签页对应的文件路径
  ///
  /// 仅章节类型和备份预览类型返回有效路径，其他类型返回 null
  String? getTabFilePath(EditorTab tab) {
    switch (tab.type) {
      case EditorTabType.chapter:
        // 章节可能已被云同步删除，查不到时按无路径处理
        final chapter = _chapters.where((c) => c.uuid == tab.id).firstOrNull;
        if (chapter == null) return null;
        return getChapterFilePath(chapter);
      case EditorTabType.settings:
        final item = _settingItems.where((i) => i.uuid == tab.id).firstOrNull;
        if (item == null) return null;
        return getSettingItemFilePath(item);
      case EditorTabType.backupPreview:
        return tab.backupFilePath;
    }
  }

  // ================= 章节文件读写 =================

  /// 读取章节文件内容
  @override
  Future<String> readChapterContent(ChapterModel chapter) async {
    return await tryReadChapterContent(chapter) ?? '';
  }

  /// 读取章节内容，读取失败时返回 null
  ///
  /// 与 [readChapterContent] 的区别在于能区分「内容为空」与「读取失败」，
  /// 供编辑器在读取失败时展示错误占位并阻止保存。
  Future<String?> tryReadChapterContent(ChapterModel chapter) async {
    try {
      final filePath = getChapterFilePath(chapter);
      final file = File(filePath);

      if (!await file.exists()) {
        debugPrint('章节文件不存在: $filePath');
        return null;
      }

      return await file.readAsString();
    } catch (e) {
      debugPrint('读取章节文件失败: $e');
      return null;
    }
  }

  // ================= 全文搜索文本缓存 =================

  /// 全文搜索用的章节文本缓存（按章节 uuid 索引，插入顺序即最近使用顺序）
  ///
  /// 全文搜索每次关键词变化都要重扫全书，同一批章节文件会被反复读取与解码；
  /// 缓存后连续输入、切换大小写敏感等操作不再重复磁盘 IO。
  /// 内容变化由保存、删除、章节列表重载三条路径同步失效，避免返回过期文本。
  final Map<String, String> _searchTextCache = <String, String>{};
  static const int _searchTextCacheMaxEntries = 96;
  static const int _searchTextCacheMaxChars = 8 * 1024 * 1024;
  int _searchTextCacheChars = 0;

  /// 读取供全文搜索使用的章节文本（命中缓存则跳过磁盘读取）
  Future<String> readChapterContentForSearch(ChapterModel chapter) async {
    final String? cached = _searchTextCache.remove(chapter.uuid);
    if (cached != null) {
      // 命中后重新插到末尾，维持最近使用顺序
      _searchTextCache[chapter.uuid] = cached;
      return cached;
    }
    final String content = await readChapterContent(chapter);
    _putSearchTextCache(chapter.uuid, content);
    return content;
  }

  /// 写入搜索文本缓存，并按条目数/总字符数淘汰最久未使用的条目
  void _putSearchTextCache(String uuid, String content) {
    final String? previous = _searchTextCache.remove(uuid);
    if (previous != null) _searchTextCacheChars -= previous.length;
    // 单章内容就超过上限时不入缓存，避免一条挤掉全部
    if (content.length > _searchTextCacheMaxChars) return;
    _searchTextCache[uuid] = content;
    _searchTextCacheChars += content.length;
    while (_searchTextCache.length > _searchTextCacheMaxEntries ||
        (_searchTextCacheChars > _searchTextCacheMaxChars && _searchTextCache.length > 1)) {
      final String oldestKey = _searchTextCache.keys.first;
      final String removed = _searchTextCache.remove(oldestKey)!;
      _searchTextCacheChars -= removed.length;
    }
  }

  /// 清空搜索文本缓存（切换书籍、重载章节列表时调用）
  void _clearSearchTextCache() {
    _searchTextCache.clear();
    _searchTextCacheChars = 0;
  }

  /// 内容写盘时转为后台 isolate 做 UTF-8 编码的字符数阈值
  ///
  /// [File.writeAsString] 的 String→UTF-8 编码发生在调用方 isolate，
  /// 数万字以上的超长章节一次编码会占用主线程数毫秒到十几毫秒，
  /// 与自动保存的帧调度叠加时表现为偶发掉帧；编码本身是纯计算，
  /// 转后台 isolate 后主线程只承担一次字节缓冲复制。
  /// 阈值以下同步编码更快，避免每次保存都付 isolate 启动与消息往返的成本。
  static const int _backgroundEncodeThreshold = 60000;

  /// 已确认存在的父目录路径集合
  ///
  /// 自动保存时每秒都会写一次章节文件，旧实现在每次写入前都做一次
  /// `parent.exists()` 系统调用。图书目录结构在写作过程中几乎不变，
  /// 记下确认过的目录即可省掉高频路径上的 stat；一旦写入失败（目录被外部
  /// 删除，如云同步、恢复、回收站清理），会剔除该路径并重建目录后重试一次，
  /// 保证缓存不会把新内容写丢。
  final Set<String> _confirmedParentDirs = <String>{};

  /// 目录缓存的条目上限
  ///
  /// 长篇作品加上多本书会累积大量路径字符串，超过上限时整体作废；
  /// 重建成本只是每个目录一次 stat，不影响正确性。
  static const int _confirmedParentDirsMaxEntries = 256;

  /// 确保文件的父目录存在（带路径缓存，命中时零 IO）
  Future<void> _ensureParentDir(File file) async {
    final parentDir = file.parent;
    if (_confirmedParentDirs.contains(parentDir.path)) return;
    if (!await parentDir.exists()) {
      await parentDir.create(recursive: true);
    }
    if (_confirmedParentDirs.length >= _confirmedParentDirsMaxEntries) {
      _confirmedParentDirs.clear();
    }
    _confirmedParentDirs.add(parentDir.path);
  }

  /// 把文本内容写入文件，超长内容在后台 isolate 完成 UTF-8 编码
  ///
  /// 写入结果与 [File.writeAsString]（默认 UTF-8、无 BOM）逐字节一致；
  /// 后台编码分支使用 [File.writeAsBytes] 并强制刷盘，保证保存后立即落盘。
  /// 父目录可能在写入前被外部删除，此时作废目录缓存、重建目录后重试一次。
  Future<void> _writeContentToFile(File file, String content) async {
    await _ensureParentDir(file);
    try {
      await _writeContentOnce(file, content);
    } on FileSystemException {
      _confirmedParentDirs.remove(file.parent.path);
      await _ensureParentDir(file);
      await _writeContentOnce(file, content);
    }
  }

  /// 单次写入（已完成父目录检查，不含重试逻辑）
  Future<void> _writeContentOnce(File file, String content) async {
    // 直接覆盖原文件时，若写到一半进程被系统回收（安卓端切后台写盘尤为常见），
    // 磁盘上会留下截断的半截正文，旧内容已被覆盖、新内容又不完整。
    // 改为先写同目录临时文件并刷盘，再用 rename 原子替换：
    // 任何时刻磁盘上的章节文件要么是旧内容、要么是完整的新内容。
    final File tempFile =
        File('${file.path}.tmp${DateTime.now().microsecondsSinceEpoch}');
    try {
      if (content.length < _backgroundEncodeThreshold) {
        await tempFile.writeAsString(content, flush: true);
      } else {
        final Uint8List bytes = await compute(_encodeUtf8ForIsolate, content);
        await tempFile.writeAsBytes(bytes, flush: true);
      }
      await tempFile.rename(file.path);
    } catch (e) {
      // 替换失败（如目标被外部程序占用）时清掉临时文件，
      // 异常继续上抛，交由上层重建目录后重试一次
      try {
        if (await tempFile.exists()) await tempFile.delete();
      } catch (cleanupError) {
        // 清理写入用临时文件失败不能盖掉原始异常，下面仍要 rethrow
        debugPrint('章节临时文件清理失败: ${tempFile.path}，$cleanupError');
      }
      rethrow;
    }
  }

  /// 保存章节内容到文件
  /// [chapter] 章节模型
  /// [content] 章节内容
  /// [knownWordCount] 调用方已统计好的字数（内容与编辑器文本一致时传入，
  /// 免去保存路径上重复的整章扫描）
  /// 返回是否保存成功
  @override
  Future<bool> saveChapterContent(
    ChapterModel chapter,
    String content, {
    bool reloadChapters = true,
    int? knownWordCount,
  }) async {
    try {
      final filePath = getChapterFilePath(chapter);
      final file = File(filePath);

      // 写入文件（父目录检查已带缓存，超长内容在后台 isolate 完成 UTF-8 编码）
      await _writeContentToFile(file, content);

      // 计算字数（调用方已统计过时直接复用，避免同一份长文本被扫描两次）
      final wordCount = knownWordCount ?? WordCountUtils.countWords(content);

      // 更新数据库中的字数和修改时间
      final previousWordCount = chapter.wordCount;
      chapter.wordCount = wordCount;
      chapter.updatedAt = DateTime.now();

      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveChapter(chapter);

        // 更新书籍总字数（按增量维护，避免每次保存都全表扫描累加）
        await _applyWordCountDelta(previousWordCount, wordCount);
      });

      // 刷新章节列表
      //
      // 批量保存（保存全部/自动保存）时由调用方在循环结束后统一刷新一次，
      // 避免每个标签页都触发一次全表查询与列表重建。
      if (reloadChapters) {
        await _loadChapters();
      }

      // 通知刷新书架（更新最近编辑显示）
      //
      // 自动保存每秒都会走到这里，改为节流合并：持续输入时不会反复触发
      // 书架的数据库查询与列表重建，退出工作台前会由 flush 补齐最后一次。
      _scheduleBookshelfRefresh();

      // 保存当前章节的光标位置到缓存（用于下次打开时恢复）
      await saveChapterCursorPositionIfAny(chapter.uuid);

      // 磁盘内容已刷新，搜索缓存同步为新内容（放在章节列表重载之后，
      // 避免刚写入的条目被重载时的整体作废清掉）
      _putSearchTextCache(chapter.uuid, content);

      return true;
    } catch (e) {
      debugPrint('保存章节文件失败: $e');
      return false;
    }
  }

  /// 累计触发全量重算书籍总字数的保存次数阈值
  ///
  /// 增量维护在正常运行下与全量累加完全等价；每累计这么多次保存做一次
  /// 全量重算，用于自愈历史数据中可能出现的不一致，同时避免频繁全表扫描。
  static const int _fullRecalcSaveInterval = 64;

  /// 距上次全量重算书籍总字数已经过的保存次数
  int _savesSinceFullRecalc = 0;

  /// 维护当前书籍的总字数
  ///
  /// 常规情况只按本次章节字数变化量更新书籍总字数（O(1)）；
  /// 出现负数越界或累计到重算阈值时，回退为全量重算以保证数值正确。
  /// 必须在写事务内调用，保证读取到的章节字数为最新值。
  Future<void> _applyWordCountDelta(
    int previousWordCount,
    int wordCount,
  ) async {
    final book = _currentBook;
    if (book == null) return;

    final delta = wordCount - previousWordCount;
    var totalWordCount = book.wordCount + delta;
    _savesSinceFullRecalc++;

    if (totalWordCount < 0 || _savesSinceFullRecalc >= _fullRecalcSaveInterval) {
      _savesSinceFullRecalc = 0;
      final allChapters = await DriftStore.instance.chaptersByBook(book.uuid);
      totalWordCount = allChapters.fold<int>(0, (sum, c) => sum + c.wordCount);
    }

    book.wordCount = totalWordCount;
    book.updatedAt = DateTime.now();

    // 这里直接落库：调用方事务回滚时最坏是字数先更新、章节记录回滚，
    // 下次保存会按实际章节重新算回来
    await DriftStore.instance.saveBook(book);
  }

  // ================= 章节 CRUD =================

  /// 清理文件名中的非法字符
  String _sanitizeFileName(String fileName) {
    // 移除 Windows 文件名中不允许的字符: \ / : * ? " < > |
    return fileName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
  }

  /// 目标路径已被占用时另取文件名，返回实际路径与所用序号
  ///
  /// 序号为 1 表示沿用目标路径。重命名正文时若目标位置已存在同名文件，
  /// 直接 rename 会静默覆盖对方内容，必须绕开
  ({String path, int suffix}) _resolveUniqueTargetPath({
    required String desiredPath,
    required String currentPath,
  }) {
    if (desiredPath == currentPath || !File(desiredPath).existsSync()) {
      return (path: desiredPath, suffix: 1);
    }
    final int sepIndex = desiredPath.lastIndexOf(Platform.pathSeparator);
    final String dir = sepIndex >= 0 ? desiredPath.substring(0, sepIndex + 1) : '';
    final String name = sepIndex >= 0 ? desiredPath.substring(sepIndex + 1) : desiredPath;
    final int dotIndex = name.lastIndexOf('.');
    final String stem = dotIndex > 0 ? name.substring(0, dotIndex) : name;
    final String ext = dotIndex > 0 ? name.substring(dotIndex) : '';
    for (int index = 2; index < 1000; index++) {
      final String candidate = '$dir$stem ($index)$ext';
      if (!File(candidate).existsSync()) {
        return (path: candidate, suffix: index);
      }
    }
    final int fallback = DateTime.now().microsecondsSinceEpoch;
    return (path: '$dir$stem ($fallback)$ext', suffix: fallback);
  }

  /// 给相对路径的文件名追加序号，保留扩展名
  ///
  /// `正文/第一章.txt` + 2 -> `正文/第一章 (2).txt`
  String _withNameSuffix(String relativePath, int index) {
    final int slashIndex = relativePath.lastIndexOf('/');
    final String dir = slashIndex >= 0 ? relativePath.substring(0, slashIndex + 1) : '';
    final String name = slashIndex >= 0 ? relativePath.substring(slashIndex + 1) : relativePath;
    final int dotIndex = name.lastIndexOf('.');
    final String stem = dotIndex > 0 ? name.substring(0, dotIndex) : name;
    final String ext = dotIndex > 0 ? name.substring(dotIndex) : '';
    return '$dir$stem ($index)$ext';
  }

  /// 更新章节标题
  /// [refreshUi] 为 false 时跳过列表重载与通知，由调用方批量改名后统一收尾
  /// 返回是否更新成功
  Future<bool> _updateChapterTitle(
    ChapterModel chapter,
    String newTitle, {
    bool refreshUi = true,
  }) async {
    // 检查章节标题是否发生了变化
    if (chapter.title == newTitle) return true;

    // 保存旧的文件路径
    final oldFilePath = getChapterFilePath(chapter);

    // 保存旧标题用于重命名备份目录
    final oldTitle = chapter.title;

    // 重命名失败时必须把内存模型一起还原：只改内存不改磁盘会让章节停在
    // 「标题新、文件仍在旧路径」的错位状态，后续保存按新路径写盘，
    // 旧文件变成无人引用的孤儿正文
    final String oldRelativePath = chapter.filePath;
    final DateTime oldUpdatedAt = chapter.updatedAt;

    // 更新章节标题
    chapter.title = newTitle;
    chapter.updatedAt = DateTime.now();

    // 生成新的文件路径
    String newRelativePath;
    final volumeName = getVolumeName(chapter.volumeUuid);
    if (volumeName.isNotEmpty) {
      newRelativePath = joinRelativePath([
        _sanitizeFileName(volumeName),
        '${_sanitizeFileName(chapter.title)}${GlobalConstants.chapterFileExtension}',
      ]);
    } else {
      newRelativePath = '${_sanitizeFileName(chapter.title)}${GlobalConstants.chapterFileExtension}';
    }
    chapter.filePath = newRelativePath;

    // 生成新的完整文件路径
    final newFilePath = getChapterFilePath(chapter);

    // 重命名文件
    try {
      final oldFile = File(oldFilePath);
      if (await oldFile.exists()) {
        final newFile = File(newFilePath);
        // 确保新文件的父目录存在
        final parentDir = newFile.parent;
        if (!await parentDir.exists()) {
          await parentDir.create(recursive: true);
        }
        // 同分卷下已有同名章节时，rename 会静默覆盖对方正文，
        // 这里追加「 (n)」另取文件名，并把实际路径写回章节
        final ({String path, int suffix}) target = _resolveUniqueTargetPath(
          desiredPath: newFilePath,
          currentPath: oldFilePath,
        );
        if (target.suffix > 1) {
          chapter.filePath = _withNameSuffix(chapter.filePath, target.suffix);
        }
        // 重命名文件
        await oldFile.rename(target.path);
      }
    } catch (e) {
      debugPrint('重命名章节文件失败: $e');
      chapter.title = oldTitle;
      chapter.filePath = oldRelativePath;
      chapter.updatedAt = oldUpdatedAt;
      return false;
    }

    // 重命名备份目录
    if (_currentBook != null) {
      await BackupService.instance.renameChapterBackupDir(
        bookUuid: _currentBook!.uuid,
        oldChapterTitle: oldTitle,
        newChapterTitle: newTitle,
        volumeName: getVolumeName(chapter.volumeUuid),
      );
    }

    // 更新备份计时器中的章节标题
    BackupService.instance.updateTabBackupInfo(
      tabId: chapter.uuid,
      chapterTitle: newTitle,
    );

    // 更新数据库中的章节标题和文件路径
    // 实际落盘的路径可能因重名追加了序号，回滚时按它搬回
    final String actualFilePath = getChapterFilePath(chapter);
    try {
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveChapter(chapter);
      });
    } catch (e) {
      // 正文已改名、记录没写成：章节仍指向旧路径，打开就读不到内容，
      // 下次保存还会往旧路径写一份新正文。这里把正文与备份目录搬回旧名，
      // 并还原内存模型，让本次改名整体失败
      debugPrint('更新章节记录失败: $e');
      try {
        final File renamed = File(actualFilePath);
        if (await renamed.exists() && !await File(oldFilePath).exists()) {
          await renamed.rename(oldFilePath);
        }
        if (_currentBook != null) {
          await BackupService.instance.renameChapterBackupDir(
            bookUuid: _currentBook!.uuid,
            oldChapterTitle: newTitle,
            newChapterTitle: oldTitle,
            volumeName: getVolumeName(chapter.volumeUuid),
          );
        }
      } catch (rollbackError) {
        debugPrint('回滚章节文件失败: $rollbackError');
      }
      BackupService.instance.updateTabBackupInfo(
        tabId: chapter.uuid,
        chapterTitle: oldTitle,
      );
      chapter.title = oldTitle;
      chapter.filePath = oldRelativePath;
      chapter.updatedAt = oldUpdatedAt;
      return false;
    }

    if (refreshUi) {
      // 刷新章节列表
      await _loadChapters();

      // _loadChapters 只替换内部列表、不发出变更通知，而目录面板的标题来自
      // provider.chapters，必须在这里主动通知，否则重命名后目录里仍是旧标题
      notifyDataChanged();

      // 章节改名已落盘，交由云同步服务安排一次同步
      _notifyBookshelfRefresh();
    }

    return true;
  }

  /// 新建章节
  /// [title] 章节标题
  /// [volumeUuid] 分卷 UUID，空字符串表示无分卷
  /// 返回新建的章节模型，失败返回 null
  Future<ChapterModel?> addChapter({
    required String title,
    String volumeUuid = '',
  }) async {
    if (_currentBook == null) return null;

    // 检查同一分卷下是否已存在同名章节
    final existing = _chapters.where(
      (c) => c.title == title && c.volumeUuid == volumeUuid,
    );
    if (existing.isNotEmpty) return null;

    // 计算排序序号
    final globalMaxOrder = _chapters.fold<int>(0, (max, c) => c.orderIndex > max ? c.orderIndex : max);
    final volumeChapters = _chapters.where((c) => c.volumeUuid == volumeUuid).toList();
    final volumeMaxOrder = volumeChapters.fold<int>(0, (max, c) => c.volumeOrderIndex > max ? c.volumeOrderIndex : max);

    // 生成文件路径
    String filePath;
    final volumeName = getVolumeName(volumeUuid);
    if (volumeName.isNotEmpty) {
      filePath = joinRelativePath([
        _sanitizeFileName(volumeName),
        '${_sanitizeFileName(title)}${GlobalConstants.chapterFileExtension}',
      ]);
    } else {
      filePath = '${_sanitizeFileName(title)}${GlobalConstants.chapterFileExtension}';
    }

    // 创建章节模型
    final chapter = ChapterModel()
      ..uuid = const Uuid().v4()
      ..bookUuid = _currentBook!.uuid
      ..title = title
      ..volumeUuid = volumeUuid
      ..orderIndex = globalMaxOrder + 1
      ..volumeOrderIndex = volumeMaxOrder + 1
      ..wordCount = 0
      ..filePath = filePath
      ..createdAt = DateTime.now()
      ..updatedAt = DateTime.now();

    // 创建章节文件
    String? createdFilePath;
    try {
      final fullPath = getChapterFilePath(chapter);
      // 目录里可能已经有一个同名文件（上次写库失败留下的孤儿，或导入、同步
      // 残留的正文），直接 writeAsString 会把那份内容清空，这里另取不冲突的名字
      final ({String path, int suffix}) target = _resolveUniqueTargetPath(
        desiredPath: fullPath,
        currentPath: '',
      );
      if (target.suffix > 1) {
        chapter.filePath = _withNameSuffix(chapter.filePath, target.suffix);
      }
      final file = File(target.path);
      final parentDir = file.parent;
      if (!await parentDir.exists()) {
        await parentDir.create(recursive: true);
      }
      // 根据首行缩进设置写入初始内容；缩进由排版实现时不写缩进字符
      final bool useCharIndent = SettingsService.instance.isFirstLineIndentEnabled &&
          SettingsService.instance.isFullWidthSpaceIndentEnabled;
      final initialContent = useCharIndent ? '\u{3000}\u{3000}' : '';
      await file.writeAsString(initialContent);
      createdFilePath = target.path;
    } catch (e) {
      debugPrint('创建章节文件失败: $e');
      return null;
    }

    // 写入数据库：写不进去就把刚建的文件删掉，否则目录里会多一个列表里
    // 查不到的孤儿正文，下次新建同标题章节还得绕开它
    final DateTime? oldBookUpdatedAt = _currentBook?.updatedAt;
    try {
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveChapter(chapter);

        // 更新书籍修改时间
        if (_currentBook != null) {
          _currentBook!.updatedAt = DateTime.now();
        }
      });
      if (_currentBook != null) {
        await DriftStore.instance.saveBook(_currentBook!);
      }
    } catch (e) {
      debugPrint('写入章节记录失败: $e');
      try {
        final File file = File(createdFilePath);
        if (await file.exists()) {
          await file.delete();
        }
      } catch (deleteError) {
        debugPrint('清理未入库的章节文件失败: $deleteError');
      }
      if (_currentBook != null && oldBookUpdatedAt != null) {
        _currentBook!.updatedAt = oldBookUpdatedAt;
      }
      return null;
    }

    // 刷新章节列表
    await _loadChapters();

    // 通知刷新书架（更新最近编辑显示）
    _notifyBookshelfRefresh();

    notifyDataChanged();

    return chapter;
  }

  /// 重命名章节
  /// [chapterUuid] 章节UUID
  /// [newTitle] 新标题
  /// 返回是否重命名成功
  Future<bool> renameChapter({
    required String chapterUuid,
    required String newTitle,
  }) async {
    final chapter = _chapters.where((c) => c.uuid == chapterUuid).firstOrNull;
    if (chapter == null) return false;

    // 检查同一分卷下是否已存在同名章节
    final existing = _chapters.where(
      (c) => c.title == newTitle && c.volumeUuid == chapter.volumeUuid && c.uuid != chapterUuid,
    );
    if (existing.isNotEmpty) return false;

    final success = await _updateChapterTitle(chapter, newTitle);
    if (success) {
      // 同步更新已打开标签页的标题和标题输入框
      final tab = _openedTabs.where((t) => t.id == chapterUuid).firstOrNull;
      if (tab != null) {
        tab.title = newTitle;
        if (tab.chapterTitleController != null) {
          tab.chapterTitleController!.text = newTitle;
        }
      }
      // 标签页标题同步后需再通知一次，让标签栏和目录一起重建
      notifyDataChanged();
    }
    return success;
  }

  /// 取某个分卷内第一个带序号章节的序号
  ///
  /// 删除前调用，作为删除后重新编号的起点，避免把 21 起步的卷改成从 1 开始。
  /// 整卷都没有可解析的序号时返回 null。
  int? _firstNumberInVolume(String? volumeUuid) {
    final siblings =
        _chapters.where((c) => c.volumeUuid == volumeUuid).toList()
          ..sort((a, b) => a.volumeOrderIndex.compareTo(b.volumeOrderIndex));
    for (final chapter in siblings) {
      final info = ChapterNumberUtils.parseChapterNumber(chapter.title);
      if (info != null) return info.number;
    }
    return null;
  }

  /// 删除章节后把该分卷剩余章节的序号补成连续
  ///
  /// [startNumber] 为该卷删除前首个带序号章节的序号，重编号从这里起算，
  /// 于是删掉「第1章」后原「第2章」会变成「第1章」。
  /// 解析不出序号的标题（「序章」「番外」等）保持原样，也不占用序号。
  Future<void> _renumberChaptersAfterDelete({
    required String? volumeUuid,
    required int startNumber,
  }) async {
    final siblings =
        _chapters.where((c) => c.volumeUuid == volumeUuid).toList()
          ..sort((a, b) => a.volumeOrderIndex.compareTo(b.volumeOrderIndex));
    if (siblings.isEmpty) return;

    var nextNumber = startNumber;
    var changed = false;
    for (final chapter in siblings) {
      final newTitle = ChapterNumberUtils.renumberTitleTo(
        chapter.title,
        nextNumber,
      );
      // 无序号章节不参与编号，也不消耗序号位
      if (newTitle == null) continue;
      nextNumber += 1;
      if (newTitle == chapter.title) continue;

      // 批量改名不逐次刷新，避免删除一次触发多次列表重载与云同步
      final renamed = await _updateChapterTitle(
        chapter,
        newTitle,
        refreshUi: false,
      );
      if (!renamed) continue;
      changed = true;

      // 标题输入框与标签栏必须一起改，否则下次保存会把旧序号写回标题
      final tab = _openedTabs.where((t) => t.id == chapter.uuid).firstOrNull;
      if (tab != null) {
        tab.title = newTitle;
        if (tab.chapterTitleController != null) {
          tab.chapterTitleController!.text = newTitle;
        }
      }
    }

    if (!changed) return;
    await _loadChapters();
    notifyDataChanged();
    _notifyBookshelfRefresh();
  }

  /// 删除章节
  /// [chapterUuid] 章节UUID
  /// 返回是否删除成功
  Future<bool> deleteChapter({required String chapterUuid}) async {
    // 固定当前书籍引用：后续 await 期间用户可能切换或关闭书籍
    final bookAtStart = _currentBook;
    if (bookAtStart == null) return false;

    final chapter = _chapters.where((c) => c.uuid == chapterUuid).firstOrNull;
    if (chapter == null) return false;

    // 删除前记下该卷的起始序号，删除后据此把卷内序号补连续
    final renumberStart = _firstNumberInVolume(chapter.volumeUuid);

    // 关闭该章节的标签页（如果已打开）
    final tabIndex = _openedTabs.indexWhere((t) => t.id == chapterUuid);
    if (tabIndex != -1) {
      closeTab(chapterUuid);
    }

    // 将章节移入回收站，失败时中止删除，避免出现章节记录已删而正文已移走的不可恢复状态
    final volumeName = getVolumeName(chapter.volumeUuid);

    final movedToRecycleBin = await RecycleItemService.instance
        .moveChapterToRecycleBin(
          chapter: chapter,
          bookTitle: bookAtStart.title,
          volumeName: volumeName,
          chapterFilePath: getChapterFilePath(chapter),
        );
    if (!movedToRecycleBin) {
      debugPrint('章节移入回收站失败，已取消删除: $chapterUuid');
      return false;
    }

    // 从数据库中删除章节记录
    final int oldWordCount = bookAtStart.wordCount;
    final DateTime oldUpdatedAt = bookAtStart.updatedAt;
    try {
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.deleteChapter(chapter.id);

        // 更新书籍总字数
        final allChapters = await DriftStore.instance.chaptersByBook(bookAtStart.uuid);
        final totalWordCount = allChapters.fold<int>(0, (sum, c) => sum + c.wordCount);
        bookAtStart.wordCount = totalWordCount;
        bookAtStart.updatedAt = DateTime.now();
      });
      await DriftStore.instance.saveBook(bookAtStart);
    } catch (e) {
      // 正文已经搬进回收站，记录却还在库里：不搬回来就会变成「记录在、
      // 正文空白」的状态，用户下次保存还会按原路径写出一份空正文
      debugPrint('删除章节记录失败，正在撤销回收: $e');
      await RecycleItemService.instance.undoRecycle(
        itemUuid: chapterUuid,
        itemType: RecycleItemType.chapter.value,
        originalFilePath: getChapterFilePath(chapter),
      );
      bookAtStart.wordCount = oldWordCount;
      bookAtStart.updatedAt = oldUpdatedAt;
      return false;
    }

    // 章节记录删除成功后再清理历史备份：
    // 顺序反过来的话，写库失败会留下一条指向不存在文件的章节记录，且历史版本已丢
    try {
      final backupPath = await AppPaths.instance.getBackupPath();
      final sanitizedChapter = _sanitizeFileName(chapter.title);
      String chapterBackupPath;
      if (volumeName.isNotEmpty) {
        final sanitizedVolume = _sanitizeFileName(volumeName);
        chapterBackupPath = '$backupPath${Platform.pathSeparator}${bookAtStart.uuid}${Platform.pathSeparator}chapters${Platform.pathSeparator}$sanitizedVolume${Platform.pathSeparator}$sanitizedChapter';
      } else {
        chapterBackupPath = '$backupPath${Platform.pathSeparator}${bookAtStart.uuid}${Platform.pathSeparator}chapters${Platform.pathSeparator}$sanitizedChapter';
      }
      final backupDir = Directory(chapterBackupPath);
      if (await backupDir.exists()) {
        await backupDir.delete(recursive: true);
      }
    } catch (e) {
      debugPrint('删除章节备份目录失败: $e');
    }

    // 刷新章节列表（期间若已切换到其它书籍则跳过，避免覆盖其章节列表）
    if (identical(_currentBook, bookAtStart)) {
      await _loadChapters();

      // 章节删掉后卷内序号会断开，按删除前的起始序号补齐
      if (renumberStart != null) {
        await _renumberChaptersAfterDelete(
          volumeUuid: chapter.volumeUuid,
          startNumber: renumberStart,
        );
      }
    }

    // 清理章节光标位置缓存
    await ChapterCursorCacheService.instance.removeChapter(
      bookUuid: bookAtStart.uuid,
      chapterUuid: chapterUuid,
    );

    // 章节已彻底删除，关闭它的历史备份预览标签：
    // 此时标签指向的备份目录已被清掉，留着只会打开一个读不出内容的空标签
    closeBackupPreviewTabsOfSource(
      bookUuid: bookAtStart.uuid,
      sourceTitle: chapter.title,
      volumeName: volumeName,
      isSetting: false,
    );

    notifyDataChanged();
    // 同步书架最近编辑与字数显示
    _notifyBookshelfRefresh();

    return true;
  }

  /// 批量删除章节
  /// [chapterUuids] 要删除的章节UUID列表
  /// 返回成功删除的数量
  Future<int> batchDeleteChapters({required List<String> chapterUuids}) async {
    // 固定当前书籍引用：后续 await 期间用户可能切换或关闭书籍
    final bookAtStart = _currentBook;
    if (bookAtStart == null || chapterUuids.isEmpty) return 0;

    // 取出待删除的章节对象
    final chaptersToDelete = _chapters
        .where((c) => chapterUuids.contains(c.uuid))
        .toList();
    if (chaptersToDelete.isEmpty) return 0;

    // 集中关闭已打开的章节标签页
    for (final chapter in chaptersToDelete) {
      if (_openedTabs.any((t) => t.id == chapter.uuid)) {
        closeTab(chapter.uuid);
      }
    }

    // 删除前按分卷记下起始序号，删除后逐卷把序号补连续
    final renumberStarts = <String?, int>{};
    for (final volumeUuid in {for (final c in chaptersToDelete) c.volumeUuid}) {
      final startNumber = _firstNumberInVolume(volumeUuid);
      if (startNumber != null) renumberStarts[volumeUuid] = startNumber;
    }

    // 批量将章节移入回收站
    final movedCount = await RecycleItemService.instance
        .moveChaptersToRecycleBinBatch(
          chapters: chaptersToDelete,
          bookTitle: bookAtStart.title,
          bookFolderPath: bookFolderPath,
          volumeNameOf: getVolumeName,
        );
    // 任一章节搬入失败即整批回滚，此时不能继续删记录与备份
    if (movedCount < chaptersToDelete.length) {
      debugPrint('批量移入回收站失败，已整批回滚，取消后续删除');
      return 0;
    }

    // 删除所有章节记录、重算总字数、更新书籍
    final int oldWordCount = bookAtStart.wordCount;
    final DateTime oldBookUpdatedAt = bookAtStart.updatedAt;
    try {
      await DriftStore.instance.runTxn(() async {
        for (final chapter in chaptersToDelete) {
          await DriftStore.instance.deleteChapter(chapter.id);
        }

        // 重新查询剩余章节并累计总字数
        final remainingChapters = await DriftStore.instance.chaptersByBook(bookAtStart.uuid);
        final totalWordCount = remainingChapters.fold<int>(
          0,
          (sum, c) => sum + c.wordCount,
        );
        bookAtStart.wordCount = totalWordCount;
        bookAtStart.updatedAt = DateTime.now();
      });
      await DriftStore.instance.saveBook(bookAtStart);
    } catch (e) {
      // 正文已经整批搬进回收站，记录却还在库里：逐条搬回来再把书籍统计还原，
      // 否则这批章节打开都是空白，用户重试还会在回收站里留下重复条目
      debugPrint('批量删除章节记录失败，正在撤销回收: $e');
      for (final chapter in chaptersToDelete) {
        await RecycleItemService.instance.undoRecycle(
          itemUuid: chapter.uuid,
          itemType: RecycleItemType.chapter.value,
          originalFilePath: _bookFolderService.chapterFilePath(
            bookAtStart,
            chapter,
          ),
        );
      }
      bookAtStart.wordCount = oldWordCount;
      bookAtStart.updatedAt = oldBookUpdatedAt;
      return 0;
    }

    // 章节记录删除成功后再清理历史备份，避免写库失败时历史已不可追
    final backupPath = await AppPaths.instance.getBackupPath();
    for (final chapter in chaptersToDelete) {
      try {
        final sanitizedChapter = _sanitizeFileName(chapter.title);
        final volumeName = getVolumeName(chapter.volumeUuid);
        String chapterBackupPath;
        if (volumeName.isNotEmpty) {
          final sanitizedVolume = _sanitizeFileName(volumeName);
          chapterBackupPath = '$backupPath${Platform.pathSeparator}${bookAtStart.uuid}${Platform.pathSeparator}chapters${Platform.pathSeparator}$sanitizedVolume${Platform.pathSeparator}$sanitizedChapter';
        } else {
          chapterBackupPath = '$backupPath${Platform.pathSeparator}${bookAtStart.uuid}${Platform.pathSeparator}chapters${Platform.pathSeparator}$sanitizedChapter';
        }
        final backupDir = Directory(chapterBackupPath);
        if (await backupDir.exists()) {
          await backupDir.delete(recursive: true);
        }
      } catch (e) {
        debugPrint('删除章节备份目录失败: $e');
      }
    }

    // 刷新章节列表（期间若已切换到其它书籍则跳过，避免覆盖其章节列表）
    if (identical(_currentBook, bookAtStart)) {
      await _loadChapters();

      // 逐卷补齐删除后断开的序号
      for (final entry in renumberStarts.entries) {
        await _renumberChaptersAfterDelete(
          volumeUuid: entry.key,
          startNumber: entry.value,
        );
      }
    }

    // 集中清理章节光标位置缓存
    for (final chapter in chaptersToDelete) {
      await ChapterCursorCacheService.instance.removeChapter(
        bookUuid: bookAtStart.uuid,
        chapterUuid: chapter.uuid,
      );
    }

    // 这批章节已彻底删除，逐章关掉它们的历史备份预览标签
    for (final chapter in chaptersToDelete) {
      closeBackupPreviewTabsOfSource(
        bookUuid: bookAtStart.uuid,
        sourceTitle: chapter.title,
        volumeName: getVolumeName(chapter.volumeUuid),
        isSetting: false,
      );
    }

    // 通知 UI 刷新并同步书架最近编辑/字数
    notifyDataChanged();
    _notifyBookshelfRefresh();

    return chaptersToDelete.length;
  }

  /// 收集可移动到目标分卷的章节（跳过已在目标分卷与目标分卷下重名的）
  List<ChapterModel> _collectMovableChapters(
    List<String> chapterUuids,
    String targetVolumeUuid,
  ) {
    final chaptersToMove = <ChapterModel>[];
    for (final chapterUuid in chapterUuids) {
      final chapter = _chapters.where((c) => c.uuid == chapterUuid).firstOrNull;
      if (chapter == null) continue;
      if (chapter.volumeUuid == targetVolumeUuid) continue;
      // 检查目标分卷下是否已存在同名章节
      final existing = _chapters.where(
        (c) => c.title == chapter.title && c.volumeUuid == targetVolumeUuid,
      );
      if (existing.isNotEmpty) continue;
      chaptersToMove.add(chapter);
    }
    return chaptersToMove;
  }

  /// 目标分卷内下一个可用的分卷内排序序号
  int _nextVolumeOrderIndex(String volumeUuid, {String? excludeUuid}) {
    final sameVolume = _chapters.where(
      (c) =>
          c.volumeUuid == volumeUuid &&
          (excludeUuid == null || c.uuid != excludeUuid),
    );
    final int maxOrder = sameVolume.fold<int>(
      0,
      (max, c) => c.volumeOrderIndex > max ? c.volumeOrderIndex : max,
    );
    return maxOrder + 1;
  }

  /// 生成移动后章节的文件相对路径
  String _buildMovedChapterRelativePath(String volumeName, String chapterTitle) {
    final String fileName =
        '${_sanitizeFileName(chapterTitle)}${GlobalConstants.chapterFileExtension}';
    if (volumeName.isEmpty) return fileName;
    return joinRelativePath([_sanitizeFileName(volumeName), fileName]);
  }

  /// 移动章节正文文件到新路径，失败只记录日志
  Future<bool> _moveChapterDataFile({
    required ChapterModel chapter,
    required String oldFilePath,
  }) async {
    try {
      final File oldFile = File(oldFilePath);
      if (!await oldFile.exists()) return true;
      final File newFile = File(getChapterFilePath(chapter));
      final Directory parentDir = newFile.parent;
      if (!await parentDir.exists()) {
        await parentDir.create(recursive: true);
      }
      // 目标分卷下可能残留同名文件，直接 rename 会覆盖它，按「 (n)」另取文件名
      final ({String path, int suffix}) target = _resolveUniqueTargetPath(
        desiredPath: newFile.path,
        currentPath: oldFilePath,
      );
      if (target.suffix > 1) {
        chapter.filePath = _withNameSuffix(chapter.filePath, target.suffix);
      }
      await oldFile.rename(target.path);
      return true;
    } catch (e) {
      debugPrint('移动章节文件失败: $e');
      return false;
    }
  }

  /// 拼出章节备份目录路径（分卷名为空时直接落在 chapters 下）
  String _chapterBackupPath({
    required String backupPath,
    required String bookUuid,
    required String volumeName,
    required String sanitizedChapter,
  }) {
    final String sep = Platform.pathSeparator;
    final String base = '$backupPath$sep$bookUuid${sep}chapters$sep';
    if (volumeName.isEmpty) return '$base$sanitizedChapter';
    return '$base${_sanitizeFileName(volumeName)}$sep$sanitizedChapter';
  }

  /// 移动章节备份目录到目标分卷目录下，失败只记录日志
  Future<void> _moveChapterBackupDir({
    required ChapterModel chapter,
    required String oldVolumeName,
    required String newVolumeName,
    required String bookUuid,
  }) async {
    try {
      final String backupPath = await AppPaths.instance.getBackupPath();
      final String sanitizedChapter = _sanitizeFileName(chapter.title);
      final String oldBackupPath = _chapterBackupPath(
        backupPath: backupPath,
        bookUuid: bookUuid,
        volumeName: oldVolumeName,
        sanitizedChapter: sanitizedChapter,
      );
      final String newBackupPath = _chapterBackupPath(
        backupPath: backupPath,
        bookUuid: bookUuid,
        volumeName: newVolumeName,
        sanitizedChapter: sanitizedChapter,
      );
      final Directory oldBackupDir = Directory(oldBackupPath);
      if (!await oldBackupDir.exists()) return;
      final Directory newBackupDir = Directory(newBackupPath);
      if (await newBackupDir.exists()) return;
      if (!await newBackupDir.parent.exists()) {
        await newBackupDir.parent.create(recursive: true);
      }
      await oldBackupDir.rename(newBackupPath);
    } catch (e) {
      debugPrint('移动章节备份目录失败: $e');
    }
  }

  /// 同步备份服务中记录的章节分卷信息
  void _updateChapterBackupInfo(ChapterModel chapter, String volumeName) {
    BackupService.instance.updateTabBackupInfo(
      tabId: chapter.uuid,
      chapterTitle: chapter.title,
      volumeName: volumeName,
    );
  }

  /// 写库失败时把已搬进新分卷的章节正文与备份目录搬回原分卷
  ///
  /// 只在「新路径存在且旧路径不存在」时搬回，避免覆盖原分卷里已有的同名文件；
  /// 回滚过程中的异常只记录日志，不能掩盖原始写库错误。
  Future<void> _rollbackMovedChapterAndBackup({
    required ChapterModel chapter,
    required String oldFilePath,
    required String oldVolumeName,
    required String newVolumeName,
    required String bookUuid,
  }) async {
    try {
      final String movedFilePath = getChapterFilePath(chapter);
      if (movedFilePath.isNotEmpty && movedFilePath != oldFilePath) {
        final File movedFile = File(movedFilePath);
        final File oldFile = File(oldFilePath);
        if (await movedFile.exists() && !await oldFile.exists()) {
          if (!await oldFile.parent.exists()) {
            await oldFile.parent.create(recursive: true);
          }
          await movedFile.rename(oldFilePath);
        }
      }
    } catch (e) {
      debugPrint('回滚章节正文失败: $e');
    }

    try {
      final String backupPath = await AppPaths.instance.getBackupPath();
      final String sanitizedChapter = _sanitizeFileName(chapter.title);
      final String oldBackupPath = _chapterBackupPath(
        backupPath: backupPath,
        bookUuid: bookUuid,
        volumeName: oldVolumeName,
        sanitizedChapter: sanitizedChapter,
      );
      final String newBackupPath = _chapterBackupPath(
        backupPath: backupPath,
        bookUuid: bookUuid,
        volumeName: newVolumeName,
        sanitizedChapter: sanitizedChapter,
      );
      if (oldBackupPath != newBackupPath) {
        final Directory newBackupDir = Directory(newBackupPath);
        final Directory oldBackupDir = Directory(oldBackupPath);
        if (await newBackupDir.exists() && !await oldBackupDir.exists()) {
          if (!await oldBackupDir.parent.exists()) {
            await oldBackupDir.parent.create(recursive: true);
          }
          await newBackupDir.rename(oldBackupPath);
        }
      }
    } catch (e) {
      debugPrint('回滚章节备份目录失败: $e');
    }

    // 备份计时器记的分卷名也跟着回到原分卷
    _updateChapterBackupInfo(chapter, oldVolumeName);
  }

  /// 批量移动章节到指定分卷
  /// [chapterUuids] 要移动的章节UUID列表
  /// [targetVolumeUuid] 目标分卷UUID，空字符串表示未分卷
  /// 返回成功移动的数量
  Future<int> batchMoveChaptersToVolume({
    required List<String> chapterUuids,
    required String targetVolumeUuid,
  }) async {
    if (_currentBook == null) return 0;

    final targetVolumeName = getVolumeName(targetVolumeUuid);

    // 收集可移动的章节（跳过目标分卷相同和目标分卷下重名的）
    final chaptersToMove = _collectMovableChapters(
      chapterUuids,
      targetVolumeUuid,
    );
    if (chaptersToMove.isEmpty) return 0;

    // 按全局 orderIndex 排序，确保移动项在目标分卷中的相对顺序与原始顺序一致
    chaptersToMove.sort((a, b) => a.orderIndex.compareTo(b.orderIndex));

    // 计算目标分卷内的起始排序序号
    int nextVolumeOrderIndex = _nextVolumeOrderIndex(targetVolumeUuid);
    final String bookUuid = _currentBook!.uuid;

    // 逐个移动文件和备份目录（文件系统操作无法批量）
    int movedCount = 0;
    // 记录已落盘的章节，供写库失败时逐条搬回原分卷
    final List<
      ({
        ChapterModel chapter,
        String oldFilePath,
        String oldVolumeName,
        String oldVolumeUuid,
        int oldVolumeOrderIndex,
        String oldRelativePath,
        DateTime oldUpdatedAt,
      })
    >
    movedEntries = [];
    for (final chapter in chaptersToMove) {
      final oldVolumeName = getVolumeName(chapter.volumeUuid);
      final oldFilePath = getChapterFilePath(chapter);

      // 记录回滚所需的旧状态：正文文件搬移失败时整个章节要回到原分卷
      final String oldVolumeUuid = chapter.volumeUuid;
      final int oldVolumeOrderIndex = chapter.volumeOrderIndex;
      final String oldRelativePath = chapter.filePath;
      final DateTime oldUpdatedAt = chapter.updatedAt;

      // 更新章节的分卷归属和排序
      chapter.volumeUuid = targetVolumeUuid;
      chapter.updatedAt = DateTime.now();
      chapter.volumeOrderIndex = nextVolumeOrderIndex++;
      chapter.filePath = _buildMovedChapterRelativePath(
        targetVolumeName,
        chapter.title,
      );

      // 正文文件没搬成功就整体回滚并跳过，否则章节记录会指向不存在的文件
      if (!await _moveChapterDataFile(chapter: chapter, oldFilePath: oldFilePath)) {
        chapter.volumeUuid = oldVolumeUuid;
        chapter.volumeOrderIndex = oldVolumeOrderIndex;
        chapter.filePath = oldRelativePath;
        chapter.updatedAt = oldUpdatedAt;
        nextVolumeOrderIndex--;
        continue;
      }
      await _moveChapterBackupDir(
        chapter: chapter,
        oldVolumeName: oldVolumeName,
        newVolumeName: targetVolumeName,
        bookUuid: bookUuid,
      );
      _updateChapterBackupInfo(chapter, targetVolumeName);
      movedEntries.add((
        chapter: chapter,
        oldFilePath: oldFilePath,
        oldVolumeName: oldVolumeName,
        oldVolumeUuid: oldVolumeUuid,
        oldVolumeOrderIndex: oldVolumeOrderIndex,
        oldRelativePath: oldRelativePath,
        oldUpdatedAt: oldUpdatedAt,
      ));
      movedCount++;
    }

    // 一个都没搬成功时不必写库，也不触发同步
    if (movedCount == 0) return 0;

    // 单事务批量更新所有章节记录和书籍修改时间
    final DateTime previousBookUpdatedAt = _currentBook!.updatedAt;
    try {
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveChapters(chaptersToMove);
        _currentBook!.updatedAt = DateTime.now();
      });
      if (_currentBook != null) {
        await DriftStore.instance.saveBook(_currentBook!);
      }
    } catch (e) {
      // 文件都已经搬进目标分卷，记录却没写成：章节仍指向旧路径，正文读不出来。
      // 逆序把每条章节的正文与备份目录搬回原分卷，再还原内存模型，整批不生效
      debugPrint('批量更新章节记录失败: $e');
      for (final entry in movedEntries.reversed) {
        await _rollbackMovedChapterAndBackup(
          chapter: entry.chapter,
          oldFilePath: entry.oldFilePath,
          oldVolumeName: entry.oldVolumeName,
          newVolumeName: targetVolumeName,
          bookUuid: bookUuid,
        );
        entry.chapter.volumeUuid = entry.oldVolumeUuid;
        entry.chapter.volumeOrderIndex = entry.oldVolumeOrderIndex;
        entry.chapter.filePath = entry.oldRelativePath;
        entry.chapter.updatedAt = entry.oldUpdatedAt;
      }
      _currentBook!.updatedAt = previousBookUpdatedAt;
      return 0;
    }

    // 重建全局 orderIndex 并刷新章节列表
    await _rebuildGlobalOrderIndex();
    notifyDataChanged();

    // 章节移动已落盘，交由云同步服务安排一次同步
    _notifyBookshelfRefresh();

    return movedCount;
  }

  /// 移动章节到指定分卷
  /// [chapterUuid] 章节UUID
  /// [targetVolumeUuid] 目标分卷UUID，空字符串表示未分卷
  /// 返回是否移动成功
  Future<bool> moveChapterToVolume({
    required String chapterUuid,
    required String targetVolumeUuid,
  }) async {
    if (_currentBook == null) return false;

    // 固定书籍 UUID：后续 await 期间用户可能切换书籍，回滚仍要用原书籍的备份目录
    final String bookUuid = _currentBook!.uuid;

    final chapter = _chapters.where((c) => c.uuid == chapterUuid).firstOrNull;
    if (chapter == null) return false;

    // 目标分卷与当前分卷相同，无需移动
    if (chapter.volumeUuid == targetVolumeUuid) return false;

    // 检查目标分卷下是否已存在同名章节
    final existing = _chapters.where(
      (c) =>
          c.title == chapter.title &&
          c.volumeUuid == targetVolumeUuid &&
          c.uuid != chapterUuid,
    );
    if (existing.isNotEmpty) return false;

    // 保存旧的文件路径与分卷名
    final oldFilePath = getChapterFilePath(chapter);
    final oldVolumeName = getVolumeName(chapter.volumeUuid);
    final newVolumeName = getVolumeName(targetVolumeUuid);

    // 记录回滚所需的旧状态
    final String oldVolumeUuid = chapter.volumeUuid;
    final int oldVolumeOrderIndex = chapter.volumeOrderIndex;
    final String oldRelativePath = chapter.filePath;
    final DateTime oldUpdatedAt = chapter.updatedAt;

    // 更新章节的分卷归属、排序与文件路径
    chapter.volumeUuid = targetVolumeUuid;
    chapter.updatedAt = DateTime.now();
    chapter.filePath = _buildMovedChapterRelativePath(
      newVolumeName,
      chapter.title,
    );
    chapter.volumeOrderIndex = _nextVolumeOrderIndex(
      targetVolumeUuid,
      excludeUuid: chapterUuid,
    );

    // 移动章节文件，失败时回滚内存状态后终止，避免 UI 与磁盘不一致
    if (!await _moveChapterDataFile(chapter: chapter, oldFilePath: oldFilePath)) {
      chapter.volumeUuid = oldVolumeUuid;
      chapter.volumeOrderIndex = oldVolumeOrderIndex;
      chapter.filePath = oldRelativePath;
      chapter.updatedAt = oldUpdatedAt;
      return false;
    }
    await _moveChapterBackupDir(
      chapter: chapter,
      oldVolumeName: oldVolumeName,
      newVolumeName: newVolumeName,
      bookUuid: _currentBook!.uuid,
    );
    _updateChapterBackupInfo(chapter, newVolumeName);

    // 更新数据库
    try {
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveChapter(chapter);
      });
    } catch (e) {
      // 正文与备份目录已搬进目标分卷，记录却没写成：章节仍指向旧路径，正文读不出来。
      // 这里把正文与备份目录搬回原分卷，再还原内存模型，整体不生效
      debugPrint('更新章节记录失败: $e');
      await _rollbackMovedChapterAndBackup(
        chapter: chapter,
        oldFilePath: oldFilePath,
        oldVolumeName: oldVolumeName,
        newVolumeName: newVolumeName,
        bookUuid: bookUuid,
      );
      chapter.volumeUuid = oldVolumeUuid;
      chapter.volumeOrderIndex = oldVolumeOrderIndex;
      chapter.filePath = oldRelativePath;
      chapter.updatedAt = oldUpdatedAt;
      return false;
    }

    // 重建全局 orderIndex 并刷新章节列表
    await _rebuildGlobalOrderIndex();
    notifyDataChanged();

    // 章节移动已落盘，交由云同步服务安排一次同步
    _notifyBookshelfRefresh();
    return true;
  }

  // ================= 分卷辅助 =================

  /// 根据分卷 UUID 获取分卷名称
  String getVolumeName(String volumeUuid) {
    if (volumeUuid.isEmpty) return '';
    final volume = _volumes.where((v) => v.uuid == volumeUuid).firstOrNull;
    return volume?.name ?? '';
  }

  /// 根据分卷名称获取分卷 UUID
  String getVolumeUuid(String volumeName) {
    if (volumeName.isEmpty) return '';
    final volume = _volumes.where((v) => v.name == volumeName).firstOrNull;
    return volume?.uuid ?? '';
  }

  // ================= 分卷 CRUD =================

  /// 新建分卷
  /// [volumeName] 分卷名称
  /// 返回新建分卷的 UUID，失败返回 null
  Future<String?> addVolume({required String volumeName}) async {
    if (_currentBook == null) return null;
    if (volumeName.trim().isEmpty) return null;

    // 检查是否已存在同名分卷
    if (_volumes.any((v) => v.name == volumeName)) return null;

    // 计算排序序号
    final maxOrder = _volumes.fold<int>(0, (max, v) => v.orderIndex > max ? v.orderIndex : max);

    // 创建分卷模型
    final volume = VolumeModel()
      ..uuid = const Uuid().v4()
      ..bookUuid = _currentBook!.uuid
      ..name = volumeName
      ..orderIndex = maxOrder + 1
      ..createdAt = DateTime.now()
      ..updatedAt = DateTime.now();

    // 创建分卷目录
    final chaptersDir = '$bookFolderPath${Platform.pathSeparator}chapters';
    final volumeDir = Directory('$chaptersDir${Platform.pathSeparator}${_sanitizeFileName(volumeName)}');
    bool createdDir = false;
    try {
      if (!await volumeDir.exists()) {
        await volumeDir.create(recursive: true);
        createdDir = true;
      }
    } catch (e) {
      debugPrint('创建分卷目录失败: $e');
      return null;
    }

    // 写入数据库：写不进去就把刚建的空目录清掉，避免留下没有记录的空分卷目录
    try {
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveVolume(volume);
      });
    } catch (e) {
      debugPrint('写入分卷记录失败: $e');
      if (createdDir) {
        try {
          if (await volumeDir.exists()) {
            await volumeDir.delete(recursive: true);
          }
        } catch (deleteError) {
          debugPrint('清理未入库的分卷目录失败: $deleteError');
        }
      }
      // 调用方按返回 null 提示「分卷创建失败」，不要抛出去打断弹窗流程
      return null;
    }

    // 刷新分卷列表
    await _loadVolumes();

    notifyDataChanged();

    // 新建分卷已落盘，交由云同步服务安排一次同步
    _notifyBookshelfRefresh();
    return volume.uuid;
  }

  /// 调整同一分卷内章节的顺序
  /// [volumeUuid] 分卷 UUID
  /// [oldIndex] 原索引
  /// [newIndex] 新索引
  Future<void> reorderChaptersInVolume(String volumeUuid, int oldIndex, int newIndex) async {
    if (_currentBook == null) return;

    // 获取该分卷下的所有章节，并按现有的 volumeOrderIndex 排序
    final volumeChapters = _chapters
        .where((c) => c.volumeUuid == volumeUuid)
        .toList()
      ..sort((a, b) => a.volumeOrderIndex.compareTo(b.volumeOrderIndex));

    // 章节与分卷共用同一套拖拽索引换算，边界（越界、拖回原位）在其中统一判断
    final int? insertIndex = resolveReorderInsertIndex(
      oldIndex: oldIndex,
      newIndex: newIndex,
      itemCount: volumeChapters.length,
    );
    if (insertIndex == null) return;

    // 写盘失败时数据库事务会整体回滚，但下面改动的是 _chapters 里的同一批对象，
    // 卷内序号、全局序号、修改时间和标题里的章节序号都要能还原，
    // 否则列表会停在拖动后的顺序与标题上，与磁盘内容不一致
    final backup = <
        String,
        ({
          int volumeOrderIndex,
          int orderIndex,
          DateTime updatedAt,
          String title,
        })>{
      for (final item in _chapters)
        item.uuid: (
          volumeOrderIndex: item.volumeOrderIndex,
          orderIndex: item.orderIndex,
          updatedAt: item.updatedAt,
          title: item.title,
        ),
    };

    final chapter = volumeChapters.removeAt(oldIndex);
    volumeChapters.insert(insertIndex, chapter);

    try {
      // 更新卷内序号与修改时间，修改时间保证排序变化参与同步合并
      final now = DateTime.now();
      for (int i = 0; i < volumeChapters.length; i++) {
        volumeChapters[i].volumeOrderIndex = i;
        volumeChapters[i].updatedAt = now;
      }

      // 位置变化后标题里的序号跟着走：调换位置的章节只交换序号数值，
      // 标题其余文字与章节正文仍跟随原章节，避免出现「第3章」排在「第1章」前面
      ChapterNumberUtils.renumberByPosition(volumeChapters);

      // 重建全局 orderIndex 并写入数据库
      await _rebuildGlobalOrderIndex();
    } catch (error) {
      for (final item in _chapters) {
        final original = backup[item.uuid];
        if (original == null) continue;
        item.volumeOrderIndex = original.volumeOrderIndex;
        item.orderIndex = original.orderIndex;
        item.updatedAt = original.updatedAt;
        item.title = original.title;
      }
      debugPrint('保存章节排序失败，已还原内存顺序: $error');
      notifyDataChanged();
      rethrow;
    }

    notifyDataChanged();

    // 章节排序已落盘，交由云同步服务安排一次同步
    _notifyBookshelfRefresh();
  }

  /// 重建所有章节的全局 orderIndex
  ///
  /// 按分卷顺序与卷内 volumeOrderIndex 重新分配全局 orderIndex，
  /// 确保 _chapters 按 orderIndex 排序时，各分卷内章节顺序与 volumeOrderIndex 一致。
  /// 同时将更新后的章节数据批量写入数据库。
  Future<void> _rebuildGlobalOrderIndex() async {
    // 写盘失败时事务会回滚，但内存里就地改写的序号与修改时间不会跟着回滚，
    // 这里先记下原值，失败时整体还原
    final previousChapters = _chapters;
    final backup = <String, ({int orderIndex, DateTime updatedAt})>{
      for (final item in _chapters)
        item.uuid: (orderIndex: item.orderIndex, updatedAt: item.updatedAt),
    };

    // 按分卷分组（包含未分卷组）
    final groups = <String, List<ChapterModel>>{};
    for (final v in _volumes) {
      groups[v.uuid] = [];
    }
    groups[''] = [];

    for (final c in _chapters) {
      groups.putIfAbsent(c.volumeUuid, () => []).add(c);
    }

    // 卷内按 volumeOrderIndex 排序
    for (final list in groups.values) {
      list.sort((a, b) => a.volumeOrderIndex.compareTo(b.volumeOrderIndex));
    }

    // 按分卷顺序拼接（未分卷在前，各分卷按 orderIndex 排序）
    final newAllChapters = <ChapterModel>[];
    if (groups.containsKey('')) {
      newAllChapters.addAll(groups['']!);
    }
    for (final v in _volumes) {
      if (groups.containsKey(v.uuid)) {
        newAllChapters.addAll(groups[v.uuid]!);
      }
    }

    // 重新分配全局 orderIndex，序号变化的章节同步更新修改时间，
    // 使新的排序结果能参与云同步合并
    final now = DateTime.now();
    for (int i = 0; i < newAllChapters.length; i++) {
      final chapter = newAllChapters[i];
      if (chapter.orderIndex == i) continue;
      chapter.orderIndex = i;
      chapter.updatedAt = now;
    }

    _chapters = newAllChapters;

    // 立即通知 UI 更新，避免拖拽完成后因等待数据库写入而产生的闪烁
    notifyDataChanged();

    try {
      // 批量写入数据库
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveChapters(newAllChapters);
      });
    } catch (error) {
      for (final item in _chapters) {
        final original = backup[item.uuid];
        if (original == null) continue;
        item.orderIndex = original.orderIndex;
        item.updatedAt = original.updatedAt;
      }
      _chapters = previousChapters;
      debugPrint('保存章节全局序号失败，已还原内存顺序: $error');
      notifyDataChanged();
      rethrow;
    }
  }

  /// 调整分卷的显示顺序
  /// [oldIndex] 原索引
  /// [newIndex] 新索引（onReorder 语义：插入到该位置之前）
  Future<void> reorderVolumes(int oldIndex, int newIndex) async {
    if (_currentBook == null) return;

    final volumes = List<VolumeModel>.from(_volumes);
    final int? insertIndex = resolveReorderInsertIndex(
      oldIndex: oldIndex,
      newIndex: newIndex,
      itemCount: volumes.length,
    );
    if (insertIndex == null) return;

    // 写盘失败时数据库会回滚，内存里的分卷列表与序号需要按原状还原
    final previousVolumes = _volumes;
    final backup = <String, ({int orderIndex, DateTime updatedAt})>{
      for (final item in volumes)
        item.uuid: (orderIndex: item.orderIndex, updatedAt: item.updatedAt),
    };

    final volume = volumes.removeAt(oldIndex);
    volumes.insert(insertIndex, volume);

    // 重排分卷序号与修改时间，修改时间保证排序变化参与同步合并
    final now = DateTime.now();
    for (int i = 0; i < volumes.length; i++) {
      volumes[i].orderIndex = i;
      volumes[i].updatedAt = now;
    }
    _volumes = volumes;

    // 立即通知 UI 更新，避免等待数据库写入造成顺序生效延迟
    notifyDataChanged();

    try {
      // 写入数据库，并重建章节的全局 orderIndex（分卷顺序变化会影响章节归组顺序）
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveVolumes(volumes);
      });
      await _rebuildGlobalOrderIndex();
    } catch (error) {
      for (final item in volumes) {
        final original = backup[item.uuid];
        if (original == null) continue;
        item.orderIndex = original.orderIndex;
        item.updatedAt = original.updatedAt;
      }
      _volumes = previousVolumes;
      debugPrint('保存分卷排序失败，已还原内存顺序: $error');
      notifyDataChanged();
      rethrow;
    }

    notifyDataChanged();

    // 分卷排序已落盘，交由云同步服务安排一次同步
    _notifyBookshelfRefresh();
  }

  /// 切换分卷展开/折叠状态
  /// [volumeUuid] 分卷 UUID
  Future<void> toggleVolumeExpanded({required String volumeUuid}) async {
    final volume = _volumes.where((v) => v.uuid == volumeUuid).firstOrNull;
    if (volume == null) return;

    volume.isExpanded = !volume.isExpanded;

    await DriftStore.instance.runTxn(() async {
      await DriftStore.instance.saveVolume(volume);
    });

    notifyDataChanged();
  }

  /// 重命名分卷
  /// [volumeUuid] 分卷 UUID
  /// [newName] 新分卷名
  /// 返回是否重命名成功
  Future<bool> renameVolume({
    required String volumeUuid,
    required String newName,
  }) async {
    // 固定当前书籍引用：后续 await 期间用户可能切换或关闭书籍
    final bookAtStart = _currentBook;
    final bookFolderAtStart = bookFolderPath;
    if (bookAtStart == null) return false;
    // 章节列表同样快照，避免 await 期间切换书籍后改到别的书的章节
    final chaptersAtStart = List<ChapterModel>.from(_chapters);
    if (newName.trim().isEmpty) return false;

    // 查找分卷
    final volume = _volumes.where((v) => v.uuid == volumeUuid).firstOrNull;
    if (volume == null) return false;
    if (volume.name == newName) return true;

    // 检查是否已存在同名分卷
    if (_volumes.any((v) => v.name == newName && v.uuid != volumeUuid)) return false;

    final oldName = volume.name;

    // 重命名分卷目录
    final chaptersDir = '$bookFolderAtStart${Platform.pathSeparator}chapters';
    final oldDir = Directory('$chaptersDir${Platform.pathSeparator}${_sanitizeFileName(oldName)}');
    final newDir = Directory('$chaptersDir${Platform.pathSeparator}${_sanitizeFileName(newName)}');

    try {
      if (await oldDir.exists()) {
        if (!await newDir.parent.exists()) {
          await newDir.parent.create(recursive: true);
        }
        await oldDir.rename(newDir.path);
      }
    } catch (e) {
      debugPrint('重命名分卷目录失败: $e');
      return false;
    }

    // 重命名备份目录
    final backupPath = await AppPaths.instance.getBackupPath();
    final oldBackupDir = Directory('$backupPath${Platform.pathSeparator}${bookAtStart.uuid}${Platform.pathSeparator}chapters${Platform.pathSeparator}${_sanitizeFileName(oldName)}');
    final newBackupDir = Directory('$backupPath${Platform.pathSeparator}${bookAtStart.uuid}${Platform.pathSeparator}chapters${Platform.pathSeparator}${_sanitizeFileName(newName)}');

    try {
      if (await oldBackupDir.exists()) {
        if (!await newBackupDir.exists()) {
          await oldBackupDir.rename(newBackupDir.path);
        }
      }
    } catch (e) {
      debugPrint('重命名分卷备份目录失败: $e');
    }

    // 获取该分卷下的所有章节
    final volumeChapters = chaptersAtStart.where((c) => c.volumeUuid == volumeUuid).toList();

    // 记下改动前的路径与时间，写库失败时据此还原内存状态
    final previousChapterPaths = <String, (String, DateTime)>{
      for (final chapter in volumeChapters)
        chapter.uuid: (chapter.filePath, chapter.updatedAt),
    };
    final previousVolumeUpdatedAt = volume.updatedAt;

    // 更新所有章节的 filePath（volumeUuid 不变，只需更新路径中的分卷名部分）
    for (final chapter in volumeChapters) {
      chapter.updatedAt = DateTime.now();
      chapter.filePath = joinRelativePath([
        _sanitizeFileName(newName),
        '${_sanitizeFileName(chapter.title)}${GlobalConstants.chapterFileExtension}',
      ]);

      // 更新备份计时器中的分卷名
      BackupService.instance.updateTabBackupInfo(
        tabId: chapter.uuid,
        chapterTitle: chapter.title,
        volumeName: newName,
      );
    }

    // 更新分卷名称
    volume.name = newName;
    volume.updatedAt = DateTime.now();

    // 批量更新数据库
    try {
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveVolume(volume);
        for (final chapter in volumeChapters) {
          await DriftStore.instance.saveChapter(chapter);
        }
      });
    } catch (e) {
      // 目录已经改名，记录却没写成：章节 filePath 会指向不存在的文件，
      // 分卷名也还停在旧值。这里把目录和内存状态一起还原，让本次改名整体失败
      debugPrint('更新分卷名称失败: $e');
      try {
        if (await newDir.exists() && !await oldDir.exists()) {
          await oldDir.rename(newDir.path);
        }
        if (await newBackupDir.exists() && !await oldBackupDir.exists()) {
          await oldBackupDir.rename(newBackupDir.path);
        }
      } catch (rollbackError) {
        debugPrint('回滚分卷目录失败: $rollbackError');
      }
      for (final chapter in volumeChapters) {
        final previous = previousChapterPaths[chapter.uuid];
        if (previous == null) continue;
        chapter.filePath = previous.$1;
        chapter.updatedAt = previous.$2;
      }
      volume.name = oldName;
      volume.updatedAt = previousVolumeUpdatedAt;
      return false;
    }

    // 刷新列表；若 await 期间已切换书籍则跳过，避免覆盖新书状态
    if (identical(_currentBook, bookAtStart)) {
      await _loadVolumes();
      await _loadChapters();
    }

    // 更新已打开标签页中的分卷信息
    for (final tab in _openedTabs) {
      final chapter = volumeChapters.where((c) => c.uuid == tab.id).firstOrNull;
      if (chapter != null) {
        BackupService.instance.startTabBackupTimer(
          tabId: tab.id,
          bookUuid: bookAtStart.uuid,
          chapterTitle: tab.title,
          volumeName: newName,
          contentGetter: () => tab.textController?.text ?? '',
        );
      }
    }

    notifyDataChanged();

    // 分卷改名已落盘，交由云同步服务安排一次同步
    _notifyBookshelfRefresh();
    return true;
  }

  /// 删除分卷
  /// [volumeUuid] 分卷 UUID
  /// 返回是否删除成功
  Future<bool> deleteVolume({required String volumeUuid}) async {
    // 固定当前书籍引用：后续 await 期间用户可能切换或关闭书籍
    final bookAtStart = _currentBook;
    final bookFolderAtStart = bookFolderPath;
    if (bookAtStart == null) return false;

    // 查找分卷
    final volume = _volumes.where((v) => v.uuid == volumeUuid).firstOrNull;
    if (volume == null) return false;

    final volumeName = volume.name;

    // 获取该分卷下的所有章节
    final volumeChapters = _chapters.where((c) => c.volumeUuid == volumeUuid).toList();

    if (volumeChapters.isNotEmpty) {
      // 集中关闭已打开的章节标签页
      for (final chapter in volumeChapters) {
        if (_openedTabs.any((t) => t.id == chapter.uuid)) {
          closeTab(chapter.uuid);
        }
      }

      // 批量将章节移入回收站
      final movedCount = await RecycleItemService.instance
          .moveChaptersToRecycleBinBatch(
            chapters: volumeChapters,
            bookTitle: bookAtStart.title,
            bookFolderPath: bookFolderAtStart,
            volumeNameOf: getVolumeName,
          );
      // 任一章节搬入失败即整批回滚，此时不能删记录与备份
      if (movedCount < volumeChapters.length) {
        debugPrint('批量移入回收站失败，已整批回滚，取消删除分卷');
        return false;
      }

      // 删除所有章节记录、重算总字数、更新书籍
      final int oldWordCount = bookAtStart.wordCount;
      final DateTime oldUpdatedAt = bookAtStart.updatedAt;
      try {
        await DriftStore.instance.runTxn(() async {
          for (final chapter in volumeChapters) {
            await DriftStore.instance.deleteChapter(chapter.id);
          }

          // 重新查询剩余章节并累计总字数
          final remainingChapters = await DriftStore.instance.chaptersByBook(bookAtStart.uuid);
          final totalWordCount = remainingChapters.fold<int>(
            0,
            (sum, c) => sum + c.wordCount,
          );
          bookAtStart.wordCount = totalWordCount;
          bookAtStart.updatedAt = DateTime.now();
        });
        await DriftStore.instance.saveBook(bookAtStart);
      } catch (e) {
        // 整卷正文已经在回收站、章节记录还在库里：逐条搬回来再把书籍统计还原，
        // 否则整卷章节打开都是空白
        debugPrint('删除分卷内章节记录失败，正在撤销回收: $e');
        for (final chapter in volumeChapters) {
          await RecycleItemService.instance.undoRecycle(
            itemUuid: chapter.uuid,
            itemType: RecycleItemType.chapter.value,
            originalFilePath:
                '$bookFolderAtStart${Platform.pathSeparator}chapters'
                '${Platform.pathSeparator}${relativePathToPlatform(chapter.filePath)}',
          );
        }
        bookAtStart.wordCount = oldWordCount;
        bookAtStart.updatedAt = oldUpdatedAt;
        return false;
      }

      // 记录删掉之后才清历史备份：反过来写库失败时备份已经没了，
      // 撤销回收也只能拿回正文，历史版本无法恢复
      final backupPath = await AppPaths.instance.getBackupPath();
      final sanitizedVolume = _sanitizeFileName(volumeName);
      for (final chapter in volumeChapters) {
        try {
          final sanitizedChapter = _sanitizeFileName(chapter.title);
          final chapterBackupPath =
              '$backupPath${Platform.pathSeparator}${bookAtStart.uuid}${Platform.pathSeparator}chapters${Platform.pathSeparator}$sanitizedVolume${Platform.pathSeparator}$sanitizedChapter';
          final backupDir = Directory(chapterBackupPath);
          if (await backupDir.exists()) {
            await backupDir.delete(recursive: true);
          }
        } catch (e) {
          debugPrint('删除章节备份目录失败: $e');
        }
      }

      // 集中清理章节光标位置缓存
      for (final chapter in volumeChapters) {
        await ChapterCursorCacheService.instance.removeChapter(
          bookUuid: bookAtStart.uuid,
          chapterUuid: chapter.uuid,
        );
      }
    }

    // 从数据库中删除分卷记录
    // 先删记录再删目录：目录删掉后写库失败会留下「分卷还在、正文目录已空」
    // 的不可恢复状态，反过来最坏只是残留一个空目录
    try {
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.deleteVolume(volume.id);
      });
    } catch (e) {
      debugPrint('删除分卷记录失败: $e');
      return false;
    }

    // 删除分卷目录（如果还有残留）
    final chaptersDir = '$bookFolderAtStart${Platform.pathSeparator}chapters';
    final volumeDir = Directory('$chaptersDir${Platform.pathSeparator}${_sanitizeFileName(volumeName)}');
    try {
      if (await volumeDir.exists()) {
        await volumeDir.delete(recursive: true);
      }
    } catch (e) {
      debugPrint('删除分卷目录失败: $e');
    }

    // 删除分卷备份目录
    final backupPath = await AppPaths.instance.getBackupPath();
    final backupDir = Directory('$backupPath${Platform.pathSeparator}${bookAtStart.uuid}${Platform.pathSeparator}chapters${Platform.pathSeparator}${_sanitizeFileName(volumeName)}');
    try {
      if (await backupDir.exists()) {
        await backupDir.delete(recursive: true);
      }
    } catch (e) {
      debugPrint('删除分卷备份目录失败: $e');
    }

    // 一次性刷新章节和分卷列表；若已切换书籍则跳过
    if (identical(_currentBook, bookAtStart)) {
      await _loadChapters();
      await _loadVolumes();
    }

    // 通知 UI 刷新并同步书架最近编辑/字数
    notifyDataChanged();
    _notifyBookshelfRefresh();
    return true;
  }

  // ================= 设定数据操作 =================

  /// 根据分组 UUID 获取分组名称
  String getSettingGroupName(String groupUuid) {
    if (groupUuid.isEmpty) return '';
    final group = _settingGroups.where((g) => g.uuid == groupUuid).firstOrNull;
    return group?.name ?? '';
  }

  /// 读取设定项文件内容
  Future<String> readSettingItemContent(SettingItemModel item) async {
    try {
      final filePath = getSettingItemFilePath(item);
      final file = File(filePath);

      if (!await file.exists()) {
        debugPrint('设定项文件不存在: $filePath');
        return '';
      }

      return await file.readAsString();
    } catch (e) {
      debugPrint('读取设定项文件失败: $e');
      return '';
    }
  }

  /// 保存设定项内容到文件
  /// [item] 设定项模型
  /// [content] 设定项内容
  /// 返回是否保存成功
  Future<bool> saveSettingItemContent(SettingItemModel item, String content) async {
    try {
      final filePath = getSettingItemFilePath(item);
      final file = File(filePath);

      // 写入文件（父目录检查已带缓存，超长大纲同样在后台 isolate 编码）
      await _writeContentToFile(file, content);

      // 计算字数
      final wordCount = WordCountUtils.countWords(content);

      // 更新数据库中的字数和修改时间
      item.wordCount = wordCount;
      item.updatedAt = DateTime.now();

      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveSettingItem(item);

        // 更新书籍修改时间
        if (_currentBook != null) {
          _currentBook!.updatedAt = DateTime.now();
        }
      });
      if (_currentBook != null) {
        await DriftStore.instance.saveBook(_currentBook!);
      }

      // 刷新设定项列表
      await _loadSettingItems();

      // 通知刷新书架
      _notifyBookshelfRefresh();

      debugPrint('设定项保存成功: ${item.title}, 字数: $wordCount');
      return true;
    } catch (e) {
      debugPrint('保存设定项文件失败: $e');
      return false;
    }
  }

  /// 新建设定分组
  /// [name] 分组名称
  /// 返回新建的设定分组模型，失败返回 null
  Future<SettingGroupModel?> addSettingGroup({required String name}) async {
    if (_currentBook == null) return null;

    // 检查是否已存在同名分组
    if (_settingGroups.any((g) => g.name == name)) return null;

    // 计算排序序号
    final maxOrder = _settingGroups.fold<int>(0, (max, g) => g.orderIndex > max ? g.orderIndex : max);

    final group = SettingGroupModel()
      ..uuid = const Uuid().v4()
      ..bookUuid = _currentBook!.uuid
      ..name = name
      ..orderIndex = maxOrder + 1
      ..isExpanded = true
      ..createdAt = DateTime.now()
      ..updatedAt = DateTime.now();

    await DriftStore.instance.runTxn(() async {
      await DriftStore.instance.saveSettingGroup(group);

      // 更新书籍修改时间
      if (_currentBook != null) {
        _currentBook!.updatedAt = DateTime.now();
      }
    });
    if (_currentBook != null) {
      await DriftStore.instance.saveBook(_currentBook!);
    }

    await _loadSettingGroups();
    notifyDataChanged();

    // 新建分组已落盘，交由云同步服务安排一次同步
    _notifyBookshelfRefresh();

    return group;
  }

  /// 新建设定项
  /// [title] 设定项标题
  /// [groupUuid] 分组 UUID，空字符串表示未分组
  /// 返回新建的设定项模型，失败返回 null
  Future<SettingItemModel?> addSettingItem({
    required String title,
    String groupUuid = '',
  }) async {
    if (_currentBook == null) return null;

    // 检查同一分组下是否已存在同名设定项
    final existing = _settingItems.where(
      (i) => i.title == title && i.groupUuid == groupUuid,
    );
    if (existing.isNotEmpty) return null;

    // 计算排序序号
    final globalMaxOrder = _settingItems.fold<int>(0, (max, i) => i.orderIndex > max ? i.orderIndex : max);
    final groupItems = _settingItems.where((i) => i.groupUuid == groupUuid).toList();
    final groupMaxOrder = groupItems.fold<int>(0, (max, i) => i.groupOrderIndex > max ? i.groupOrderIndex : max);

    // 生成文件路径
    String filePath;
    final groupName = getSettingGroupName(groupUuid);
    if (groupName.isNotEmpty) {
      filePath = joinRelativePath([
        _sanitizeFileName(groupName),
        '${_sanitizeFileName(title)}${GlobalConstants.settingFileExtension}',
      ]);
    } else {
      filePath = '${_sanitizeFileName(title)}${GlobalConstants.settingFileExtension}';
    }

    final item = SettingItemModel()
      ..uuid = const Uuid().v4()
      ..bookUuid = _currentBook!.uuid
      ..title = title
      ..groupUuid = groupUuid
      ..orderIndex = globalMaxOrder + 1
      ..groupOrderIndex = groupMaxOrder + 1
      ..wordCount = 0
      ..filePath = filePath
      ..createdAt = DateTime.now()
      ..updatedAt = DateTime.now();

    // 创建设定项文件
    String? createdFilePath;
    try {
      final fullPath = getSettingItemFilePath(item);
      // 同名文件可能来自上次写库失败的残留或导入遗留，直接覆盖会清空那份正文
      final ({String path, int suffix}) target = _resolveUniqueTargetPath(
        desiredPath: fullPath,
        currentPath: '',
      );
      if (target.suffix > 1) {
        item.filePath = _withNameSuffix(item.filePath, target.suffix);
      }
      final file = File(target.path);
      final parentDir = file.parent;
      if (!await parentDir.exists()) {
        await parentDir.create(recursive: true);
      }
      await file.writeAsString('');
      createdFilePath = target.path;
    } catch (e) {
      debugPrint('创建设定项文件失败: $e');
      return null;
    }

    // 写入数据库：失败时删掉刚建的空文件，避免留下列表里查不到的孤儿正文
    final DateTime? oldBookUpdatedAt = _currentBook?.updatedAt;
    try {
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveSettingItem(item);

        // 更新书籍修改时间
        if (_currentBook != null) {
          _currentBook!.updatedAt = DateTime.now();
        }
      });
      if (_currentBook != null) {
        await DriftStore.instance.saveBook(_currentBook!);
      }
    } catch (e) {
      debugPrint('写入设定项记录失败: $e');
      try {
        final File file = File(createdFilePath);
        if (await file.exists()) {
          await file.delete();
        }
      } catch (deleteError) {
        debugPrint('清理未入库的设定项文件失败: $deleteError');
      }
      if (_currentBook != null && oldBookUpdatedAt != null) {
        _currentBook!.updatedAt = oldBookUpdatedAt;
      }
      return null;
    }

    await _loadSettingItems();
    notifyDataChanged();

    // 新建设定项已落盘，交由云同步服务安排一次同步
    _notifyBookshelfRefresh();

    return item;
  }

  /// 重命名设定分组
  /// [groupUuid] 分组 UUID
  /// [newName] 新分组名
  /// 返回是否重命名成功
  Future<bool> renameSettingGroup({
    required String groupUuid,
    required String newName,
  }) async {
    if (_currentBook == null) return false;
    if (newName.trim().isEmpty) return false;

    final group = _settingGroups.where((g) => g.uuid == groupUuid).firstOrNull;
    if (group == null) return false;
    if (group.name == newName) return true;

    // 检查是否已存在同名分组
    if (_settingGroups.any((g) => g.name == newName && g.uuid != groupUuid)) return false;

    final oldName = group.name;

    // 重命名分组目录
    final settingsDir = '$bookFolderPath${Platform.pathSeparator}settings';
    final oldDir = Directory('$settingsDir${Platform.pathSeparator}${_sanitizeFileName(oldName)}');
    final newDir = Directory('$settingsDir${Platform.pathSeparator}${_sanitizeFileName(newName)}');

    try {
      if (await oldDir.exists()) {
        if (!await newDir.parent.exists()) {
          await newDir.parent.create(recursive: true);
        }
        await oldDir.rename(newDir.path);
      }
    } catch (e) {
      debugPrint('重命名设定分组目录失败: $e');
      return false;
    }

    // 获取该分组下的所有设定项
    final groupItems = _settingItems.where((i) => i.groupUuid == groupUuid).toList();

    // 记下改动前的路径与时间，写库失败时据此还原内存状态
    final previousItemPaths = <String, (String, DateTime)>{
      for (final item in groupItems) item.uuid: (item.filePath, item.updatedAt),
    };
    final previousGroupUpdatedAt = group.updatedAt;

    // 更新所有设定项的 filePath
    for (final item in groupItems) {
      item.updatedAt = DateTime.now();
      item.filePath = joinRelativePath([
        _sanitizeFileName(newName),
        '${_sanitizeFileName(item.title)}${GlobalConstants.settingFileExtension}',
      ]);
    }

    // 更新分组名称
    group.name = newName;
    group.updatedAt = DateTime.now();

    // 批量更新数据库
    try {
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveSettingGroup(group);
        for (final item in groupItems) {
          await DriftStore.instance.saveSettingItem(item);
        }
      });
    } catch (e) {
      // 目录已改名、记录没写成：设定项 filePath 指向不存在的文件，
      // 这里把目录与内存状态一起还原，让本次改名整体失败
      debugPrint('更新设定分组失败: $e');
      try {
        if (await newDir.exists() && !await oldDir.exists()) {
          await oldDir.rename(newDir.path);
        }
      } catch (rollbackError) {
        debugPrint('回滚设定分组目录失败: $rollbackError');
      }
      for (final item in groupItems) {
        final previous = previousItemPaths[item.uuid];
        if (previous == null) continue;
        item.filePath = previous.$1;
        item.updatedAt = previous.$2;
      }
      group.name = oldName;
      group.updatedAt = previousGroupUpdatedAt;
      return false;
    }

    await _loadSettingGroups();
    await _loadSettingItems();

    notifyDataChanged();

    // 分组改名已落盘，交由云同步服务安排一次同步
    _notifyBookshelfRefresh();
    return true;
  }

  /// 重命名设定项
  /// [itemUuid] 设定项 UUID
  /// [newTitle] 新标题
  /// 返回是否重命名成功
  Future<bool> renameSettingItem({
    required String itemUuid,
    required String newTitle,
  }) async {
    // 固定当前书籍引用：后续 await 期间用户可能切换或关闭书籍
    final bookAtStart = _currentBook;
    if (bookAtStart == null) return false;

    final item = _settingItems.where((i) => i.uuid == itemUuid).firstOrNull;
    if (item == null) return false;
    if (item.title == newTitle) return true;

    // 检查同一分组下是否已存在同名设定项
    if (_settingItems.any((i) => i.title == newTitle && i.groupUuid == item.groupUuid && i.uuid != itemUuid)) return false;

    // 保存旧标题和文件路径，用于后续重命名文件和备份目录
    final oldTitle = item.title;
    final oldFilePath = getSettingItemFilePath(item);

    // 与章节重命名同理：磁盘改名失败时把内存模型还原，避免标题与落盘路径错位
    final String oldRelativePath = item.filePath;
    final DateTime oldUpdatedAt = item.updatedAt;

    // 更新标题
    item.title = newTitle;
    item.updatedAt = DateTime.now();

    // 生成新的文件路径
    final groupName = getSettingGroupName(item.groupUuid);
    if (groupName.isNotEmpty) {
      item.filePath = joinRelativePath([
        _sanitizeFileName(groupName),
        '${_sanitizeFileName(newTitle)}${GlobalConstants.settingFileExtension}',
      ]);
    } else {
      item.filePath = '${_sanitizeFileName(newTitle)}${GlobalConstants.settingFileExtension}';
    }

    // 重命名文件
    final newFilePath = getSettingItemFilePath(item);
    try {
      final oldFile = File(oldFilePath);
      if (await oldFile.exists()) {
        final newFile = File(newFilePath);
        if (!await newFile.parent.exists()) {
          await newFile.parent.create(recursive: true);
        }
        // 同分组下已有同名设定项时不能直接 rename，否则覆盖对方正文
        final ({String path, int suffix}) target = _resolveUniqueTargetPath(
          desiredPath: newFilePath,
          currentPath: oldFilePath,
        );
        if (target.suffix > 1) {
          item.filePath = _withNameSuffix(item.filePath, target.suffix);
        }
        await oldFile.rename(target.path);
      }
    } catch (e) {
      debugPrint('重命名设定项文件失败: $e');
      item.title = oldTitle;
      item.filePath = oldRelativePath;
      item.updatedAt = oldUpdatedAt;
      return false;
    }

    // 正文可能因重名追加了序号，伴生文件必须跟着实际落盘路径走
    final String actualFilePath = getSettingItemFilePath(item);
    // 伴生文件随正文一同迁移
    await _moveSettingCompanionFile(oldFilePath, actualFilePath);
    // 折叠状态为本地专用文件，随正文一同迁移
    await _moveSettingFoldStateFile(oldFilePath, actualFilePath);

    // 重命名备份目录（沿用标题变更后的新目录名）
    await BackupService.instance.renameSettingBackupDir(
      bookUuid: bookAtStart.uuid,
      oldSettingTitle: oldTitle,
      newSettingTitle: newTitle,
    );

    // 更新数据库
    final DateTime previousBookUpdatedAt = bookAtStart.updatedAt;
    try {
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveSettingItem(item);

        bookAtStart.updatedAt = DateTime.now();
      });
      await DriftStore.instance.saveBook(bookAtStart);
    } catch (e) {
      // 文件已经改名，记录却没写成：设定项仍指向旧路径，正文读不出来。
      // 这里把正文、伴生文件、折叠状态一并搬回旧位置，再还原内存模型
      debugPrint('更新设定项记录失败: $e');
      try {
        final File renamed = File(actualFilePath);
        if (await renamed.exists() && !await File(oldFilePath).exists()) {
          await renamed.rename(oldFilePath);
        }
        await _moveSettingCompanionFile(actualFilePath, oldFilePath);
        await _moveSettingFoldStateFile(actualFilePath, oldFilePath);
      } catch (rollbackError) {
        debugPrint('回滚设定项文件失败: $rollbackError');
      }
      item.title = oldTitle;
      item.filePath = oldRelativePath;
      item.updatedAt = oldUpdatedAt;
      bookAtStart.updatedAt = previousBookUpdatedAt;
      return false;
    }

    if (identical(_currentBook, bookAtStart)) {
      await _loadSettingItems();
    }

    // 更新已打开标签页的标题及备份计时器中的标题
    final tab = _openedTabs.where((t) => t.id == itemUuid).firstOrNull;
    if (tab != null) {
      tab.title = newTitle;
      BackupService.instance.updateTabBackupInfo(tabId: itemUuid, chapterTitle: newTitle);
    }

    notifyDataChanged();

    // 设定项改名已落盘，交由云同步服务安排一次同步
    _notifyBookshelfRefresh();
    return true;
  }

  /// 删除设定分组
  /// [groupUuid] 分组 UUID
  /// 返回是否删除成功
  Future<bool> deleteSettingGroup({required String groupUuid}) async {
    // 固定当前书籍引用：后续 await 期间用户可能切换或关闭书籍
    final bookAtStart = _currentBook;
    final bookFolderAtStart = bookFolderPath;
    if (bookAtStart == null) return false;

    final group = _settingGroups.where((g) => g.uuid == groupUuid).firstOrNull;
    if (group == null) return false;

    final groupName = group.name;

    // 获取该分组下的所有设定项
    final groupItems = _settingItems.where((i) => i.groupUuid == groupUuid).toList();

    if (groupItems.isNotEmpty) {
      // 集中关闭已打开的设定项标签页
      for (final item in groupItems) {
        if (_openedTabs.any((t) => t.id == item.uuid)) {
          closeTab(item.uuid);
        }
      }

      // 批量将设定项移入回收站
      final movedCount = await RecycleItemService.instance
          .moveSettingItemsToRecycleBinBatch(
            items: groupItems,
            bookTitle: bookAtStart.title,
            bookFolderPath: bookFolderAtStart,
            groupNameOf: getSettingGroupName,
          );
      // 任一项搬入失败即整批回滚，此时不能删记录与备份
      if (movedCount < groupItems.length) {
        debugPrint('批量移入回收站失败，已整批回滚，取消删除分组');
        return false;
      }

      // 删除所有设定项记录、更新书籍修改时间
      final DateTime oldUpdatedAt = bookAtStart.updatedAt;
      try {
        await DriftStore.instance.runTxn(() async {
          for (final item in groupItems) {
            await DriftStore.instance.deleteSettingItem(item.id);
          }

          bookAtStart.updatedAt = DateTime.now();
        });
        await DriftStore.instance.saveBook(bookAtStart);
      } catch (e) {
        // 组内正文已整批进回收站、记录还在库里，逐条搬回来
        debugPrint('删除分组内设定项记录失败，正在撤销回收: $e');
        for (final item in groupItems) {
          await RecycleItemService.instance.undoRecycle(
            itemUuid: item.uuid,
            itemType: RecycleItemType.setting.value,
            originalFilePath: getSettingItemFilePath(item),
          );
        }
        bookAtStart.updatedAt = oldUpdatedAt;
        return false;
      }

      // 记录删除成功后再清备份，避免写库失败时历史已不可追
      for (final item in groupItems) {
        await BackupService.instance.deleteSettingBackups(
          bookAtStart.uuid,
          item.title,
        );
      }

      // 清理分组内设定项的上次编辑节点缓存
      for (final item in groupItems) {
        await OutlineLastEditCacheService.instance.removeSettingItem(
          bookUuid: bookAtStart.uuid,
          settingItemUuid: item.uuid,
        );
      }

      // 分组内的设定项一并删除，其关键词索引条目也必须立刻清除，
      // 否则正文关键词高亮会残留到重新进入工作台
      purgeSettingItemKeywords(groupItems.map((SettingItemModel item) => item.uuid));
    }

    // 从数据库中删除分组记录
    // 先删记录再删目录：目录删掉后写库失败会留下「分组还在、目录已空」
    // 的不可恢复状态，反过来最坏只残留一个空目录
    try {
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.deleteSettingGroup(group.id);
      });
    } catch (e) {
      debugPrint('删除设定分组记录失败: $e');
      return false;
    }

    // 删除分组目录
    final settingsDir = '$bookFolderAtStart${Platform.pathSeparator}settings';
    final groupDir = Directory('$settingsDir${Platform.pathSeparator}${_sanitizeFileName(groupName)}');
    try {
      if (await groupDir.exists()) {
        await groupDir.delete(recursive: true);
      }
    } catch (e) {
      debugPrint('删除设定分组目录失败: $e');
    }

    // 一次性刷新设定项和分组列表
    if (identical(_currentBook, bookAtStart)) {
      await _loadSettingItems();
      await _loadSettingGroups();
    }

    // 通知 UI 刷新并同步书架最近编辑/字数
    notifyDataChanged();
    _notifyBookshelfRefresh();
    return true;
  }

  /// 删除设定项
  /// [itemUuid] 设定项 UUID
  /// 返回是否删除成功
  Future<bool> deleteSettingItem({required String itemUuid}) async {
    // 固定当前书籍引用：后续 await 期间用户可能切换或关闭书籍
    final bookAtStart = _currentBook;
    if (bookAtStart == null) return false;

    final item = _settingItems.where((i) => i.uuid == itemUuid).firstOrNull;
    if (item == null) return false;

    // 保存标题，用于后续删除对应的备份目录
    final itemTitle = item.title;

    // 关闭已打开的标签页
    final tab = _openedTabs.where((t) => t.id == itemUuid).firstOrNull;
    if (tab != null) {
      closeTab(itemUuid);
    }

    // 设定项文件路径在删除前算好，删除后 item 指向的路径已不存在
    final itemFilePath = getSettingItemFilePath(item);

    // 将设定项移入回收站，失败时中止删除，避免出现设定项记录已删而正文已移走的不可恢复状态
    final groupName = getSettingGroupName(item.groupUuid);
    final movedToRecycleBin = await RecycleItemService.instance
        .moveSettingItemToRecycleBin(
          item: item,
          bookTitle: bookAtStart.title,
          groupName: groupName,
          itemFilePath: itemFilePath,
        );
    if (!movedToRecycleBin) {
      debugPrint('设定项移入回收站失败，已取消删除: $itemUuid');
      return false;
    }

    // 从数据库中删除设定项记录
    final DateTime oldUpdatedAt = bookAtStart.updatedAt;
    try {
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.deleteSettingItem(item.id);

        bookAtStart.updatedAt = DateTime.now();
      });
      await DriftStore.instance.saveBook(bookAtStart);
    } catch (e) {
      // 正文已经搬进回收站、记录还在库里，必须搬回来，否则设定项打开是空白
      debugPrint('删除设定项记录失败，正在撤销回收: $e');
      await RecycleItemService.instance.undoRecycle(
        itemUuid: itemUuid,
        itemType: RecycleItemType.setting.value,
        originalFilePath: itemFilePath,
      );
      bookAtStart.updatedAt = oldUpdatedAt;
      return false;
    }

    // 记录删掉之后才清理折叠状态与编辑缓存：写库失败时它们要跟着正文一起留下，
    // 早删会让撤销后的设定项丢失大纲折叠状态
    await _deleteSettingFoldStateFile(item);
    await OutlineLastEditCacheService.instance.removeSettingItem(
      bookUuid: bookAtStart.uuid,
      settingItemUuid: itemUuid,
    );

    // 记录删除成功后再清备份，避免写库失败时历史已不可追
    await BackupService.instance.deleteSettingBackups(bookAtStart.uuid, itemTitle);

    // 清除该设定项在书籍级关键词索引中的条目：
    // 设定项与伴生文件已删除，若索引仍保留条目，正文和阅读模式的关键词高亮
    // 会一直残留到重新进入工作台（重新 load）为止；此处即时移除并通知监听者。
    purgeSettingItemKeywords(<String>[itemUuid]);

    // 设定项与其备份均已删除，关闭它的历史备份预览标签
    closeBackupPreviewTabsOfSource(
      bookUuid: bookAtStart.uuid,
      sourceTitle: itemTitle,
      volumeName: '',
      isSetting: true,
      settingItemFilePath: itemFilePath,
    );

    if (identical(_currentBook, bookAtStart)) {
      await _loadSettingItems();
    }
    notifyDataChanged();
    // 同步书架最近编辑与字数显示
    _notifyBookshelfRefresh();
    return true;
  }

  /// 删除设定项的大纲折叠状态文件
  ///
  /// 折叠状态文件按设定项文件路径派生，正文删除后不再有意义，
  /// 残留文件会被之后新建的同名设定项误读。
  Future<void> _deleteSettingFoldStateFile(SettingItemModel item) async {
    final String? foldFilePath = BookFolderService.foldStateFilePath(getSettingItemFilePath(item));
    if (foldFilePath == null) return;
    try {
      final File file = File(foldFilePath);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (e) {
      debugPrint('删除设定项折叠状态文件失败: $e');
    }
  }

  /// 迁移设定项的大纲伴生文件
  ///
  /// 伴生文件按设定项文件路径派生，正文改名或移动分组后需要同步迁移，
  /// 否则关键词、关联与备注会残留在旧路径下。
  Future<void> _moveSettingCompanionFile(String oldItemFilePath, String newItemFilePath) async {
    await OutlineCompanionStore.instance.move(oldItemFilePath, newItemFilePath);

    // 节点附加图片位于设定项所在目录，随文件一并迁移
    final Map<String, OutlineNoteData> notes =
        await OutlineCompanionStore.instance.readNotes(newItemFilePath);
    final List<String> imageFileNames = [
      for (final note in notes.values)
        if (note.imageFileName.isNotEmpty) note.imageFileName,
    ];
    if (imageFileNames.isEmpty) return;
    await OutlineNoteService().moveImages(
      oldSettingItemFilePath: oldItemFilePath,
      newSettingItemFilePath: newItemFilePath,
      imageFileNames: imageFileNames,
    );
  }

  /// 迁移设定项的大纲折叠状态文件
  ///
  /// 折叠状态文件按设定项文件路径派生，正文改名或移动分组后需要同步迁移，
  /// 否则折叠状态会残留在旧路径下，并与之后新建的同名设定项混淆。
  Future<void> _moveSettingFoldStateFile(String oldItemFilePath, String newItemFilePath) async {
    final String? oldFoldPath = BookFolderService.foldStateFilePath(oldItemFilePath);
    final String? newFoldPath = BookFolderService.foldStateFilePath(newItemFilePath);
    if (oldFoldPath == null || newFoldPath == null || oldFoldPath == newFoldPath) return;
    try {
      final File oldFile = File(oldFoldPath);
      if (!await oldFile.exists()) return;
      final File newFile = File(newFoldPath);
      if (!await newFile.parent.exists()) {
        await newFile.parent.create(recursive: true);
      }
      // 目标文件已存在时先移除，避免重命名因目标存在而失败
      if (await newFile.exists()) {
        await newFile.delete();
      }
      await oldFile.rename(newFoldPath);
    } catch (e) {
      debugPrint('迁移设定项折叠状态文件失败: $e');
    }
  }

  /// 切换设定分组展开/折叠状态
  /// [groupUuid] 分组 UUID
  Future<void> toggleSettingGroupExpanded({required String groupUuid}) async {
    final group = _settingGroups.where((g) => g.uuid == groupUuid).firstOrNull;
    if (group == null) return;

    group.isExpanded = !group.isExpanded;

    await DriftStore.instance.runTxn(() async {
      await DriftStore.instance.saveSettingGroup(group);
    });

    notifyDataChanged();
  }

  /// 重新排序指定分组内的设定项
  /// [groupUuid] 分组 UUID，空字符串表示未分组
  /// [oldIndex] 原始位置
  /// [newIndex] 目标位置
  Future<void> reorderSettingItemsInGroup(String groupUuid, int oldIndex, int newIndex) async {
    if (_currentBook == null) return;

    // 获取该分组下的所有设定项，并按现有的 groupOrderIndex 排序
    final groupItems = _settingItems
        .where((i) => i.groupUuid == groupUuid)
        .toList()
      ..sort((a, b) => a.groupOrderIndex.compareTo(b.groupOrderIndex));

    if (oldIndex < 0 || oldIndex >= groupItems.length) return;
    if (newIndex < 0 || newIndex > groupItems.length) return;

    if (oldIndex < newIndex) {
      newIndex -= 1;
    }

    if (oldIndex == newIndex) return;

    // 写盘失败时数据库事务会回滚，但下面改动的是 _settingItems 里的同一批对象，
    // 组内序号与修改时间要能还原，否则列表停在拖动后的顺序、与磁盘不一致
    final backup =
        <String, ({int groupOrderIndex, int orderIndex, DateTime updatedAt})>{
      for (final entry in _settingItems)
        entry.uuid: (
          groupOrderIndex: entry.groupOrderIndex,
          orderIndex: entry.orderIndex,
          updatedAt: entry.updatedAt,
        ),
    };

    final item = groupItems.removeAt(oldIndex);
    groupItems.insert(newIndex, item);

    try {
      // 更新组内序号与修改时间，修改时间保证排序变化参与同步合并
      final now = DateTime.now();
      for (int i = 0; i < groupItems.length; i++) {
        groupItems[i].groupOrderIndex = i;
        groupItems[i].updatedAt = now;
      }

      // 重建全局 orderIndex 并写入数据库
      await _rebuildGlobalSettingOrderIndex();
    } catch (error) {
      for (final entry in _settingItems) {
        final original = backup[entry.uuid];
        if (original == null) continue;
        entry.groupOrderIndex = original.groupOrderIndex;
        entry.orderIndex = original.orderIndex;
        entry.updatedAt = original.updatedAt;
      }
      debugPrint('保存设定项排序失败，已还原内存顺序: $error');
      notifyDataChanged();
      rethrow;
    }

    notifyDataChanged();

    // 设定项排序已落盘，交由云同步服务安排一次同步
    _notifyBookshelfRefresh();
  }

  /// 重建所有设定项的全局 orderIndex
  ///
  /// 按分组顺序与组内 groupOrderIndex 重新分配全局 orderIndex，
  /// 确保 _settingItems 按 orderIndex 排序时，各分组内设定项顺序与 groupOrderIndex 一致。
  /// 同时将更新后的设定项数据批量写入数据库。
  Future<void> _rebuildGlobalSettingOrderIndex() async {
    // 写盘失败时事务会回滚，但内存里就地改写的序号与修改时间不会跟着回滚，
    // 这里先记下原值，失败时整体还原
    final previousItems = _settingItems;
    final backup = <String, ({int orderIndex, DateTime updatedAt})>{
      for (final entry in _settingItems)
        entry.uuid: (orderIndex: entry.orderIndex, updatedAt: entry.updatedAt),
    };

    // 按分组分组（包含未分组）
    final groups = <String, List<SettingItemModel>>{};
    for (final g in _settingGroups) {
      groups[g.uuid] = [];
    }
    groups[''] = [];

    for (final i in _settingItems) {
      groups.putIfAbsent(i.groupUuid, () => []).add(i);
    }

    // 组内按 groupOrderIndex 排序
    for (final list in groups.values) {
      list.sort((a, b) => a.groupOrderIndex.compareTo(b.groupOrderIndex));
    }

    // 按分组顺序拼接（未分组在前，各分组按 orderIndex 排序）
    final newAllItems = <SettingItemModel>[];
    if (groups.containsKey('')) {
      newAllItems.addAll(groups['']!);
    }
    for (final g in _settingGroups) {
      if (groups.containsKey(g.uuid)) {
        newAllItems.addAll(groups[g.uuid]!);
      }
    }

    // 重新分配全局 orderIndex，序号变化的设定项同步更新修改时间，
    // 使新的排序结果能参与云同步合并
    final now = DateTime.now();
    for (int i = 0; i < newAllItems.length; i++) {
      final item = newAllItems[i];
      if (item.orderIndex == i) continue;
      item.orderIndex = i;
      item.updatedAt = now;
    }

    _settingItems = newAllItems;

    // 立即通知 UI 更新，避免拖拽完成后因等待数据库写入而产生的闪烁
    notifyDataChanged();

    try {
      // 批量写入数据库
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveSettingItems(newAllItems);
      });
    } catch (error) {
      for (final entry in _settingItems) {
        final original = backup[entry.uuid];
        if (original == null) continue;
        entry.orderIndex = original.orderIndex;
        entry.updatedAt = original.updatedAt;
      }
      _settingItems = previousItems;
      debugPrint('保存设定项全局序号失败，已还原内存顺序: $error');
      notifyDataChanged();
      rethrow;
    }
  }

  /// 调整设定分组的显示顺序
  /// [oldIndex] 原索引
  /// [newIndex] 新索引（onReorder 语义：插入到该位置之前）
  Future<void> reorderSettingGroups(int oldIndex, int newIndex) async {
    if (_currentBook == null) return;

    final groups = List<SettingGroupModel>.from(_settingGroups);
    if (oldIndex < 0 || oldIndex >= groups.length) return;
    if (newIndex < 0 || newIndex > groups.length) return;

    if (oldIndex < newIndex) {
      newIndex -= 1;
    }
    if (oldIndex == newIndex) return;

    // 写盘失败时数据库会回滚，内存里的分组列表与序号需要按原状还原
    final previousGroups = _settingGroups;
    final backup = <String, ({int orderIndex, DateTime updatedAt})>{
      for (final entry in groups)
        entry.uuid: (orderIndex: entry.orderIndex, updatedAt: entry.updatedAt),
    };

    final group = groups.removeAt(oldIndex);
    groups.insert(newIndex, group);

    // 重排分组序号与修改时间，修改时间保证排序变化参与同步合并
    final now = DateTime.now();
    for (int i = 0; i < groups.length; i++) {
      groups[i].orderIndex = i;
      groups[i].updatedAt = now;
    }
    _settingGroups = groups;

    // 立即通知 UI 更新，避免等待数据库写入造成顺序生效延迟
    notifyDataChanged();

    try {
      // 写入数据库，并重建设定项的全局 orderIndex（分组顺序变化会影响设定项归组顺序）
      await DriftStore.instance.saveSettingGroups(groups);
      await _rebuildGlobalSettingOrderIndex();
    } catch (error) {
      for (final entry in groups) {
        final original = backup[entry.uuid];
        if (original == null) continue;
        entry.orderIndex = original.orderIndex;
        entry.updatedAt = original.updatedAt;
      }
      _settingGroups = previousGroups;
      debugPrint('保存设定分组排序失败，已还原内存顺序: $error');
      notifyDataChanged();
      rethrow;
    }

    notifyDataChanged();

    // 分组排序已落盘，交由云同步服务安排一次同步
    _notifyBookshelfRefresh();
  }

  /// 移动设定项到指定分组
  /// [itemUuid] 设定项 UUID
  /// [targetGroupUuid] 目标分组 UUID，空字符串表示未分组
  /// 返回是否移动成功
  Future<bool> moveSettingItemToGroup({
    required String itemUuid,
    required String targetGroupUuid,
  }) async {
    if (_currentBook == null) return false;

    final item = _settingItems.where((i) => i.uuid == itemUuid).firstOrNull;
    if (item == null) return false;

    // 目标分组与当前分组相同，无需移动
    if (item.groupUuid == targetGroupUuid) return false;

    // 检查目标分组下是否已存在同名设定项
    final existing = _settingItems.where(
      (i) => i.title == item.title && i.groupUuid == targetGroupUuid && i.uuid != itemUuid,
    );
    if (existing.isNotEmpty) return false;

    // 保存旧的文件路径
    final oldFilePath = getSettingItemFilePath(item);
    final newGroupName = getSettingGroupName(targetGroupUuid);

    // 记录回滚所需的旧状态：磁盘或写库任一步失败都要让移动整体不生效
    final String oldGroupUuid = item.groupUuid;
    final int oldGroupOrderIndex = item.groupOrderIndex;
    final String oldRelativePath = item.filePath;
    final DateTime oldUpdatedAt = item.updatedAt;

    // 更新设定项的分组归属
    item.groupUuid = targetGroupUuid;
    item.updatedAt = DateTime.now();

    // 生成新的文件路径
    if (newGroupName.isNotEmpty) {
      item.filePath = joinRelativePath([
        _sanitizeFileName(newGroupName),
        '${_sanitizeFileName(item.title)}${GlobalConstants.settingFileExtension}',
      ]);
    } else {
      item.filePath = '${_sanitizeFileName(item.title)}${GlobalConstants.settingFileExtension}';
    }

    // 重命名文件
    final newFilePath = getSettingItemFilePath(item);
    try {
      final oldFile = File(oldFilePath);
      if (await oldFile.exists()) {
        final newFile = File(newFilePath);
        if (!await newFile.parent.exists()) {
          await newFile.parent.create(recursive: true);
        }
        // 目标分组下若残留在同名文件，rename 会把它覆盖掉，先另取文件名
        final ({String path, int suffix}) target = _resolveUniqueTargetPath(
          desiredPath: newFilePath,
          currentPath: oldFilePath,
        );
        if (target.suffix > 1) {
          item.filePath = _withNameSuffix(item.filePath, target.suffix);
        }
        await oldFile.rename(target.path);
      }
    } catch (e) {
      debugPrint('移动设定项文件失败: $e');
      // 文件没搬成功，内存里的分组与路径也要回到原样，否则列表显示已移动但正文打不开
      item.groupUuid = oldGroupUuid;
      item.groupOrderIndex = oldGroupOrderIndex;
      item.filePath = oldRelativePath;
      item.updatedAt = oldUpdatedAt;
      return false;
    }

    // 正文可能因重名追加了序号，伴生文件必须跟着实际落盘路径走
    final String actualFilePath = getSettingItemFilePath(item);
    // 伴生文件随正文一同迁移
    await _moveSettingCompanionFile(oldFilePath, actualFilePath);
    // 折叠状态为本地专用文件，随正文一同迁移
    await _moveSettingFoldStateFile(oldFilePath, actualFilePath);

    // 更新组内序号
    final targetGroupItems = _settingItems.where((i) => i.groupUuid == targetGroupUuid && i.uuid != itemUuid).toList();
    item.groupOrderIndex = targetGroupItems.length;

    // 更新数据库
    final BookModel bookAtStart = _currentBook!;
    final DateTime previousBookUpdatedAt = bookAtStart.updatedAt;
    try {
      await DriftStore.instance.runTxn(() async {
        await DriftStore.instance.saveSettingItem(item);

        bookAtStart.updatedAt = DateTime.now();
      });
      await DriftStore.instance.saveBook(bookAtStart);
    } catch (e) {
      // 正文已搬进目标分组，记录却没写成：设定项仍指向旧路径，正文读不出来。
      // 把正文、伴生文件、折叠状态一并搬回旧位置，再还原内存模型
      debugPrint('更新设定项记录失败: $e');
      try {
        final File movedFile = File(actualFilePath);
        final File oldFile = File(oldFilePath);
        if (await movedFile.exists() && !await oldFile.exists()) {
          if (!await oldFile.parent.exists()) {
            await oldFile.parent.create(recursive: true);
          }
          await movedFile.rename(oldFilePath);
        }
        await _moveSettingCompanionFile(actualFilePath, oldFilePath);
        await _moveSettingFoldStateFile(actualFilePath, oldFilePath);
      } catch (rollbackError) {
        debugPrint('回滚设定项文件失败: $rollbackError');
      }
      item.groupUuid = oldGroupUuid;
      item.groupOrderIndex = oldGroupOrderIndex;
      item.filePath = oldRelativePath;
      item.updatedAt = oldUpdatedAt;
      bookAtStart.updatedAt = previousBookUpdatedAt;
      return false;
    }

    // 重建全局 orderIndex 并刷新设定项列表
    await _rebuildGlobalSettingOrderIndex();
    notifyDataChanged();

    // 设定项移动已落盘，交由云同步服务安排一次同步
    _notifyBookshelfRefresh();
    return true;
  }

  /// 批量删除设定项
  /// [itemUuids] 要删除的设定项UUID列表
  /// 返回成功删除的数量
  Future<int> batchDeleteSettingItems({required List<String> itemUuids}) async {
    // 固定当前书籍引用：后续 await 期间用户可能切换或关闭书籍
    final bookAtStart = _currentBook;
    final bookFolderAtStart = bookFolderPath;
    if (bookAtStart == null || itemUuids.isEmpty) return 0;

    // 取出待删除的设定项对象
    final itemsToDelete = _settingItems
        .where((i) => itemUuids.contains(i.uuid))
        .toList();
    if (itemsToDelete.isEmpty) return 0;

    // 集中关闭已打开的设定项标签页
    for (final item in itemsToDelete) {
      if (_openedTabs.any((t) => t.id == item.uuid)) {
        closeTab(item.uuid);
      }
    }

    // 批量将设定项移入回收站
    final movedCount = await RecycleItemService.instance
        .moveSettingItemsToRecycleBinBatch(
          items: itemsToDelete,
          bookTitle: bookAtStart.title,
          bookFolderPath: bookFolderAtStart,
          groupNameOf: getSettingGroupName,
        );
    // 任一项搬入失败即整批回滚，此时不能继续删记录与备份
    if (movedCount < itemsToDelete.length) {
      debugPrint('批量移入回收站失败，已整批回滚，取消后续删除');
      return 0;
    }

    // 集中删除设定项折叠状态文件
    for (final item in itemsToDelete) {
      await _deleteSettingFoldStateFile(item);
    }

    // 集中清理设定项的上次编辑节点缓存
    for (final item in itemsToDelete) {
      await OutlineLastEditCacheService.instance.removeSettingItem(
        bookUuid: bookAtStart.uuid,
        settingItemUuid: item.uuid,
      );
    }

    // 删除所有设定项记录、更新书籍修改时间
    final DateTime oldBookUpdatedAt = bookAtStart.updatedAt;
    try {
      await DriftStore.instance.runTxn(() async {
        for (final item in itemsToDelete) {
          await DriftStore.instance.deleteSettingItem(item.id);
        }

        bookAtStart.updatedAt = DateTime.now();
      });
      await DriftStore.instance.saveBook(bookAtStart);
    } catch (e) {
      // 正文已经整批搬进回收站、记录却还在库里：逐条搬回来再把书籍时间还原，
      // 否则这批设定项打开都是空白，用户重试还会在回收站里留下重复条目
      debugPrint('批量删除设定项记录失败，正在撤销回收: $e');
      for (final item in itemsToDelete) {
        await RecycleItemService.instance.undoRecycle(
          itemUuid: item.uuid,
          itemType: RecycleItemType.setting.value,
          originalFilePath: _bookFolderService.settingItemFilePath(
            bookAtStart,
            item,
          ),
        );
      }
      bookAtStart.updatedAt = oldBookUpdatedAt;
      return 0;
    }

    // 记录删除成功后再清备份，避免写库失败时历史已不可追
    for (final item in itemsToDelete) {
      await BackupService.instance.deleteSettingBackups(
        bookAtStart.uuid,
        item.title,
      );
    }

    // 这批设定项与其备份均已删除，逐个关掉它们的历史备份预览标签
    for (final item in itemsToDelete) {
      closeBackupPreviewTabsOfSource(
        bookUuid: bookAtStart.uuid,
        sourceTitle: item.title,
        volumeName: '',
        isSetting: true,
        settingItemFilePath: getSettingItemFilePath(item),
      );
    }

    // 一次性刷新设定项列表
    if (identical(_currentBook, bookAtStart)) {
      await _loadSettingItems();
    }

    // 通知 UI 刷新并同步书架最近编辑/字数
    notifyDataChanged();
    _notifyBookshelfRefresh();

    return itemsToDelete.length;
  }

  /// 批量移动设定项到指定分组
  /// [itemUuids] 要移动的设定项UUID列表
  /// [targetGroupUuid] 目标分组UUID，空字符串表示未分组
  /// 返回成功移动的数量
  Future<int> batchMoveSettingItemsToGroup({
    required List<String> itemUuids,
    required String targetGroupUuid,
  }) async {
    if (_currentBook == null) return 0;

    final targetGroupName = getSettingGroupName(targetGroupUuid);

    // 收集可移动的设定项（跳过目标分组相同和目标分组下重名的）
    final itemsToMove = <SettingItemModel>[];
    for (final itemUuid in itemUuids) {
      final item = _settingItems.where((i) => i.uuid == itemUuid).firstOrNull;
      if (item == null) continue;
      if (item.groupUuid == targetGroupUuid) continue;
      // 检查目标分组下是否已存在同名设定项
      final existing = _settingItems.where(
        (i) => i.title == item.title && i.groupUuid == targetGroupUuid,
      );
      if (existing.isNotEmpty) continue;
      itemsToMove.add(item);
    }

    if (itemsToMove.isEmpty) return 0;

    // 按全局 orderIndex 排序，确保移动项在目标分组中的相对顺序与原始顺序一致
    itemsToMove.sort((a, b) => a.orderIndex.compareTo(b.orderIndex));

    // 计算目标分组内的起始排序序号
    final targetGroupItems = _settingItems.where((i) => i.groupUuid == targetGroupUuid).toList();
    int nextGroupOrderIndex = targetGroupItems.length;

    // 逐个移动文件（文件系统操作无法批量）
    for (final item in itemsToMove) {
      final oldFilePath = getSettingItemFilePath(item);

      // 更新设定项的分组归属和排序
      item.groupUuid = targetGroupUuid;
      item.updatedAt = DateTime.now();
      item.groupOrderIndex = nextGroupOrderIndex++;

      // 生成新的文件相对路径
      final String newRelativePath = targetGroupName.isNotEmpty
          ? joinRelativePath([
              _sanitizeFileName(targetGroupName),
              '${_sanitizeFileName(item.title)}${GlobalConstants.settingFileExtension}',
            ])
          : '${_sanitizeFileName(item.title)}${GlobalConstants.settingFileExtension}';
      item.filePath = newRelativePath;

      // 移动设定项文件
      final String newFilePath = getSettingItemFilePath(item);
      try {
        final oldFile = File(oldFilePath);
        if (await oldFile.exists()) {
          final parentDir = Directory(newFilePath).parent;
          if (!await parentDir.exists()) {
            await parentDir.create(recursive: true);
          }
          await oldFile.rename(newFilePath);
        }
      } catch (e) {
        debugPrint('移动设定项文件失败: $e');
      }

      // 伴生文件随正文一同迁移
      await _moveSettingCompanionFile(oldFilePath, newFilePath);
      // 折叠状态为本地专用文件，随正文一同迁移
      await _moveSettingFoldStateFile(oldFilePath, newFilePath);
    }

    // 批量更新所有设定项记录（内部单事务），书籍修改时间随后单独回写：
    // 设定项与书籍已同为 drift 表，仍分两步写，最坏只出现「记录已存、书籍时间未更新」，
    // 下次任意保存会重新刷新书籍时间，不影响正文
    await DriftStore.instance.saveSettingItems(itemsToMove);
    _currentBook!.updatedAt = DateTime.now();
    if (_currentBook != null) {
      await DriftStore.instance.saveBook(_currentBook!);
    }

    // 重建全局 orderIndex 并刷新设定项列表
    await _rebuildGlobalSettingOrderIndex();
    notifyDataChanged();

    // 设定项移动已落盘，交由云同步服务安排一次同步
    _notifyBookshelfRefresh();

    return itemsToMove.length;
  }
}

/// [BookDataMixin._writeContentToFile] 的 isolate 入口
///
/// 只做纯计算：把文本编码为 UTF-8 字节，返回可跨 isolate 传输的
/// [Uint8List]（不持有任何 Flutter 或数据库对象）。
Uint8List _encodeUtf8ForIsolate(String content) => utf8.encode(content);
