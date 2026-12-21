import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:yunmeng/core/models/outline_keyword.dart';
import 'package:yunmeng/core/models/outline_link.dart';
import 'package:yunmeng/core/models/outline_note.dart';
import 'package:yunmeng/core/services/cloud_sync/cloud_sync_service.dart';
import 'package:yunmeng/core/services/workspace/book_folder_service.dart';

/// 设定项大纲伴生数据集合
///
/// 关键词、关联与备注统一保存在同一个 `.json` 中，
/// 各字段按「层级索引路径」或标识与大纲节点对应。
/// 折叠状态属于本地界面状态，单独保存在 `.fold.json`，不在此列。
class OutlineCompanionData {
  /// 节点路径 → 关键词数据
  Map<String, OutlineKeywordFileNode> keywords;

  /// 关联标识 → 关联目标
  Map<String, OutlineLinkTarget> links;

  /// 节点路径 → 关联文本范围
  Map<String, List<OutlineLinkRange>> linkNodes;

  /// 节点路径 → 备注与图片数据
  Map<String, OutlineNoteData> notes;

  /// 读取时文件存在却无法解析（云同步半写、文件损坏或读取异常）
  ///
  /// 此时各字段均为空，仅用于让调用方区分「确实没有数据」与「数据读不出来」，
  /// 避免在迁移等会删除原文件的流程中把读不出内容的文件当成空文件处理。
  /// 不参与序列化。
  bool unreadable = false;

  OutlineCompanionData({
    Map<String, OutlineKeywordFileNode>? keywords,
    Map<String, OutlineLinkTarget>? links,
    Map<String, List<OutlineLinkRange>>? linkNodes,
    Map<String, OutlineNoteData>? notes,
  })  : keywords = keywords ?? {},
        links = links ?? {},
        linkNodes = linkNodes ?? {},
        notes = notes ?? {};

  /// 是否没有任何有效内容
  bool get isEmpty =>
      keywords.values.every((node) => node.keywords.isEmpty) &&
      links.isEmpty &&
      linkNodes.values.every((ranges) => ranges.isEmpty) &&
      notes.values.every((note) => note.isEmpty);

  /// 全部合并 [other]（以 [other] 的条目覆盖同键数据）
  void mergeFrom(OutlineCompanionData other) {
    keywords.addAll(other.keywords);
    links.addAll(other.links);
    linkNodes.addAll(other.linkNodes);
    notes.addAll(other.notes);
  }
}

/// 大纲伴生文件的写入结果
///
/// 只有保存路径需要向用户提示失败时才需要区分：内容没变化不必提示，
/// 写入失败则必须提示，否则用户会以为关键词/关联/备注已经存进磁盘
enum CompanionWriteResult {
  /// 路径无效或内容未变化，没有产生写入
  unchanged,

  /// 已成功写入磁盘
  saved,

  /// 写入失败，磁盘上仍是上一次的内容
  failed,
}

/// 大纲伴生文件读写
///
/// 所有读写操作在同一任务链中串行执行，避免关键词、关联、备注的保存
/// 并发读写同一文件而互相覆盖。
class OutlineCompanionStore {
  OutlineCompanionStore._();

  /// 全局单例
  static final OutlineCompanionStore instance = OutlineCompanionStore._();

  /// 读写任务链
  Future<void> _taskChain = Future.value();

  static final RegExp _legacyPathPattern = RegExp(r'^\d+(\.\d+)*$');

  /// 判断是否为老文件的层级路径键
  static bool isLegacyNodePath(String key) => _legacyPathPattern.hasMatch(key);

  /// 稳定输出键顺序：老路径按数值排序，新 ID 保持调用方的树遍历顺序
  static List<String> orderedNodeKeys(Iterable<String> keys) {
    final list = keys.toList();
    if (list.isNotEmpty && list.every(isLegacyNodePath)) {
      list.sort(_compareNodePaths);
    }
    return list;
  }

  // ================= 对外接口 =================

