import 'package:drift/drift.dart';
import 'package:yunmeng/core/data/app_database.dart';
import 'package:yunmeng/core/services/database_service.dart';
import 'package:yunmeng/core/data/model_drift_mapper.dart';
import 'package:yunmeng/core/models/book.dart';
import 'package:yunmeng/core/models/chapter.dart';
import 'package:yunmeng/core/models/group.dart';
import 'package:yunmeng/core/models/recycle_bin.dart';
import 'package:yunmeng/core/models/recycle_item.dart';
import 'package:yunmeng/core/models/setting_group.dart';
import 'package:yunmeng/core/models/setting_item.dart';
import 'package:yunmeng/core/models/volume.dart';
import 'package:yunmeng/core/models/writing_stat.dart';

/// 全部业务域的数据库读写入口。
///
/// 上层逻辑只与业务模型打交道，不感知 SQLite 与表结构。本类约定：
/// - 新对象（id <= 0）交给 SQLite 自增分配主键，并回填到模型；
/// - 已有对象按 id 覆盖写入（upsert）；
/// - 时间字段按毫秒时间戳存盘，读写时由 [bookDriftValues] 等负责换算。
class DriftStore {
  DriftStore._();

  static final DriftStore instance = DriftStore._();

  /// 取 drift 实例，未打开时先打开（启动预打开失败时兜底）
  Future<AppDatabase> _database() async {
    final service = DatabaseService.instance;
    final opened = service.drift;
    if (opened != null) return opened;
    return service.openDrift();
  }

  /// 在一个事务里执行多条写入，任一失败整体回滚
  Future<void> runTxn(Future<void> Function() action) async {
    final db = await _database();
    await db.transaction(action);
  }

  // ================= books =================

  /// 查出全部书籍
  Future<List<BookModel>> allBooks() async {
    final db = await _database();
    final rows = await db.select(db.books).get();
    // 必须返回可增长列表：调用方（书架控制器）会在结果上做 insert/removeWhere，
    // 固定长度列表会抛 Unsupported operation: Cannot add to a fixed-length list
    return rows.map(bookFromDrift).toList();
  }

  /// 按 uuid 查一本书（uuid 唯一，最多一条）
  Future<BookModel?> bookByUuid(String uuid) async {
    final db = await _database();
    final row = await (db.select(db.books)..where((t) => t.uuid.equals(uuid)))
        .getSingleOrNull();
    return row == null ? null : bookFromDrift(row);
  }

  /// 写入（或覆盖）一本书
  Future<void> saveBook(BookModel book) async {
    final db = await _database();
    final id = await _write(db, db.books, bookDriftValues(book));
    if (book.id <= 0) book.id = id;
  }

  /// 批量写入书籍
  Future<void> saveBooks(List<BookModel> books) async {
    if (books.isEmpty) return;
    final db = await _database();
    await db.transaction(() async {
      for (final book in books) {
        final id = await _write(db, db.books, bookDriftValues(book));
        if (book.id <= 0) book.id = id;
      }
    });
  }

  /// 按 id 删除一本书（章节保留）
  Future<void> deleteBook(int id) async {
    if (id <= 0) return;
    final db = await _database();
    await db.customStatement('DELETE FROM books WHERE id = ?', <Object?>[id]);
  }

  /// 按 uuid 删除一本书（云同步按稳定标识删记录时使用）
  Future<void> deleteBookByUuid(String uuid) async {
    final db = await _database();
    await (db.delete(db.books)..where((t) => t.uuid.equals(uuid))).go();
  }

  /// 按 id 批量删除书籍
  Future<void> deleteBooks(List<int> ids) async {
    final targets = ids.where((id) => id > 0).toList(growable: false);
    if (targets.isEmpty) return;
    final db = await _database();
    await (db.delete(db.books)..where((t) => t.id.isIn(targets))).go();
  }

  // ================= groups =================

  /// 查出全部分组
  Future<List<GroupModel>> allGroups() async {
    final db = await _database();
    final rows = await db.select(db.groups).get();
    // 同上：分组列表调用方也会 add/removeWhere，不能返回固定长度列表
    return rows.map(groupFromDrift).toList();
  }

