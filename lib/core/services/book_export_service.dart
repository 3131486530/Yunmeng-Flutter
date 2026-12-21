import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/models/book.dart';
import 'package:yunmeng/core/models/chapter.dart';
import 'package:yunmeng/core/models/setting_group.dart';
import 'package:yunmeng/core/models/setting_item.dart';
import 'package:yunmeng/core/models/volume.dart';
import 'package:yunmeng/core/services/app_paths.dart';
import 'package:yunmeng/core/services/workspace/outline_companion_store.dart';
import 'package:yunmeng/core/utils/android_native.dart';
import 'package:yunmeng/core/utils/relative_path_utils.dart';
import 'package:path/path.dart' as p;
import 'package:yunmeng/core/data/drift_store.dart';

/// 导出进度回调类型
typedef ExportProgressCallback = void Function(int current, int total, String status);

/// 导出结果
class ExportResult {
  /// 是否成功
  final bool success;
  /// 错误信息
  final String? errorMessage;
  /// 导出的文件/文件夹路径
  final String? exportPath;
  /// 导出的书籍数量
  final int bookCount;
  /// 正文缺失的章节/设定项标题
  ///
  /// 正文文件不存在或读取抛异常时，内容会退化为空串（导出件里只剩标题）。
  /// 这里记录受影响的条目，供调用方提示用户导出件可能不完整
  final List<String> missingContentTitles;

  ExportResult({
    required this.success,
    this.errorMessage,
    this.exportPath,
    this.bookCount = 0,
    this.missingContentTitles = const <String>[],
  });

  /// 是否存在正文缺失（导出件内容不完整）
  bool get hasMissingContent => missingContentTitles.isNotEmpty;
}

/// 书籍导出服务
///
/// 负责将书籍导出为 txt 格式：
/// - 合并导出：将一本书的所有章节合并为一个文件
/// - 按结构导出：按照分卷建文件夹、每章一个文件的目录结构导出
class BookExportService {
  /// 单例实例
  static final BookExportService instance = BookExportService._internal();
  BookExportService._internal();

  /// 章节预读并发度：单章文件较小，串行读盘是长书导出等待的主要来源
  static const int _exportReadConcurrency = 4;

  /// 预读缓存的总字符上限，超出后不再缓存（超大书籍降级为按需读盘）
  static const int _exportPrefetchMaxChars = 8 * 1024 * 1024;

  /// 单次导出会话内的章节内容缓存（key 为章节相对路径，与读取时使用的路径一致）
  final Map<String, String> _prefetchedChapterText = <String, String>{};

  /// 导出前批量并发预读章节内容
  ///
  /// 以固定并发度分批读取，后续按顺序串行拼接时不再逐章等待磁盘 IO。
  /// 超过字符上限后停止预读，由 [_readChapterContent] 按需读盘。
  Future<void> _prefetchChapterTexts(
    String bookFolderPath,
    List<ChapterModel> chapters,
  ) async {
    _prefetchedChapterText.clear();
    if (chapters.isEmpty) return;

    var cachedChars = 0;
    for (var start = 0; start < chapters.length; start += _exportReadConcurrency) {
      if (cachedChars >= _exportPrefetchMaxChars) break;
      final end = start + _exportReadConcurrency < chapters.length
          ? start + _exportReadConcurrency
          : chapters.length;
      final batch = await Future.wait([
        for (var i = start; i < end; i++)
          _readChapterContent(bookFolderPath, chapters[i].filePath),
      ]);
      for (var i = 0; i < batch.length; i++) {
        final key = chapters[start + i].filePath;
        if (key.isEmpty) continue;
        cachedChars += batch[i].length;
        _prefetchedChapterText[key] = batch[i];
      }
    }
  }

  /// 导出单本书籍
  ///
  /// [book] 要导出的书籍模型
  /// [exportDir] 导出目标目录
    /// [mergeIntoOneFile] 是否合并为一个文件导出
  /// [onProgress] 进度回调
  Future<ExportResult> exportBook({
    required BookModel book,
    required String exportDir,
    required bool mergeIntoOneFile,
    ExportProgressCallback? onProgress,
  }) async {
    try {
      // 查询该书籍的所有章节和分卷
      final chapters = await DriftStore.instance.chaptersByBook(book.uuid);

      final volumes = await DriftStore.instance.volumesByBook(book.uuid);

      // 查询该书籍的所有设定项和设定分组
      final settingItems = await DriftStore.instance.settingItemsByBook(book.uuid);

      final settingGroups = await DriftStore.instance.settingGroupsByBook(book.uuid);

      if (chapters.isEmpty && settingItems.isEmpty) {
        return ExportResult(
          success: false,
          errorMessage: '书籍「${book.title}」没有可导出的内容',
        );
      }

      // 获取书籍文件夹路径
      final worksPath = await AppPaths.instance.getBooksPath();
      final bookFolderPath = '$worksPath${Platform.pathSeparator}${book.title}';

      // 预读章节内容，避免拼接阶段逐章串行等待磁盘 IO
      _clearMissingContent();
      await _prefetchChapterTexts(bookFolderPath, chapters);

      const extension = '.txt';

      if (mergeIntoOneFile) {
        // 合并为文件导出
        return await _exportMerged(
          book: book,
          chapters: chapters,
          volumes: volumes,
          settingItems: settingItems,
          settingGroups: settingGroups,
          bookFolderPath: bookFolderPath,
          exportDir: exportDir,
          extension: extension,
          onProgress: onProgress,
        );
      } else {
        // 按目录结构导出
        return await _exportStructured(
          book: book,
          chapters: chapters,
          volumes: volumes,
          settingItems: settingItems,
          settingGroups: settingGroups,
          bookFolderPath: bookFolderPath,
          exportDir: exportDir,
          extension: extension,
          onProgress: onProgress,
        );
      }
    } catch (e) {
      debugPrint('导出书籍失败: $e');
      return ExportResult(
        success: false,
        errorMessage: '导出失败: $e',
      );
    } finally {
      // 导出结束即释放预读缓存，避免长期占用内存
      _prefetchedChapterText.clear();
    }
  }

