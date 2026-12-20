import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/constants/constants.dart';
import 'package:yunmeng/core/models/chapter.dart';
import 'package:yunmeng/core/models/volume.dart';
import 'package:yunmeng/core/services/app_paths.dart';
import 'package:yunmeng/core/services/book_import_source.dart';
import 'package:yunmeng/core/utils/android_native.dart';
import 'package:yunmeng/core/utils/relative_path_utils.dart';
import 'package:yunmeng/core/utils/text_parser.dart';
import 'package:yunmeng/core/utils/word_count_utils.dart';
import 'package:uuid/uuid.dart';

/// 导入进度回调类型
typedef ProgressCallback = void Function(int current, int total, String status);

/// 导入结果
class ImportResult {
  /// 是否成功
  final bool success;
  
  /// 错误信息（失败时）
  final String? errorMessage;
  
  /// 书名
  final String bookTitle;
  
  /// 书籍文件夹路径
  final String bookFolderPath;
  
  /// 识别到的章节数量
  final int chapterCount;
  
  /// 识别到的分卷数量
  final int volumeCount;
  
  /// 总字数
  final int totalWordCount;
  
  /// 章节列表
  final List<ChapterModel> chapters;
  
  /// 分卷列表
  final List<VolumeModel> volumes;

  /// 被跳过的文件（超出大小限制、读取失败或内容为空），用于导入后提示用户
  final List<String> skippedFiles;

  ImportResult({
    required this.success,
    this.errorMessage,
    this.bookTitle = '',
    this.bookFolderPath = '',
    this.chapterCount = 0,
    this.volumeCount = 0,
    this.totalWordCount = 0,
    this.chapters = const [],
    this.volumes = const [],
    this.skippedFiles = const [],
  });
}

/// 书籍导入服务
/// 
/// 负责处理书籍导入的核心逻辑：
/// - 读取 txt 文件
/// - 解析文本内容，识别章节和分卷
/// - 创建书籍目录结构
/// - 保存章节文件
class BookImportService {
  /// 单例实例
  static final BookImportService instance = BookImportService._internal();
  BookImportService._internal();
  
  /// 文本解析器
  final TextParser _parser = TextParser();

  /// 单个导入文件的大小上限（64MB）
  ///
  /// 章节解析需要完整文本，超出该上限时直接拒绝，避免整文件读入内存导致 OOM。
  static const int maxImportFileBytes = 64 * 1024 * 1024;

  /// 章节文件名去重序号缓存，键为「目录|基名|扩展名」
  final Map<String, int> _fileNameCounters = <String, int>{};

  /// 卷名到章节目录名的映射，保证同一次导入里每个分卷独占一个目录
  ///
  /// 卷名清洗后可能撞成同一个名字，纯非法字符的卷名还会被清洗成空串，
  /// 前者让两卷的章节混进同一目录、无法判断原卷，后者让章节落到 chapters
  /// 根目录、相对路径以分隔符开头。这里统一兜底并去重。
  final Map<String, String> _volumeDirNames = <String, String>{};
  final Set<String> _usedVolumeDirNames = <String>{};
  
