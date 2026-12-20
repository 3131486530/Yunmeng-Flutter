import 'dart:async';
import 'dart:io';
import 'package:yunmeng/core/data/drift_store.dart';
import 'package:yunmeng/core/models/book.dart';
import 'package:yunmeng/core/models/chapter.dart';
import 'package:yunmeng/core/models/group.dart';
import 'package:yunmeng/core/models/setting_group.dart';
import 'package:yunmeng/core/models/setting_item.dart';
import 'package:yunmeng/core/models/volume.dart';
import 'package:yunmeng/core/models/writing_stat.dart';
import 'package:yunmeng/core/services/app_paths.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/services/cache_services/custom_color_cache_service.dart';
import 'package:yunmeng/core/services/cache_services/misc_cache_service.dart';
import 'package:yunmeng/core/services/cache_services/workspace_session_cache_service.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_models.dart';

/// 书籍信息集合名
const String kBooksCollection = 'books';

/// 分卷集合名
const String kVolumesCollection = 'volumes';

/// 章节集合名
const String kChaptersCollection = 'chapters';

/// 设定分组集合名
const String kSettingGroupsCollection = 'settingGroups';

/// 设定项集合名
const String kSettingItemsCollection = 'settingItems';

/// 书籍分组集合名
const String kGroupsCollection = 'groups';

/// 排序变更时间字段名
///
/// 实体中记录顺序调整时间的字段，与 [updatedAt]（内容修改时间）区分开，
/// 使调整顺序不会改变「最近编辑」，同时排序结果仍能参与同步合并
const String kOrderUpdatedAtField = 'orderUpdatedAt';

/// 字数统计集合名
const String kStatsCollection = 'stats';

/// 自定义词典集合名
///
/// 该集合不承载词典内容，只记录每个词典的存在状态，使词典的删除能够
/// 借助元数据的删除记录在各设备间传播；词典内容由文件同步按普通文件传输
const String kDictsCollection = 'dicts';

/// 自定义主题集合名
///
/// 该集合不承载主题内容，只记录每个主题的存在状态，使主题的删除能够
/// 借助元数据的删除记录在各设备间传播；主题内容由文件同步按普通文件传输
const String kThemesCollection = 'themes';

/// 应用设置集合名
///
/// 只承载一条记录，内容为除字体家族以外的全部设置项，
/// 使换设备后无需重新配置字号、布局、开关与自定义项
const String kAppSettingsCollection = 'appSettings';

/// 杂项操作记忆集合名
///
/// 承载书架分组选择、列表排序、工具面板顺序、折叠状态与正文标红开关等
/// 点击出来的偏好，记录只有一条
const String kMiscPreferencesCollection = 'miscPreferences';

/// 工作台会话集合名
///
/// 承载每本书上次打开的标签页与选中位置，记录只有一条
const String kWorkspaceSessionCollection = 'workspaceSession';

/// 自定义颜色集合名
///
/// 承载自制调色板中的颜色，记录只有一条，换设备后可直接复用
const String kCustomColorsCollection = 'customColors';

/// 存放于全局元数据文件的集合
///
/// 这些集合不隶属于某本书，改动频率低、数据量小
const Set<String> kGlobalCollectionNames = {
  kGroupsCollection,
  kStatsCollection,
  kDictsCollection,
  kThemesCollection,
  kAppSettingsCollection,
  kMiscPreferencesCollection,
  kWorkspaceSessionCollection,
  kCustomColorsCollection,
};

/// 读取本机自定义颜色并转换为同步实体
Future<List<Map<String, dynamic>>> _loadCustomColorEntities() async {
  return <Map<String, dynamic>>[
    CustomColorCacheService.instance.buildSyncEntity(),
  ];
}

/// 自定义颜色（正文、标题、大纲等场景中用户自选或自存的颜色）
final MetadataEntityType _customColorsType = MetadataEntityType(
  name: kCustomColorsCollection,
  perBook: false,
  keyOf: _uuidKeyOf,
  loadAll: () => _loadCustomColorEntities(),
  putAll: (entities) async {
    for (final Map<String, dynamic> entity in entities) {
      unawaited(
        Future<void>.delayed(Duration.zero, () async {
          await CustomColorCacheService.instance.applySyncedData(entity);
        }),
      );
    }
  },
  // 云端删除颜色记录时保留本机数据，避免误清用户自制调色板
  deleteByKeys: (keys) async {},
);