  /// 按 uuid 删除一个分组
  Future<void> deleteGroupByUuid(String uuid) async {
    final db = await _database();
    await (db.delete(db.groups)..where((t) => t.uuid.equals(uuid))).go();
  }

  /// 写入（或覆盖）一个分组
  Future<void> saveGroup(GroupModel group) async {
    final db = await _database();
    final id = await _write(db, db.groups, groupDriftValues(group));
    if (group.id <= 0) group.id = id;
  }

  /// 批量写入分组
  Future<void> saveGroups(List<GroupModel> groups) async {
    if (groups.isEmpty) return;
    final db = await _database();
    await db.transaction(() async {
      for (final group in groups) {
        final id = await _write(db, db.groups, groupDriftValues(group));
        if (group.id <= 0) group.id = id;
      }
    });
  }

  /// 按 id 删除一个分组
  Future<void> deleteGroup(int id) async {
    if (id <= 0) return;
    final db = await _database();
    await db.customStatement('DELETE FROM groups WHERE id = ?', <Object?>[id]);
  }

  // ================= 章节表 =================

  /// 全部章节
  Future<List<ChapterModel>> allChapters() async {
    final db = await _database();
    final rows = await db.select(db.chapters).get();
    return rows.map(chapterFromDrift).toList();
  }

  /// 某本书的全部章节，按全局序号升序
  Future<List<ChapterModel>> chaptersByBook(String bookUuid) async {
    if (bookUuid.isEmpty) return <ChapterModel>[];
    final db = await _database();
    final query = db.select(db.chapters)
      ..where((t) => t.bookUuid.equals(bookUuid))
      ..orderBy([(t) => OrderingTerm.asc(t.orderIndex)]);
    final rows = await query.get();
    return rows.map(chapterFromDrift).toList();
  }

  /// 按 uuid 查章节
  Future<ChapterModel?> chapterByUuid(String uuid) async {
    if (uuid.isEmpty) return null;
    final db = await _database();
    final query = db.select(db.chapters)
      ..where((t) => t.uuid.equals(uuid));
    final row = await query.getSingleOrNull();
    return row == null ? null : chapterFromDrift(row);
  }

  /// 写入一个章节（upsert，新章节回填 id）
  Future<void> saveChapter(ChapterModel chapter) async {
    final db = await _database();
    final id = await _write(db, db.chapters, chapterDriftValues(chapter));
    if (chapter.id <= 0) chapter.id = id;
  }

  /// 批量写入章节（同一事务内）
  Future<void> saveChapters(List<ChapterModel> chapters) async {
    if (chapters.isEmpty) return;
    final db = await _database();
    await db.transaction(() async {
      for (final chapter in chapters) {
        final id = await _write(db, db.chapters, chapterDriftValues(chapter));
        if (chapter.id <= 0) chapter.id = id;
      }
    });
  }

  /// 按 id 删除章节
  Future<void> deleteChapter(int id) async {
    if (id <= 0) return;
    final db = await _database();
    await db.customStatement('DELETE FROM chapters WHERE id = ?', <Object?>[id]);
  }

  /// 批量按 id 删除章节，返回删除行数
  Future<int> deleteChapters(List<int> ids) async {
    final targets = ids.where((id) => id > 0).toList();
    if (targets.isEmpty) return 0;
    final db = await _database();
    return (db.delete(db.chapters)..where((t) => t.id.isIn(targets))).go();
  }

  /// 按 uuid 删除章节，返回删除行数
  Future<int> deleteChapterByUuid(String uuid) async {
    if (uuid.isEmpty) return 0;
    final db = await _database();
    return (db.delete(db.chapters)..where((t) => t.uuid.equals(uuid))).go();
  }

  /// 删除某本书的全部章节，返回删除行数
  Future<int> deleteChaptersByBook(String bookUuid) async {
    if (bookUuid.isEmpty) return 0;
    final db = await _database();
    return (db.delete(db.chapters)..where((t) => t.bookUuid.equals(bookUuid))).go();
  }

  // ================= 分卷表 =================

