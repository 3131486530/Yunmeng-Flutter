import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/data/drift_store.dart';
import 'package:yunmeng/core/models/book.dart';
import 'package:yunmeng/core/models/chapter.dart';
import 'package:yunmeng/core/services/app_paths.dart';
import 'package:yunmeng/core/utils/relative_path_utils.dart';

/// 数据完整性校验结果
class IntegrityCheckResult {
  /// 丢失文件夹的书籍列表
  final List<BookModel> missingFolderBooks;

  /// 丢失文件的章节列表（按书籍分组）
  final Map<String, List<MissingChapterInfo>> missingFileChapters;

  /// 无主章节（所属书籍不存在的章节）
  final List<ChapterModel> orphanChapters;

  /// 是否有问题
  bool get hasIssues =>
      missingFolderBooks.isNotEmpty ||
      missingFileChapters.isNotEmpty ||
      orphanChapters.isNotEmpty;

  IntegrityCheckResult({
    this.missingFolderBooks = const [],
    this.missingFileChapters = const {},
    this.orphanChapters = const [],
  });
}

/// 丢失章节信息
class MissingChapterInfo {
  final ChapterModel chapter;
  final String expectedPath;

  MissingChapterInfo({
    required this.chapter,
    required this.expectedPath,
  });
}

/// 数据完整性校验服务
///
/// 在应用启动时检查数据库与本地文件的一致性：
/// 1. 检查书籍文件夹是否存在
/// 2. 检查章节文件是否存在
/// 3. 检查孤儿章节（书籍不存在但章节存在）
class DataIntegrityService {
  static final DataIntegrityService instance = DataIntegrityService._internal();
  DataIntegrityService._internal();

  /// 执行完整性校验
  ///
  /// 返回校验结果
  Future<IntegrityCheckResult> checkIntegrity() async {
    debugPrint('开始数据完整性校验...');

    final missingFolderBooks = <BookModel>[];
    final missingFileChapters = <String, List<MissingChapterInfo>>{};
    final orphanChapters = <ChapterModel>[];

    try {
      final worksPath = await AppPaths.instance.getBooksPath();

      // 1. 获取所有书籍
      final books = await DriftStore.instance.allBooks();
      final bookUuidSet = books.map((b) => b.uuid).toSet();

      // 1.1 一次性取出全部章节并按书籍分组
      // 逐本查询会为每本书各打一次数据库，书多时纯往返开销就能拖慢启动
      final allChapters = await DriftStore.instance.allChapters();
      final chaptersByBookUuid = <String, List<ChapterModel>>{};
      for (final chapter in allChapters) {
        chaptersByBookUuid.putIfAbsent(chapter.bookUuid, () => <ChapterModel>[]).add(chapter);
      }

      // 2. 检查每本书的文件夹是否存在
      for (final book in books) {
        final bookFolderPath = '$worksPath${Platform.pathSeparator}${book.title}';
        final bookDir = Directory(bookFolderPath);

        if (!await bookDir.exists()) {
          debugPrint('书籍文件夹不存在: ${book.title}');
          missingFolderBooks.add(book);
          continue;
        }

        // 3. 检查该书籍的章节文件是否存在
        // 逐章 exists() 要按章节数打同量级的文件系统往返，章节多时为数千次平台调用；
        // 改为把 chapters 目录列一遍拿到真实文件集合，再与数据库记录比对
        final chapters = chaptersByBookUuid[book.uuid] ?? const <ChapterModel>[];
        if (chapters.isNotEmpty) {
          final chaptersDirPath = '$bookFolderPath${Platform.pathSeparator}chapters';
          final existingChapterPaths = <String>{};
          try {
            await for (final entity in Directory(chaptersDirPath)
                .list(recursive: true, followLinks: false)) {
              if (entity is File) {
                existingChapterPaths.add(entity.path);
              }
            }
          } on FileSystemException {
            // chapters 目录不存在或不可读：下面按全部缺失处理，与原逐章检查结论一致
          }

          final missingChapters = <MissingChapterInfo>[];

          for (final chapter in chapters) {
            // 构建章节文件的完整路径
            final chapterFilePath =
                '$chaptersDirPath${Platform.pathSeparator}'
                '${relativePathToPlatform(chapter.filePath)}';

            if (!existingChapterPaths.contains(chapterFilePath)) {
              debugPrint('章节文件不存在: ${book.title} - ${chapter.title}');
              missingChapters.add(MissingChapterInfo(
                chapter: chapter,
                expectedPath: chapterFilePath,
              ));
            }
          }

          if (missingChapters.isNotEmpty) {
            missingFileChapters[book.uuid] = missingChapters;
          }
        }

        // 每本书处理完让出一次事件循环：校验期间界面仍要出帧，
        // 长时间连续占用主 isolate 会表现为进入应用后持续卡顿
        await Future<void>.delayed(Duration.zero);
      }

      // 4. 检查无主章节（所属书籍不存在的章节）
      // 注意：需要同时检查书架和回收站中的书籍，避免误报
      // 章节已在上方一次性取全，这里直接复用，不再重复查库
      
      // 获取回收站中所有书籍的 bookUuid
      final recycledBooks = await DriftStore.instance.allRecycleBins();
      final recycledBookUuidSet = recycledBooks.map((b) => b.bookUuid).toSet();
      
      for (final chapter in allChapters) {
        // 如果章节所属书籍既不在书架，也不在回收站，才是真正的无主章节
        if (!bookUuidSet.contains(chapter.bookUuid) && !recycledBookUuidSet.contains(chapter.bookUuid)) {
          debugPrint('无主章节: ${chapter.title} (bookUuid: ${chapter.bookUuid})');
          orphanChapters.add(chapter);
        }
      }

      debugPrint(
          '校验完成: 丢失文件夹书籍 ${missingFolderBooks.length} 本, '
          '丢失文件章节 ${missingFileChapters.values.fold(0, (sum, list) => sum + list.length)} 个, '
          '无主章节 ${orphanChapters.length} 个');

      return IntegrityCheckResult(
        missingFolderBooks: missingFolderBooks,
        missingFileChapters: missingFileChapters,
        orphanChapters: orphanChapters,
      );
    } catch (e) {
      debugPrint('数据完整性校验失败: $e');
      return IntegrityCheckResult();
    }
  }