  /// 把设定项的伴生文件复制到指定目录
  ///
  /// 复制合并 `.json` 以及其中记录的图片，图片写入目标目录的 image 文件夹。
  /// [targetBaseName] 为目标文件名（不含扩展名），便于调用方让伴生文件与
  /// 导出的设定文件、备份文件保持同名；[includeImages] 为 false 时只复制
  /// 合并 `.json`，用于不需要图片副本的场景。返回是否复制了合并伴生文件。
  static Future<bool> copyTo({
    required String? sourceSettingItemFilePath,
    required String targetDir,
    required String targetBaseName,
    bool includeImages = true,
  }) async {
    if (sourceSettingItemFilePath == null || sourceSettingItemFilePath.isEmpty) return false;

    final String? sourceMetaPath = BookFolderService.outlineMetaFilePath(sourceSettingItemFilePath);
    if (sourceMetaPath == null) return false;

    try {
      final File sourceFile = File(sourceMetaPath);
      if (!await sourceFile.exists()) return false;

      final String content = await sourceFile.readAsString();
      final Directory targetDirectory = Directory(targetDir);
      if (!await targetDirectory.exists()) {
        await targetDirectory.create(recursive: true);
      }

      final String targetMetaName =
          _resolveUniqueCompanionMetaName(targetDirectory, targetBaseName);
      final String targetMetaPath = '$targetDir${Platform.pathSeparator}$targetMetaName';
      await File(targetMetaPath).writeAsString(content);

      if (includeImages) {
        await _copyCompanionImages(
          metaContent: content,
          sourceSettingItemFilePath: sourceSettingItemFilePath,
          targetDir: targetDir,
        );
      }
      return true;
    } catch (e) {
      debugPrint('复制大纲伴生文件失败: $e');
      return false;
    }
  }

  /// 在目标目录内生成不冲突的伴生文件名
  ///
  /// [targetBaseName] 由调用方按正文文件名给出，同一目录内重复导出、
  /// 或不同分组清洗后撞名时可能重复，这里追加「 (2)」「 (3)」避免覆盖已有附件。
  static String _resolveUniqueCompanionMetaName(
    Directory targetDirectory,
    String targetBaseName,
  ) {
    final String suffix = BookFolderService.outlineMetaFileSuffix;
    final String base = targetBaseName.isEmpty ? '未命名设定' : targetBaseName;
    String candidate = '$base$suffix';
    int index = 2;
    while (File('${targetDirectory.path}${Platform.pathSeparator}$candidate').existsSync()) {
      candidate = '$base ($index)$suffix';
      index++;
    }
    return candidate;
  }

  /// 复制伴生文件中记录的图片到目标目录的 image 文件夹
  ///
  /// 图片文件名由伴生文件中的 `image` 字段给出，仅复制实际存在的文件。
  static Future<void> _copyCompanionImages({
    required String metaContent,
    required String sourceSettingItemFilePath,
    required String targetDir,
  }) async {
    final Set<String> imageFileNames = {};
    try {
      _collectImageFileNames(jsonDecode(metaContent), imageFileNames);
    } catch (e) {
      debugPrint('解析大纲伴生文件失败: $e');
      return;
    }
    if (imageFileNames.isEmpty) return;

    final String? sourceImageDir = BookFolderService.settingImageDirectory(sourceSettingItemFilePath);
    if (sourceImageDir == null) return;

    final String targetImageDir =
        '$targetDir${Platform.pathSeparator}${BookFolderService.settingImageDirName}';
    for (final String fileName in imageFileNames) {
      // 只取文件名，避免异常字段导致路径跳出目标目录
      final String safeName = fileName.split(RegExp(r'[\\/]')).last;
      if (safeName.isEmpty) continue;

      final File source = File('$sourceImageDir${Platform.pathSeparator}$safeName');
      if (!await source.exists()) continue;

      final Directory targetImageDirectory = Directory(targetImageDir);
      if (!await targetImageDirectory.exists()) {
        await targetImageDirectory.create(recursive: true);
      }
      await source.copy('$targetImageDir${Platform.pathSeparator}$safeName');
    }
  }

