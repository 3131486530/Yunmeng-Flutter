import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart' as sq;

part 'app_database.g.dart';

/// 数据库文件名。
const String appDatabaseFileName = 'yunmeng_db.sqlite';

/// 改名前的数据库文件名，首次启动时迁到新文件名。
const String appDatabaseLegacyFileName = 'quick_write_db.sqlite';

/// 当前表结构版本。整库重建策略下，每次改动表结构都需要把它 +1。
const int appDatabaseSchemaVersion = 2;

/// 升级前备份的存放目录名（与数据库文件同级）。
const String appDatabaseBackupDirName = 'db_backups';

/// 最多保留的备份份数，超出后淘汰最旧的一份。
const int appDatabaseMaxBackups = 3;

// ================= 表结构 =================
//
// 本文件用 drift（SQLite）承载全部业务表。字段顺序、字段名与
// lib/core/models 下的业务模型保持一致，便于模型与数据行逐字段映射。
//
// 约定：所有时间列统一存「毫秒时间戳」（integer），排序、比较都按整数处理，
// 与 Dart 侧 DateTime 的换算集中在映射层完成。

/// 书籍表，对应 BookModel
@DataClassName('BookEntity')
@TableIndex(name: 'books_group_id', columns: {#groupId})
class Books extends Table {
  @override
  String get tableName => 'books';

  IntColumn get id => integer().autoIncrement()();

  /// 书籍唯一 ID（跨设备同步、重装恢复都用它，不依赖自增主键）
  TextColumn get uuid => text()();

  /// 书名
  TextColumn get title => text().withDefault(const Constant(''))();

  /// 封面文件名，空表示无封面
  TextColumn get coverFileName => text().withDefault(const Constant(''))();

  /// 简介/大纲
  TextColumn get synopsis => text().withDefault(const Constant(''))();

  /// 总字数
  IntColumn get wordCount => integer().withDefault(const Constant(0))();

  /// 最新章节名
  TextColumn get latestChapter =>
      text().withDefault(const Constant('暂无章节'))();

  /// 上次编辑时间（毫秒）
  IntColumn get updatedAt => integer()();

  /// 创建时间（毫秒）
  IntColumn get createdAt => integer()();

  /// 排序索引
  IntColumn get orderIndex => integer().withDefault(const Constant(0))();

  /// 上次调整排序的时间（毫秒），可为空
  IntColumn get orderUpdatedAt => integer().nullable()();

  /// 所属分组 UUID，空表示未分组
  TextColumn get groupId => text().withDefault(const Constant(''))();

  @override
  List<Set<Column>> get uniqueKeys => [
        {uuid},
      ];
}

/// 章节表，对应 ChapterModel
@DataClassName('ChapterEntity')
@TableIndex(name: 'chapters_book_uuid', columns: {#bookUuid})
@TableIndex(name: 'chapters_volume_uuid', columns: {#volumeUuid})
class Chapters extends Table {
  @override
  String get tableName => 'chapters';

  IntColumn get id => integer().autoIncrement()();

  /// 章节唯一 ID
  TextColumn get uuid => text()();

  /// 所属书籍 UUID
  TextColumn get bookUuid => text()();

  /// 章节标题
  TextColumn get title => text().withDefault(const Constant(''))();

  /// 所属分卷 UUID，空表示未分卷
  TextColumn get volumeUuid => text().withDefault(const Constant(''))();

  /// 在全书中的排序
  IntColumn get orderIndex => integer().withDefault(const Constant(0))();

  /// 在所属分卷内的排序
  IntColumn get volumeOrderIndex => integer().withDefault(const Constant(0))();

  /// 字数
  IntColumn get wordCount => integer().withDefault(const Constant(0))();

  /// 正文文件路径（相对作品根目录）
  TextColumn get filePath => text().withDefault(const Constant(''))();

  IntColumn get createdAt => integer()();

  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
        {uuid},
      ];
}

/// 书籍分组表，对应 GroupModel
@DataClassName('GroupEntity')
class Groups extends Table {
  @override
  String get tableName => 'groups';

  IntColumn get id => integer().autoIncrement()();

  TextColumn get name => text().withDefault(const Constant(''))();

  /// 分组唯一 ID
  TextColumn get uuid => text()();

  IntColumn get orderIndex => integer().withDefault(const Constant(0))();

  IntColumn get createdAt => integer()();

  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
        {uuid},
      ];
}

/// 分卷表，对应 VolumeModel
@DataClassName('VolumeEntity')
@TableIndex(name: 'volumes_book_uuid', columns: {#bookUuid})
class Volumes extends Table {
  @override
  String get tableName => 'volumes';

  IntColumn get id => integer().autoIncrement()();

  /// 分卷唯一 ID
  TextColumn get uuid => text()();

  /// 所属书籍 UUID
  TextColumn get bookUuid => text()();

  TextColumn get name => text().withDefault(const Constant(''))();

  IntColumn get orderIndex => integer().withDefault(const Constant(0))();

  /// 分卷在目录中是否展开
  BoolColumn get isExpanded => boolean().withDefault(const Constant(true))();

  IntColumn get createdAt => integer()();

  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
        {uuid},
      ];
}

/// 设定分组表，对应 SettingGroupModel
@DataClassName('SettingGroupEntity')
@TableIndex(name: 'setting_groups_book_uuid', columns: {#bookUuid})
class SettingGroups extends Table {
  @override
  String get tableName => 'setting_groups';

  IntColumn get id => integer().autoIncrement()();

  /// 分组唯一 ID
  TextColumn get uuid => text()();

  /// 所属书籍 UUID
  TextColumn get bookUuid => text()();

  TextColumn get name => text().withDefault(const Constant(''))();

  IntColumn get orderIndex => integer().withDefault(const Constant(0))();

  BoolColumn get isExpanded => boolean().withDefault(const Constant(true))();

  IntColumn get createdAt => integer()();

  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
        {uuid},
      ];
}

/// 设定项表，对应 SettingItemModel
@DataClassName('SettingItemEntity')
@TableIndex(name: 'setting_items_book_uuid', columns: {#bookUuid})
@TableIndex(name: 'setting_items_group_uuid', columns: {#groupUuid})
class SettingItems extends Table {
  @override
  String get tableName => 'setting_items';

  IntColumn get id => integer().autoIncrement()();

  /// 设定项唯一 ID
  TextColumn get uuid => text()();

  /// 所属书籍 UUID
  TextColumn get bookUuid => text()();

  TextColumn get title => text().withDefault(const Constant(''))();

  /// 所属设定分组 UUID
  TextColumn get groupUuid => text().withDefault(const Constant(''))();

  /// 在全书设定中的排序
  IntColumn get orderIndex => integer().withDefault(const Constant(0))();

  /// 在所属分组内的排序
  IntColumn get groupOrderIndex => integer().withDefault(const Constant(0))();

  IntColumn get wordCount => integer().withDefault(const Constant(0))();

  /// 正文文件路径（相对作品根目录）
  TextColumn get filePath => text().withDefault(const Constant(''))();

  IntColumn get createdAt => integer()();

  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
        {uuid},
      ];
}

/// 回收站记录表，对应 RecycleBinModel
@DataClassName('RecycleBinEntity')
class RecycleBins extends Table {
  @override
  String get tableName => 'recycle_bins';

  IntColumn get id => integer().autoIncrement()();

  /// 记录唯一 ID
  TextColumn get uuid => text()();

  /// 原书籍 UUID
  TextColumn get bookUuid => text().withDefault(const Constant(''))();

  TextColumn get title => text().withDefault(const Constant(''))();

  TextColumn get coverFileName => text().withDefault(const Constant(''))();

  TextColumn get synopsis => text().withDefault(const Constant(''))();

  IntColumn get wordCount => integer().withDefault(const Constant(0))();

  TextColumn get latestChapter =>
      text().withDefault(const Constant('暂无章节'))();

  IntColumn get updatedAt => integer()();

  IntColumn get createdAt => integer()();

  /// 原排序索引
  IntColumn get orderIndex => integer().withDefault(const Constant(0))();

  /// 原所属分组 UUID
  TextColumn get groupId => text().withDefault(const Constant(''))();

  /// 回收站中的文件夹名（UUID 命名）
  TextColumn get recycleFolderName => text().withDefault(const Constant(''))();

  /// 原书籍文件夹名，恢复时用于检测重名
  TextColumn get originalFolderName =>
      text().withDefault(const Constant(''))();

  /// 删除时间（毫秒）
  IntColumn get deletedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
        {uuid},
      ];
}

/// 回收项表（被删除的单章/单条设定），对应 RecycleItemModel
@DataClassName('RecycleItemEntity')
@TableIndex(name: 'recycle_items_book_uuid', columns: {#bookUuid})
class RecycleItems extends Table {
  @override
  String get tableName => 'recycle_items';

  IntColumn get id => integer().autoIncrement()();

  /// 记录唯一 ID
  TextColumn get uuid => text()();

  /// 回收项类型：'chapter' 或 'setting'（与 RecycleItemType.value 一致）
  TextColumn get itemType => text().withDefault(const Constant('chapter'))();

  /// 被删除对象的 UUID
  TextColumn get itemUuid => text().withDefault(const Constant(''))();

  /// 所属书籍 UUID
  TextColumn get bookUuid => text().withDefault(const Constant(''))();

  TextColumn get bookTitle => text().withDefault(const Constant(''))();

  TextColumn get title => text().withDefault(const Constant(''))();

  /// 所属容器（分卷/设定分组）名称
  TextColumn get containerName => text().withDefault(const Constant(''))();

  /// 所属容器 UUID
  TextColumn get containerUuid => text().withDefault(const Constant(''))();

  IntColumn get wordCount => integer().withDefault(const Constant(0))();

  IntColumn get createdAt => integer()();

  IntColumn get updatedAt => integer()();

  /// 回收站中的正文文件路径
  TextColumn get recycleFilePath => text().withDefault(const Constant(''))();

  /// 删除时间（毫秒）
  IntColumn get deletedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
        {uuid},
      ];
}

/// 写作统计表，对应 WritingStatModel
@DataClassName('WritingStatEntity')
@TableIndex(name: 'writing_stats_book_uuid', columns: {#bookUuid})
@TableIndex(name: 'writing_stats_date', columns: {#date})
class WritingStats extends Table {
  @override
  String get tableName => 'writing_stats';

  IntColumn get id => integer().autoIncrement()();

  /// 所属书籍 UUID
  TextColumn get bookUuid => text()();

  /// 统计日期（当天 0 点的毫秒时间戳）
  IntColumn get date => integer()();

  /// 新增字数
  IntColumn get wordsAdded => integer().withDefault(const Constant(0))();

  /// 键（击）入字数
  IntColumn get typedWords => integer().withDefault(const Constant(0))();

  /// 写作时长（秒）
  IntColumn get durationSeconds => integer().withDefault(const Constant(0))();

  IntColumn get updatedAt => integer()();

  /// 同一本书同一天只应有一条统计记录
  @override
  List<Set<Column>> get uniqueKeys => [
        {bookUuid, date},
      ];
}

// ================= 数据库 =================

@DriftDatabase(tables: [
  Books,
  Chapters,
  Groups,
  Volumes,
  SettingGroups,
  SettingItems,
  RecycleBins,
  RecycleItems,
  WritingStats,
])
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  /// 单元测试用内存库。
  AppDatabase.memory() : super(NativeDatabase.memory());

  /// 表结构变化直接重建库，不做逐版本迁移（重建前会先把旧库整份备份到
  /// [appDatabaseBackupDirName]，数据仍可由用户自有备份与云同步恢复）
  @override
  int get schemaVersion => appDatabaseSchemaVersion;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async => m.createAll(),
        onUpgrade: (m, from, to) async {
          // 版本升级时整库重建：只保留最新表结构，不写逐版本迁移脚本。
          // 打开连接前已由 [_backupDatabaseBeforeUpgrade] 备份旧库文件，
          // 这里即使中途失败也能回滚到备份。
          for (final table in allTables) {
            await m.deleteTable(table.actualTableName);
          }
          await m.createAll();
        },
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = OFF');
          await customStatement('PRAGMA journal_mode = WAL');
        },
      );
}

/// 打开（或创建）本地 SQLite 数据库。
///
/// 打开前若发现本地库版本低于 [appDatabaseSchemaVersion]，会先把旧库整份
/// 复制到数据库同级的 [appDatabaseBackupDirName] 目录，再交给 drift 做整库重建，
/// 避免版本升级直接抹掉用户数据。
LazyDatabase openAppDatabaseConnection({String? filePath}) {
  return LazyDatabase(() async {
    try {
      sq.sqlite3.tempDirectory = (await getTemporaryDirectory()).path;
    } catch (_) {
      // 临时目录不可用时交给 sqlite3 默认值
    }
    final String target;
    if (filePath != null) {
      target = filePath;
    } else {
      final dir = await getApplicationDocumentsDirectory();
      target = p.join(dir.path, appDatabaseFileName);
      // 改名前的旧库按原文件名存在，先搬到新文件名再打开，
      // 否则会直接建一个空库，用户作品全部看不到
      await _migrateLegacyDatabase(
        File(p.join(dir.path, appDatabaseLegacyFileName)),
        File(target),
      );
    }
    final dbFile = File(target);
    await _backupDatabaseBeforeUpgrade(dbFile);
    return NativeDatabase.createInBackground(dbFile);
  });
}

/// 把改名前的数据库搬到新文件名。
///
/// 主库与 `-wal`/`-shm` 附属文件一起搬，避免已提交但未 checkpoint 的事务丢失；
/// 目标文件已存在时不动，绝不覆盖新库。任何异常都吞掉，继续按原路径使用。
Future<void> _migrateLegacyDatabase(File source, File target) async {
  try {
    if (!await source.exists() || await target.exists()) return;
    await source.rename(target.path);
    for (final suffix in const <String>['-wal', '-shm']) {
      final sidecar = File('${source.path}$suffix');
      if (await sidecar.exists()) {
        await sidecar.rename('${target.path}$suffix');
      }
    }
    print('数据库文件已迁移到新文件名: ${target.path}');
  } catch (e) {
    print('数据库文件迁移失败，保留旧文件名: $e');
  }
}

/// 升级前的数据库安全网：库文件存在且版本低于当前 schema 版本时，
/// 把主库与 `-wal`/`-shm` 附属文件整份复制到备份目录。
///
/// 备份只是兜底手段，任何异常都吞掉，绝不阻塞启动。
Future<void> _backupDatabaseBeforeUpgrade(File dbFile) async {
  try {
    if (!await dbFile.exists()) return;
    final oldVersion = _readDatabaseUserVersion(dbFile.path);
    if (oldVersion == null ||
        oldVersion <= 0 ||
        oldVersion >= appDatabaseSchemaVersion) {
      return;
    }
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final stamp = '${now.year}${two(now.month)}${two(now.day)}'
        '_${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final backupDir = Directory(
      p.join(
        dbFile.parent.path,
        appDatabaseBackupDirName,
        'v${oldVersion}_$stamp',
      ),
    );
    await backupDir.create(recursive: true);
    final fileName = p.basename(dbFile.path);
    for (final suffix in const ['', '-wal', '-shm']) {
      final source = File('${dbFile.path}$suffix');
      if (!await source.exists()) continue;
      await source.copy(p.join(backupDir.path, '$fileName$suffix'));
    }
    await _pruneDatabaseBackups(dbFile.parent);
  } catch (_) {
    // 备份失败不影响正常打开；下一次版本升级会重新尝试
  }
}

/// 读取库文件当前的 schema 版本（对应 `PRAGMA user_version`），读不到返回 null。
int? _readDatabaseUserVersion(String path) {
  sq.Database? rawDb;
  try {
    try {
      rawDb = sq.sqlite3.open(path, mode: sq.OpenMode.readOnly);
    } on sq.SqliteException {
      // 只读模式打不开 WAL 库时退回普通打开
      rawDb = sq.sqlite3.open(path);
    }
    final db = rawDb;
    final rows = db.select('PRAGMA user_version');
    if (rows.isEmpty) return null;
    final value = rows.first.columnAt(0);
    return value is int ? value : null;
  } catch (_) {
    return null;
  } finally {
    rawDb?.close();
  }
}

/// 备份目录只保留最近 [appDatabaseMaxBackups] 份，避免无限增长。
Future<void> _pruneDatabaseBackups(Directory dbDir) async {
  try {
    final root = Directory(p.join(dbDir.path, appDatabaseBackupDirName));
    if (!await root.exists()) return;
    final backups = <Directory>[];
    await for (final entity in root.list()) {
      if (entity is Directory) backups.add(entity);
    }
    if (backups.length <= appDatabaseMaxBackups) return;
    backups.sort((a, b) => a.path.compareTo(b.path));
    final stale = backups.take(backups.length - appDatabaseMaxBackups).toList();
    for (final dir in stale) {
      await dir.delete(recursive: true);
    }
  } catch (_) {
    // 清理失败不影响主流程
  }
}
