import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:yunmeng/core/models/graph/graph_document.dart';
import 'package:yunmeng/core/services/app_paths.dart';
import 'package:uuid/uuid.dart';

/// 白板存储服务
///
/// 一份白板一个文件，按书籍存放在 `works/<书名>/graphs/` 下，
/// 与章节、设定并列，随书籍目录一起参与云同步与回收站迁移。
/// 文件后缀为 `.qwgraph`，内容是本项目的白板 JSON。
class GraphService {
  GraphService._();

  /// 全局单例
  static final GraphService instance = GraphService._();

  /// 图谱子目录名
  static const String dirName = 'graphs';

  /// 图谱文件后缀
  static const String fileSuffix = '.qwgraph';

  /// 单份图谱建议的节点数量上限
  ///
  /// 超过该数量时界面会提示性能风险，但不阻止继续编辑
  static const int softNodeLimit = 500;

  final Uuid _uuid = const Uuid();

  /// 取得指定书籍的图谱目录，不存在时自动创建
  Future<String> graphDirOf(String bookTitle) async {
    final booksPath = await AppPaths.instance.getBooksPath();
    final dir = Directory(
      '$booksPath${Platform.pathSeparator}$bookTitle'
      '${Platform.pathSeparator}$dirName',
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir.path;
  }

  /// 列出指定书籍的全部图谱，按最近修改时间倒序
  ///
  /// 单个文件损坏时跳过该文件，不影响其余图谱的展示
  Future<List<GraphDocument>> list(String bookTitle) async {
    final result = <GraphDocument>[];
    try {
      final dirPath = await graphDirOf(bookTitle);
      final dir = Directory(dirPath);
      await for (final entity in dir.list()) {
        if (entity is! File || !entity.path.endsWith(fileSuffix)) continue;
        try {
          final content = await entity.readAsString();
          final doc = GraphDocument.decode(content);
          if (doc.id.isEmpty) continue;
          result.add(doc);
        } catch (e) {
          debugPrint('关系图文件解析失败: ${entity.path} -> $e');
        }
      }
    } catch (e) {
      debugPrint('读取关系图列表失败: $e');
    }
    result.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return result;
  }

  /// 读取单份图谱，文件不存在或损坏时返回 null
  Future<GraphDocument?> load(String bookTitle, String id) async {
    try {
      final file = File(await _filePathOf(bookTitle, id));
      if (!await file.exists()) return null;
      return GraphDocument.decode(await file.readAsString());
    } catch (e) {
      debugPrint('读取关系图失败: $e');
      return null;
    }
  }

  /// 保存单份图谱
  ///
  /// 先写入临时文件再重命名，避免写入中断产生半截文件
  Future<bool> save(String bookTitle, GraphDocument doc) async {
    try {
      doc.updatedAt = DateTime.now();
      final path = await _filePathOf(bookTitle, doc.id);
      final temp = File('$path.tmp');
      await temp.writeAsString(doc.encode(), flush: true);
      await temp.rename(path);
      return true;
    } catch (e) {
      debugPrint('保存关系图失败: $e');
      return false;
    }
  }

  /// 删除单份图谱（含残留的临时文件）
  Future<bool> delete(String bookTitle, String id) async {
    try {
      final path = await _filePathOf(bookTitle, id);
      final file = File(path);
      if (await file.exists()) await file.delete();
      final temp = File('$path.tmp');
      if (await temp.exists()) await temp.delete();
      return true;
    } catch (e) {
      debugPrint('删除关系图失败: $e');
      return false;
    }
  }

  /// 新建一份空白画布
  GraphDocument create({String title = ''}) {
    final now = DateTime.now();
    final doc = GraphDocument(
      id: _uuid.v4(),
      kind: GraphKind.whiteboard,
      title: title.isEmpty ? '白板 ${_shortStamp(now)}' : title,
      createdAt: now,
      updatedAt: now,
    );
    return doc;
  }

  /// 生成一份新的节点标识
  String newNodeId() => _uuid.v4();

  /// 生成一份新的连线标识
  String newEdgeId() => _uuid.v4();

  Future<String> _filePathOf(String bookTitle, String id) async {
    final dirPath = await graphDirOf(bookTitle);
    return '$dirPath${Platform.pathSeparator}$id$fileSuffix';
  }

  /// 生成形如 20261201-0930 的短时间戳，用于默认标题
  String _shortStamp(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}${two(time.month)}${two(time.day)}'
        '-${two(time.hour)}${two(time.minute)}';
  }
}
