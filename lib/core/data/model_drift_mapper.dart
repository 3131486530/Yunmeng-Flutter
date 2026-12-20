import 'package:yunmeng/core/data/app_database.dart';
import 'package:yunmeng/core/models/book.dart';
import 'package:yunmeng/core/models/chapter.dart';
import 'package:yunmeng/core/models/group.dart';
import 'package:yunmeng/core/models/recycle_bin.dart';
import 'package:yunmeng/core/models/recycle_item.dart';
import 'package:yunmeng/core/models/setting_group.dart';
import 'package:yunmeng/core/models/setting_item.dart';
import 'package:yunmeng/core/models/volume.dart';
import 'package:yunmeng/core/models/writing_stat.dart';

// 业务模型 ↔ 数据行（drift 表）的字段映射。
//
// app_database.dart 里的表列顺序与 lib/core/models 下的模型字段顺序
// 完全一致，因此写入时按顺序展开成值列表、读取时逐字段回填即可；
// 时间字段在库里存毫秒时间戳，这里负责与 DateTime 互相转换。

/// BookModel → books 表一行（列顺序：id, uuid, title, coverFileName,
/// synopsis, wordCount, latestChapter, updatedAt, createdAt, orderIndex,
/// orderUpdatedAt, groupId）
List<Object?> bookDriftValues(BookModel book) => <Object?>[
      book.id,
      book.uuid,
      book.title,
      book.coverFileName,
      book.synopsis,
      book.wordCount,
      book.latestChapter,
      book.updatedAt.millisecondsSinceEpoch,
      book.createdAt.millisecondsSinceEpoch,
      book.orderIndex,
      book.orderUpdatedAt?.millisecondsSinceEpoch,
      book.groupId,
    ];

/// books 表一行 → BookModel
BookModel bookFromDrift(BookEntity row) => BookModel()
  ..id = row.id
  ..uuid = row.uuid
  ..title = row.title
  ..coverFileName = row.coverFileName
  ..synopsis = row.synopsis
  ..wordCount = row.wordCount
  ..latestChapter = row.latestChapter
  ..updatedAt = DateTime.fromMillisecondsSinceEpoch(row.updatedAt)
  ..createdAt = DateTime.fromMillisecondsSinceEpoch(row.createdAt)
  ..orderIndex = row.orderIndex
  ..orderUpdatedAt = row.orderUpdatedAt == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(row.orderUpdatedAt!)
  ..groupId = row.groupId;

/// GroupModel → groups 表一行（列顺序：id, name, uuid, orderIndex,
/// createdAt, updatedAt）
List<Object?> groupDriftValues(GroupModel group) => <Object?>[
      group.id,
      group.name,
      group.uuid,
      group.orderIndex,
      group.createdAt.millisecondsSinceEpoch,
      group.updatedAt.millisecondsSinceEpoch,
    ];

/// groups 表一行 → GroupModel
GroupModel groupFromDrift(GroupEntity row) => GroupModel()
  ..id = row.id
  ..name = row.name
  ..uuid = row.uuid
  ..orderIndex = row.orderIndex
  ..createdAt = DateTime.fromMillisecondsSinceEpoch(row.createdAt)
  ..updatedAt = DateTime.fromMillisecondsSinceEpoch(row.updatedAt);

/// ChapterModel → chapters 表一行（列顺序：id, uuid, bookUuid, title,
/// volumeUuid, orderIndex, volumeOrderIndex, wordCount, filePath,
/// createdAt, updatedAt）
List<Object?> chapterDriftValues(ChapterModel chapter) => <Object?>[
      chapter.id,
      chapter.uuid,
      chapter.bookUuid,
      chapter.title,
      chapter.volumeUuid,
      chapter.orderIndex,
      chapter.volumeOrderIndex,
      chapter.wordCount,
      chapter.filePath,
      chapter.createdAt.millisecondsSinceEpoch,
      chapter.updatedAt.millisecondsSinceEpoch,
    ];