  /// 递归收集伴生 JSON 中记录的全部图片文件名
  ///
  /// 图片可能出现在备注数据与关键词节点快照中，因此遍历整个结构。
  static void _collectImageFileNames(dynamic node, Set<String> result) {
    if (node is Map) {
      final dynamic image = node['image'];
      if (image is String && image.isNotEmpty) result.add(image);
      for (final value in node.values) {
        _collectImageFileNames(value, result);
      }
    } else if (node is List) {
      for (final value in node) {
        _collectImageFileNames(value, result);
      }
    }
  }

  /// 读取设定项的伴生数据
  Future<OutlineCompanionData> read(String? settingItemFilePath) {
    return _enqueue(() => _loadData(settingItemFilePath));
  }

  /// 读取关键词
  Future<Map<String, OutlineKeywordFileNode>> readKeywords(String? settingItemFilePath) async {
    return (await read(settingItemFilePath)).keywords;
  }

  /// 读取关联目标与关联文本范围
  Future<OutlineLinkFile> readLinks(String? settingItemFilePath) async {
    final OutlineCompanionData data = await read(settingItemFilePath);
    return OutlineLinkFile(links: data.links, nodes: data.linkNodes);
  }

  /// 读取备注与图片
  Future<Map<String, OutlineNoteData>> readNotes(String? settingItemFilePath) async {
    return (await read(settingItemFilePath)).notes;
  }

  /// 更新伴生数据
  ///
  /// [mutate] 在读取到的最新数据上执行修改，返回值表示文件内容发生变化且已写入磁盘。
  Future<bool> update(
    String? settingItemFilePath,
    void Function(OutlineCompanionData data) mutate,
  ) async {
    final CompanionWriteResult result = await updateWithResult(
      settingItemFilePath,
      mutate,
    );
    return result == CompanionWriteResult.saved;
  }

  /// 与 [update] 相同，但把「无需写入」与「写入失败」区分开
  ///
  /// [update] 的返回值只能表示「有没有变化」，写盘失败和内容未变化都映射成 false，
  /// 调用方若据此认为「已保存」，内容其实只留在内存里。
  /// 需要给用户失败提示的保存路径应当走这个入口
  Future<CompanionWriteResult> updateWithResult(
    String? settingItemFilePath,
    void Function(OutlineCompanionData data) mutate,
  ) {
    final String? metaPath = BookFolderService.outlineMetaFilePath(settingItemFilePath);
    if (metaPath == null) return Future.value(CompanionWriteResult.unchanged);

    return _enqueue(() async {
      try {
        final OutlineCompanionData data = await _loadData(settingItemFilePath);
        final String before = encode(data);
        mutate(data);
        final String after = encode(data);
        if (before == after) return CompanionWriteResult.unchanged;

        await _writeOrDelete(metaPath, data);
        CloudSyncService.instance.notifyLocalChange();
        return CompanionWriteResult.saved;
      } catch (e) {
        debugPrint('保存大纲伴生文件失败: $e');
        return CompanionWriteResult.failed;
      }
    });
  }

  /// 保存关键词数据（区分写入结果）
  Future<CompanionWriteResult> updateKeywordsWithResult(
    String? settingItemFilePath,
    Map<String, OutlineKeywordFileNode> nodes,
  ) {
    return updateWithResult(settingItemFilePath, (data) {
      data.keywords = Map<String, OutlineKeywordFileNode>.of(nodes);
    });
  }

  /// 保存关联目标与关联文本范围（区分写入结果）
  Future<CompanionWriteResult> updateLinksWithResult({
    required String? settingItemFilePath,
    required Map<String, OutlineLinkTarget> links,
    required Map<String, List<OutlineLinkRange>> nodes,
  }) {
    return updateWithResult(settingItemFilePath, (data) {
      data.links = Map<String, OutlineLinkTarget>.of(links);
      data.linkNodes = {
        for (final entry in nodes.entries) entry.key: List<OutlineLinkRange>.of(entry.value),
      };
    });
  }

  /// 保存备注与图片数据（区分写入结果）
  Future<CompanionWriteResult> updateNotesWithResult(
    String? settingItemFilePath,
    Map<String, OutlineNoteData> nodes,
  ) {
    return updateWithResult(settingItemFilePath, (data) {
      data.notes = Map<String, OutlineNoteData>.of(nodes);
    });
  }