/// 参与元数据同步的实体类型注册表
final List<MetadataEntityType> kMetadataEntityTypes = [
  _booksType,
  _volumesType,
  _chaptersType,
  _settingGroupsType,
  _settingItemsType,
  _groupsType,
  _statsType,
  _dictsType,
  _themesType,
  _appSettingsType,
  _miscPreferencesType,
  _workspaceSessionType,
  _customColorsType,
];

/// 参与同步的一种元数据实体类型
///
/// 以 JSON 作为统一的交换格式，各类型的差异仅体现在所属集合、
/// 稳定标识与读写方式上，合并逻辑因此可以完全共用
class MetadataEntityType {
  /// 类型标识，同时作为快照中的集合名
  final String name;

  /// 该类型是否按书籍存放
  ///
  /// 按书籍存放的类型每本书一个远端文件，其余类型集中存放在全局文件
  final bool perBook;

  /// 读取本地全部实体
  final Future<List<Map<String, dynamic>>> Function() loadAll;

  /// 从实体 JSON 中取出稳定标识
  final String Function(Map<String, dynamic> json) keyOf;

  /// 写入实体，本地已存在同标识实体时更新
  final Future<void> Function(List<Map<String, dynamic>> entities)
  putAll;

  /// 按稳定标识删除本地实体
  final Future<void> Function(Set<String> keys) deleteByKeys;

  /// 表示顺序的字段名
  ///
  /// 这些字段按 [kOrderUpdatedAtField] 记录的时间单独合并，
  /// 不随内容修改时间变化，为空表示该类型不参与顺序合并
  final List<String> orderFields;

  const MetadataEntityType({
    required this.name,
    required this.perBook,
    required this.loadAll,
    required this.keyOf,
    required this.putAll,
    required this.deleteByKeys,
    this.orderFields = const [],
  });
}

// ================= 通用工具 =================

/// 读取实体的 uuid 字段作为稳定标识
String _uuidKeyOf(Map<String, dynamic> json) => json['uuid'] as String? ?? '';

/// 读取实体的最后修改时间
///
/// 时间缺失的历史数据按最早时间处理，使其在合并时不会压过正常数据
DateTime _updatedAtOf(Map<String, dynamic> json) {
  final raw = json['updatedAt'] as String?;
  if (raw == null) return DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  return DateTime.tryParse(raw) ??
      DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
}

/// 读取实体的顺序调整时间
///
/// 未记录过顺序调整的实体按内容修改时间处理，
/// 使历史数据沿用原有的合并结论
DateTime metadataOrderUpdatedAtOf(Map<String, dynamic> json) {
  final raw = json[kOrderUpdatedAtField] as String?;
  if (raw != null) {
    final parsed = DateTime.tryParse(raw);
    if (parsed != null) return parsed;
  }
  return _updatedAtOf(json);
}

/// 读取全体实体的「稳定标识 → 底层 ID」映射
///
/// 写入前据此沿用已有 ID，避免同一实体被重复插入
Map<String, int> _idMapOf<T>(
  List<T> existing,
  String Function(T item) keyOf,
  int Function(T item) idOf,
) {
  return {for (final item in existing) keyOf(item): idOf(item)};
}

/// 解析实体应使用的底层 ID
int _resolveId(String key, Map<String, int> idMap) =>
    idMap[key] ?? 0;

/// 逐个删除指定标识的实体
///
/// uuid 为唯一索引，drift 未提供按多个标识批量删除的接口，
/// 因此逐个删除；单次同步涉及的删除数量通常很小
Future<void> _deleteEach(
  Set<String> keys,
  Future<int> Function(String key) deleteOne,
) async {
  for (final key in keys) {
    await deleteOne(key);
  }
}

// ================= 书籍信息 =================

