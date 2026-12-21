import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';

/// 章节归档包内的清单文件名
const String kArchiveManifestFileName = '_manifest.json';

/// 章节归档包的文件扩展名
const String kArchiveExtension = '.zip';

/// 每多少章合并为一个归档包
///
/// 坚果云对 WebDAV 请求次数有严格限制，逐章上传会迅速耗尽配额；
/// 合并归档可以成数量级地减少请求次数。分块而非整本打包，
/// 是为把「修改少量章节」的重复传输量控制在较小范围
const int kChapterChunkSize = 100;

/// 生成章节归档包的逻辑键
///
/// [chunkIndex] 为章节按顺序每 [kChapterChunkSize] 章划分后的块序号
String chapterChunkKey(String bookUuid, int chunkIndex) {
  final paddedIndex = chunkIndex.toString().padLeft(3, '0');
  return 'books/$bookUuid/chapters/$paddedIndex$kArchiveExtension';
}

/// 判断逻辑键是否为章节归档包
bool isChapterChunkKey(String key) {
  return key.contains('/chapters/') && key.endsWith(kArchiveExtension);
}

/// 章节归档清单中的一个章节项
///
/// 记录章节在归档包中的身份与内容特征，是判断章节是否变化、下载后校验完整性的依据
class ChapterManifestEntry {
  /// 章节 UUID，同时也是归档包内的文件名
  final String uuid;

  /// 章节正文的内容哈希（sha256 十六进制字符串）
  final String hash;

  /// 章节正文的字节数
  final int size;

  const ChapterManifestEntry({
    required this.uuid,
    required this.hash,
    required this.size,
  });

  /// 归档包内的文件名
  String get entryName => '$uuid.txt';

  Map<String, dynamic> toJson() => {'uuid': uuid, 'hash': hash, 'size': size};

  factory ChapterManifestEntry.fromJson(Map<String, dynamic> json) {
    return ChapterManifestEntry(
      uuid: json['uuid'] as String? ?? '',
      hash: json['hash'] as String? ?? '',
      size: json['size'] as int? ?? 0,
    );
  }
}

/// 章节归档清单
///
/// 章节按 UUID 升序排列，保证同一批章节无论本地顺序如何变化都能得到相同的清单，
/// 从而使「内容未变则不重传」的判断稳定可靠
class ChapterArchiveManifest {
  /// 清单格式版本
  final int version;

  /// 章节项列表（按 UUID 升序）
  final List<ChapterManifestEntry> entries;

  const ChapterArchiveManifest({this.version = 1, required this.entries});

  /// 序列化为清单文件内容
  Uint8List toBytes() {
    final jsonMap = <String, dynamic>{
      'version': version,
      'chapters': entries.map((entry) => entry.toJson()).toList(),
    };
    return utf8.encode(jsonEncode(jsonMap));
  }

  /// 从清单文件内容反序列化
  factory ChapterArchiveManifest.fromBytes(List<int> bytes) {
    Map<String, dynamic> jsonMap;
    try {
      jsonMap = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    } on FormatException {
      throw const FormatException('章节归档清单格式不正确，归档文件可能已损坏');
    } on TypeError {
      throw const FormatException('章节归档清单格式不正确，归档文件可能已损坏');
    }
    final rawChapters = jsonMap['chapters'];
    final entries = <ChapterManifestEntry>[];
    if (rawChapters is List) {
      for (final rawEntry in rawChapters) {
        if (rawEntry is Map<String, dynamic>) {
          entries.add(ChapterManifestEntry.fromJson(rawEntry));
        }
      }
    }
    return ChapterArchiveManifest(
      version: jsonMap['version'] as int? ?? 1,
      entries: entries,
    );
  }
}

/// 归档包的内容标识
///
/// 以清单的哈希作为整个归档包的内容标识：任一章节内容变化都会改变清单，
/// 因此无需解压或逐个比对文件即可判断归档包是否发生变化
String manifestHashOf(ChapterArchiveManifest manifest) {
  return sha256.convert(manifest.toBytes()).toString();
}

/// 待打包的章节
class ChapterArchiveSource {
  /// 章节 UUID
  final String uuid;

  /// 章节正文的本地绝对路径
  final String localPath;

  /// 章节正文的内容哈希（sha256 十六进制字符串）
  final String hash;

  /// 章节正文的字节数
  final int size;

  const ChapterArchiveSource({
    required this.uuid,
    required this.localPath,
    required this.hash,
    required this.size,
  });
}

/// 由待打包章节生成归档清单
///
/// 按 UUID 升序排列，使清单内容只取决于章节集合本身
ChapterArchiveManifest buildManifest(List<ChapterArchiveSource> sources) {
  final sorted = List<ChapterArchiveSource>.from(sources)
    ..sort((a, b) => a.uuid.compareTo(b.uuid));

  return ChapterArchiveManifest(
    entries: [
      for (final source in sorted)
        ChapterManifestEntry(
          uuid: source.uuid,
          hash: source.hash,
          size: source.size,
        ),
    ],
  );
}