  /// 全部分卷
  Future<List<VolumeModel>> allVolumes() async {
    final db = await _database();
    final rows = await db.select(db.volumes).get();
    return rows.map(volumeFromDrift).toList();
  }

  /// 某本书的全部分卷，按排序索引升序
  Future<List<VolumeModel>> volumesByBook(String bookUuid) async {
    if (bookUuid.isEmpty) return <VolumeModel>[];
    final db = await _database();
    final query = db.select(db.volumes)
      ..where((t) => t.bookUuid.equals(bookUuid))
      ..orderBy([(t) => OrderingTerm.asc(t.orderIndex)]);
    final rows = await query.get();
    return rows.map(volumeFromDrift).toList();
  }

  /// 按 uuid 查分卷
  Future<VolumeModel?> volumeByUuid(String uuid) async {
    if (uuid.isEmpty) return null;
    final db = await _database();
    final query = db.select(db.volumes)
      ..where((t) => t.uuid.equals(uuid));
    final row = await query.getSingleOrNull();
    return row == null ? null : volumeFromDrift(row);
  }

  /// 写入一个分卷（upsert，新分卷回填 id）
  Future<void> saveVolume(VolumeModel volume) async {
    final db = await _database();
    final id = await _write(db, db.volumes, volumeDriftValues(volume));
    if (volume.id <= 0) volume.id = id;
  }

  /// 批量写入分卷（同一事务内）
  Future<void> saveVolumes(List<VolumeModel> volumes) async {
    if (volumes.isEmpty) return;
    final db = await _database();
    await db.transaction(() async {
      for (final volume in volumes) {
        final id = await _write(db, db.volumes, volumeDriftValues(volume));
        if (volume.id <= 0) volume.id = id;
      }
    });
  }

  /// 按 id 删除分卷
  Future<void> deleteVolume(int id) async {
    if (id <= 0) return;
    final db = await _database();
    await db.customStatement('DELETE FROM volumes WHERE id = ?', <Object?>[id]);
  }

  /// 批量按 id 删除分卷，返回删除行数
  Future<int> deleteVolumes(List<int> ids) async {
    final targets = ids.where((id) => id > 0).toList();
    if (targets.isEmpty) return 0;
    final db = await _database();
    return (db.delete(db.volumes)..where((t) => t.id.isIn(targets))).go();
  }

  /// 按 uuid 删除分卷，返回删除行数
  Future<int> deleteVolumeByUuid(String uuid) async {
    if (uuid.isEmpty) return 0;
    final db = await _database();
    return (db.delete(db.volumes)..where((t) => t.uuid.equals(uuid))).go();
  }

  /// 删除某本书的全部分卷，返回删除行数
  Future<int> deleteVolumesByBook(String bookUuid) async {
    if (bookUuid.isEmpty) return 0;
    final db = await _database();
    return (db.delete(db.volumes)..where((t) => t.bookUuid.equals(bookUuid))).go();
  }

  // ================= 设定分组表 =================

  /// 全部设定分组
  Future<List<SettingGroupModel>> allSettingGroups() async {
    final db = await _database();
    final rows = await db.select(db.settingGroups).get();
    return rows.map(settingGroupFromDrift).toList();
  }

  /// 某本书的全部设定分组，按排序索引升序
  Future<List<SettingGroupModel>> settingGroupsByBook(String bookUuid) async {
    if (bookUuid.isEmpty) return <SettingGroupModel>[];
    final db = await _database();
    final query = db.select(db.settingGroups)
      ..where((t) => t.bookUuid.equals(bookUuid))
      ..orderBy([(t) => OrderingTerm.asc(t.orderIndex)]);
    final rows = await query.get();
    return rows.map(settingGroupFromDrift).toList();
  }

  /// 按 uuid 查设定分组
  Future<SettingGroupModel?> settingGroupByUuid(String uuid) async {
    if (uuid.isEmpty) return null;
    final db = await _database();
    final query = db.select(db.settingGroups)
      ..where((t) => t.uuid.equals(uuid));
    final row = await query.getSingleOrNull();
    return row == null ? null : settingGroupFromDrift(row);
  }

