import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:yunmeng/core/data/app_database.dart';
import 'package:yunmeng/core/services/app_paths.dart';

/// 应用数据库服务（SQLite / drift）
///
/// 全应用只在这一处打开数据库，避免多处各自初始化时重复打开同一个库。
class DatabaseService {
  // ================= 单例模式 =================

  static final DatabaseService instance = DatabaseService._internal();
  DatabaseService._internal();

  /// 打开中的任务，避免并发调用重复建连接
  Future<AppDatabase>? _opening;

  AppDatabase? _drift;

  /// 当前已打开的数据库（未打开时为 null）
  AppDatabase? get drift => _drift;

  /// 数据库是否已打开
  bool get isDriftOpen => _drift != null;

  /// 数据库文件路径
  String get driftFilePath {
    final separator = Platform.pathSeparator;
    return '${AppPaths.instance.databaseDirectory}$separator$appDatabaseFileName';
  }

  /// 打开数据库并确保建表完成
  ///
  /// 已打开时直接复用。首次调用会触发 onCreate 建出全部表。
  Future<AppDatabase> openDrift() {
    final existing = _drift;
    if (existing != null) return Future.value(existing);
    return _opening ??= _openFresh();
  }

  Future<AppDatabase> _openFresh() async {
    try {
      if (!AppPaths.instance.isInitialized) {
        await AppPaths.instance.initialize();
      }

      final db = AppDatabase(openAppDatabaseConnection(filePath: driftFilePath));
      // 触发懒加载连接，确保表结构与 PRAGMA 在本次调用内完成
      await db.customSelect('SELECT 1').get();
      _drift = db;
      return db;
    } finally {
      _opening = null;
    }
  }

  /// 关闭数据库
  Future<void> closeDrift() async {
    final db = _drift;
    _drift = null;
    _opening = null;
    if (db == null) return;
    try {
      await db.close();
    } catch (e) {
      debugPrint('关闭数据库失败: $e');
    }
  }
}