  /// 导入单本书籍
  /// 
  /// [filePath] 文件路径（txt）
  /// [bookTitle] 书名（可选，默认使用文件名）
  /// [onProgress] 进度回调
  Future<ImportResult> importBook({
    required String filePath,
    String? bookTitle,
    ProgressCallback? onProgress,
  }) async {
    // 本次导入新建的书籍目录，失败时用于清理残留
    String? createdFolderPath;
    try {
      // 1-3. 校验文件、读取正文并解析出章节结构
      final prepared = await _prepareParsedBook(
        filePath: filePath,
        bookTitle: bookTitle,
        onProgress: onProgress,
      );
      if (prepared.error != null) return prepared.error!;
      final title = prepared.title!;
      final parseResult = prepared.parseResult!;
      
      onProgress?.call(20, 100, '正在创建书籍目录...');
      
      // 4. 创建书籍目录结构
      final bookDir = await _createBookDirectory(title);
      final bookFolderPath = bookDir.path;
      // 同名时目录名会被改成唯一的「书名 (n)」，书名必须跟着改，
      // 否则书架标题与磁盘目录对不上，删除和同步都会找不到文件
      final String finalTitle = bookDir.title;
      createdFolderPath = bookFolderPath;
      
      onProgress?.call(25, 100, '正在导入章节文件...');
      
      // 5. 导入章节文件并创建章节数据（主要耗时操作，占 25-90%）
      final chapters = <ChapterModel>[];
      final volumes = <VolumeModel>[];
      final volumeUuidMap = _buildVolumesFromParse(
        parseResult.volumes,
        volumes,
      );
      
      final totalWordCount = await _importParsedChapters(
        parsedChapters: parseResult.chapters,
        bookFolderPath: bookFolderPath,
        volumeUuidMap: volumeUuidMap,
        chapters: chapters,
        onProgress: onProgress,
      );
      
      onProgress?.call(100, 100, '导入完成');
      
      return ImportResult(
        success: true,
        bookTitle: finalTitle,
        bookFolderPath: bookFolderPath,
        chapterCount: chapters.length,
        volumeCount: parseResult.volumes.length,
        totalWordCount: totalWordCount,
        chapters: chapters,
        volumes: volumes,
      );
    } catch (e) {
      debugPrint('导入书籍失败: $e');
      await _cleanupFailedImport(createdFolderPath);
      return ImportResult(
        success: false,
        errorMessage: '导入失败: $e',
      );
    }
  }
  
  /// 校验导入文件大小，超限时返回错误提示
  Future<String?> _checkFileSize(File file) async {
    int length = 0;
    try {
      length = await file.length();
    } catch (e) {
      debugPrint('读取文件大小失败: $e');
      return null;
    }
    if (length > maxImportFileBytes) {
      final double sizeMb = length / (1024 * 1024);
      final int limitMb = maxImportFileBytes ~/ (1024 * 1024);
      return '文件过大（${sizeMb.toStringAsFixed(1)} MB），单个文件不能超过 $limitMb MB，请拆分后再导入';
    }
    return null;
  }

  /// 读取文件头部字节，用于探测编码
  Future<Uint8List> _readHeadBytes(File file, int maxBytes) async {
    final raf = await file.open();
    try {
      final int length = await raf.length();
      final int size = length < maxBytes ? length : maxBytes;
      if (size <= 0) {
        return Uint8List(0);
      }
      return await raf.read(size);
    } finally {
      await raf.close();
    }
  }

  /// 头部字节能否按 UTF-8 正常解码（出现替换字符即视为不兼容）
  bool _isUtf8Compatible(Uint8List head) {
    if (head.isEmpty) {
      return true;
    }
    // 头部可能正好截断在多字节字符中间，最多回退 3 个字节再判定
    for (int cut = 0; cut <= 3 && cut < head.length; cut++) {
      final Uint8List probe = cut == 0
          ? head
          : Uint8List.sublistView(head, 0, head.length - cut);
      try {
        utf8.decode(probe);
        return true;
      } catch (_) {
        continue;
      }
    }
    return false;
  }

  /// 流式读取 txt 内容
  ///
  /// UTF-8 文件按块解码，避免一次性持有整份字节；编码探测不通过或流式
  /// 结果出现乱码时，回退到多编码整读逻辑 [_decodeTxtBytes]
  Future<String> _readTxtFileStreaming(
    File file, {
    ProgressCallback? onProgress,
  }) async {
    final int total = await file.length();
    final Uint8List head = await _readHeadBytes(file, 4096);

    if (_isUtf8Compatible(head)) {
      final buffer = StringBuffer();
      int readBytes = 0;
      String? streamError;
      try {
        final stream = file.openRead().map((chunk) {
          readBytes += chunk.length;
          return chunk;
        }).transform(utf8.decoder);
        await for (final chunk in stream) {
          buffer.write(chunk);
          if (onProgress != null && total > 0) {
            final int percent = (readBytes * 10 ~/ total).clamp(0, 10).toInt();
            onProgress(percent, 100, '正在读取文件...');
          }
        }
      } catch (e) {
        streamError = e.toString();
        debugPrint('流式读取 txt 失败，回退整读: $e');
      }
      if (streamError != null) {
        // 头部是合法 UTF-8，说明这本书本来就是 UTF-8，只是中途夹了少量坏字节。
        // 交给 _decodeTxtBytes 会先用 GB18030 把整份 UTF-8 字节重解一遍，
        // 得到的通篇乱码又能骗过乱码检测，结果是整本书报废。这里直接容错解码，
        // 只把解不出来的坏字节替换掉，其余正文照常保留
        return utf8.decode(await file.readAsBytes(), allowMalformed: true);
      }
      final String content = buffer.toString();
      if (!_hasGarbledText(content)) {
        return content;
      }
    }

    return _decodeTxtBytes(await file.readAsBytes());
  }