  /// 合并为文件导出
  ///
  /// 章节合并为一个文件，设定项合并为另一个文件。
  /// 如果设定项为空，则只导出章节文件。
  Future<ExportResult> _exportMerged({
    required BookModel book,
    required List<ChapterModel> chapters,
    required List<VolumeModel> volumes,
    required List<SettingItemModel> settingItems,
    required List<SettingGroupModel> settingGroups,
    required String bookFolderPath,
    required String exportDir,
    required String extension,
    ExportProgressCallback? onProgress,
  }) async {
    final tracker = _ExportProgressTracker(
      chapters.length + settingItems.length,
      onProgress,
    );
    tracker.start('正在准备导出...');

    // 分卷 UUID -> 分卷名称 的映射
    final volumeMap = <String, String>{};
    for (final v in volumes) {
      volumeMap[v.uuid] = v.name;
    }

    // 分组 UUID -> 分组名称 的映射
    final groupMap = <String, String>{};
    for (final g in settingGroups) {
      groupMap[g.uuid] = g.name;
    }

    // 合并导出先写正文、再写设定：后一步失败时前一步的成品已经落盘，
    // 而移动端会把整个中转目录打包成 zip，残缺书稿会一并交给用户。
    // 因此先记录目录快照，失败时只回滚本次新写出的文件。
    final Set<String> entriesBefore = _listEntryNamesSync(exportDir);
    try {
      // ========== 导出正文合并文件 ==========
      if (chapters.isNotEmpty) {
        await _writeMergedChapterFile(
          book: book,
          chapters: chapters,
          volumes: volumes,
          volumeMap: volumeMap,
          bookFolderPath: bookFolderPath,
          exportDir: exportDir,
          extension: extension,
          tracker: tracker,
        );
      }

      // ========== 导出设定合并文件 ==========
      if (settingItems.isNotEmpty) {
        await _writeMergedSettingFile(
          book: book,
          settingItems: settingItems,
          groupMap: groupMap,
          bookFolderPath: bookFolderPath,
          exportDir: exportDir,
          extension: extension,
          tracker: tracker,
        );
      }
    } catch (e) {
      _removeEntriesAddedAfter(exportDir, entriesBefore);
      rethrow;
    }

    return ExportResult(
      success: true,
      exportPath: exportDir,
      bookCount: 1,
      missingContentTitles: _missingContentTitles(chapters: chapters, settings: settingItems),
    );
  }

  /// 写出合并后的正文文件，写入 TXT 文件
  Future<void> _writeMergedChapterFile({
    required BookModel book,
    required List<ChapterModel> chapters,
    required List<VolumeModel> volumes,
    required Map<String, String> volumeMap,
    required String bookFolderPath,
    required String exportDir,
    required String extension,
    required _ExportProgressTracker tracker,
  }) async {
    final sortedChapters = _sortChaptersForMerged(
      chapters,
      volumes.map((v) => v.uuid).toList(),
    );
    // 与按目录导出保持一致：目标目录里已有同名文件时追加「 (n)」，
    // 不覆盖用户此前导出的同名书稿
    final chapterFileName = _resolveUniqueFileNameSync(
      exportDir,
      _sanitizeFileName(book.title) + extension,
    );
    final chapterFilePath = p.join(exportDir, chapterFileName);

    await _writeMergedChaptersAsText(
      sortedChapters: sortedChapters,
      volumeMap: volumeMap,
      bookFolderPath: bookFolderPath,
      chapterFilePath: chapterFilePath,
      tracker: tracker,
    );
  }

  /// 列出目录下直接子项的名称，目录不存在或不可读时返回空集合
  Set<String> _listEntryNamesSync(String dirPath) {
    try {
      final Directory dir = Directory(dirPath);
      if (!dir.existsSync()) return <String>{};
      return dir.listSync().map((e) => p.basename(e.path)).toSet();
    } catch (e) {
      debugPrint('读取导出目录快照失败: $e');
      return <String>{};
    }
  }

  /// 删除 [dirPath] 下在 [before] 之后新出现的条目
  ///
  /// 只删本次新写出的内容，用户此前导出的同名或其它书稿不受影响
  void _removeEntriesAddedAfter(String dirPath, Set<String> before) {
    try {
      final Directory dir = Directory(dirPath);
      if (!dir.existsSync()) return;
      for (final entity in dir.listSync()) {
        final String name = p.basename(entity.path);
        if (before.contains(name)) continue;
        try {
          entity.deleteSync(recursive: true);
        } catch (e) {
          debugPrint('回滚导出残留失败: $name, 错误: $e');
        }
      }
    } catch (e) {
      debugPrint('回滚导出残留失败: $e');
    }
  }

  /// 正文合并导出为纯文本
  Future<void> _writeMergedChaptersAsText({
    required List<ChapterModel> sortedChapters,
    required Map<String, String> volumeMap,
    required String bookFolderPath,
    required String chapterFilePath,
    required _ExportProgressTracker tracker,
  }) async {
    final buffer = StringBuffer();
    String currentVolumeUuid = '';
    bool hasUnvolumeHeader = false;

    for (final chapter in sortedChapters) {
      if (chapter.volumeUuid.isNotEmpty &&
          chapter.volumeUuid != currentVolumeUuid) {
        currentVolumeUuid = chapter.volumeUuid;
        final volumeName = _resolveVolumeTitle(volumeMap[chapter.volumeUuid]);
        if (volumeName.isNotEmpty) {
          buffer.writeln();
          buffer.writeln('【$volumeName】');
          buffer.writeln();
        }
      } else if (chapter.volumeUuid.isEmpty && !hasUnvolumeHeader) {
        hasUnvolumeHeader = true;
        buffer.writeln();
        buffer.writeln('【未分卷】');
        buffer.writeln();
      }

      buffer.writeln(chapter.title);
      buffer.writeln();

      final content = await _readChapterContent(bookFolderPath, chapter.filePath);
      if (content.isNotEmpty) {
        buffer.writeln(content);
        buffer.writeln();
      }

      tracker.tick(chapter.title);
    }

    await _writeTextAtomically(chapterFilePath, buffer.toString());
  }

  /// 写出合并后的设定文件，并归档伴生附件
  Future<void> _writeMergedSettingFile({
    required BookModel book,
    required List<SettingItemModel> settingItems,
    required Map<String, String> groupMap,
    required String bookFolderPath,
    required String exportDir,
    required String extension,
    required _ExportProgressTracker tracker,
  }) async {
    final sortedSettings = _sortSettingsForMerged(
      settingItems,
      groupMap.keys.toList(),
    );
    final settingBaseName = _sanitizeFileName('${book.title}（设定）');
    final settingFileName = _resolveUniqueFileNameSync(
      exportDir,
      settingBaseName + extension,
    );
    final settingFilePath = p.join(exportDir, settingFileName);

    await _writeMergedSettingsAsText(
      sortedSettings: sortedSettings,
      groupMap: groupMap,
      bookFolderPath: bookFolderPath,
      settingFilePath: settingFilePath,
      tracker: tracker,
    );

    // 合并导出没有单个正文文件，伴生文件统一归档到附件目录。
    // 附件目录名必须跟着去重后的文件名走：同一本书重复导出到同一目录时，
    // 正文会变成「书名（设定） (2).txt」，附件目录若仍用「书名（设定）附件」，
    // 新旧两次的附件就会挤进同一个目录，同名附件互相覆盖
    await _exportMergedSettingCompanions(
      settingItems: settingItems,
      bookFolderPath: bookFolderPath,
      attachmentRoot:
          p.join(exportDir, '${p.basenameWithoutExtension(settingFileName)}附件'),
    );
  }