/// 将章节打包为归档文件
///
/// 归档内含清单文件与各章节正文，正文以章节 UUID 命名，
/// 与本地文件名解耦，使本地重命名章节不会影响归档内容。
/// 各条目逐个写入目标文件，避免整包在内存中拼装
///
/// 清单里的哈希与体积按打包时磁盘上的真实内容重算后返回，
/// 不再沿用调用方传入的清单：索引中的哈希可能来自上一次扫描，
/// 若章节在扫描后又被保存过，沿用旧哈希会打出正文与清单不一致的包，
/// 下载侧逐章校验将永久失败。返回值即包内实际生效的清单
Future<ChapterArchiveManifest> packArchiveToFile(
  File target,
  ChapterArchiveManifest manifest,
  List<ChapterArchiveSource> sources,
) async {
  final sourceByUuid = {for (final source in sources) source.uuid: source};
  final encoder = ZipFileEncoder();
  final packedEntries = <ChapterManifestEntry>[];

  encoder.create(target.path);
  try {
    for (final entry in manifest.entries) {
      final source = sourceByUuid[entry.uuid];
      if (source == null) continue;

      final chapterFile = File(source.localPath);
      if (!await chapterFile.exists()) continue;

      // 章节正文只从磁盘读取一次：写入包内的字节与清单登记的哈希同源，
      // 从根本上保证包内清单与正文一致（单章正文很小，逐个装载可接受）
      final bytes = await chapterFile.readAsBytes();
      encoder.addArchiveFile(
        ArchiveFile(entry.entryName, bytes.length, bytes),
      );
      packedEntries.add(
        ChapterManifestEntry(
          uuid: entry.uuid,
          hash: sha256.convert(bytes).toString(),
          size: bytes.length,
        ),
      );
    }

    // 清单最后写入：此时各章节的真实哈希已经确定；
    // 下载侧按条目名查找清单，与清单在包内的位置无关
    final resolved = ChapterArchiveManifest(
      version: manifest.version,
      entries: packedEntries,
    );
    final manifestBytes = resolved.toBytes();
    encoder.addArchiveFile(
      ArchiveFile(kArchiveManifestFileName, manifestBytes.length, manifestBytes),
    );
    return resolved;
  } finally {
    encoder.closeSync();
  }
}

/// 归档包的解包结果
class ChapterArchiveContent {
  /// 归档清单
  final ChapterArchiveManifest manifest;

  /// 章节 UUID → 章节正文
  final Map<String, Uint8List> chapters;

  const ChapterArchiveContent({required this.manifest, required this.chapters});
}

/// 解包归档文件
///
/// 以文件流方式读取归档，避免整包字节与解包结果同时驻留内存
ChapterArchiveContent unpackArchiveFile(File file) {
  final input = InputFileStream(file.path);
  try {
    return _contentFromArchive(
      ZipDecoder().decodeStream(input, throwOnError: true),
    );
  } finally {
    input.close();
  }
}

/// 从已解析的归档中提取清单与章节正文
ChapterArchiveContent _contentFromArchive(Archive archive) {
  // 读取清单
  final manifestFile = archive.findFile(kArchiveManifestFileName);
  if (manifestFile == null) {
    throw StateError('归档包缺少清单文件');
  }
  final manifest = ChapterArchiveManifest.fromBytes(
    manifestFile.content as List<int>,
  );

  // 读取各章节正文
  final chapters = <String, Uint8List>{};
  for (final entry in manifest.entries) {
    final file = archive.findFile(entry.entryName);
    if (file == null) continue;
    chapters[entry.uuid] = Uint8List.fromList(file.content as List<int>);
  }

  return ChapterArchiveContent(manifest: manifest, chapters: chapters);
}

/// 校验解包结果是否与清单一致
///
/// 逐章核对内容哈希，任一章节缺失即视为归档不完整。
/// [repairStaleManifest] 为真时，哈希不一致但字节长度与清单一致的条目
/// 按「清单过期」处理：旧版本打出的归档包可能沿用扫描时的旧哈希，
/// 正文本身是完好的，此时用真实内容修正清单后继续，避免这类包让同步
/// 永久停在失败状态。长度也不一致的条目仍按损坏抛错，不会被当成清单过期。
/// 返回校验（必要时已修正）后的内容，供写入与基线记录使用
ChapterArchiveContent verifyArchiveContent(
  ChapterArchiveContent content, {
  bool repairStaleManifest = false,
}) {
  var repaired = false;
  final entries = <ChapterManifestEntry>[];

  for (final entry in content.manifest.entries) {
    final bytes = content.chapters[entry.uuid];
    if (bytes == null) {
      throw StateError('归档包缺少章节内容: ${entry.uuid}');
    }
    final actual = sha256.convert(bytes).toString();
    if (actual == entry.hash) {
      entries.add(entry);
      continue;
    }
    if (!repairStaleManifest) {
      throw StateError('章节内容校验失败: ${entry.uuid}');
    }
    // 只有长度与清单一致、仅仅是哈希对不上，才可能是清单记录了扫描时的旧哈希；
    // 长度都不一致说明正文被截断或替换，属于真实损坏，必须按失败处理，
    // 否则损坏的正文会被当作最新版本写回本地并推回远端
    if (bytes.length != entry.size) {
      throw StateError(
        '章节内容长度与清单不一致: ${entry.uuid} '
        '(清单 ${entry.size} 字节，实际 ${bytes.length} 字节)',
      );
    }
    repaired = true;
    entries.add(
      ChapterManifestEntry(
        uuid: entry.uuid,
        hash: actual,
        size: bytes.length,
      ),
    );
  }

  if (!repaired) return content;
  return ChapterArchiveContent(
    manifest: ChapterArchiveManifest(
      version: content.manifest.version,
      entries: entries,
    ),
    chapters: content.chapters,
  );
}