  /// 解码 txt 文件字节内容
  ///
  /// 先尝试 UTF-8；出现乱码时交给系统字符集按 GB18030 解码（覆盖 GBK 与 GB2312），
  /// 都不可用时退回 UTF-8 容错解码
  Future<String> _decodeTxtBytes(Uint8List bytes) async {
    // 尝试 UTF-8
    try {
      final content = utf8.decode(bytes);
      // 检查是否有乱码字符
      if (!_hasGarbledText(content)) {
        return content;
      }
    } catch (_) {
      // UTF-8 严格解码失败是预期分支，不是错误：文本多半是 GBK/GB18030 编码。
      // 这里不记日志，避免正常导入 GBK 文件时刷屏，下面直接走系统字符集解码。
    }
    
    // 安卓端没有内置 GBK 码表，交给系统字符集解码（GB18030 覆盖 GBK 与 GB2312）
    final String? nativeContent =
        await AndroidNative.decodeTextBytes(bytes, 'GB18030');
    if (nativeContent != null &&
        nativeContent.isNotEmpty &&
        !_hasGarbledText(nativeContent)) {
      return nativeContent;
    }

    // 无可用的字符集解码能力时退回 UTF-8 容错解码，至少保留能识别的内容
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// 书名清洗：书名同时被用作书籍目录名
  ///
  /// 导入的书名来自 TXT 文件名或外部传入的自定义书名，长度不可控、
  /// 可能带 Windows 保留字符。不处理会直接踩两个坑：超长书名让章节文件名
  /// 超出文件系统上限导致写盘失败；含保留字符的目录名在跨端或坚果云同步后
  /// 变成非法路径。规则与新建书籍入口保持一致
  String _sanitizeBookTitle(String title) {
    var cleaned = title
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceAll(RegExp(r'[\x00-\x1F]'), ' ')
        .trim();
    // 纯点号（. / ..）在文件系统里指代当前目录与上级目录
    if (cleaned.replaceAll('.', '').isEmpty) return '未命名书籍';
    if (cleaned.runes.length > 60) {
      cleaned = String.fromCharCodes(cleaned.runes.take(60)).trim();
      // 截断后可能只剩点号或空白
      if (cleaned.replaceAll('.', '').isEmpty) return '未命名书籍';
    }
    return cleaned;
  }

  /// 创建书籍目录结构
  ///
  /// 书名即目录名（删除、回收站恢复都按书名拼路径），所以同名导入必须换一个
  /// 未被占用的目录名。否则新书的章节文件会写进已有的那本书目录里，
  /// 同名章节还会把旧书正文直接覆盖掉。返回实际使用的目录路径与书名。
  Future<({String path, String title})> _createBookDirectory(String bookTitle) async {
    final worksPath = await AppPaths.instance.getBooksPath();
    // 书名即目录名，先清洗再判重；落库的 title 用清洗后的名字，
    // 才能与 BookFolderService 按 title 拼出的目录对得上
    final String baseTitle = _sanitizeBookTitle(bookTitle);
    String finalTitle = baseTitle;
    String bookFolderPath = '$worksPath${Platform.pathSeparator}$finalTitle';
    int suffix = 1;
    while (Directory(bookFolderPath).existsSync()) {
      finalTitle = '$baseTitle ($suffix)';
      bookFolderPath = '$worksPath${Platform.pathSeparator}$finalTitle';
      suffix++;
    }

    final bookDirectory = Directory(bookFolderPath);
    bookDirectory.createSync(recursive: true);

    // 创建 chapters 文件夹
    final chaptersPath = '$bookFolderPath${Platform.pathSeparator}chapters';
    Directory(chaptersPath).createSync(recursive: true);

    return (path: bookFolderPath, title: finalTitle);
  }

  /// 保存章节文件
  ///
  /// 返回相对于书籍 chapters 目录的相对路径
  Future<String> _saveChapterFile({
    required String bookFolderPath,
    required String volumeName,
    required String chapterTitle,
    required String content,
  }) async {
    final chaptersPath = '$bookFolderPath${Platform.pathSeparator}chapters';

    // 落盘前清掉裸控制字符（分页符等），避免写进正文后出现不可见字符
    final String safeContent = _sanitizeControlChars(content);

    // 标题可能为空或整串都是非法字符，兜底一个可读名字，避免生成隐藏文件
    final String sanitizedTitle = _sanitizeFileName(chapterTitle);
    final String safeChapterTitle = sanitizedTitle.isEmpty ? '未命名章节' : sanitizedTitle;

    // 同名章节不能互相覆盖：解析出的标题可能重复，或被清洗成同一个名字，
    // 直接写会让后一章把前一章正文覆盖掉，导入后多章内容变成同一份
    if (volumeName.isNotEmpty) {
      final safeVolumeName = _resolveVolumeDirName(volumeName);
      final targetPath = '$chaptersPath${Platform.pathSeparator}$safeVolumeName';
      await Directory(targetPath).create(recursive: true);
      final fileName = _resolveUniqueFileName(
        targetPath,
        safeChapterTitle,
        GlobalConstants.chapterFileExtension,
      );
      final chapterFile = File('$targetPath${Platform.pathSeparator}$fileName');
      await _writeChapterFileAtomically(chapterFile, safeContent);
      return joinRelativePath([safeVolumeName, fileName]);
    }

    await Directory(chaptersPath).create(recursive: true);
    final fileName = _resolveUniqueFileName(
      chaptersPath,
      safeChapterTitle,
      GlobalConstants.chapterFileExtension,
    );
    final chapterFile = File('$chaptersPath${Platform.pathSeparator}$fileName');
    await _writeChapterFileAtomically(chapterFile, safeContent);
    return fileName;
  }

  /// 原子写入章节正文（先写同目录临时文件，刷盘后再改名替换）
  ///
  /// 导入超长文本的耗时明显，期间应用被系统回收或导入被中止时，
  /// 直接覆盖写会在目录里留下截断的半截正文；重试导入又不会覆盖它，
  /// 该残章就作为孤儿文件长期滞留并被云同步上传。
  /// 改为临时文件 + rename 后，任何时刻目标文件要么不存在、要么内容完整。
  Future<void> _writeChapterFileAtomically(File target, String content) async {
    final String separator = Platform.pathSeparator;
    final File tempFile = File('${target.path}.tmp${DateTime.now().microsecondsSinceEpoch}');
    try {
      await tempFile.writeAsString(content, flush: true);
      await tempFile.rename(target.path);
    } catch (e) {
      try {
        if (await tempFile.exists()) await tempFile.delete();
      } catch (cleanupError) {
        // 清理失败不能盖掉原始写入异常，下面还要 debugPrint 并 rethrow 原始错误
        debugPrint('导入章节临时文件清理失败: ${tempFile.path}，$cleanupError');
      }
      debugPrint('写入章节文件失败: ${target.path.split(separator).last}，$e');
      rethrow;
    }
  }

  /// 在目标目录里取一个未被占用的文件名
  ///
  /// 从「标题.扩展名」开始，冲突时依次尝试「标题 (2).扩展名」「标题 (3).扩展名」
  String _resolveUniqueFileName(String dirPath, String baseName, String extension) {
    final String separator = Platform.pathSeparator;
    final String cacheKey = '$dirPath$separator$baseName$extension';
    // 同名章节（重复标题、清洗后撞名、空标题兜底）会很多，逐个从 1 探测是平方级开销，
    // 记下每个基名下个可用序号，只在导入任务开始时重置
    int index = _fileNameCounters[cacheKey] ?? 1;
    var candidate =
        index <= 1 ? '$baseName$extension' : '$baseName ($index)$extension';
    while (File('$dirPath$separator$candidate').existsSync()) {
      index++;
      candidate = '$baseName ($index)$extension';
    }
    _fileNameCounters[cacheKey] = index + 1;
    return candidate;
  }

  /// 丢弃已落盘但未能写入书架的书籍目录
  ///
  /// 章节文件写完后若写库失败，目录会变成书架看不到的孤儿，调用方需主动回收
  Future<void> discardImportedFolder(String bookFolderPath) async {
    if (bookFolderPath.isEmpty) return;
    await _cleanupFailedImport(bookFolderPath);
  }

  /// 导入失败时清理本次新建的书籍目录
  ///
  /// 不清会留下书架看不到、又会被下次同名导入当成「已存在目录」复用的孤儿文件
  Future<void> _cleanupFailedImport(String? bookFolderPath) async {
    if (bookFolderPath == null) {
      return;
    }
    try {
      final dir = Directory(bookFolderPath);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (e) {
      debugPrint('清理导入残留目录失败: $bookFolderPath, 错误: $e');
    }
  }

  /// 清理文件名中的非法字符
  String _sanitizeFileName(String fileName, {int maxLength = 60}) {
    // 移除文件系统不允许的字符: \ / : * ? " < > | 以及换行等控制字符
    var cleaned = fileName
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceAll(RegExp(r'[\x00-\x1F]'), ' ')
        .trim();
    // 以点开头会变成隐藏文件，以点结尾在 Windows 上无法创建
    cleaned = cleaned.replaceAll(RegExp(r'^\.+|\.+$'), '').trim();
    if (cleaned.isEmpty) return '';
    // 章节标题常取自章节首行，可能长达数百字；超过文件系统 255 字节上限会直接写入失败，
    // 中文按 3 字节估算，截到 60 个字符，留足扩展名与去重后缀的余量
    if (cleaned.runes.length <= maxLength) return cleaned;
    return String.fromCharCodes(cleaned.runes.take(maxLength)).trim();
  }

  /// 生成分卷目录名：空名兜底「未命名分卷」，撞名追加「 (n)」
  ///
  /// 同一个卷名重复调用返回同一个结果，调用方的目录与相对路径才不会各处不一致。
  String _resolveVolumeDirName(String volumeName) {
    final String? cached = _volumeDirNames[volumeName];
    if (cached != null) return cached;
    final String sanitized = _sanitizeFileName(volumeName);
    final String base = sanitized.isEmpty ? '未命名分卷' : sanitized;
    String candidate = base;
    int index = 2;
    while (_usedVolumeDirNames.contains(candidate.toLowerCase())) {
      candidate = '$base ($index)';
      index++;
    }
    _usedVolumeDirNames.add(candidate.toLowerCase());
    _volumeDirNames[volumeName] = candidate;
    return candidate;
  }
  
  /// 计算字数
  int _countWords(String text) {
    return WordCountUtils.countWords(text);
  }
  
  /// 检查是否有乱码
  bool _hasGarbledText(String text) {
    // 只把替换字符、BOM 乱码与典型乱码串视为乱码，不要把 \x0B、\x0C 这类
    // 控制字符算进来：老式 txt 常用分页符分隔章节，UTF-8 解码成功后若因
    // 控制字符被判成乱码，就会转用 GB18030 重新解码 UTF-8 字节，
    // 把整章正常正文变成真乱码。控制字符改由落盘前统一剔除
    final garbledPatterns = [
      RegExp(r'锘'), // BOM 乱码
      RegExp(r'[\ufffd]{2,}'), // 替换字符
      RegExp(r'锟斤拷|烫烫烫|屯屯屯'), // 典型错误解码串
    ];
    
    for (final pattern in garbledPatterns) {
      if (pattern.hasMatch(text)) {
        return true;
      }
    }
    return false;
  }

  /// 剔除正文中的裸控制字符，只保留换行、回车与制表符
  ///
  /// 导入的 txt 常带分页符（\x0C）与其它控制字符，这些字符不可见，
  /// 会污染正文与字数统计，因此统一在落盘前清掉
  String _sanitizeControlChars(String text) {
    if (text.isEmpty) return text;
    return text.replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F]'), '');
  }

  /// 从文件夹导入书籍
  ///
  /// [source] 文件夹数据来源（安卓端 SAF 授权目录或真实文件路径）
  /// [bookTitle] 书名（可选，默认使用文件夹名）
  /// [onProgress] 进度回调
  ///
  /// 文件夹结构规则：
  /// - 选择的文件夹名称作为书名
  /// - 子目录作为分卷（目录名作为分卷名）
  /// - txt 文件作为章节（文件名作为章节名）
  Future<ImportResult> importFromFolder({
    required ImportFolderSource source,
    String? bookTitle,
    ProgressCallback? onProgress,
  }) async {
    // 本次导入新建的书籍目录，失败时用于清理残留
    String? createdFolderPath;
    try {
      // 使用传入的书名或文件夹名
      final title = bookTitle ?? source.folderName;

      onProgress?.call(0, 100, '正在扫描文件夹...');

      // 1. 扫描文件夹结构
      final scanResult = await source.listFiles();
      if (scanResult.isEmpty) {
        return ImportResult(
          success: false,
          errorMessage: '未找到有效的章节文件（txt）',
        );
      }

      onProgress?.call(10, 100, '正在创建书籍目录...');

      // 2. 创建书籍目录结构
      final bookDir = await _createBookDirectory(title);
      final bookFolderPath = bookDir.path;
      final String finalTitle = bookDir.title;
      createdFolderPath = bookFolderPath;

      onProgress?.call(15, 100, '正在导入章节文件...');

      // 3. 导入章节文件并创建章节数据
      final chapters = <ChapterModel>[];
      final volumes = <VolumeModel>[];
      final volumeInfo = _collectFolderVolumes(scanResult, volumes);

      final importStats = await _importFolderChapters(
        entries: scanResult,
        bookFolderPath: bookFolderPath,
        volumeUuidMap: volumeInfo.uuids,
        chapters: chapters,
        onProgress: onProgress,
      );
      final totalWordCount = importStats.totalWordCount;

      if (chapters.isEmpty) {
        // 目录已建但没有任何章节落盘，撤掉避免留空目录
        await _cleanupFailedImport(createdFolderPath);
        return ImportResult(
          success: false,
          errorMessage: '所有章节文件内容为空',
        );
      }

      // 4. 为章节设置正确的分卷排序索引
      _assignVolumeOrderIndex(chapters);

      onProgress?.call(100, 100, '导入完成');

      return ImportResult(
        success: true,
        bookTitle: finalTitle,
        bookFolderPath: bookFolderPath,
        chapterCount: chapters.length,
        volumeCount: volumeInfo.names.length,
        totalWordCount: totalWordCount,
        chapters: chapters,
        volumes: volumes,
        skippedFiles: importStats.skippedFiles,
      );
    } on FolderUnavailableException {
      return ImportResult(
        success: false,
        errorMessage: '文件夹不存在',
      );
    } catch (e) {
      debugPrint('从文件夹导入书籍失败: $e');
      await _cleanupFailedImport(createdFolderPath);
      return ImportResult(
        success: false,
        errorMessage: '导入失败: $e',
      );
    }
  }

  /// 为章节分配分卷排序索引
  /// 校验导入文件、读取正文并解析为章节结构
  ///
  /// 任一步失败时通过 [prepared.error] 返回可直接上抛的失败结果。
  Future<({ImportResult? error, String? title, ParseResult? parseResult})>
  _prepareParsedBook({
    required String filePath,
    String? bookTitle,
    ProgressCallback? onProgress,
  }) async {
    final file = File(filePath);
    if (!await file.exists()) {
      return (
        error: ImportResult(success: false, errorMessage: '文件不存在'),
        title: null,
        parseResult: null,
      );
    }

    final fileName = file.path.split(Platform.pathSeparator).last;
    final extension = fileName.split('.').last.toLowerCase();
    if (extension != 'txt') {
      return (
        error: ImportResult(
          success: false,
          errorMessage: '不支持的文件格式，仅支持 txt',
        ),
        title: null,
        parseResult: null,
      );
    }

    // 使用传入的书名或文件名（去除扩展名）
    final title = bookTitle ?? fileName.replaceAll(RegExp(r'\.[^.]+$'), '');

    onProgress?.call(0, 100, '正在读取文件...');

    final sizeError = await _checkFileSize(file);
    if (sizeError != null) {
      return (
        error: ImportResult(success: false, errorMessage: sizeError),
        title: null,
        parseResult: null,
      );
    }

    final rawContent = await _readTxtFileStreaming(
      file,
      onProgress: onProgress,
    );
    // 记事本保存的 UTF-8 txt 普遍带 BOM（U+FEFF）。它不是 Unicode 空白，
    // String.trim() 去不掉，会让首行的「第一章」匹配不上标题正则，第一章
    // 于是被当成前言并入后面的章节；统一剥掉，落盘正文也不再带这个不可见字符
    final String content = rawContent.startsWith('\uFEFF')
        ? rawContent.substring(1)
        : rawContent;
    if (content.isEmpty) {
      return (
        error: ImportResult(success: false, errorMessage: '文件内容为空'),
        title: null,
        parseResult: null,
      );
    }

    onProgress?.call(10, 100, '正在解析文本...');
    final parseResult = _parser.parse(content);
    if (parseResult.chapters.isEmpty) {
      return (
        error: ImportResult(success: false, errorMessage: '未能识别到章节内容'),
        title: null,
        parseResult: null,
      );
    }
    return (error: null, title: title, parseResult: parseResult);
  }

  /// 为解析出的分卷创建卷模型，返回 卷名 -> uuid 映射
  Map<String, String> _buildVolumesFromParse(
    List<String> volumeNames,
    List<VolumeModel> volumes,
  ) {
    final map = <String, String>{};
    for (final volumeName in volumeNames) {
      final volumeUuid = const Uuid().v4();
      map[volumeName] = volumeUuid;
      volumes.add(VolumeModel()
        ..uuid = volumeUuid
        ..bookUuid = '' // 稍后在 Provider 中设置
        ..name = volumeName
        ..orderIndex = map.length - 1
        ..createdAt = DateTime.now()
        ..updatedAt = DateTime.now());
    }
    return map;
  }

  /// 逐章落盘解析结果并生成章节模型，返回全书总字数
  Future<int> _importParsedChapters({
    required List<ParsedChapter> parsedChapters,
    required String bookFolderPath,
    required Map<String, String> volumeUuidMap,
    required List<ChapterModel> chapters,
    ProgressCallback? onProgress,
  }) async {
    _fileNameCounters.clear();
    _volumeDirNames.clear();
    _usedVolumeDirNames.clear();
    int totalWordCount = 0;
    final totalChapters = parsedChapters.length;
    // 上千章的书逐章回调会让弹窗每章重建一次，进度整数重复时不再重复通知
    int lastProgress = -1;
    for (int i = 0; i < totalChapters; i++) {
      final parsedChapter = parsedChapters[i];
      final progress = 25 + (i / totalChapters * 65).toInt();
      if (progress != lastProgress) {
        lastProgress = progress;
        onProgress?.call(progress, 100, '正在导入: ${parsedChapter.title}');
      }
      final wordCount = _countWords(parsedChapter.content);
      totalWordCount += wordCount;
      final chapterFilePath = await _saveChapterFile(
        bookFolderPath: bookFolderPath,
        volumeName: parsedChapter.volumeName,
        chapterTitle: parsedChapter.title,
        content: parsedChapter.content,
      );
      final volumeUuid = volumeUuidMap[parsedChapter.volumeName] ?? '';
      chapters.add(ChapterModel()
        ..uuid = const Uuid().v4()
        ..bookUuid = '' // 稍后在 Provider 中设置
        ..title = parsedChapter.title
        ..volumeUuid = volumeUuid
        ..orderIndex = parsedChapter.orderIndex
        ..volumeOrderIndex = parsedChapter.volumeOrderIndex
        ..wordCount = wordCount
        ..filePath = chapterFilePath
        ..createdAt = DateTime.now()
        ..updatedAt = DateTime.now());
    }
    return totalWordCount;
  }

  /// 收集文件夹扫描结果中的分卷，创建卷模型并返回卷名集合与 uuid 映射
  ({Set<String> names, Map<String, String> uuids}) _collectFolderVolumes(
    List<ImportFileEntry> entries,
    List<VolumeModel> volumes,
  ) {
    final names = <String>{};
    final uuids = <String, String>{};
    for (final entry in entries) {
      if (entry.volumeName.isNotEmpty && !names.contains(entry.volumeName)) {
        names.add(entry.volumeName);
        final volumeUuid = const Uuid().v4();
        uuids[entry.volumeName] = volumeUuid;
        volumes.add(VolumeModel()
          ..uuid = volumeUuid
          ..bookUuid = ''
          ..name = entry.volumeName
          ..orderIndex = volumes.length
          ..createdAt = DateTime.now()
          ..updatedAt = DateTime.now());
      }
    }
    return (names: names, uuids: uuids);
  }

  /// 逐章导入文件夹条目并生成章节模型，返回全书总字数
  Future<({int totalWordCount, List<String> skippedFiles})> _importFolderChapters({
    required List<ImportFileEntry> entries,
    required String bookFolderPath,
    required Map<String, String> volumeUuidMap,
    required List<ChapterModel> chapters,
    ProgressCallback? onProgress,
  }) async {
    _fileNameCounters.clear();
    _volumeDirNames.clear();
    _usedVolumeDirNames.clear();
    int totalWordCount = 0;
    int orderIndex = 0;
    final skippedFiles = <String>[];
    final totalFiles = entries.length;
    // 上千章的书逐章回调会让弹窗每章重建一次，进度整数重复时不再重复通知
    int lastProgress = -1;
    for (int i = 0; i < totalFiles; i++) {
      final fileInfo = entries[i];
      final progress = 15 + (i / totalFiles * 75).toInt();
      if (progress != lastProgress) {
        lastProgress = progress;
        onProgress?.call(progress, 100, '正在导入: ${fileInfo.chapterTitle}');
      }
      final expectedSize = await fileInfo.size();
      // 跳过时记下文件名，导入完成后提示用户，避免章节无声丢失
      if (expectedSize != null && expectedSize > maxImportFileBytes) {
        skippedFiles.add('${fileInfo.chapterTitle}（文件过大）');
        continue;
      }
      final bytes = await fileInfo.loadBytes();
      if (bytes == null) {
        skippedFiles.add('${fileInfo.chapterTitle}（读取失败）');
        continue;
      }
      if (bytes.length > maxImportFileBytes) {
        skippedFiles.add('${fileInfo.chapterTitle}（文件过大）');
        continue;
      }
      // 单个文件解析失败只跳过该文件，不能让整本导入中断
      String content;
      try {
        content = await _decodeTxtBytes(bytes);
      } catch (e) {
        debugPrint('解析章节文件失败: ${fileInfo.chapterTitle}, 错误: $e');
        skippedFiles.add('${fileInfo.chapterTitle}（解析失败）');
        continue;
      }
      if (content.isEmpty) {
        skippedFiles.add('${fileInfo.chapterTitle}（内容为空）');
        continue;
      }
      final wordCount = _countWords(content);
      totalWordCount += wordCount;
      final chapterFilePath = await _saveChapterFile(
        bookFolderPath: bookFolderPath,
        volumeName: fileInfo.volumeName,
        chapterTitle: fileInfo.chapterTitle,
        content: content,
      );
      final volumeUuid = volumeUuidMap[fileInfo.volumeName] ?? '';
      chapters.add(ChapterModel()
        ..uuid = const Uuid().v4()
        ..bookUuid = ''
        ..title = fileInfo.chapterTitle
        ..volumeUuid = volumeUuid
        ..orderIndex = orderIndex
        ..volumeOrderIndex = 0
        ..wordCount = wordCount
        ..filePath = chapterFilePath
        ..createdAt = DateTime.now()
        ..updatedAt = DateTime.now());
      orderIndex++;
    }
    return (totalWordCount: totalWordCount, skippedFiles: skippedFiles);
  }

  void _assignVolumeOrderIndex(List<ChapterModel> chapters) {
    // 按分卷分组
    final volumeGroups = <String, List<ChapterModel>>{};

    for (final chapter in chapters) {
      final volumeKey = chapter.volumeUuid.isEmpty ? '' : chapter.volumeUuid;
      volumeGroups.putIfAbsent(volumeKey, () => []).add(chapter);
    }

    // 为每个分卷内的章节设置分卷排序索引
    for (final group in volumeGroups.values) {
      for (int i = 0; i < group.length; i++) {
        group[i].volumeOrderIndex = i;
      }
    }
  }
}