  /// 设定合并导出为纯文本
  Future<void> _writeMergedSettingsAsText({
    required List<SettingItemModel> sortedSettings,
    required Map<String, String> groupMap,
    required String bookFolderPath,
    required String settingFilePath,
    required _ExportProgressTracker tracker,
  }) async {
    final buffer = StringBuffer();
    String currentGroupUuid = '';
    bool hasUngroupHeader = false;

    for (final item in sortedSettings) {
      if (item.groupUuid.isNotEmpty && item.groupUuid != currentGroupUuid) {
        currentGroupUuid = item.groupUuid;
        final groupName = _resolveGroupTitle(groupMap[item.groupUuid]);
        if (groupName.isNotEmpty) {
          buffer.writeln();
          buffer.writeln('【$groupName】');
          buffer.writeln();
        }
      } else if (item.groupUuid.isEmpty && !hasUngroupHeader) {
        hasUngroupHeader = true;
        buffer.writeln();
        buffer.writeln('【未分组】');
        buffer.writeln();
      }

      buffer.writeln(item.title);
      buffer.writeln();

      final content = await _readSettingContent(bookFolderPath, item.filePath);
      if (content.isNotEmpty) {
        buffer.writeln(content);
        buffer.writeln();
      }

      tracker.tick(item.title);
    }

    await _writeTextAtomically(settingFilePath, buffer.toString());
  }

  /// 按目录结构导出
  ///
  /// 在导出目录下创建以书名命名的文件夹，
  /// 章节放在"正文"子文件夹（按分卷建子目录），设定放在"设定相关"子文件夹（按分组建子目录）
  Future<ExportResult> _exportStructured({
    required BookModel book,
    required List<ChapterModel> chapters,
    required List<VolumeModel> volumes,
    required List<SettingItemModel> settingItems,
    required List<SettingGroupModel> settingGroups,
    required String bookFolderPath,
    required String exportDir,
    required String extension,
    ExportProgressCallback? onProgress,
  }) async {
    final totalItems = chapters.length + settingItems.length;
    int processedItems = 0;
    onProgress?.call(0, totalItems, '正在准备导出...');

    // 导出目录以书名命名，重名时追加「 (n)」，
    // 避免覆盖用户已有导出结果，也避免旧文件与本次结果混在同一目录
    final String bookExportDir = _resolveUniqueDirPathSync(
      exportDir,
      _sanitizeFileName(book.title).isEmpty ? '未命名书籍' : _sanitizeFileName(book.title),
    );
    final Directory bookExportDirRef = Directory(bookExportDir);
    await bookExportDirRef.create(recursive: true);

    try {

      // 分卷 UUID -> 分卷名称 的映射
      final volumeMap = <String, String>{};
      for (final v in volumes) {
        volumeMap[v.uuid] = v.name;
      }

      // 分组 UUID -> 分组名称 的映射
      final groupMap = <String, String>{};
      for (final g in settingGroups) {
        groupMap[g.uuid] = g.name;
      }

      // 分卷/分组的目录名要先去重：清洗后撞名的两个分卷若共用一个目录，
      // 卷内章节就会混在一起，导出件看不出归属
      final volumeDirNames = _buildUniqueDirNames(volumeMap, fallback: '未命名分卷');
      final groupDirNames = _buildUniqueDirNames(groupMap, fallback: '未命名分组');

      // ========== 导出正文（按分卷建子文件夹） ==========
      if (chapters.isNotEmpty) {
        for (final chapter in chapters) {
          // 确定章节文件的存放目录
          String chapterDir;
          if (chapter.volumeUuid.isNotEmpty) {
            chapterDir = p.join(
              bookExportDir,
              '正文',
              volumeDirNames.resolve(chapter.volumeUuid),
            );
          } else {
            chapterDir = p.join(bookExportDir, '正文');
          }

          await Directory(chapterDir).create(recursive: true);

          final content = await _readChapterContent(bookFolderPath, chapter.filePath);
          // 章节标题清洗后可能重名（同标题章节、全非法字符标题），
          // 重名时追加「 (n)」，避免同一目录下的正文互相覆盖
          final String chapterBaseName =
              _sanitizeFileName(chapter.title).isEmpty
                  ? '未命名章节'
                  : _sanitizeFileName(chapter.title);
          final String fileName = _resolveUniqueFileNameSync(
            chapterDir,
            chapterBaseName + extension,
          );
          final filePath = p.join(chapterDir, fileName);

          await _writeTextAtomically(filePath, content);

          processedItems++;
          onProgress?.call(processedItems, totalItems, '正在导出: ${chapter.title}');
        }
      }

      // ========== 导出设定（按分组建子文件夹） ==========
      if (settingItems.isNotEmpty) {
        for (final item in settingItems) {
          // 确定设定项文件的存放目录
          String settingDir;
          if (item.groupUuid.isNotEmpty) {
            settingDir = p.join(
              bookExportDir,
              '设定相关',
              groupDirNames.resolve(item.groupUuid),
            );
          } else {
            settingDir = p.join(bookExportDir, '设定相关');
          }

          await Directory(settingDir).create(recursive: true);

          final content = await _readSettingContent(bookFolderPath, item.filePath);
          // 设定项标题同样可能清洗后重名，重名追加「 (n)」避免互相覆盖
          final String settingBaseName =
              _sanitizeFileName(item.title).isEmpty
                  ? '未命名设定'
                  : _sanitizeFileName(item.title);
          final String fileName = _resolveUniqueFileNameSync(
            settingDir,
            settingBaseName + extension,
          );
          final filePath = p.join(settingDir, fileName);

          await _writeTextAtomically(filePath, content);

          // 伴生文件必须跟最终文件名同基名：设定项标题清洗后可能重名，正文靠
          // 「 (n)」后缀区分，伴生文件若仍用清洗后的标题，同名的几个设定项会写到
          // 同一个伴生文件里互相覆盖，归档后就再也配不上各自的正文
          await _exportSettingCompanion(
            bookFolderPath: bookFolderPath,
            relativePath: item.filePath,
            targetDir: settingDir,
            targetBaseName: p.basenameWithoutExtension(fileName),
          );

          processedItems++;
          onProgress?.call(processedItems, totalItems, '正在导出: ${item.title}');
        }
      }

      return ExportResult(
        success: true,
        exportPath: bookExportDir,
        bookCount: 1,
        missingContentTitles: _missingContentTitles(chapters: chapters, settings: settingItems),
      );
    } catch (_) {
      // 导出中断时本次目录只有半套内容（缺章节或设定项），整目录清理掉，
      // 否则用户拿到的是一份看起来完整、实际缺内容的归档
      try {
        if (bookExportDirRef.existsSync()) {
          await bookExportDirRef.delete(recursive: true);
        }
      } catch (cleanupError) {
        debugPrint('清理导出目录失败: $cleanupError');
      }
      rethrow;
    }
  }