  /// 用指定内容覆盖伴生文件
  ///
  /// 用于历史版本恢复；内容为空（空字符串或空对象）时删除伴生文件。
  /// 写入与其它读写在任务链中串行执行，避免与自动保存互相覆盖。
  Future<void> replaceContent(String? settingItemFilePath, String content) {
    final String? metaPath = BookFolderService.outlineMetaFilePath(settingItemFilePath);
    if (metaPath == null) return Future.value();

    return _enqueue(() async {
      try {
        final File file = File(metaPath);
        final String compact = content.replaceAll(RegExp(r'\s'), '');

        if (compact.isEmpty || compact == '{}') {
          if (await file.exists()) await file.delete();
        } else {
          final Directory parentDir = file.parent;
          if (!await parentDir.exists()) {
            await parentDir.create(recursive: true);
          }
          if (!await file.exists() || await file.readAsString() != content) {
            await _writeAtomically(file, content);
          }
        }
        CloudSyncService.instance.notifyLocalChange();
      } catch (e) {
        debugPrint('恢复大纲伴生文件失败: $e');
      }
    });
  }

  /// 随设定项文件重命名或移动迁移伴生文件
  ///
  /// 旧路径的数据会合并到新路径：同键条目以旧路径（当前设定项）的数据为准，
  /// 新路径独有的条目保留；迁移完成后删除旧位置的伴生文件。
  Future<void> move(String? oldFilePath, String? newFilePath) {
    if (oldFilePath == null ||
        newFilePath == null ||
        oldFilePath.isEmpty ||
        newFilePath.isEmpty ||
        oldFilePath == newFilePath) {
      return Future.value();
    }

    final String? oldMetaPath = BookFolderService.outlineMetaFilePath(oldFilePath);
    final String? newMetaPath = BookFolderService.outlineMetaFilePath(newFilePath);
    // 两个不同的设定项路径可能推导出同一个伴生文件（如路径规范化后相同），
    // 此时先写后删会把刚写好的数据删掉，直接跳过迁移。
    if (oldMetaPath == null ||
        newMetaPath == null ||
        oldMetaPath == newMetaPath) {
      return Future.value();
    }

    return _enqueue(() async {
      try {
        final OutlineCompanionData source = await _loadData(oldFilePath);
        final File oldFile = File(oldMetaPath);
        final bool hasOldFile = await oldFile.exists();
        if (source.isEmpty && !hasOldFile) return;

        final OutlineCompanionData target = await _loadData(newFilePath);
        target.mergeFrom(source);
        await _writeOrDelete(newMetaPath, target);

        // 旧文件存在但解析不出内容时（云同步半写、文件损坏），source 会被
        // 降级为空数据，合并到新位置的内容里不含旧数据；此时若仍删除旧文件，
        // 用户的关键词、关联与备注就只剩 .corrupt 副本可找回，故保留原文件。
        if (await oldFile.exists() && !source.unreadable) {
          await oldFile.delete();
        }
        CloudSyncService.instance.notifyLocalChange();
      } catch (e) {
        debugPrint('迁移大纲伴生文件失败: $e');
      }
    });
  }

  // ================= 任务链 =================

