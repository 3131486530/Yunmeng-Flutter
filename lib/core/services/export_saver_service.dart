import 'dart:io';
import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;

import '../utils/android_native.dart';

/// 打包过程被用户中断时抛出
///
/// 与普通异常区分开：中断是用户主动行为，调用方应提示「已取消」而不是失败
class ExportCancelledException implements Exception {
  const ExportCancelledException();

  @override
  String toString() => '导出已取消';
}

/// 导出内容保存服务（移动端）
///
/// 移动端受分区存储限制，无法通过真实文件路径直接写入公共目录，
/// 因此导出内容先落到应用私有的临时中转目录，再由本服务打包成单个文件，
/// 通过系统「保存」选择器写入用户指定的公共位置。
class ExportSaverService {
  /// 单例实例
  static final ExportSaverService instance = ExportSaverService._internal();
  ExportSaverService._internal();

  /// 创建导出中转目录
  ///
  /// 返回应用临时目录下的一个全新文件夹，供导出内容先落盘再打包
  Future<Directory> createStagingDirectory() async {
    return Directory.systemTemp.createTemp('yunmeng_export_');
  }

  /// 将中转目录中的导出内容保存到公共存储
  ///
  /// - 内容只有一个文件时，直接保存该文件，不做多余的打包
  /// - 内容包含多个文件或目录结构时，统一打包成一个 zip 再保存
  ///
  /// [stagingDirectory] 导出中转目录
  /// [preferredName] 打包为 zip 时使用的默认文件名（不含扩展名）
  ///
  /// 返回保存后文件的路径；用户在系统保存框取消时返回 null
  Future<String?> saveToPublicStorage({
    required Directory stagingDirectory,
    required String preferredName,
    void Function(double progress, String status)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final contents = await stagingDirectory
        .list()
        .where((entity) => entity is File || entity is Directory)
        .toList();

    if (contents.isEmpty) {
      throw Exception('没有可保存的导出内容');
    }

    // 单个文件：直接保存原文件
    if (contents.length == 1 && contents.first is File) {
      final file = contents.first as File;
      if (isCancelled?.call() ?? false) throw const ExportCancelledException();
      onProgress?.call(0.2, '正在读取文件...');
      // 安卓端优先交给系统文档选择器直接搬运文件，避免整文件读进内存
      final nativePath = await _tryNativeSave(
        file,
        _sanitizeFileName(p.basename(file.path)),
      );
      if (nativePath != null) {
        onProgress?.call(1, '已保存');
        return nativePath;
      }
      final bytes = await file.readAsBytes();
      if (isCancelled?.call() ?? false) throw const ExportCancelledException();
      onProgress?.call(0.8, '正在保存...');
      final Uri? savedUri = await FilePicker.saveFile(
        dialogTitle: '选择保存位置',
        fileName: _sanitizeFileName(p.basename(file.path)),
        bytes: bytes,
      );
      return _savedUriToPath(savedUri);
    }

    // 多个文件或目录结构：打包成一个 zip 便于保存
    //
    // 打包过程逐项写入磁盘上的 zip，而不是把全部内容堆在内存里再一次性编码：
    // 整本导出动辄几十兆，内存里同时保留原始内容与压缩结果，
    // 在中低端安卓机上很容易被系统直接杀掉
    final zipFile = File(
      p.join(stagingDirectory.path, '${_sanitizeFileName(preferredName)}.zip'),
    );

    // 先展开出全部待打包条目，才能给出准确的打包进度
    final entries = <MapEntry<File, String>>[];
    for (final entity in contents) {
      final entryName = p.basename(entity.path);
      if (entity is File) {
        entries.add(MapEntry(entity, entryName));
      } else if (entity is Directory) {
        entries.addAll(_collectDirectoryEntries(entity, entryName));
      }
    }

    if (entries.isEmpty) {
      throw Exception('没有可保存的导出内容');
    }

    final int total = entries.length;
    // 中转目录里可能有上百个章节文件，逐项回调会让界面每秒重建几十次，
    // 这里按固定次数（约 50 次）节流，保证最后一项一定回调
    final int step = total <= 50 ? 1 : (total / 50).ceil();

    final encoder = ZipFileEncoder();
    encoder.create(zipFile.path);
    try {
      for (int i = 0; i < total; i++) {
        if (isCancelled?.call() ?? false) throw const ExportCancelledException();
        final entry = entries[i];
        encoder.addFile(entry.key, entry.value);
        if ((i + 1) % step == 0 || i == total - 1) {
          onProgress?.call((i + 1) / total * 0.9, '正在打包 ${i + 1}/$total');
        }
      }
    } finally {
      // 无论打包是否中断都要收尾，否则 zip 尾部目录信息缺失、文件不可用
      encoder.closeSync();
    }

    if (!await zipFile.exists() || await zipFile.length() == 0) {
      if (isCancelled?.call() ?? false) throw const ExportCancelledException();
      throw Exception('打包失败');
    }

    onProgress?.call(0.95, '正在保存...');

    // 安卓端优先交给系统文档选择器直接搬运压缩包，避免整包读进内存
    final nativeZipPath = await _tryNativeSave(zipFile, p.basename(zipFile.path));
    if (nativeZipPath != null) {
      onProgress?.call(1, '已保存');
      return nativeZipPath;
    }

    final Uri? savedUri = await FilePicker.saveFile(
      dialogTitle: '选择保存位置',
      fileName: p.basename(zipFile.path),
      bytes: await zipFile.readAsBytes(),
    );
    return _savedUriToPath(savedUri);
  }

  /// 尝试通过系统文档保存选择器落盘
  ///
  /// 用户在系统保存框取消时抛 [ExportCancelledException]，让调用方按取消
  /// 结束；只有保存通道不可用（定制系统上偶发）才返回 null 交给文件选择器
  /// 兜底。此前取消与不可用都映射成 null，用户取消后会被再弹一次保存框，
  /// 几十兆的导出包还要整包读进内存。
  /// file_picker 13 的 saveFile 返回 Uri：file scheme 转本地路径，
  /// 其它（如 Android content://）保留原始字符串，与升级前行为一致
  String? _savedUriToPath(Uri? uri) {
    if (uri == null) return null;
    if (uri.scheme == 'file' || uri.scheme.isEmpty) {
      try {
        return uri.toFilePath();
      } catch (_) {
        // 形如 file: 但路径不合法时 toFilePath 会抛，这里不是错误分支：
        // 下面统一退回 uri.toString()，行为与升级前的字符串路径一致。
      }
    }
    return uri.toString();
  }

  Future<String?> _tryNativeSave(File file, String fileName) async {
    
    final isZip = fileName.toLowerCase().endsWith('.zip');
    final mime = isZip ? 'application/zip' : 'application/octet-stream';
    try {
      final String? saved = await AndroidNative.saveFileToDocumentStrict(
        path: file.path,
        fileName: fileName,
        mimeType: mime,
      );
      if (saved == null) throw const ExportCancelledException();
      return saved;
    } on ExportCancelledException {
      rethrow;
    } catch (e) {
      debugPrint('系统保存框不可用，退回文件选择器: $e');
      return null;
    }
  }

  /// 展开目录（含子文件夹）中的全部文件
  ///
  /// 返回「磁盘文件 → 压缩包内路径」的配对列表，供打包循环逐项写入并统计进度
  List<MapEntry<File, String>> _collectDirectoryEntries(
    Directory directory,
    String archivePath,
  ) {
    final entries = <MapEntry<File, String>>[];
    for (final entity in directory.listSync(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      // 压缩包内部统一使用 "/" 作为路径分隔符
      final relativePath = p
          .relative(entity.path, from: directory.path)
          .replaceAll(Platform.pathSeparator, '/');
      entries.add(MapEntry(entity, '$archivePath/$relativePath'));
    }
    return entries;
  }

  /// 清理中转目录
  Future<void> disposeStagingDirectory(Directory stagingDirectory) async {
    if (await stagingDirectory.exists()) {
      await stagingDirectory.delete(recursive: true);
    }
  }

  /// 清理文件名中的非法字符
  ///
  /// 标题可能以空格或非法字符为主，清洗后为空会导致保存框拿不到文件名，
  /// 因此统一兜底为 export
  ///
  /// 与 BookExportService 对齐：去掉首尾点（点开头会变成隐藏文件，
  /// 点结尾在 Windows 上无法创建）、按字符上限截断。书名由用户自由输入，
  /// 超长时打包出来的 zip 名会超出文件系统限制，直接保存失败。
  String _sanitizeFileName(String fileName) {
    var cleaned = fileName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
    cleaned = cleaned.replaceAll(RegExp(r'^\.+|\.+$'), '').trim();
    if (cleaned.isEmpty) return 'export';
    if (cleaned.runes.length <= 60) return cleaned;
    final truncated = String.fromCharCodes(cleaned.runes.take(60)).trim();
    return truncated.isEmpty ? 'export' : truncated;
  }
}