  /// 写入一个设定分组（upsert，新记录回填 id）
  Future<void> saveSettingGroup(SettingGroupModel value) async {
    final db = await _database();
    final id = await _write(db, db.settingGroups, settingGroupDriftValues(value));
    if (value.id <= 0) value.id = id;
  }

  /// 批量写入设定分组（同一事务内）
  Future<void> saveSettingGroups(List<SettingGroupModel> values) async {
    if (values.isEmpty) return;
    final db = await _database();
    await db.transaction(() async {
      for (final value in values) {
        final id = await _write(db, db.settingGroups, settingGroupDriftValues(value));
        if (value.id <= 0) value.id = id;
      }
    });
  }

  /// 按 id 删除单个设定分组
  Future<void> deleteSettingGroup(int id) async {
    if (id <= 0) return;
    final db = await _database();
    await db.customStatement('DELETE FROM setting_groups WHERE id = ?', <Object?>[id]);
  }

  /// 批量按 id 删除设定分组，返回删除行数
  Future<int> deleteSettingGroups(List<int> ids) async {
    final targets = ids.where((id) => id > 0).toList();
    if (targets.isEmpty) return 0;
    final db = await _database();
    return (db.delete(db.settingGroups)..where((t) => t.id.isIn(targets))).go();
  }

  /// 按 uuid 删除设定分组，返回删除行数
  Future<int> deleteSettingGroupByUuid(String uuid) async {
    if (uuid.isEmpty) return 0;
    final db = await _database();
    return (db.delete(db.settingGroups)..where((t) => t.uuid.equals(uuid))).go();
  }

  /// 删除某本书的全部设定分组，返回删除行数
  Future<int> deleteSettingGroupsByBook(String bookUuid) async {
    if (bookUuid.isEmpty) return 0;
    final db = await _database();
    return (db.delete(db.settingGroups)..where((t) => t.bookUuid.equals(bookUuid))).go();
  }

  // ================= 设定项表 =================

  /// 全部设定项
  Future<List<SettingItemModel>> allSettingItems() async {
    final db = await _database();
    final rows = await db.select(db.settingItems).get();
    return rows.map(settingItemFromDrift).toList();
  }

  /// 某本书的全部设定项，按排序索引升序
  Future<List<SettingItemModel>> settingItemsByBook(String bookUuid) async {
    if (bookUuid.isEmpty) return <SettingItemModel>[];
    final db = await _database();
    final query = db.select(db.settingItems)
      ..where((t) => t.bookUuid.equals(bookUuid))
      ..orderBy([(t) => OrderingTerm.asc(t.orderIndex)]);
    final rows = await query.get();
    return rows.map(settingItemFromDrift).toList();
  }

  /// 按 uuid 查设定项
  Future<SettingItemModel?> settingItemByUuid(String uuid) async {
    if (uuid.isEmpty) return null;
    final db = await _database();
    final query = db.select(db.settingItems)
      ..where((t) => t.uuid.equals(uuid));
    final row = await query.getSingleOrNull();
    return row == null ? null : settingItemFromDrift(row);
  }

  /// 写入一个设定项（upsert，新记录回填 id）
  Future<void> saveSettingItem(SettingItemModel value) async {
    final db = await _database();
    final id = await _write(db, db.settingItems, settingItemDriftValues(value));
    if (value.id <= 0) value.id = id;
  }

  /// 批量写入设定项（同一事务内）
  Future<void> saveSettingItems(List<SettingItemModel> values) async {
    if (values.isEmpty) return;
    final db = await _database();
    await db.transaction(() async {
      for (final value in values) {
        final id = await _write(db, db.settingItems, settingItemDriftValues(value));
        if (value.id <= 0) value.id = id;
      }
    });
  }

  /// 按 id 删除单个设定项
  Future<void> deleteSettingItem(int id) async {
    if (id <= 0) return;
    final db = await _database();
    await db.customStatement('DELETE FROM setting_items WHERE id = ?', <Object?>[id]);
  }

  /// 批量按 id 删除设定项，返回删除行数
  Future<int> deleteSettingItems(List<int> ids) async {
    final targets = ids.where((id) => id > 0).toList();
    if (targets.isEmpty) return 0;
    final db = await _database();
    return (db.delete(db.settingItems)..where((t) => t.id.isIn(targets))).go();
  }