/// chapters 表一行 → ChapterModel
ChapterModel chapterFromDrift(ChapterEntity row) => ChapterModel()
  ..id = row.id
  ..uuid = row.uuid
  ..bookUuid = row.bookUuid
  ..title = row.title
  ..volumeUuid = row.volumeUuid
  ..orderIndex = row.orderIndex
  ..volumeOrderIndex = row.volumeOrderIndex
  ..wordCount = row.wordCount
  ..filePath = row.filePath
  ..createdAt = DateTime.fromMillisecondsSinceEpoch(row.createdAt)
  ..updatedAt = DateTime.fromMillisecondsSinceEpoch(row.updatedAt);

/// VolumeModel → volumes 表一行（列顺序：id, uuid, bookUuid, name,
/// orderIndex, isExpanded, createdAt, updatedAt）
List<Object?> volumeDriftValues(VolumeModel volume) => <Object?>[
      volume.id,
      volume.uuid,
      volume.bookUuid,
      volume.name,
      volume.orderIndex,
      volume.isExpanded,
      volume.createdAt.millisecondsSinceEpoch,
      volume.updatedAt.millisecondsSinceEpoch,
    ];

/// volumes 表一行 → VolumeModel
VolumeModel volumeFromDrift(VolumeEntity row) => VolumeModel()
  ..id = row.id
  ..uuid = row.uuid
  ..bookUuid = row.bookUuid
  ..name = row.name
  ..orderIndex = row.orderIndex
  ..isExpanded = row.isExpanded
  ..createdAt = DateTime.fromMillisecondsSinceEpoch(row.createdAt)
  ..updatedAt = DateTime.fromMillisecondsSinceEpoch(row.updatedAt);

/// SettingGroupModel → setting_groups 表一行（列顺序：id, uuid, bookUuid, name,
/// orderIndex, isExpanded, createdAt, updatedAt）
List<Object?> settingGroupDriftValues(SettingGroupModel group) => <Object?>[
      group.id,
      group.uuid,
      group.bookUuid,
      group.name,
      group.orderIndex,
      group.isExpanded,
      group.createdAt.millisecondsSinceEpoch,
      group.updatedAt.millisecondsSinceEpoch,
    ];

/// setting_groups 表一行 → SettingGroupModel
SettingGroupModel settingGroupFromDrift(SettingGroupEntity row) => SettingGroupModel()
  ..id = row.id
  ..uuid = row.uuid
  ..bookUuid = row.bookUuid
  ..name = row.name
  ..orderIndex = row.orderIndex
  ..isExpanded = row.isExpanded
  ..createdAt = DateTime.fromMillisecondsSinceEpoch(row.createdAt)
  ..updatedAt = DateTime.fromMillisecondsSinceEpoch(row.updatedAt);

/// SettingItemModel → setting_items 表一行（列顺序：id, uuid, bookUuid, title,
/// groupUuid, orderIndex, groupOrderIndex, wordCount, filePath,
/// createdAt, updatedAt）
List<Object?> settingItemDriftValues(SettingItemModel item) => <Object?>[
      item.id,
      item.uuid,
      item.bookUuid,
      item.title,
      item.groupUuid,
      item.orderIndex,
      item.groupOrderIndex,
      item.wordCount,
      item.filePath,
      item.createdAt.millisecondsSinceEpoch,
      item.updatedAt.millisecondsSinceEpoch,
    ];

/// setting_items 表一行 → SettingItemModel
SettingItemModel settingItemFromDrift(SettingItemEntity row) => SettingItemModel()
  ..id = row.id
  ..uuid = row.uuid
  ..bookUuid = row.bookUuid
  ..title = row.title
  ..groupUuid = row.groupUuid
  ..orderIndex = row.orderIndex
  ..groupOrderIndex = row.groupOrderIndex
  ..wordCount = row.wordCount
  ..filePath = row.filePath
  ..createdAt = DateTime.fromMillisecondsSinceEpoch(row.createdAt)
  ..updatedAt = DateTime.fromMillisecondsSinceEpoch(row.updatedAt);