final MetadataEntityType _booksType = MetadataEntityType(
  name: kBooksCollection,
  perBook: true,
  keyOf: _uuidKeyOf,
  orderFields: const ['orderIndex'],
  loadAll: () async {
    // 书籍域已切到 drift，同步读写同样走新库
    final books = await DriftStore.instance.allBooks();
    return [for (final book in books) book.toJson()];
  },
  putAll: (entities) async {
    final idMap = _idMapOf<BookModel>(
      await DriftStore.instance.allBooks(),
      (book) => book.uuid,
      (book) => book.id,
    );

    final models = <BookModel>[];
    for (final json in entities) {
      final model = BookModel.fromJson(json);
      model.id = _resolveId(model.uuid, idMap);
      models.add(model);
    }
    await DriftStore.instance.saveBooks(models);
  },
  deleteByKeys: (keys) async {
    if (keys.isEmpty) return;
    await _deleteEach(keys, (key) async {
      await DriftStore.instance.deleteBookByUuid(key);
      return 1;
    });
  },
);

// ================= 分卷 =================

final MetadataEntityType _volumesType = MetadataEntityType(
  name: kVolumesCollection,
  perBook: true,
  keyOf: _uuidKeyOf,
  loadAll: () async {
    final volumes = await DriftStore.instance.allVolumes();
    return [for (final volume in volumes) volume.toJson()];
  },
  putAll: (entities) async {
    final localVolumes = await DriftStore.instance.allVolumes();
    final idMap = _idMapOf<VolumeModel>(
      localVolumes,
      (volume) => volume.uuid,
      (volume) => volume.id,
    );

    // 展开状态属于本机界面偏好，已存在的分卷沿用本地值
    final expandedByUuid = {
      for (final volume in localVolumes) volume.uuid: volume.isExpanded,
    };

    final models = <VolumeModel>[];
    for (final json in entities) {
      final model = VolumeModel.fromJson(json);
      model.id = _resolveId(model.uuid, idMap);
      final localExpanded = expandedByUuid[model.uuid];
      if (localExpanded != null) model.isExpanded = localExpanded;
      models.add(model);
    }
    await DriftStore.instance.saveVolumes(models);
  },
  deleteByKeys: (keys) async {
    if (keys.isEmpty) return;
    await _deleteEach(
      keys,
      (key) => DriftStore.instance.deleteVolumeByUuid(key),
    );
  },
);

// ================= 章节 =================

final MetadataEntityType _chaptersType = MetadataEntityType(
  name: kChaptersCollection,
  perBook: true,
  keyOf: _uuidKeyOf,
  loadAll: () async {
    final chapters = await DriftStore.instance.allChapters();
    return [for (final chapter in chapters) chapter.toJson()];
  },
  putAll: (entities) async {
    final idMap = _idMapOf<ChapterModel>(
      await DriftStore.instance.allChapters(),
      (chapter) => chapter.uuid,
      (chapter) => chapter.id,
    );

    final models = <ChapterModel>[];
    for (final json in entities) {
      final model = ChapterModel.fromJson(json);
      model.id = _resolveId(model.uuid, idMap);
      models.add(model);
    }
    await DriftStore.instance.saveChapters(models);
  },
  deleteByKeys: (keys) async {
    if (keys.isEmpty) return;
    await _deleteEach(
      keys,
      (key) => DriftStore.instance.deleteChapterByUuid(key),
    );
  },
);

// ================= 设定分组 =================

final MetadataEntityType _settingGroupsType = MetadataEntityType(
  name: kSettingGroupsCollection,
  perBook: true,
  keyOf: _uuidKeyOf,
  loadAll: () async {
    final groups = await DriftStore.instance.allSettingGroups();
    return [for (final group in groups) group.toJson()];
  },
  putAll: (entities) async {
    final localGroups = await DriftStore.instance.allSettingGroups();
    final idMap = _idMapOf<SettingGroupModel>(
      localGroups,
      (group) => group.uuid,
      (group) => group.id,
    );

    // 展开状态属于本机界面偏好，已存在的分组沿用本地值
    final expandedByUuid = {
      for (final group in localGroups) group.uuid: group.isExpanded,
    };

    final models = <SettingGroupModel>[];
    for (final json in entities) {
      final model = SettingGroupModel.fromJson(json);
      model.id = _resolveId(model.uuid, idMap);
      final localExpanded = expandedByUuid[model.uuid];
      if (localExpanded != null) model.isExpanded = localExpanded;
      models.add(model);
    }
    await DriftStore.instance.saveSettingGroups(models);
  },
  deleteByKeys: (keys) async {
    if (keys.isEmpty) return;
    await _deleteEach(
      keys,
      (key) => DriftStore.instance.deleteSettingGroupByUuid(key),
    );
  },
);