  /// 把操作追加到任务链，保证同一时刻只有一个读写在执行
  Future<T> _enqueue<T>(Future<T> Function() action) {
    final Completer<T> completer = Completer<T>();
    _taskChain = _taskChain.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, stackTrace) {
        debugPrint('大纲伴生文件操作失败: $e');
        completer.completeError(e, stackTrace);
      }
    });
    return completer.future;
  }

  // ================= 读取 =================

  /// 读取伴生数据，文件不存在时返回空数据
  Future<OutlineCompanionData> _loadData(String? settingItemFilePath) async {
    final String? metaPath = BookFolderService.outlineMetaFilePath(settingItemFilePath);
    if (metaPath == null) return OutlineCompanionData();

    try {
      final File metaFile = File(metaPath);
      if (!await metaFile.exists()) return OutlineCompanionData();
      // 需 await，否则解析异常会绕过本 catch 直接抛给上层
      return await _readMetaFile(metaFile);
    } catch (e) {
      debugPrint('读取大纲伴生文件失败: $e');
      return OutlineCompanionData()..unreadable = true;
    }
  }

  /// 解析合并伴生文件
  Future<OutlineCompanionData> _readMetaFile(File file) async {
    final Map<String, dynamic>? json = await _readJsonMap(file);
    // 调用前已确认文件存在，此处取不到 JSON 对象说明内容损坏（副本已在
    // _readJsonMap 中留档），标记为读取失败供迁移等流程判断。
    if (json == null) return OutlineCompanionData()..unreadable = true;

    final Map<String, dynamic>? links = _asMap(json['links']);
    return OutlineCompanionData(
      keywords: _parseKeywords(json['keywords']),
      links: _parseLinkTargets(links?['links']),
      linkNodes: _parseLinkNodes(links?['nodes']),
      notes: _parseNotes(json['notes']),
    );
  }

  // ================= 写入 =================

  /// 写入或删除合并伴生文件
  Future<void> _writeOrDelete(String metaPath, OutlineCompanionData data) async {
    final File file = File(metaPath);

    // 没有任何内容时不保留空文件
    if (data.isEmpty) {
      if (await file.exists()) await file.delete();
      return;
    }

    final String content = const JsonEncoder.withIndent('  ').convert(_toJson(data));
    if (await file.exists() && await file.readAsString() == content) return;

    await _writeAtomically(file, content);
  }

  /// 先写临时文件再重命名，避免写入中断留下被截断的伴生文件
  Future<void> _writeAtomically(File file, String content) async {
    final Directory parentDir = file.parent;
    if (!await parentDir.exists()) {
      await parentDir.create(recursive: true);
    }
    final File tempFile = File('${file.path}.tmp');
    await tempFile.writeAsString(content, flush: true);
    await tempFile.rename(file.path);
  }

  /// 把伴生数据编码为稳定顺序的 JSON 字符串
  ///
  /// 没有任何内容时返回空字符串；备份等需要读取内存伴生数据的场景可直接复用。
  static String encode(OutlineCompanionData data) =>
      data.isEmpty ? '' : jsonEncode(_toJson(data));

  /// 转换为便于阅读和比对的 JSON 结构
  static Map<String, dynamic> _toJson(OutlineCompanionData data) {
    final Map<String, dynamic> json = {'version': 2};

    final List<String> keywordPaths = orderedNodeKeys(
      data.keywords.keys.where((key) => data.keywords[key]!.keywords.isNotEmpty),
    );
    if (keywordPaths.isNotEmpty) {
      json['keywords'] = {
        for (final path in keywordPaths) path: data.keywords[path]!.toJson(),
      };
    }

    final List<String> linkIds = data.links.keys.toList()..sort();
    final List<String> linkPaths = orderedNodeKeys(
      data.linkNodes.keys.where((key) => data.linkNodes[key]!.isNotEmpty),
    );
    if (linkIds.isNotEmpty || linkPaths.isNotEmpty) {
      json['links'] = {
        if (linkIds.isNotEmpty)
          'links': {
            for (final id in linkIds) id: data.links[id]!.toJson(),
          },
        if (linkPaths.isNotEmpty)
          'nodes': {
            for (final path in linkPaths)
              path: [for (final range in data.linkNodes[path]!) range.toJson()],
          },
      };
    }

    final List<String> notePaths = orderedNodeKeys(
      data.notes.keys.where((key) => !data.notes[key]!.isEmpty),
    );
    if (notePaths.isNotEmpty) {
      json['notes'] = {
        for (final path in notePaths) path: data.notes[path]!.toJson(),
      };
    }

    return json;
  }

  // ================= 解析工具 =================

  /// 解析关键词映射
  Map<String, OutlineKeywordFileNode> _parseKeywords(dynamic raw) {
    final Map<String, OutlineKeywordFileNode> result = {};
    final Map<String, dynamic>? map = _asMap(raw);
    if (map == null) return result;
    for (final entry in map.entries) {
      final Map<String, dynamic>? value = _asMap(entry.value);
      if (entry.key.isEmpty || value == null) continue;
      result[entry.key] = OutlineKeywordFileNode.fromJson(value);
    }
    return result;
  }

  /// 解析关联目标映射
  Map<String, OutlineLinkTarget> _parseLinkTargets(dynamic raw) {
    final Map<String, OutlineLinkTarget> result = {};
    final Map<String, dynamic>? map = _asMap(raw);
    if (map == null) return result;
    for (final entry in map.entries) {
      final Map<String, dynamic>? value = _asMap(entry.value);
      if (entry.key.isEmpty || value == null) continue;
      result[entry.key] = OutlineLinkTarget.fromJson(value).copyWith(id: entry.key);
    }
    return result;
  }

  /// 解析节点路径到关联文本范围的映射
  Map<String, List<OutlineLinkRange>> _parseLinkNodes(dynamic raw) {
    final Map<String, List<OutlineLinkRange>> result = {};
    final Map<String, dynamic>? map = _asMap(raw);
    if (map == null) return result;
    for (final entry in map.entries) {
      final dynamic rawRanges = entry.value;
      if (entry.key.isEmpty || rawRanges is! List) continue;

      final List<OutlineLinkRange> ranges = [];
      for (final range in rawRanges) {
        final Map<String, dynamic>? value = _asMap(range);
        if (value == null) continue;
        ranges.add(OutlineLinkRange.fromJson(value));
      }
      if (ranges.isNotEmpty) result[entry.key] = ranges;
    }
    return result;
  }

  /// 解析节点路径到备注与图片的映射
  Map<String, OutlineNoteData> _parseNotes(dynamic raw) {
    final Map<String, OutlineNoteData> result = {};
    final Map<String, dynamic>? map = _asMap(raw);
    if (map == null) return result;
    for (final entry in map.entries) {
      final Map<String, dynamic>? value = _asMap(entry.value);
      if (entry.key.isEmpty || value == null) continue;
      final OutlineNoteData note = OutlineNoteData.fromJson(value);
      if (note.isEmpty) continue;
      result[entry.key] = note;
    }
    return result;
  }

  /// 读取 JSON 对象，文件不存在或格式非法时返回 null
  Future<Map<String, dynamic>?> _readJsonMap(File file) async {
    try {
      if (!await file.exists()) return null;
      final dynamic decoded = jsonDecode(await file.readAsString());
      final Map<String, dynamic>? map = _asMap(decoded);
      // 内容不是 JSON 对象同样视为损坏，先留副本再降级
      if (map == null) await _backupCorruptedFile(file);
      return map;
    } catch (e) {
      debugPrint('解析大纲伴生文件失败: ${file.path}，$e');
      await _backupCorruptedFile(file);
      return null;
    }
  }

  /// 把损坏的伴生文件另存为副本
  ///
  /// 解析失败后内存会降级为空数据，下一次写入将整体覆盖原文件，
  /// 因此先把损坏内容留档，避免用户的关键词、关联与备注不可恢复。
  Future<void> _backupCorruptedFile(File file) async {
    try {
      final String path = file.path;
      if (path.toLowerCase().endsWith('.corrupt')) return;
      String target = '$path.corrupt';
      if (await File(target).exists()) {
        target = '$path.${DateTime.now().millisecondsSinceEpoch}.corrupt';
      }
      await file.copy(target);
      debugPrint('损坏大纲伴生文件已备份: $target');
    } catch (e) {
      debugPrint('备份损坏大纲伴生文件失败: ${file.path}，$e');
    }
  }

  /// 转换为字符串键的 Map，非 Map 类型返回 null
  Map<String, dynamic>? _asMap(dynamic value) {
    return value is Map ? Map<String, dynamic>.from(value) : null;
  }

  /// 比较两个节点层级路径的先后顺序
  ///
  /// 路径形如 `0.2.1`，按每级索引数值比较，保证同级顺序与大纲树一致。
  static int _compareNodePaths(String a, String b) {
    final List<int> segmentsA = a.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final List<int> segmentsB = b.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final int length = segmentsA.length < segmentsB.length ? segmentsA.length : segmentsB.length;
    for (int i = 0; i < length; i++) {
      final int diff = segmentsA[i] - segmentsB[i];
      if (diff != 0) return diff;
    }
    return segmentsA.length - segmentsB.length;
  }
}