  /// 合并导出时按分卷顺序、卷内序号排列章节，未分卷置于末尾
  List<ChapterModel> _sortChaptersForMerged(
    List<ChapterModel> chapters,
    List<String> volumeUuids,
  ) {
    final groups = <String, List<ChapterModel>>{};
    for (final chapter in chapters) {
      groups.putIfAbsent(chapter.volumeUuid, () => []).add(chapter);
    }
    for (final group in groups.values) {
      group.sort((a, b) {
        final result = a.volumeOrderIndex.compareTo(b.volumeOrderIndex);
        return result != 0 ? result : a.orderIndex.compareTo(b.orderIndex);
      });
    }

    final unassigned = groups.remove('');
    final sorted = <ChapterModel>[];
    for (final uuid in volumeUuids) {
      final group = groups.remove(uuid);
      if (group != null) sorted.addAll(group);
    }
    // 卷已删除等情况下的孤立章节
    for (final group in groups.values) {
      sorted.addAll(group);
    }
    if (unassigned != null) sorted.addAll(unassigned);
    return sorted;
  }

  /// 合并导出时按分组顺序、组内序号排列设定项，未分组置于末尾
  List<SettingItemModel> _sortSettingsForMerged(
    List<SettingItemModel> items,
    List<String> groupUuids,
  ) {
    final groups = <String, List<SettingItemModel>>{};
    for (final item in items) {
      groups.putIfAbsent(item.groupUuid, () => []).add(item);
    }
    for (final group in groups.values) {
      group.sort((a, b) {
        final result = a.groupOrderIndex.compareTo(b.groupOrderIndex);
        return result != 0 ? result : a.orderIndex.compareTo(b.orderIndex);
      });
    }

    final ungrouped = groups.remove('');
    final sorted = <SettingItemModel>[];
    for (final uuid in groupUuids) {
      final group = groups.remove(uuid);
      if (group != null) sorted.addAll(group);
    }
    for (final group in groups.values) {
      sorted.addAll(group);
    }
    if (ungrouped != null) sorted.addAll(ungrouped);
    return sorted;
  }

  /// 本次导出中正文缺失的条目键
  ///
  /// 加 c:/s: 前缀区分章节与设定项，避免两者相对路径同名时串味
  final Set<String> _missingContentKeys = <String>{};

  /// 记录一条正文缺失（文件丢失或读取失败）
  void _noteMissingContent(String relativePath, {required bool isChapter}) {
    if (relativePath.isEmpty) return;
    _missingContentKeys.add('${isChapter ? 'c' : 's'}:$relativePath');
  }

  /// 清空正文缺失记录（每次导出入口开始时调用）
  void _clearMissingContent() => _missingContentKeys.clear();

  /// 把缺失条目键还原成用户可读的标题清单
  List<String> _missingContentTitles({
    Iterable<ChapterModel> chapters = const <ChapterModel>[],
    Iterable<SettingItemModel> settings = const <SettingItemModel>[],
  }) {
    if (_missingContentKeys.isEmpty) return const <String>[];
    final titleMap = <String, String>{};
    for (final chapter in chapters) {
      if (chapter.filePath.isNotEmpty) {
        titleMap['c:${chapter.filePath}'] = chapter.title;
      }
    }
    for (final item in settings) {
      if (item.filePath.isNotEmpty) {
        titleMap['s:${item.filePath}'] = item.title;
      }
    }
    final titles = <String>[];
    for (final key in _missingContentKeys) {
      final title = titleMap[key];
      // 找不到标题时回退成相对路径，至少让用户知道是哪个文件
      titles.add(title == null || title.isEmpty ? key.substring(2) : title);
    }
    return titles;
  }

  /// 读取文本文件，非 UTF-8 内容回退 GB18030 与容错解码
  ///
  /// 章节/设定文件本应由导入统一转成 UTF-8，但历史数据、外部拷入或云同步
  /// 回来的旧文件可能是 GBK/GB18030。严格解码会抛 FormatException，之前被
  /// 直接当成「正文缺失」，导出件里只剩标题，用户看不出正文已丢。
  Future<String> _readTextFileWithFallback(File file) async {
    try {
      return await file.readAsString();
    } catch (e) {
      if (e is! FormatException) rethrow;
      final Uint8List bytes = await file.readAsBytes();
      final String? decoded =
          await AndroidNative.decodeTextBytes(bytes, 'GB18030');
      if (decoded != null && decoded.isNotEmpty) return decoded;
      // 没有原生字符集可用时至少保留可识别内容，不让整章退化成空正文
      return utf8.decode(bytes, allowMalformed: true);
    }
  }

  /// 读取章节内容
  ///
  /// [bookFolderPath] 书籍文件夹路径
  /// [relativePath] 章节文件的相对路径
  Future<String> _readChapterContent(String bookFolderPath, String relativePath) async {
    if (relativePath.isEmpty) return '';

    final cached = _prefetchedChapterText[relativePath];
    if (cached != null) return cached;

    final fullPath = p.join(bookFolderPath, 'chapters', relativePathToPlatform(relativePath));
    final file = File(fullPath);

    if (!await file.exists()) {
      // 正文文件缺失：记入告警清单，避免导出件静默只剩标题
      _noteMissingContent(relativePath, isChapter: true);
      return '';
    }

    try {
      return await _readTextFileWithFallback(file);
    } catch (e) {
      debugPrint('读取章节文件失败: $fullPath, 错误: $e');
      _noteMissingContent(relativePath, isChapter: true);
      return '';
    }
  }

  /// 读取设定项内容
  ///
  /// [bookFolderPath] 书籍文件夹路径
  /// [relativePath] 设定项文件的相对路径
  Future<String> _readSettingContent(String bookFolderPath, String relativePath) async {
    if (relativePath.isEmpty) return '';

    final fullPath = p.join(bookFolderPath, 'settings', relativePathToPlatform(relativePath));
    final file = File(fullPath);

    if (!await file.exists()) {
      // 正文文件缺失：记入告警清单，避免导出件静默只剩标题
      _noteMissingContent(relativePath, isChapter: false);
      return '';
    }

    try {
      return await _readTextFileWithFallback(file);
    } catch (e) {
      debugPrint('读取设定项文件失败: $fullPath, 错误: $e');
      _noteMissingContent(relativePath, isChapter: false);
      return '';
    }
  }