  /// 按 uuid 删除设定项，返回删除行数
  Future<int> deleteSettingItemByUuid(String uuid) async {
    if (uuid.isEmpty) return 0;
    final db = await _database();
    return (db.delete(db.settingItems)..where((t) => t.uuid.equals(uuid))).go();
  }

  /// 删除某本书的全部设定项，返回删除行数
  Future<int> deleteSettingItemsByBook(String bookUuid) async {
    if (bookUuid.isEmpty) return 0;
    final db = await _database();
    return (db.delete(db.settingItems)..where((t) => t.bookUuid.equals(bookUuid))).go();
  }

  // ================= 回收站书籍表 =================

  /// 全部回收站书籍记录
  Future<List<RecycleBinModel>> allRecycleBins() async {
    final db = await _database();
    final rows = await db.select(db.recycleBins).get();
    return rows.map(recycleBinFromDrift).toList();
  }

  /// 写入一个回收站书籍记录（upsert，新记录回填 id）
  Future<void> saveRecycleBin(RecycleBinModel value) async {
    final db = await _database();
    final id = await _write(db, db.recycleBins, recycleBinDriftValues(value));
    if (value.id <= 0) value.id = id;
  }

  /// 批量写入回收站书籍记录（同一事务内）
  Future<void> saveRecycleBins(List<RecycleBinModel> values) async {
    if (values.isEmpty) return;
    final db = await _database();
    await db.transaction(() async {
      for (final value in values) {
        final id = await _write(db, db.recycleBins, recycleBinDriftValues(value));
        if (value.id <= 0) value.id = id;
      }
    });
  }

  /// 按 id 删除回收站书籍记录，返回删除行数
  Future<int> deleteRecycleBin(int id) async {
    if (id <= 0) return 0;
    final db = await _database();
    return (db.delete(db.recycleBins)..where((t) => t.id.equals(id))).go();
  }

  /// 批量按 id 删除回收站书籍记录，返回删除行数
  Future<int> deleteRecycleBins(List<int> ids) async {
    final targets = ids.where((id) => id > 0).toList();
    if (targets.isEmpty) return 0;
    final db = await _database();
    return (db.delete(db.recycleBins)..where((t) => t.id.isIn(targets))).go();
  }

  // ================= 回收项表 =================

  /// 全部回收项（按删除时间降序）
  Future<List<RecycleItemModel>> allRecycleItems() async {
    final db = await _database();
    final query = db.select(db.recycleItems)
      ..orderBy([(t) => OrderingTerm.desc(t.deletedAt)]);
    final rows = await query.get();
    return rows.map(recycleItemFromDrift).toList();
  }

  /// 写入一个回收项（upsert，新记录回填 id）
  Future<void> saveRecycleItem(RecycleItemModel value) async {
    final db = await _database();
    final id = await _write(db, db.recycleItems, recycleItemDriftValues(value));
    if (value.id <= 0) value.id = id;
  }

  /// 批量写入回收项（同一事务内）
  Future<void> saveRecycleItems(List<RecycleItemModel> values) async {
    if (values.isEmpty) return;
    final db = await _database();
    await db.transaction(() async {
      for (final value in values) {
        final id = await _write(db, db.recycleItems, recycleItemDriftValues(value));
        if (value.id <= 0) value.id = id;
      }
    });
  }

  /// 按 id 删除回收项，返回删除行数
  Future<int> deleteRecycleItem(int id) async {
    if (id <= 0) return 0;
    final db = await _database();
    return (db.delete(db.recycleItems)..where((t) => t.id.equals(id))).go();
  }

  /// 批量按 id 删除回收项，返回删除行数
  Future<int> deleteRecycleItems(List<int> ids) async {
    final targets = ids.where((id) => id > 0).toList();
    if (targets.isEmpty) return 0;
    final db = await _database();
    return (db.delete(db.recycleItems)..where((t) => t.id.isIn(targets))).go();
  }

  // ================= 码字统计表 =================