// ================= 设定项 =================

final MetadataEntityType _settingItemsType = MetadataEntityType(
  name: kSettingItemsCollection,
  perBook: true,
  keyOf: _uuidKeyOf,
  loadAll: () async {
    final items = await DriftStore.instance.allSettingItems();
    return [for (final item in items) item.toJson()];
  },
  putAll: (entities) async {
    final idMap = _idMapOf<SettingItemModel>(
      await DriftStore.instance.allSettingItems(),
      (item) => item.uuid,
      (item) => item.id,
    );

    final models = <SettingItemModel>[];
    for (final json in entities) {
      final model = SettingItemModel.fromJson(json);
      model.id = _resolveId(model.uuid, idMap);
      models.add(model);
    }
    await DriftStore.instance.saveSettingItems(models);
  },
  deleteByKeys: (keys) async {
    if (keys.isEmpty) return;
    await _deleteEach(
      keys,
      (key) => DriftStore.instance.deleteSettingItemByUuid(key),
    );
  },
);

// ================= 书籍分组 =================

final MetadataEntityType _groupsType = MetadataEntityType(
  name: kGroupsCollection,
  perBook: false,
  keyOf: _uuidKeyOf,
  loadAll: () async {
    final groups = await DriftStore.instance.allGroups();
    return [for (final group in groups) group.toJson()];
  },
  putAll: (entities) async {
    final idMap = _idMapOf<GroupModel>(
      await DriftStore.instance.allGroups(),
      (group) => group.uuid,
      (group) => group.id,
    );

    final models = <GroupModel>[];
    for (final json in entities) {
      final model = GroupModel.fromJson(json);
      model.id = _resolveId(model.uuid, idMap);
      models.add(model);
    }
    await DriftStore.instance.saveGroups(models);
  },
  deleteByKeys: (keys) async {
    if (keys.isEmpty) return;
    await _deleteEach(keys, (key) async {
      await DriftStore.instance.deleteGroupByUuid(key);
      return 1;
    });
  },
);

// ================= 字数统计 =================

/// 生成字数统计的稳定标识
///
/// 统计以「书籍 + 日期」为粒度，不存在天然的主键字段，因此由两者组合而成
String _statKeyOf(Map<String, dynamic> json) {
  final bookUuid = json['bookUuid'] as String? ?? '';
  final date = json['date'] as String? ?? '';
  return '$bookUuid@$date';
}

/// 生成字数统计用于本地匹配的归一化标识
///
/// 云端 key 必须保持 [statKeyOf] 的原始形态以兼容既有同步文件；
/// 但匹配本地记录时若直接比较原始日期字符串，同日不同表示
/// （本地零点与带时区/带时分秒的远端数据）会被当成两条记录，
/// 从而为同一天重复插入一份统计，导致总览与日历数字翻倍。
String _statIdentityOf(Map<String, dynamic> json) {
  final bookUuid = json['bookUuid'] as String? ?? '';
  final rawDate = json['date'] as String? ?? '';
  final parsed = DateTime.tryParse(rawDate);
  if (parsed == null) return '$bookUuid@$rawDate';
  final day = parsed.toLocal();
  return '$bookUuid@'
      '${day.year.toString().padLeft(4, '0')}-'
      '${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';
}