  /// 导出章节列表（分卷/章节导出）
  ///
  /// [chapters] 要导出的章节列表
  /// [bookTitle] 书籍标题，用于定位数据文件夹和命名
  /// [volumeName] 分卷名称（分卷导出时使用）
  /// [exportDir] 导出目标目录
    /// [mergeIntoOneFile] 是否合并为一个文件导出
  /// [onProgress] 进度回调
  Future<ExportResult> exportChapters({
    required List<ChapterModel> chapters,
    required String bookTitle,
    String? volumeName,
    required String exportDir,
    required bool mergeIntoOneFile,
    ExportProgressCallback? onProgress,
  }) async {
    try {
      if (chapters.isEmpty) {
        return ExportResult(
          success: false,
          errorMessage: '没有可导出的章节内容',
        );
      }

      // 获取书籍文件夹路径
      final worksPath = await AppPaths.instance.getBooksPath();
      final bookFolderPath = '$worksPath${Platform.pathSeparator}$bookTitle';

      // 预读章节内容，避免拼接阶段逐章串行等待磁盘 IO
      _clearMissingContent();
      await _prefetchChapterTexts(bookFolderPath, chapters);

      const extension = '.txt';

      // 查询分卷映射（volumeUuid -> volumeName）
      final volumeMap = <String, String>{};
      {
        final bookUuid = chapters.first.bookUuid;
        final volumes = await DriftStore.instance.volumesByBook(bookUuid);
        for (final v in volumes) {
          volumeMap[v.uuid] = v.name;
        }
      }
      final volumeDirNames = _buildUniqueDirNames(volumeMap, fallback: '未命名分卷');

      // 单章导出：直接导出为单个文件
      if (chapters.length == 1) {
        return await _exportSingleChapter(
          chapter: chapters.first,
          bookFolderPath: bookFolderPath,
          exportDir: exportDir,
          extension: extension,
          onProgress: onProgress,
        );
      }

      if (mergeIntoOneFile) {
        // 合并为一个文件导出
        return await _exportChaptersMerged(
          chapters: chapters,
          bookTitle: bookTitle,
          volumeName: volumeName,
          volumeMap: volumeMap,
          bookFolderPath: bookFolderPath,
          exportDir: exportDir,
          extension: extension,
          onProgress: onProgress,
        );
      } else {
        // 按目录结构导出
        return await _exportChaptersStructured(
          chapters: chapters,
          bookTitle: bookTitle,
          volumeName: volumeName,
          volumeDirNames: volumeDirNames,
          bookFolderPath: bookFolderPath,
          exportDir: exportDir,
          extension: extension,
          onProgress: onProgress,
        );
      }
    } catch (e) {
      debugPrint('导出章节失败: $e');
      return ExportResult(
        success: false,
        errorMessage: '导出失败: $e',
      );
    } finally {
      // 导出结束即释放预读缓存，避免长期占用内存
      _prefetchedChapterText.clear();
    }
  }

  /// 导出单个章节
  Future<ExportResult> _exportSingleChapter({
    required ChapterModel chapter,
    required String bookFolderPath,
    required String exportDir,
    required String extension,
    ExportProgressCallback? onProgress,
  }) async {
    onProgress?.call(0, 1, '正在导出: ${chapter.title}');

    // 读取章节内容
    final content = await _readChapterContent(bookFolderPath, chapter.filePath);

    // 文件名使用章节名，重名时追加「 (n)」，不覆盖此前导出的同名文件
    final fileName = _resolveUniqueFileNameSync(
      exportDir,
      _sanitizeFileName(chapter.title) + extension,
    );
    final filePath = p.join(exportDir, fileName);

    await _writeTextAtomically(filePath, content);

    onProgress?.call(1, 1, '导出完成');

    return ExportResult(
      success: true,
      exportPath: filePath,
      bookCount: 1,
      missingContentTitles: _missingContentTitles(chapters: [chapter]),
    );
  }

  /// 合并章节为一个文件导出
  Future<ExportResult> _exportChaptersMerged({
    required List<ChapterModel> chapters,
    required String bookTitle,
    String? volumeName,
    required Map<String, String> volumeMap,
    required String bookFolderPath,
    required String exportDir,
    required String extension,
    ExportProgressCallback? onProgress,
  }) async {
    onProgress?.call(0, chapters.length, '正在准备导出...');

    final sortedChapters = _sortChaptersForMerged(chapters, volumeMap.keys.toList());

    // 确定导出文件名，重名时追加「 (n)」，不覆盖此前导出的同名文件
    final fileName = _resolveUniqueFileNameSync(
      exportDir,
      _sanitizeFileName(volumeName ?? bookTitle) + extension,
    );
    final filePath = p.join(exportDir, fileName);

    final buffer = StringBuffer();
    // 如果有分卷名称，写入分卷标题
    if (volumeName != null && volumeName.isNotEmpty) {
      buffer.writeln('【$volumeName】');
      buffer.writeln();
    }

    // 记录当前分卷，用于在分卷切换时插入分卷标题
    String currentVolumeUuid = '';
    bool hasUnvolumeHeader = false;

    for (int i = 0; i < sortedChapters.length; i++) {
      final chapter = sortedChapters[i];

      // 分卷切换时插入分卷标题
      if (volumeName == null && chapter.volumeUuid.isNotEmpty && chapter.volumeUuid != currentVolumeUuid) {
        currentVolumeUuid = chapter.volumeUuid;
        final vName = _resolveVolumeTitle(volumeMap[chapter.volumeUuid]);
        if (vName.isNotEmpty) {
          buffer.writeln();
          buffer.writeln('【$vName】');
          buffer.writeln();
        }
      } else if (volumeName == null && chapter.volumeUuid.isEmpty && !hasUnvolumeHeader) {
        hasUnvolumeHeader = true;
        buffer.writeln();
        buffer.writeln('【未分卷】');
        buffer.writeln();
      }

      buffer.writeln(chapter.title);
      buffer.writeln();

      final content = await _readChapterContent(bookFolderPath, chapter.filePath);
      if (content.isNotEmpty) {
        buffer.writeln(content);
        buffer.writeln();
      }

      onProgress?.call(i + 1, sortedChapters.length, '正在导出: ${chapter.title}');
    }

    await _writeTextAtomically(filePath, buffer.toString());

    return ExportResult(
      success: true,
      exportPath: filePath,
      bookCount: 1,
      missingContentTitles: _missingContentTitles(chapters: chapters),
    );
  }

  /// 按目录结构导出章节
  Future<ExportResult> _exportChaptersStructured({
    required List<ChapterModel> chapters,
    required String bookTitle,
    String? volumeName,
    required _UniqueDirNames volumeDirNames,
    required String bookFolderPath,
    required String exportDir,
    required String extension,
    ExportProgressCallback? onProgress,
  }) async {
    onProgress?.call(0, chapters.length, '正在准备导出...');

    // 创建以书名命名的导出文件夹，重名时追加「 (n)」避免与旧导出混在一起
    final String bookExportDir = _resolveUniqueDirPathSync(
      exportDir,
      _sanitizeFileName(bookTitle).isEmpty ? '未命名书籍' : _sanitizeFileName(bookTitle),
    );
    await Directory(bookExportDir).create(recursive: true);

    for (int i = 0; i < chapters.length; i++) {
      final chapter = chapters[i];

      // 确定章节文件的存放目录
      String chapterDir;
      if (volumeName != null && volumeName.isNotEmpty) {
        // 分卷导出模式：在书名文件夹下创建分卷文件夹
        chapterDir = p.join(bookExportDir, _sanitizeFileName(volumeName));
      } else if (chapter.volumeUuid.isNotEmpty) {
        // 批量导出模式：按章节所属分卷建文件夹（目录名已去重）
        chapterDir = p.join(bookExportDir, volumeDirNames.resolve(chapter.volumeUuid));
      } else {
        // 无分卷：直接放在书名文件夹下
        chapterDir = bookExportDir;
      }

      // 确保目录存在
      await Directory(chapterDir).create(recursive: true);

      // 读取章节内容
      final content = await _readChapterContent(bookFolderPath, chapter.filePath);

      // 写入章节文件；清洗后重名时追加「 (n)」，避免互相覆盖
      final String chapterBaseName =
          _sanitizeFileName(chapter.title).isEmpty
              ? '未命名章节'
              : _sanitizeFileName(chapter.title);
      final String fileName = _resolveUniqueFileNameSync(
        chapterDir,
        chapterBaseName + extension,
      );
      final filePath = p.join(chapterDir, fileName);

      await _writeTextAtomically(filePath, content);

      onProgress?.call(i + 1, chapters.length, '正在导出: ${chapter.title}');
    }

    return ExportResult(
      success: true,
      exportPath: bookExportDir,
      bookCount: 1,
      missingContentTitles: _missingContentTitles(chapters: chapters),
    );
  }