  /// 复核书籍文件夹是否仍然缺失
  ///
  /// 应用启动同步等流程可能在用户处理校验提示前补齐缺失文件，
  /// 清理前按最新的文件状态重新确认，返回当前仍缺失文件夹的书籍
  Future<List<BookModel>> filterStillMissingFolderBooks(
      List<BookModel> books) async {
    if (books.isEmpty) return const [];

    final worksPath = await AppPaths.instance.getBooksPath();
    final stillMissing = <BookModel>[];
    for (final book in books) {
      final bookFolderPath = '$worksPath${Platform.pathSeparator}${book.title}';
      if (!await Directory(bookFolderPath).exists()) {
        stillMissing.add(book);
      }
    }
    return stillMissing;
  }

  /// 复核章节文件是否仍然缺失
  ///
  /// 清理前按最新的文件状态重新确认，返回当前仍缺失文件的章节
  Future<List<ChapterModel>> filterStillMissingFileChapters(
      List<MissingChapterInfo> infos) async {
    if (infos.isEmpty) return const [];

    final stillMissing = <ChapterModel>[];
    for (final info in infos) {
      if (!await File(info.expectedPath).exists()) {
        stillMissing.add(info.chapter);
      }
    }
    return stillMissing;
  }

  /// 清理丢失文件夹的书籍（从数据库删除）
  ///
  /// [books] 要删除的书籍列表
  /// 返回被删除的章节数量
  Future<int> removeMissingFolderBooks(
      List<BookModel> books) async {
    if (books.isEmpty) return 0;

    final bookUuids = books.map((b) => b.uuid).toSet();
    final bookIds = books.map((b) => b.id).toList();
    int deletedChaptersCount = 0;

    // 书籍与章节记录都已切到 drift：先删章节记录再删书，
    // 中途失败最坏是书还在书架、章节已被清掉，比「书没了章节还在」更容易发现
    await DriftStore.instance.runTxn(() async {
      for (final uuid in bookUuids) {
        deletedChaptersCount += await DriftStore.instance.deleteChaptersByBook(uuid);
      }
    });
    await DriftStore.instance.deleteBooks(bookIds);

    debugPrint('已清理 ${books.length} 本丢失文件夹的书籍，同时清理 $deletedChaptersCount 个章节');
    return deletedChaptersCount;
  }

  /// 清理丢失文件的章节（从数据库删除）
  ///
  /// [chapters] 要删除的章节列表
  Future<void> removeMissingFileChapters(
      List<ChapterModel> chapters) async {
    if (chapters.isEmpty) return;

    final chapterIds = chapters.map((c) => c.id).toList();

    await DriftStore.instance.runTxn(() async {
      await DriftStore.instance.deleteChapters(chapterIds);
    });

    debugPrint('已清理 ${chapters.length} 个丢失文件的章节');
  }

  /// 清理无主章节（从数据库删除）
  ///
  /// [chapters] 要删除的章节列表
  Future<void> removeOrphanChapters(
      List<ChapterModel> chapters) async {
    if (chapters.isEmpty) return;

    final chapterIds = chapters.map((c) => c.id).toList();

    await DriftStore.instance.runTxn(() async {
      await DriftStore.instance.deleteChapters(chapterIds);
    });

    debugPrint('已清理 ${chapters.length} 个无主章节');
  }
}