final MetadataEntityType _statsType = MetadataEntityType(
  name: kStatsCollection,
  perBook: false,
  keyOf: _statKeyOf,
  loadAll: () async {
    final stats = await DriftStore.instance.allWritingStats();
    return [for (final stat in stats) stat.toJson()];
  },
  putAll: (entities) async {
    // 统计没有 uuid 索引，按稳定标识建立现有数据的 ID 映射
    final existing = await DriftStore.instance.allWritingStats();
    final idMap = <String, int>{};
    for (final stat in existing) {
      idMap[_statIdentityOf(stat.toJson())] = stat.id;
    }

    // 同一天可能以不同日期表示出现多条实体，归一化后 ID 相同，
    // 这里按 ID 去重（保留最后一条），避免 putAll 写入重复主键。
    final models = <int, WritingStatModel>{};
    for (final json in entities) {
      final model = WritingStatModel.fromJson(json);
      model.id = _resolveId(_statIdentityOf(json), idMap);
      models[model.id] = model;
    }
    await DriftStore.instance.saveWritingStats(models.values.toList());
  },
  deleteByKeys: (keys) async {
    if (keys.isEmpty) return;

    final existing = await DriftStore.instance.allWritingStats();
    final ids = [
      for (final stat in existing)
        if (keys.contains(_statKeyOf(stat.toJson()))) stat.id,
    ];
    if (ids.isEmpty) return;
    await DriftStore.instance.deleteWritingStats(ids);
  },
);

// ================= 自定义词典 =================

/// 从词典文件路径中解析词典标识
///
/// 文件名即词典标识，无法识别时返回 null
String? _dictIdOfFile(String path) {
  final name = path.split(Platform.pathSeparator).last;
  if (!name.endsWith(kDictFileExtension)) return null;
  return name.substring(0, name.length - kDictFileExtension.length);
}

/// 读取本机词典文件并转换为存在记录
///
/// 记录仅包含词典标识与版本时间，词典内容由文件同步负责传输
Future<List<Map<String, dynamic>>> _loadDictEntities() async {
  final result = <Map<String, dynamic>>[];
  final dirPath = await AppPaths.instance.getDictPath();
  final dir = Directory(dirPath);
  if (!await dir.exists()) return result;

  await for (final entity in dir.list()) {
    if (entity is! File) continue;
    final id = _dictIdOfFile(entity.path);
    if (id == null || id.isEmpty) continue;

    final file = File(entity.path);
    final modified = await file.exists()
        ? (await file.stat()).modified
        : DateTime.now();
    result.add({'uuid': id, 'updatedAt': modified.toIso8601String()});
  }
  return result;
}

/// 删除本机指定标识的词典文件
Future<void> _deleteDictFiles(Set<String> keys) async {
  final dirPath = await AppPaths.instance.getDictPath();
  for (final id in keys) {
    final file = File('$dirPath${Platform.pathSeparator}$id$kDictFileExtension');
    if (await file.exists()) await file.delete();
  }
}

final MetadataEntityType _dictsType = MetadataEntityType(
  name: kDictsCollection,
  perBook: false,
  keyOf: _uuidKeyOf,
  loadAll: () => _loadDictEntities(),
  // 词典内容由文件同步负责，元数据层只同步存在状态，无需写入
  putAll: (entities) async {},
  deleteByKeys: (keys) async {
    if (keys.isEmpty) return;
    await _deleteDictFiles(keys);
  },
);

// ================= 自定义主题 =================

/// 从主题文件路径中解析主题标识
///
/// 文件名即主题标识，无法识别时返回 null
String? _themeIdOfFile(String path) {
  final name = path.split(Platform.pathSeparator).last;
  if (!name.endsWith(kThemeFileExtension)) return null;
  return name.substring(0, name.length - kThemeFileExtension.length);
}

/// 读取本机主题文件并转换为存在记录
///
/// 记录仅包含主题标识与版本时间，主题内容由文件同步负责传输
Future<List<Map<String, dynamic>>> _loadThemeEntities() async {
  final result = <Map<String, dynamic>>[];
  final dirPath = await AppPaths.instance.getThemePath();
  final dir = Directory(dirPath);
  if (!await dir.exists()) return result;

  await for (final entity in dir.list()) {
    if (entity is! File) continue;
    final id = _themeIdOfFile(entity.path);
    if (id == null || id.isEmpty) continue;

    final file = File(entity.path);
    final modified = await file.exists()
        ? (await file.stat()).modified
        : DateTime.now();
    result.add({'uuid': id, 'updatedAt': modified.toIso8601String()});
  }
  return result;
}