  /// 清理文件名中的非法字符
  String _sanitizeFileName(String fileName) {
    var cleaned = fileName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
    // 以点开头会变成隐藏文件，以点结尾在 Windows 上无法创建
    cleaned = cleaned.replaceAll(RegExp(r'^\.+|\.+$'), '').trim();
    if (cleaned.isEmpty) return '未命名';
    // 章节标题常取自首行、可能长达数百字，超过文件系统 255 字节上限会直接写入失败，
    // 一本里只要有一章如此整本导出就会失败；中文按 3 字节估算，
    // 截到 60 个字符，留足扩展名与「 (n)」去重后缀的余量
    if (cleaned.runes.length <= 60) return cleaned;
    final truncated = String.fromCharCodes(cleaned.runes.take(60)).trim();
    return truncated.isEmpty ? '未命名' : truncated;
  }

  /// 合并导出使用的分组标题
  ///
  /// 与卷标题同理：设定项的 groupUuid 在分组表里查不到（分组被删后的同步
  /// 竞态、历史迁移数据）或分组名为空时，写空串会让该设定项静默并进
  /// 「未分组」段落，导出件看不出原本归属。统一回落到结构化导出的兜底分组名
  String _resolveGroupTitle(String? name) {
    final trimmed = name?.trim() ?? '';
    return trimmed.isEmpty ? '未命名分组' : trimmed;
  }

  /// 合并导出使用的卷标题
  ///
  /// 章节的 volumeUuid 在卷表里查不到（分卷被删后的同步竞态、历史迁移数据）
  /// 或卷名清洗后为空时，若直接写空串，该章会被静默归到「未分卷」或干脆
  /// 丢掉卷标题，导出件看不出归属。这里统一回落到结构化导出建目录时
  /// 使用的兜底卷名，保证两条导出路径的说法一致
  String _resolveVolumeTitle(String? name) {
    final trimmed = name?.trim() ?? '';
    return trimmed.isEmpty ? '未命名分卷' : trimmed;
  }

  /// 为分卷/分组生成互不相同的目录名
  ///
  /// 名称清洗后可能撞成同一个：「卷一：上」与「卷一_上」都会变成「卷一_上」，
  /// 纯非法字符的名称统一变成「未命名」。若直接拿清洗结果建目录，两个分卷的
  /// 正文会被塞进同一个目录，归档后无法判断章节原本属于哪一卷。
  _UniqueDirNames _buildUniqueDirNames(
    Map<String, String> rawNameMap, {
    required String fallback,
  }) {
    final used = <String>{};

    String claim(String base) {
      var candidate = base;
      var index = 2;
      // 安卓文件系统区分大小写，但导出目录常被拷到 Windows/macOS，
      // 那里不区分，按小写判重才能保证跨平台不合并
      while (used.contains(candidate.toLowerCase())) {
        candidate = '$base ($index)';
        index++;
      }
      used.add(candidate.toLowerCase());
      return candidate;
    }

    final byKey = <String, String>{};
    rawNameMap.forEach((key, name) {
      final sanitized = _sanitizeFileName(name);
      // 名称本身是空白时按「无有效名称」处理，与兜底目录一起走 claim，
      // 保证多个空名分卷也不会挤进同一目录
      byKey[key] = claim(name.trim().isEmpty ? fallback : sanitized);
    });
    // 兜底目录名同样要占位：分卷被删后留下的孤儿章节会用到它，
    // 若卷表里恰好有一卷就叫「未命名分卷」，两者会被合并
    return _UniqueDirNames._(byKey, claim(fallback));
  }

  /// 导出设定项列表（分组/设定项导出）
  ///
  /// [settingItems] 要导出的设定项列表
  /// [bookTitle] 书籍标题，用于定位数据文件夹和命名
  /// [groupName] 分组名称（分组导出时使用）
  /// [exportDir] 导出目标目录
    /// [mergeIntoOneFile] 是否合并为一个文件导出
  /// [onProgress] 进度回调
  Future<ExportResult> exportSettings({
    required List<SettingItemModel> settingItems,
    required String bookTitle,
    String? groupName,
    required String exportDir,
    required bool mergeIntoOneFile,
    ExportProgressCallback? onProgress,
  }) async {
    try {
      if (settingItems.isEmpty) {
        return ExportResult(
          success: false,
          errorMessage: '没有可导出的设定内容',
        );
      }

      // 获取书籍文件夹路径
      final worksPath = await AppPaths.instance.getBooksPath();
      final bookFolderPath = '$worksPath${Platform.pathSeparator}$bookTitle';

      const extension = '.txt';

      _clearMissingContent();

      // 查询分组映射（groupUuid -> groupName）
      final groupMap = <String, String>{};
      {
        final bookUuid = settingItems.first.bookUuid;
        final groups = await DriftStore.instance.settingGroupsByBook(bookUuid);
        for (final g in groups) {
          groupMap[g.uuid] = g.name;
        }
      }
      final groupDirNames = _buildUniqueDirNames(groupMap, fallback: '未命名分组');

      // 单个设定项导出：直接导出为单个文件
      if (settingItems.length == 1) {
        return await _exportSingleSetting(
          settingItem: settingItems.first,
          bookFolderPath: bookFolderPath,
          exportDir: exportDir,
          extension: extension,
          onProgress: onProgress,
        );
      }

      if (mergeIntoOneFile) {
        // 合并为一个文件导出
        return await _exportSettingsMerged(
          settingItems: settingItems,
          bookTitle: bookTitle,
          groupName: groupName,
          groupMap: groupMap,
          bookFolderPath: bookFolderPath,
          exportDir: exportDir,
          extension: extension,
          onProgress: onProgress,
        );
      } else {
        // 按目录结构导出
        return await _exportSettingsStructured(
          settingItems: settingItems,
          bookTitle: bookTitle,
          groupName: groupName,
          groupDirNames: groupDirNames,
          bookFolderPath: bookFolderPath,
          exportDir: exportDir,
          extension: extension,
          onProgress: onProgress,
        );
      }
    } catch (e) {
      debugPrint('导出设定项失败: $e');
      return ExportResult(
        success: false,
        errorMessage: '导出失败: $e',
      );
    }
  }