/// recycle_bins 表一行 ← RecycleBinModel
List<Object?> recycleBinDriftValues(RecycleBinModel value) => <Object?>[
      value.id,
      value.uuid,
      value.bookUuid,
      value.title,
      value.coverFileName,
      value.synopsis,
      value.wordCount,
      value.latestChapter,
      value.updatedAt.millisecondsSinceEpoch,
      value.createdAt.millisecondsSinceEpoch,
      value.orderIndex,
      value.groupId,
      value.recycleFolderName,
      value.originalFolderName,
      value.deletedAt.millisecondsSinceEpoch,
    ];

/// recycle_bins 表一行 → RecycleBinModel
RecycleBinModel recycleBinFromDrift(RecycleBinEntity row) => RecycleBinModel()
  ..id = row.id
  ..uuid = row.uuid
  ..bookUuid = row.bookUuid
  ..title = row.title
  ..coverFileName = row.coverFileName
  ..synopsis = row.synopsis
  ..wordCount = row.wordCount
  ..latestChapter = row.latestChapter
  ..updatedAt = DateTime.fromMillisecondsSinceEpoch(row.updatedAt)
  ..createdAt = DateTime.fromMillisecondsSinceEpoch(row.createdAt)
  ..orderIndex = row.orderIndex
  ..groupId = row.groupId
  ..recycleFolderName = row.recycleFolderName
  ..originalFolderName = row.originalFolderName
  ..deletedAt = DateTime.fromMillisecondsSinceEpoch(row.deletedAt);

/// recycle_items 表一行 ← RecycleItemModel
List<Object?> recycleItemDriftValues(RecycleItemModel value) => <Object?>[
      value.id,
      value.uuid,
      value.itemType,
      value.itemUuid,
      value.bookUuid,
      value.bookTitle,
      value.title,
      value.containerName,
      value.containerUuid,
      value.wordCount,
      value.createdAt.millisecondsSinceEpoch,
      value.updatedAt.millisecondsSinceEpoch,
      value.recycleFilePath,
      value.deletedAt.millisecondsSinceEpoch,
    ];

/// recycle_items 表一行 → RecycleItemModel
RecycleItemModel recycleItemFromDrift(RecycleItemEntity row) => RecycleItemModel()
  ..id = row.id
  ..uuid = row.uuid
  ..itemType = row.itemType
  ..itemUuid = row.itemUuid
  ..bookUuid = row.bookUuid
  ..bookTitle = row.bookTitle
  ..title = row.title
  ..containerName = row.containerName
  ..containerUuid = row.containerUuid
  ..wordCount = row.wordCount
  ..createdAt = DateTime.fromMillisecondsSinceEpoch(row.createdAt)
  ..updatedAt = DateTime.fromMillisecondsSinceEpoch(row.updatedAt)
  ..recycleFilePath = row.recycleFilePath
  ..deletedAt = DateTime.fromMillisecondsSinceEpoch(row.deletedAt);

/// WritingStatModel → writing_stats 表一行
/// （列顺序：id, bookUuid, date, wordsAdded, typedWords, durationSeconds, updatedAt）
List<Object?> writingStatDriftValues(WritingStatModel value) => <Object?>[
      value.id,
      value.bookUuid,
      value.date.millisecondsSinceEpoch,
      value.wordsAdded,
      value.typedWords,
      value.durationSeconds,
      value.updatedAt.millisecondsSinceEpoch,
    ];

/// writing_stats 表一行 → WritingStatModel
WritingStatModel writingStatFromDrift(WritingStatEntity row) =>
    WritingStatModel()
      ..id = row.id
      ..bookUuid = row.bookUuid
      ..date = DateTime.fromMillisecondsSinceEpoch(row.date)
      ..wordsAdded = row.wordsAdded
      ..typedWords = row.typedWords
      ..durationSeconds = row.durationSeconds
      ..updatedAt = DateTime.fromMillisecondsSinceEpoch(row.updatedAt);