/// 删除本机指定标识的主题文件
Future<void> _deleteThemeFiles(Set<String> keys) async {
  final dirPath = await AppPaths.instance.getThemePath();
  for (final id in keys) {
    final file = File(
      '$dirPath${Platform.pathSeparator}$id$kThemeFileExtension',
    );
    if (await file.exists()) await file.delete();
  }
}

final MetadataEntityType _themesType = MetadataEntityType(
  name: kThemesCollection,
  perBook: false,
  keyOf: _uuidKeyOf,
  loadAll: () => _loadThemeEntities(),
  // 主题内容由文件同步负责，元数据层只同步存在状态，无需写入
  putAll: (entities) async {},
  deleteByKeys: (keys) async {
    if (keys.isEmpty) return;
    await _deleteThemeFiles(keys);
  },
);

// ================= 应用设置 =================

/// 读取本机设置并转换为同步实体
///
/// 设置保存在配置文件中，实体只有一条，稳定标识固定，
/// 修改时间用于与其它设备上的设置比较新旧
Future<List<Map<String, dynamic>>> _loadAppSettingsEntities() async {
  return [SettingsService.instance.buildSyncEntity()];
}

final MetadataEntityType _appSettingsType = MetadataEntityType(
  name: kAppSettingsCollection,
  perBook: false,
  keyOf: _uuidKeyOf,
  loadAll: () => _loadAppSettingsEntities(),
  putAll: (entities) async {
    if (entities.isEmpty) return;
    final entity = entities.first;
    // 设置落盘与界面刷新涉及文件 IO，放到数据库事务之外执行，
    // 避免长时间占用数据库事务
    unawaited(
      Future<void>.delayed(Duration.zero, () async {
        await SettingsService.instance.applySyncedSettings(entity);
      }),
    );
  },
  // 设置始终存在，不参与删除传播
  deleteByKeys: (keys) async {},
);

// ================= 杂项操作记忆 / 工作台会话 =================

/// 读取本机杂项操作记忆
Future<List<Map<String, dynamic>>> _loadMiscPreferenceEntities() async {
  return [MiscCacheService.instance.buildSyncEntity()];
}

final MetadataEntityType _miscPreferencesType = MetadataEntityType(
  name: kMiscPreferencesCollection,
  perBook: false,
  keyOf: _uuidKeyOf,
  loadAll: () => _loadMiscPreferenceEntities(),
  putAll: (entities) async {
    if (entities.isEmpty) return;
    final entity = entities.first;
    // 缓存落盘涉及文件 IO，放到数据库事务之外执行
    unawaited(
      Future<void>.delayed(Duration.zero, () async {
        await MiscCacheService.instance.applySyncedData(entity);
      }),
    );
  },
  // 缓存始终存在，不参与删除传播
  deleteByKeys: (keys) async {},
);

/// 读取本机工作台会话
Future<List<Map<String, dynamic>>> _loadWorkspaceSessionEntities() async {
  return [WorkspaceSessionCacheService.instance.buildSyncEntity()];
}

final MetadataEntityType _workspaceSessionType = MetadataEntityType(
  name: kWorkspaceSessionCollection,
  perBook: false,
  keyOf: _uuidKeyOf,
  loadAll: () => _loadWorkspaceSessionEntities(),
  putAll: (entities) async {
    if (entities.isEmpty) return;
    final entity = entities.first;
    unawaited(
      Future<void>.delayed(Duration.zero, () async {
        await WorkspaceSessionCacheService.instance.applySyncedData(entity);
      }),
    );
  },
  deleteByKeys: (keys) async {},
);

/// 读取实体的最后修改时间
///
/// 供合并逻辑比较新旧版本使用
DateTime metadataUpdatedAtOf(Map<String, dynamic> json) => _updatedAtOf(json);

/// 读取实体所属的书籍 UUID
///
/// 用于把按书籍存放的集合拆分成每本书一个文件。
/// 书籍信息自身的 UUID 即代表该书，其余实体通过 bookUuid 字段归属
String metadataBookUuidOf(String collection, Map<String, dynamic> json) {
  if (collection == kBooksCollection) return json['uuid'] as String? ?? '';
  return json['bookUuid'] as String? ?? '';
}