  /// 导出单个设定项
  Future<ExportResult> _exportSingleSetting({
    required SettingItemModel settingItem,
    required String bookFolderPath,
    required String exportDir,
    required String extension,
    ExportProgressCallback? onProgress,
  }) async {
    onProgress?.call(0, 1, '正在导出: ${settingItem.title}');

    final content = await _readSettingContent(bookFolderPath, settingItem.filePath);

    final fileName = _resolveUniqueFileNameSync(
      exportDir,
      _sanitizeFileName(settingItem.title) + extension,
    );
    final filePath = p.join(exportDir, fileName);

    await _writeTextAtomically(filePath, content);

    // 伴生文件必须跟最终文件名同基名：设定项标题清洗后可能重名，正文靠
    // 「 (n)」后缀区分，伴生文件若仍用清洗后的标题，同名的几个设定项会写到
    // 同一个伴生文件里互相覆盖，归档后就再也配不上各自的正文
    await _exportSettingCompanion(
      bookFolderPath: bookFolderPath,
      relativePath: settingItem.filePath,
      targetDir: exportDir,
      targetBaseName: p.basenameWithoutExtension(fileName),
    );

    onProgress?.call(1, 1, '导出完成');

    return ExportResult(
      success: true,
      exportPath: filePath,
      bookCount: 1,
      missingContentTitles: _missingContentTitles(settings: [settingItem]),
    );
  }

  /// 合并设定项为一个文件导出
  Future<ExportResult> _exportSettingsMerged({
    required List<SettingItemModel> settingItems,
    required String bookTitle,
    String? groupName,
    required Map<String, String> groupMap,
    required String bookFolderPath,
    required String exportDir,
    required String extension,
    ExportProgressCallback? onProgress,
  }) async {
    onProgress?.call(0, settingItems.length, '正在准备导出...');

    final sortedSettings = _sortSettingsForMerged(settingItems, groupMap.keys.toList());

    final mergedBaseName = _sanitizeFileName(
      groupName != null ? '$groupName（设定）' : '$bookTitle（设定）',
    );
    final filePath = p.join(
      exportDir,
      _resolveUniqueFileNameSync(exportDir, mergedBaseName + extension),
    );

    final buffer = StringBuffer();
    // 如果有分组名称，写入分组标题
    if (groupName != null && groupName.isNotEmpty) {
      buffer.writeln('【$groupName】');
      buffer.writeln();
    }

    String currentGroupUuid = '';
    bool hasUngroupHeader = false;

    for (int i = 0; i < sortedSettings.length; i++) {
      final item = sortedSettings[i];

      // 分组切换时插入分组标题
      if (groupName == null && item.groupUuid.isNotEmpty && item.groupUuid != currentGroupUuid) {
        currentGroupUuid = item.groupUuid;
        final gName = _resolveGroupTitle(groupMap[item.groupUuid]);
        if (gName.isNotEmpty) {
          buffer.writeln();
          buffer.writeln('【$gName】');
          buffer.writeln();
        }
      } else if (groupName == null && item.groupUuid.isEmpty && !hasUngroupHeader) {
        hasUngroupHeader = true;
        buffer.writeln();
        buffer.writeln('【未分组】');
        buffer.writeln();
      }

      buffer.writeln(item.title);
      buffer.writeln();

      final content = await _readSettingContent(bookFolderPath, item.filePath);
      if (content.isNotEmpty) {
        buffer.writeln(content);
        buffer.writeln();
      }

      onProgress?.call(i + 1, sortedSettings.length, '正在导出: ${item.title}');
    }

    await _writeTextAtomically(filePath, buffer.toString());

    // 合并导出没有单个正文文件，伴生文件统一归档到附件目录
    await _exportMergedSettingCompanions(
      settingItems: settingItems,
      bookFolderPath: bookFolderPath,
      attachmentRoot: p.join(exportDir, '$mergedBaseName附件'),
    );

    return ExportResult(
      success: true,
      exportPath: filePath,
      bookCount: 1,
      missingContentTitles: _missingContentTitles(settings: settingItems),
    );
  }

  /// 按目录结构导出设定项
  Future<ExportResult> _exportSettingsStructured({
    required List<SettingItemModel> settingItems,
    required String bookTitle,
    String? groupName,
    required _UniqueDirNames groupDirNames,
    required String bookFolderPath,
    required String exportDir,
    required String extension,
    ExportProgressCallback? onProgress,
  }) async {
    onProgress?.call(0, settingItems.length, '正在准备导出...');

    // 创建以书名命名的导出文件夹，重名时追加「 (n)」避免与旧导出混在一起
    final String bookExportDir = _resolveUniqueDirPathSync(
      exportDir,
      _sanitizeFileName(bookTitle).isEmpty ? '未命名书籍' : _sanitizeFileName(bookTitle),
    );
    await Directory(bookExportDir).create(recursive: true);

    for (int i = 0; i < settingItems.length; i++) {
      final item = settingItems[i];

      // 确定设定项文件的存放目录
      String settingDir;
      if (groupName != null && groupName.isNotEmpty) {
        // 分组导出模式：在书名文件夹下创建分组文件夹
        settingDir = p.join(bookExportDir, _sanitizeFileName(groupName));
      } else if (item.groupUuid.isNotEmpty) {
        // 批量导出模式：按设定项所属分组建文件夹（目录名已去重）
        settingDir = p.join(bookExportDir, groupDirNames.resolve(item.groupUuid));
      } else {
        // 无分组：直接放在书名文件夹下
        settingDir = bookExportDir;
      }

      await Directory(settingDir).create(recursive: true);

      final content = await _readSettingContent(bookFolderPath, item.filePath);
      // 清洗后重名时追加「 (n)」，避免同目录下设定正文互相覆盖
      final String settingBaseName =
          _sanitizeFileName(item.title).isEmpty
              ? '未命名设定'
              : _sanitizeFileName(item.title);
      final String fileName = _resolveUniqueFileNameSync(
        settingDir,
        settingBaseName + extension,
      );
      final filePath = p.join(settingDir, fileName);

      await _writeTextAtomically(filePath, content);

      // 伴生文件必须跟最终文件名同基名：设定项标题清洗后可能重名，正文靠
      // 「 (n)」后缀区分，伴生文件若仍用清洗后的标题，同名的几个设定项会写到
      // 同一个伴生文件里互相覆盖，归档后就再也配不上各自的正文
      await _exportSettingCompanion(
        bookFolderPath: bookFolderPath,
        relativePath: item.filePath,
        targetDir: settingDir,
        targetBaseName: p.basenameWithoutExtension(fileName),
      );

      onProgress?.call(i + 1, settingItems.length, '正在导出: ${item.title}');
    }

    return ExportResult(
      success: true,
      exportPath: bookExportDir,
      bookCount: 1,
      missingContentTitles: _missingContentTitles(settings: settingItems),
    );
  }

  // ================= 伴生文件导出 =================