  /// 全部码字统计（按日期升序）
  Future<List<WritingStatModel>> allWritingStats() async {
    final db = await _database();
    final query = db.select(db.writingStats)
      ..orderBy([(t) => OrderingTerm.asc(t.date)]);
    final rows = await query.get();
    return rows.map(writingStatFromDrift).toList();
  }

  /// 区间 [start, end] 内按整天的码字统计，[bookUuid] 为空表示全部书籍
  ///
  /// 按「整天范围」查而不是零点精确匹配，
  /// 历史上带时分秒的记录也能命中。
  Future<List<WritingStatModel>> writingStatsBetween(
    DateTime start,
    DateTime end, {
    String bookUuid = '',
  }) async {
    final db = await _database();
    final lower =
        DateTime(start.year, start.month, start.day).millisecondsSinceEpoch;
    final upper =
        DateTime(end.year, end.month, end.day + 1).millisecondsSinceEpoch;
    final query = db.select(db.writingStats)
      ..where((t) =>
          t.date.isBiggerOrEqualValue(lower) &
          t.date.isSmallerThanValue(upper))
      ..orderBy([(t) => OrderingTerm.asc(t.date)]);
    if (bookUuid.isNotEmpty) {
      query.where((t) => t.bookUuid.equals(bookUuid));
    }
    final rows = await query.get();
    return rows.map(writingStatFromDrift).toList();
  }

  /// 查某本书某天的第一条统计（整天范围），未命中返回 null
  Future<WritingStatModel?> writingStatOfDay(
    String bookUuid,
    DateTime day,
  ) async {
    final stats = await writingStatsBetween(day, day, bookUuid: bookUuid);
    return stats.isEmpty ? null : stats.first;
  }

  /// 写入（或覆盖）一条码字统计，新记录回填 id
  Future<void> saveWritingStat(WritingStatModel value) async {
    final db = await _database();
    final id = await _write(db, db.writingStats, writingStatDriftValues(value));
    if (value.id <= 0) value.id = id;
  }

  /// 批量写入码字统计（同一事务内）
  Future<void> saveWritingStats(List<WritingStatModel> values) async {
    if (values.isEmpty) return;
    final db = await _database();
    await db.transaction(() async {
      for (final value in values) {
        final id =
            await _write(db, db.writingStats, writingStatDriftValues(value));
        if (value.id <= 0) value.id = id;
      }
    });
  }

  /// 清空全部码字统计，返回删除行数
  Future<int> clearWritingStats() async {
    final db = await _database();
    return db.delete(db.writingStats).go();
  }

  /// 批量按 id 删除码字统计，返回删除行数
  Future<int> deleteWritingStats(List<int> ids) async {
    final targets = ids.where((id) => id > 0).toList();
    if (targets.isEmpty) return 0;
    final db = await _database();
    return (db.delete(db.writingStats)..where((t) => t.id.isIn(targets))).go();
  }

  // ================= 通用写入 =================

  /// 按列顺序写入一行
  ///
  /// 新对象（第一列 id <= 0）省略 id 列交给 SQLite 自增，
  /// 已有对象按 id 覆盖；返回该行的 id。
  Future<int> _write(
    AppDatabase db,
    TableInfo<Table, dynamic> table,
    List<Object?> values,
  ) async {
    final columns = table.$columns.map((column) => column.name).toList();
    final name = table.actualTableName;
    final rawId = values.first;
    final existingId = rawId is int ? rawId : 0;

    // 新记录不写 id 列，让 SQLite 自增分配
    final start = existingId <= 0 ? 1 : 0;

    // 可空列直接内联 NULL，其余值作为绑定变量
    final placeholders = <String>[];
    final variables = <Variable<Object>>[];
    for (var i = start; i < values.length; i++) {
      final value = values[i];
      if (value == null) {
        placeholders.add('NULL');
      } else {
        placeholders.add('?');
        variables.add(Variable<Object>(value));
      }
    }

    final sql = 'INSERT OR REPLACE INTO $name (${columns.skip(start).join(', ')}) '
        'VALUES (${placeholders.join(', ')})';
    final rowId = await db.customInsert(sql, variables: variables);
    return existingId <= 0 ? rowId : existingId;
  }
}