  /// 导出单个设定项的伴生文件
  ///
  /// 伴生文件与设定项正文同目录同名，包含合并 `.json`
  /// （关键词、关联、备注与表格）以及 image 目录中被引用的图片。
  /// 导出的伴生文件与导出的设定文件同名同目录，便于重新配对；
  /// 没有伴生文件时直接跳过，不影响正文导出。
  Future<void> _exportSettingCompanion({
    required String bookFolderPath,
    required String relativePath,
    required String targetDir,
    required String targetBaseName,
  }) async {
    if (relativePath.isEmpty) return;

    // 设定项正文的完整路径，伴生文件路径由其派生
    final String settingItemPath = p.join(
      bookFolderPath,
      'settings',
      relativePathToPlatform(relativePath),
    );
    await OutlineCompanionStore.copyTo(
      sourceSettingItemFilePath: settingItemPath,
      targetDir: targetDir,
      targetBaseName: targetBaseName,
    );
  }

  /// 导出合并模式下所有设定项的伴生文件
  ///
  /// 合并导出没有对应的单个正文文件，伴生文件统一放入附件目录，
  /// 并按设定项原有的分组目录结构归档，避免同名设定项互相覆盖。
  /// 目录段按文件系统规则清洗，两个分组清洗后撞名时追加「 (2)」区分，
  /// 避免不同分组被并进同一目录后互相覆盖同名附件。
  Future<void> _exportMergedSettingCompanions({
    required List<SettingItemModel> settingItems,
    required String bookFolderPath,
    required String attachmentRoot,
  }) async {
    // 清洗后的相对目录 → 原始相对目录，用于区分「同一分组」与「撞名分组」
    final Map<String, String> assignedDirs = <String, String>{};

    for (final item in settingItems) {
      if (item.filePath.isEmpty) continue;

      final String platformRelativePath = relativePathToPlatform(item.filePath);
      final String relativeDir = p.dirname(platformRelativePath);
      final String targetDir = relativeDir == '.'
          ? attachmentRoot
          : _resolveMergedAttachmentDir(
              attachmentRoot: attachmentRoot,
              relativeDir: relativeDir,
              assignedDirs: assignedDirs,
            );

      await _exportSettingCompanion(
        bookFolderPath: bookFolderPath,
        relativePath: item.filePath,
        targetDir: targetDir,
        targetBaseName: p.basenameWithoutExtension(platformRelativePath),
      );
    }
  }

  /// 返回设定项分组在附件目录下的目标路径
  ///
  /// 相对目录逐段清洗后再拼接，同一个原始分组始终映射到同一目录；
  /// 不同分组清洗后撞名时，给最后一段追加「 (2)」「 (3)」，保证互不干扰。
  String _resolveMergedAttachmentDir({
    required String attachmentRoot,
    required String relativeDir,
    required Map<String, String> assignedDirs,
  }) {
    final List<String> segments =
        p.split(relativeDir).map(_sanitizePathSegment).toList(growable: true);
    String key = p.joinAll(segments);
    int suffix = 2;
    while (assignedDirs.containsKey(key) && assignedDirs[key] != relativeDir) {
      segments[segments.length - 1] = '${segments.last} ($suffix)';
      key = p.joinAll(segments);
      suffix++;
    }
    assignedDirs[key] = relativeDir;
    return p.join(attachmentRoot, key);
  }

  /// 清洗单个路径段，替换文件系统不接受的字符
  ///
  /// 分组名可能包含 `: * ? " < > |` 等字符，直接参与路径拼接会建目录失败；
  /// 清洗后为空或只剩点号时回退为「未命名」，Windows 不允许结尾的空格与点也一并去掉。
  String _sanitizePathSegment(String segment) {
    String result = segment.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_').trim();
    while (result.isNotEmpty && (result.endsWith('.') || result.endsWith(' '))) {
      result = result.substring(0, result.length - 1);
    }
    if (result.isEmpty || RegExp(r'^\.+$').hasMatch(result)) return '未命名';
    if (result.length > 60) result = result.substring(0, 60);
    return result;
  }

  /// 在父目录下返回不冲突的子目录路径（重名追加「 (2)」「 (3)」）
  ///
  /// 连续导出同一本书时直接复用同名目录，旧导出文件会与新结果混在一起，
  /// 已删除章节的旧文件也会被误认为本次结果
  String _resolveUniqueDirPathSync(String parentDir, String baseName) {
    final String base = baseName.isEmpty ? '未命名' : baseName;
    String candidate = p.join(parentDir, base);
    int suffix = 2;
    while (Directory(candidate).existsSync() || File(candidate).existsSync()) {
      candidate = p.join(parentDir, '$base ($suffix)');
      suffix++;
    }
    return candidate;
  }

  /// 在目标目录内生成不冲突的文件名（重名追加「 (2)」「 (3)」）
  ///
  /// 章节/设定项标题清洗后可能撞车（同标题章节、全非法字符标题），
  /// 直接拼接会互相覆盖，导出结果只剩最后一个
  String _resolveUniqueFileNameSync(String dirPath, String baseName) {
    final int dotIndex = baseName.lastIndexOf('.');
    final String stem = dotIndex > 0 ? baseName.substring(0, dotIndex) : baseName;
    final String ext = dotIndex > 0 ? baseName.substring(dotIndex) : '';
    String candidate = baseName;
    int suffix = 2;
    while (File(p.join(dirPath, candidate)).existsSync()) {
      candidate = '$stem ($suffix)$ext';
      suffix++;
    }
    return candidate;
  }

  /// 文本导出先落临时文件再改名，避免中途失败留下内容残缺的正式文件
  Future<void> _writeTextAtomically(String filePath, String content) async {
    final File tempFile = File('$filePath$kExportTempSuffix');
    try {
      await tempFile.writeAsString(content, flush: true);
      await tempFile.rename(filePath);
    } catch (_) {
      if (tempFile.existsSync()) {
        try {
          await tempFile.delete();
        } catch (cleanupError) {
          debugPrint('清理导出临时文件失败: $cleanupError');
        }
      }
      rethrow;
    }
  }
}

/// 导出临时文件后缀，写盘中断时可据此识别残留
const String kExportTempSuffix = '.qwexport';

/// 合并导出的进度计数：正文与设定共用一份已处理数量
class _ExportProgressTracker {
  _ExportProgressTracker(this.totalItems, this.onProgress);

  final int totalItems;
  final ExportProgressCallback? onProgress;
  int processedItems = 0;

  /// 开始导出（进度归零）
  void start(String message) {
    onProgress?.call(0, totalItems, message);
  }

  /// 每写完一个条目推进一次进度
  void tick(String title) {
    processedItems++;
    onProgress?.call(processedItems, totalItems, '正在导出: $title');
  }
}

/// 分卷/分组目录名的去重结果：已知实体走各自目录，缺失实体共用兜底目录
class _UniqueDirNames {
  const _UniqueDirNames._(this._byKey, this._fallbackName);

  final Map<String, String> _byKey;
  final String _fallbackName;

  String resolve(String key) => _byKey[key] ?? _fallbackName;
}
