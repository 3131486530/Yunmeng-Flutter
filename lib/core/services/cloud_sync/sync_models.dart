/// 云同步逻辑文件模型
///
/// 定义同步过程中涉及的本地文件、远端文件、同步基线与同步计划的统一表示。
/// 其中「逻辑键」是文件在同步命名空间中的唯一标识，等同于该文件在远端的相对路径，
/// 例如 `books/{书籍UUID}/chapters/{章节UUID}.txt`，与本地书名无关
library;

import 'dart:io';

import 'package:yunmeng/core/constants/constants.dart';
import 'package:yunmeng/core/services/workspace/book_folder_service.dart';

/// 同步过程中临时文件使用的后缀
///
/// 上传与下载都先把数据写到临时文件，确认完整后再替换目标文件，
/// 同时索引本地文件时会跳过该后缀，避免临时文件被当作正式文件同步
const String kSyncTempSuffix = '.qwsync-tmp';

/// 书籍相关文件在同步命名空间中的键前缀
const String kBooksKeyPrefix = 'books/';

/// 生成章节正文的逻辑键
///
/// 逐章同步时每章是一个独立文件；归档模式下该键同时用作哈希缓存的键，
/// 保证切换平台后无需重建状态
String chapterSyncKeyOf(String bookUuid, String chapterUuid) =>
    '$kBooksKeyPrefix$bookUuid/chapters/'
    '$chapterUuid${GlobalConstants.chapterFileExtension}';

/// 生成设定文件的逻辑键
///
/// 设定文件以设定项 UUID 命名，与书名、标题无关，
/// 因此重命名或恢复后仍能对应到同一个云端文件
String settingSyncKeyOf(String bookUuid, String settingItemUuid) =>
    '$kBooksKeyPrefix$bookUuid/settings/'
    '$settingItemUuid${GlobalConstants.settingFileExtension}';

/// 生成设定项伴生文件的逻辑键
///
/// [suffix] 为伴生文件后缀，与设定文件同目录、同 UUID
String settingCompanionSyncKeyOf(
  String bookUuid,
  String settingItemUuid,
  String suffix,
) => '$kBooksKeyPrefix$bookUuid/settings/$settingItemUuid$suffix';

/// 设定项备注图片在同步命名空间中的路径段
const String kSettingImagesKeySegment = 'images';

/// 生成设定项备注图片的逻辑键
///
/// [relativeImagePath] 为图片相对设定项 settings 目录的路径，统一使用正斜杠分隔，
/// 例如 `image/xxx.png` 或 `分组/image/xxx.png`
String settingImageSyncKeyOf(String bookUuid, String relativeImagePath) =>
    '$kBooksKeyPrefix$bookUuid/$kSettingImagesKeySegment/$relativeImagePath';

/// 判断逻辑键是否为设定项备注图片
bool isSettingImageSyncKey(String key) {
  final List<String> segments = key.split('/');
  return segments.length >= 4 &&
      segments[0] == 'books' &&
      segments[1].isNotEmpty &&
      segments[2] == kSettingImagesKeySegment;
}

/// 由备注图片逻辑键解析所属书籍 UUID，无法解析时返回空字符串
String bookUuidOfSettingImageSyncKey(String key) {
  final List<String> segments = key.split('/');
  if (segments.length < 3 || segments[0] != 'books') return '';
  return segments[1];
}

/// 生成回收项对应的全部远端文件逻辑键
///
/// 章节只有正文文件；设定项包含设定文件与全部伴生文件
List<String> recycleItemRemoteKeysOf({
  required bool isChapter,
  required String bookUuid,
  required String itemUuid,
}) {
  if (isChapter) return [chapterSyncKeyOf(bookUuid, itemUuid)];
  return [
    settingSyncKeyOf(bookUuid, itemUuid),
    for (final suffix in BookFolderService.settingCompanionFileSuffixes)
      settingCompanionSyncKeyOf(bookUuid, itemUuid, suffix),
  ];
}

/// 自定义词典在同步命名空间中的键前缀
const String kDictKeyPrefix = 'dict/';

/// 自定义词典文件的扩展名
const String kDictFileExtension = '.json';

/// 生成自定义词典的逻辑键
///
/// 词典以自身标识作为文件名，集中存放于该前缀目录下
String dictSyncKeyOf(String dictionaryId) =>
    '$kDictKeyPrefix$dictionaryId$kDictFileExtension';

/// 自定义主题在同步命名空间中的键前缀
const String kThemeKeyPrefix = 'theme/';

/// 自定义主题文件的扩展名
const String kThemeFileExtension = '.json';

/// 生成自定义主题的逻辑键
///
/// 主题以自身标识作为文件名，集中存放于该前缀目录下
String themeSyncKeyOf(String themeId) =>
    '$kThemeKeyPrefix$themeId$kThemeFileExtension';

/// 触发用户确认的同步影响面比例阈值
///
/// 一次同步需要处理的文件占本地文件总数的比例超过该值时，
/// 视为改动面过大，需要用户确认后再执行
const double kSyncImpactConfirmRatio = 0.3;

/// 触发影响面确认所需的最少文件数量
///
/// 本地内容较少时占比天然偏高，设置下限可避免小幅改动被反复要求确认
const int kSyncImpactMinItemCount = 20;

/// 本地逻辑文件
///
/// 表示一个参与同步的本地文件及其当前内容特征
class LocalSyncFile {
  /// 逻辑键（等于远端相对路径，统一使用正斜杠分隔）
  final String key;

  /// 本地文件的绝对路径
  final String localPath;

  /// 文件大小（字节）
  final int size;

  /// 文件最后修改时间
  final DateTime modifiedAt;

  /// 文件内容哈希（sha256 十六进制字符串）
  final String contentHash;

  const LocalSyncFile({
    required this.key,
    required this.localPath,
    required this.size,
    required this.modifiedAt,
    required this.contentHash,
  });
}

/// 远端逻辑文件
///
/// 表示远端服务器上的一个文件及其当前内容特征
class RemoteSyncFile {
  /// 逻辑键（相对远端同步目录的路径，统一使用正斜杠分隔）
  final String key;

  /// 服务端返回的 ETag（部分服务端可能为空）
  final String etag;

  /// 文件大小（字节）
  final int size;

  /// 文件最后修改时间（服务端可能不返回）
  final DateTime? modifiedAt;

  const RemoteSyncFile({
    required this.key,
    required this.etag,
    required this.size,
    this.modifiedAt,
  });

  /// 内容标识
  ///
  /// 优先使用服务端返回的 ETag；服务端未提供 ETag 时退化为「大小-修改时间」，
  /// 用于判断远端内容是否发生变化
  String get contentId => etag.isNotEmpty
      ? etag
      : '$size-${modifiedAt?.millisecondsSinceEpoch ?? 0}';
}

/// 同步基线记录
///
/// 记录某个逻辑文件在上一次同步完成时两端的状态，是三方比对的依据。
/// 同时充当哈希缓存：本地文件的大小与修改时间未变时，
/// 可直接复用 [localHash] 而无需重新计算文件哈希
class SyncBaselineRecord {
  /// 上次同步完成时本地文件的内容哈希
  String? localHash;

  /// 上次同步完成时本地文件的大小（字节）
  int? localSize;

  /// 上次同步完成时本地文件的修改时间（毫秒时间戳）
  int? localModifiedMs;

  /// 上次同步完成时远端文件的内容标识
  String? remoteContentId;

  /// 上次同步完成时间
  DateTime? syncedAt;

  /// 墓碑标记
  ///
  /// 为 true 时表示该文件的删除动作已完成同步，用于避免已删除文件被反复重建
  bool deleted = false;

  SyncBaselineRecord();

  /// 从 JSON 反序列化
  SyncBaselineRecord.fromJson(Map<String, dynamic> json)
    : localHash = json['localHash'] as String?,
      localSize = json['localSize'] as int?,
      localModifiedMs = json['localModifiedMs'] as int?,
      remoteContentId = json['remoteContentId'] as String?,
      syncedAt = json['syncedAt'] != null
          ? DateTime.tryParse(json['syncedAt'] as String)
          : null,
      deleted = json['deleted'] as bool? ?? false;

  /// 序列化为 JSON
  Map<String, dynamic> toJson() => {
    'localHash': localHash,
    'localSize': localSize,
    'localModifiedMs': localModifiedMs,
    'remoteContentId': remoteContentId,
    'syncedAt': syncedAt?.toIso8601String(),
    'deleted': deleted,
  };
}

/// 本地文件内容特征缓存项
///
/// 记录扫描时得到的内容哈希及其对应的大小与修改时间，文件未变化时
/// 可直接复用哈希，避免每次同步都重新读取全部文件内容而被反复计算。
/// 该缓存独立于同步基线：基线记录「上次同步完成时」的状态，
/// 扫描结果只能刷新缓存，不能改写基线，否则改动会被误判为已同步
class LocalHashCacheEntry {
  /// 文件内容哈希（sha256 十六进制字符串）
  final String hash;

  /// 文件大小（字节）
  final int size;

  /// 文件最后修改时间（毫秒时间戳）
  final int modifiedMs;

  const LocalHashCacheEntry({
    required this.hash,
    required this.size,
    required this.modifiedMs,
  });

  /// 从 JSON 反序列化
  LocalHashCacheEntry.fromJson(Map<String, dynamic> json)
    : hash = json['hash'] as String? ?? '',
      size = json['size'] as int? ?? 0,
      modifiedMs = json['modifiedMs'] as int? ?? 0;

  /// 序列化为 JSON
  Map<String, dynamic> toJson() => {
    'hash': hash,
    'size': size,
    'modifiedMs': modifiedMs,
  };

  /// 文件最后修改时间
  DateTime get modifiedAt => DateTime.fromMillisecondsSinceEpoch(modifiedMs);

  /// 判断文件当前的大小与修改时间是否与缓存记录一致
  ///
  /// 一致说明内容未被改动，可直接沿用缓存中的哈希
  bool matches({required int size, required DateTime modifiedAt}) =>
      this.size == size &&
      modifiedMs == modifiedAt.millisecondsSinceEpoch;
}

/// 同步动作
///
/// 描述计划层针对单个逻辑文件给出的处理方式。文件层通常不做删除决策，
/// 因为「文件缺失」无法区分被删除、尚未下载与本地丢失三种情况；
/// 仅由设定项派生的伴生文件在明确被删除时使用 [deleteRemote]。
enum SyncAction {
  /// 上传本地文件到远端
  upload,

  /// 从远端下载文件覆盖本地
  download,

  /// 两端都存在无法自动合并的修改，保留双份
  keepBoth,

  /// 删除远端已失去本地对应内容的伴生文件或备注图片
  ///
  /// 仅用于可从设定项内容重新派生的关键词、关联、备注等伴生文件及备注图片，
  /// 避免本地删除后旧副本在下次同步被重新下载
  deleteRemote,
}

/// 同步计划项
///
/// 描述针对一个逻辑文件需要执行的动作
class SyncPlanItem {
  /// 逻辑键
  final String key;

  /// 需要执行的动作
  final SyncAction action;

  /// 当前的本地文件（本地不存在时为 null）
  final LocalSyncFile? local;

  /// 当前的远端文件（远端不存在时为 null）
  final RemoteSyncFile? remote;

  const SyncPlanItem({
    required this.key,
    required this.action,
    this.local,
    this.remote,
  });
}

/// 同步计划
///
/// 承载一次比对得出的全部待执行动作，只包含需要处理的项目，跳过项不会出现在列表中
class SyncPlan {
  /// 待执行的动作清单
  final List<SyncPlanItem> items;

  const SyncPlan(this.items);

  /// 待上传的文件数量
  int get uploadCount => _countOf(SyncAction.upload);

  /// 待下载的文件数量
  int get downloadCount => _countOf(SyncAction.download);

  /// 需要保留双份的冲突数量
  int get conflictCount => _countOf(SyncAction.keepBoth);

  /// 待清理的远端伴生文件数量
  int get deleteCount => _countOf(SyncAction.deleteRemote);

  /// 待处理项目总数
  int get totalCount => items.length;

  /// 是否存在待处理的项目
  bool get hasChanges => items.isNotEmpty;

  /// 取出指定动作的全部计划项
  ///
  /// 供同步预演按动作分组展示，让用户在真正传输前看清会动到哪些文件
  List<SyncPlanItem> itemsOf(SyncAction action) =>
      items.where((item) => item.action == action).toList(growable: false);

  /// 取出指定动作的计划项，最多 [limit] 条
  ///
  /// 预演面板只需展示少量样本，剩下的用数量概括即可，
  /// 避免一次列出上百条把界面撑爆
  List<SyncPlanItem> previewOf(SyncAction action, {int limit = 6}) =>
      itemsOf(action).take(limit).toList(growable: false);

  /// 统计指定动作的项目数量
  int _countOf(SyncAction action) =>
      items.where((item) => item.action == action).length;
}

/// 同步风险预检结果
///
/// 描述一次同步在真正传输文件之前的影响面，用于决定是否需要用户确认。
/// 首次同步与改动面过大的同步都属于高风险操作，误操作可能造成大量上传或下载
class SyncRiskAssessment {
  /// 是否为首次同步（本机尚无任何同步基线）
  final bool isFirstSync;

  /// 本次待处理的计划项数量
  final int planItemCount;

  /// 本地逻辑文件总数
  final int localFileCount;

  /// 待上传的文件数量
  final int uploadCount;

  /// 待下载的文件数量
  final int downloadCount;

  /// 需要保留双份的冲突数量
  final int conflictCount;

  /// 本次将删除的远端书籍正文目录数量
  final int deletedBookDirCount;

  const SyncRiskAssessment({
    required this.isFirstSync,
    required this.planItemCount,
    required this.localFileCount,
    this.uploadCount = 0,
    this.downloadCount = 0,
    this.conflictCount = 0,
    this.deletedBookDirCount = 0,
  });

  /// 受影响文件占本地文件总数的比例
  ///
  /// 本地尚无文件时，只要存在待处理内容即视为全部受影响
  double get impactRatio {
    if (localFileCount == 0) return planItemCount > 0 ? 1 : 0;
    return planItemCount / localFileCount;
  }

  /// 影响面比例对应的百分比整数
  int get impactPercent => (impactRatio * 100).round();

  /// 是否需要用户确认后才执行
  ///
  /// 删除云端书籍正文目录属于不可逆操作，无论改动面大小都必须确认。
  /// 首次同步与本地尚无正文时只做双向补齐：冲突保留双份、不做任何删除，
  /// 因此不纳入确认范围。自动同步与退出同步拿不到用户确认，
  /// 若在首次同步时强制确认，正文会被永久阻断，云端只留下元数据而没有章节与封面
  bool get needsConfirmation {
    if (deletedBookDirCount > 0) return true;
    if (planItemCount == 0) return false;
    if (isFirstSync || localFileCount == 0) return false;
    return planItemCount >= kSyncImpactMinItemCount &&
        impactRatio > kSyncImpactConfirmRatio;
  }

  /// 待处理内容的简要描述，例如「上传 3 个，下载 1 个」
  String get changeSummary {
    final parts = <String>[];
    if (uploadCount > 0) parts.add('上传 $uploadCount 个');
    if (downloadCount > 0) parts.add('下载 $downloadCount 个');
    if (conflictCount > 0) parts.add('保留双份 $conflictCount 个');
    if (deletedBookDirCount > 0) parts.add('删除云端书籍目录 $deletedBookDirCount 个');
    return parts.isEmpty ? '无待处理内容' : parts.join('，');
  }

  /// 高风险原因的描述，null 表示本次同步无需确认
  String? get reason {
    if (deletedBookDirCount > 0) {
      return '本次同步会删除 $deletedBookDirCount 本书在云端的正文目录（$changeSummary）';
    }
    if (isFirstSync) {
      return '本机尚未同步过，本次会把本地内容与云端进行首次合并（$changeSummary）';
    }
    return '本次需要处理 $planItemCount 个文件，约占本地内容的 $impactPercent%（$changeSummary）';
  }
}

/// 同步冲突副本
///
/// 描述一次同步中为本机版本另存出的副本及其对应的正式文件。
/// 处理冲突时既要读取副本内容，也要读回正式文件内容，因此两者成对保留
class SyncConflictCopy {
  /// 冲突副本的绝对路径
  final String copyPath;

  /// 副本对应的正式文件绝对路径
  final String originalPath;

  const SyncConflictCopy({required this.copyPath, required this.originalPath});
}

/// 单个计划项的执行结果
class SyncOutcome {
  /// 逻辑键
  final String key;

  /// 执行的动作
  final SyncAction action;

  /// 是否执行成功
  final bool success;

  /// 附加说明（失败时为错误原因）
  final String? message;

  /// 是否因服务端请求频率限制而失败
  final bool rateLimited;

  /// 本次执行中另存出的冲突副本
  final List<SyncConflictCopy> conflictCopies;

  const SyncOutcome({
    required this.key,
    required this.action,
    required this.success,
    this.message,
    this.rateLimited = false,
    this.conflictCopies = const [],
  });
}

/// 一次同步的执行汇总
class SyncSummary {
  /// 各计划项的执行结果
  final List<SyncOutcome> outcomes;

  /// 因服务端限流或用户主动中止而提前停下时未处理的项目数量
  ///
  /// 这些项目在下次同步时会被重新纳入，不会丢失
  final int abortedCount;

  /// 因服务端限流或用户主动中止而提前停下时未处理的项目键
  ///
  /// 与 [abortedCount] 一起记录：数量用于结论与提示文案，
  /// 具体是哪些文件则留给用户事后核对，不必等下一次同步再猜
  final List<String> abortedKeys;

  /// 元数据写回本地的实体数量
  final int metadataUpsertCount;

  /// 元数据从本地移除的实体数量
  final int metadataRemovalCount;

  /// 从远端读取到的元数据文件数量
  final int metadataRemoteFileCount;

  /// 元数据快照缓存命中次数（本次同步省下的下载请求数）
  final int metadataCacheHitCount;

  /// 元数据快照缓存未命中次数（本次仍需下载的元数据文件数）
  final int metadataCacheMissCount;

  /// 清理掉的已删除书籍正文目录数量
  final int deletedBookDirCount;

  /// 是否因用户未确认而中止了正文传输
  final bool cancelled;

  /// 本次同步的风险预检结果（未经过预检时为 null）
  final SyncRiskAssessment? risk;

  /// 完整性校验中未能在远端确认的已上传文件数量
  ///
  /// 为 0 表示本轮上传的文件都已确认在远端就位
  final int integrityIssueCount;

  /// 完整性校验中未能在远端确认的文件键
  ///
  /// 保留前若干项用于提示文案，便于直接定位是哪些文件没写进去
  final List<String> integrityMissingKeys;

  const SyncSummary({
    required this.outcomes,
    this.abortedCount = 0,
    this.abortedKeys = const [],
    this.metadataUpsertCount = 0,
    this.metadataRemovalCount = 0,
    this.metadataRemoteFileCount = 0,
    this.metadataCacheHitCount = 0,
    this.metadataCacheMissCount = 0,
    this.deletedBookDirCount = 0,
    this.cancelled = false,
    this.risk,
    this.integrityIssueCount = 0,
    this.integrityMissingKeys = const [],
  });

  /// 执行成功的数量
  int get doneCount => outcomes.where((outcome) => outcome.success).length;

  /// 执行失败的数量
  int get failedCount => outcomes.length - doneCount;

  /// 执行失败的结果列表
  List<SyncOutcome> get failures =>
      outcomes.where((outcome) => !outcome.success).toList();

  /// 保留双份的冲突数量
  ///
  /// 按实际另存出的副本计数，而不是按计划项数量：两端内容比对一致时不会写出
  /// 副本，只补写同步基线。此前按计划项数统计，一旦基线缺失（例如上一轮上传
  /// 结果未登记）就会把"重新核对一遍"报成"保留双份 N 个"，让人以为凭空多出
  /// N 份文件，实际磁盘上一份都没有
  int get conflictCount => conflictCopies.length;

  /// 另存出的冲突副本清单
  ///
  /// 包含两端同时修改产生的副本，以及下载归档包补齐缺失章节时为保留本地修改而写出的副本
  List<SyncConflictCopy> get conflictCopies => [
    for (final outcome in outcomes)
      if (outcome.success) ...outcome.conflictCopies,
  ];

  /// 是否存在需要处理的项目
  bool get hasChanges =>
      outcomes.isNotEmpty ||
      abortedCount > 0 ||
      metadataUpsertCount > 0 ||
      metadataRemovalCount > 0 ||
      deletedBookDirCount > 0;

  /// 统计指定动作已成功的数量
  int countOf(SyncAction action) => outcomes
      .where((outcome) => outcome.success && outcome.action == action)
      .length;
}

/// 同步进度
///
/// 描述正文文件同步的推进情况，用于向界面反馈当前的同步位置
class SyncProgress {
  /// 已处理的文件数量
  final int done;

  /// 需要处理的文件总数
  final int total;

  /// 当前文件已传输的字节数，尚未开始传输时为 0
  final int transferredBytes;

  /// 当前文件的总字节数，未知时为 0（例如目录级操作）
  final int totalBytes;

  const SyncProgress({
    required this.done,
    required this.total,
    this.transferredBytes = 0,
    this.totalBytes = 0,
  });

  /// 是否有可展示的字节级进度
  bool get hasByteProgress => totalBytes > 0;

  /// 当前文件的完成比例，无法判断时为 null
  double? get fraction =>
      hasByteProgress ? transferredBytes / totalBytes : null;
}

/// 一次同步的触发来源
///
/// 历史里只记时间、结论与计数时，用户看到连着一整排「未完成」会先怀疑
/// 是不是自己反复点了同步；反过来，定时器跑出来的一轮慢同步也容易被
/// 当成手动操作。来源与耗时都是「这一轮是怎么跑起来的」的一部分，
/// 只有落盘之后，事后翻记录才分得清该查定时器还是查自己那次点击
enum SyncTrigger {
  /// 用户点「立即同步」
  manual('手动'),

  /// 完整性校验里选择从云端恢复，关闭对话框后补跑的一轮
  afterRepair('手动（修复后重同步）'),

  /// 周期定时器到点触发
  scheduled('自动（到达同步间隔）'),

  /// 后台停留超过间隔，回到前台补的一轮
  foregroundResume('自动（回前台补同步）'),

  /// 限流冷却结束，补跑冷却期被暂缓的那一轮
  cooldownResume('自动（冷却结束补同步）'),

  /// 应用启动后的补同步
  startup('自动（启动补同步）'),

  /// 自动同步失败后的短延时重试
  autoRetry('自动（失败后重试）'),

  /// 打开书籍前为了拿到云端最新内容而同步
  beforeOpenBook('自动（打开书籍前）'),

  /// 旧版本报告没有记录这一项
  unknown('未记录');

  const SyncTrigger(this.label);

  /// 展示给用户的来源说明
  final String label;

  /// 是否由用户主动发起
  ///
  /// 自动与手动要分开看：自动轮次出现的失败更可能是网络或配额问题，
  /// 手动轮次则要先排除用户当场点得太频繁
  bool get isManual => this == manual || this == afterRepair;
}

/// 一次同步的结果报告
///
/// 与 [SyncSummary] 不同，这里只保留跨重启仍有意义的聚合信息：逐文件的执行结果
/// 会随同步次数不断增加，不适合长期留在配置里。报告落盘之后，设置页即便在应用
/// 重启之后也能说清上次同步到底发生了什么，而不是只剩一个时间点
class SyncReport {
  /// 本次同步的触发来源
  ///
  /// 与时间、结论一起落盘：历史条目要说清这一轮是定时器跑的，
  /// 还是用户自己点的
  final SyncTrigger trigger;

  /// 本次同步的实际耗时
  ///
  /// 从进入同步流程算到结果落地。为空表示旧版本报告没有记录这一项，
  /// 界面按「耗时未知」处理，不要用 0 秒冒充
  final Duration? elapsed;

  /// 同步结束时间
  final DateTime finishedAt;

  /// 是否完整成功（有失败、被限流中止、风险未确认都不算成功）
  final bool success;

  /// 是否因风险预检未获确认而中止
  final bool cancelled;

  /// 本轮是否被服务端限流
  final bool rateLimited;

  /// 上传成功的文件数量
  final int uploadCount;

  /// 下载成功的文件数量
  final int downloadCount;

  /// 清理掉的远端伴生文件数量
  final int deleteRemoteCount;

  /// 另存出的冲突副本数量
  final int conflictCount;

  /// 执行失败的文件数量
  final int failedCount;

  /// 因限流没轮到、待下次同步的项目数量
  final int abortedCount;

  /// 因限流没轮到的项目键，界面上统一叫「待下次同步」（仅保留前若干项）
  ///
  /// 只记键不记原因：没轮到不是失败，用户需要的是「轮到哪几个了」，
  /// 这些文件下次同步会自动重新纳入
  final List<String> abortedKeys;

  /// 完整性校验未通过的上传文件数量
  final int integrityIssueCount;

  /// 完整性校验未通过的文件键（仅保留前若干项）
  final List<String> integrityMissingKeys;

  /// 本次另存出的冲突副本路径（仅保留前若干项）
  ///
  /// 只记副本落地的完整路径：用户真正关心的是「多出来的那份在哪」，
  /// 记下它才能自己去核对或清理
  final List<String> conflictCopyPaths;

  /// 本次另存出的冲突副本，成对保留副本位置与原文件位置（仅保留前若干项）
  ///
  /// 报告会随配置落盘，重启之后用户再想处理这些副本时，
  /// 只有副本路径是不够的：用副本替换当前文件必须知道正式文件在哪
  final List<SyncConflictCopy> conflictCopies;

  /// 失败明细（仅保留前若干项，便于在界面上直接定位是哪些文件）
  final List<SyncReportFailure> failures;

  /// 展示给用户的完整结果文案
  final String message;

  /// 单项明细最多保留的条数
  static const int maxDetailCount = 8;

  const SyncReport({
    required this.finishedAt,
    required this.success,
    required this.message,
    this.trigger = SyncTrigger.unknown,
    this.elapsed,
    this.cancelled = false,
    this.rateLimited = false,
    this.uploadCount = 0,
    this.downloadCount = 0,
    this.deleteRemoteCount = 0,
    this.conflictCount = 0,
    this.failedCount = 0,
    this.abortedCount = 0,
    this.abortedKeys = const [],
    this.integrityIssueCount = 0,
    this.integrityMissingKeys = const [],
    this.conflictCopyPaths = const [],
    this.conflictCopies = const [],
    this.failures = const [],
  });

  /// 由一次同步的汇总结果构建报告
  factory SyncReport.fromSummary(
    SyncSummary summary, {
    required String message,
    required bool rateLimited,
    SyncTrigger trigger = SyncTrigger.unknown,
    Duration? elapsed,
    DateTime? finishedAt,
  }) {
    return SyncReport(
      finishedAt: finishedAt ?? DateTime.now(),
      trigger: trigger,
      elapsed: elapsed,
      // 上传说成功但云端查不到文件时，内容其实并没有落地，
      // 这种完整性未确认同样不能算成功
      success:
          !summary.cancelled &&
          summary.failedCount == 0 &&
          summary.abortedCount == 0 &&
          summary.integrityIssueCount == 0,
      message: message,
      cancelled: summary.cancelled,
      rateLimited: rateLimited,
      uploadCount: summary.countOf(SyncAction.upload),
      downloadCount: summary.countOf(SyncAction.download),
      deleteRemoteCount: summary.countOf(SyncAction.deleteRemote),
      conflictCount: summary.conflictCount,
      failedCount: summary.failedCount,
      abortedCount: summary.abortedCount,
      abortedKeys: summary.abortedKeys
          .take(maxDetailCount)
          .toList(growable: false),
      integrityIssueCount: summary.integrityIssueCount,
      integrityMissingKeys: summary.integrityMissingKeys
          .take(maxDetailCount)
          .toList(growable: false),
      // 冲突副本只留路径：数量已经在 conflictCount 里体现，
      // 这里补充的是「多出来的文件具体在哪」，方便用户自行核对
      conflictCopyPaths: summary.conflictCopies
          .take(maxDetailCount)
          .map((copy) => copy.copyPath)
          .toList(growable: false),
      // 成对保留：路径列表只负责展示，处理冲突时要靠这一对读写文件
      conflictCopies: summary.conflictCopies
          .take(maxDetailCount)
          .toList(growable: false),
      failures: [
        for (final outcome in summary.failures.take(maxDetailCount))
          SyncReportFailure(
            key: outcome.key,
            action: outcome.action,
            message: outcome.message ?? '未知原因',
            rateLimited: outcome.rateLimited,
          ),
      ],
    );
  }

  /// 由一次异常退出构建报告
  ///
  /// 同步在拿到汇总结果之前就中断时使用，只有原因与限流标记可记录
  factory SyncReport.failure({
    required String message,
    bool rateLimited = false,
    SyncTrigger trigger = SyncTrigger.unknown,
    Duration? elapsed,
    DateTime? finishedAt,
  }) {
    return SyncReport(
      finishedAt: finishedAt ?? DateTime.now(),
      trigger: trigger,
      elapsed: elapsed,
      success: false,
      message: message,
      rateLimited: rateLimited,
    );
  }

  /// 去掉用户已经处理掉的冲突副本
  ///
  /// 报告记的是「上次同步发生了什么」，但冲突副本是留给用户收尾的待办：
  /// 处理掉一份，剩余的份数与位置就要跟着减少，否则设置页会一直提示
  /// 同一批已经确认过的文件，用户也就不会再认真看这一行
  ///
  /// [handledCopyPaths] 已处理掉的副本路径；没有命中任何一项时原样返回，
  /// 避免无谓地重写配置文件
  SyncReport withoutConflicts(Iterable<String> handledCopyPaths) {
    final handled = handledCopyPaths.toSet();
    if (handled.isEmpty) return this;

    final remainingCopies = [
      for (final copy in conflictCopies)
        if (!handled.contains(copy.copyPath)) copy,
    ];
    final remainingPaths = [
      for (final path in conflictCopyPaths)
        if (!handled.contains(path)) path,
    ];
    if (remainingCopies.length == conflictCopies.length &&
        remainingPaths.length == conflictCopyPaths.length) {
      return this;
    }

    return SyncReport(
      finishedAt: finishedAt,
      success: success,
      message: message,
      trigger: trigger,
      elapsed: elapsed,
      cancelled: cancelled,
      rateLimited: rateLimited,
      uploadCount: uploadCount,
      downloadCount: downloadCount,
      deleteRemoteCount: deleteRemoteCount,
      // 份数按还剩多少份算：旧报告可能只有路径没有成对明细，
      // 两种来源取实际剩下的那个
      conflictCount: remainingCopies.isNotEmpty
          ? remainingCopies.length
          : remainingPaths.length,
      failedCount: failedCount,
      abortedCount: abortedCount,
      integrityIssueCount: integrityIssueCount,
      integrityMissingKeys: integrityMissingKeys,
      conflictCopyPaths: remainingPaths,
      conflictCopies: remainingCopies.isEmpty
          ? const <SyncConflictCopy>[]
          : remainingCopies,
      failures: failures,
    );
  }

  /// 只保留磁盘上确实还存在的冲突副本
  ///
  /// 副本会被跨轮接手：用户把副本删掉、或已经用它替换回正式文件之后，路径若继续
  /// 留在报告里，份数就会一轮轮只增不减，设置页长期挂着点开也找不到的条目。
  /// 因此接手前先按文件实存情况收敛一次，避免报告与实际磁盘脱节
  SyncReport withExistingConflictCopies() {
    if (conflictCopies.isEmpty && conflictCopyPaths.isEmpty) return this;
    bool alive(String path) {
      try {
        return File(path).existsSync();
      } catch (_) {
        // 路径非法或所在卷暂不可读时按不存在处理：
        // 宁可少报一条副本，也不要长期虚报一份处理不了的文件
        return false;
      }
    }

    final keptCopies = [
      for (final copy in conflictCopies)
        if (alive(copy.copyPath)) copy,
    ];
    final keptPaths = <String>{
      for (final path in conflictCopyPaths)
        if (alive(path)) path,
      for (final copy in keptCopies) copy.copyPath,
    }.toList(growable: false);
    // 按内容判断是否真的发生了收敛：只比条数会漏判——一份副本失效的同时，
    // 成对明细里又补进一条原路径列表没有的副本时，条数相等却并不等价，
    // 失效路径会继续留在报告里，份数却已被算成收敛后的值，两者从此对不上
    final keptPathSet = keptPaths.toSet();
    final keptCopyPathSet = {for (final copy in keptCopies) copy.copyPath};
    final unchanged =
        keptCopies.length == conflictCopies.length &&
        keptPaths.length == conflictCopyPaths.length &&
        keptPathSet.containsAll(conflictCopyPaths) &&
        keptCopyPathSet.containsAll(
          conflictCopies.map((copy) => copy.copyPath),
        );
    if (unchanged) {
      return this;
    }
    return _copyWith(
      // 份数按收敛后的实际条数算，路径列表与成对明细保持同一批副本
      conflictCount: keptCopies.isNotEmpty
          ? keptCopies.length
          : keptPaths.length,
      conflictCopyPaths: keptPaths,
      conflictCopies: keptCopies,
    );
  }

  /// 把上一份报告里还没收尾的冲突副本接手到本轮结果里
  ///
  /// 报告是整份覆盖写的：新一轮同步一结束，上一次的结果就被换掉，上一轮还没
  /// 处理完的副本虽然文件还躺在磁盘上，却再没有入口能把它们替换回正式文件。
  /// 副本是磁盘上真实多出来的文件，不能跟着报告换代一起消失，因此新报告要
  /// 把上一份里用户还没勾销的副本接着记下去
  ///
  /// [previous] 应是用户已经勾销过的手头报告（见 [withoutConflicts]），
  /// 其中剩下的就是还没处理的副本。本轮已经出现过的副本按路径跳过，避免同一
  /// 份副本因为连续两轮都冲突而被记两遍；旧配置只有裸路径、没有成对明细时，
  /// 路径照样接手，只是少了「用副本替换」的入口
  SyncReport withCarriedConflicts(SyncReport previous) {
    final knownPaths = <String>{
      ...conflictCopyPaths,
      for (final copy in conflictCopies) copy.copyPath,
    };
    // Set.add 返回是否真的插进去了，顺带完成去重
    final carriedCopies = <SyncConflictCopy>[
      for (final copy in previous.conflictCopies)
        if (knownPaths.add(copy.copyPath)) copy,
    ];
    final carriedPaths = <String>[
      for (final path in previous.conflictCopyPaths)
        if (knownPaths.add(path)) path,
    ];
    if (carriedCopies.isEmpty && carriedPaths.isEmpty) return this;

    // 两份列表已按路径去重、互不重叠，条数相加就是接手过来的份数。
    // 旧报告里超出明细上限、没能记下路径的那几份无从点起，不并入计数：
    // 宁可少报，也不要出现「还有 12 份」却只列得出 3 份的局面
    final carriedCount = carriedCopies.length + carriedPaths.length;
    final mergedCopies = [...carriedCopies, ...conflictCopies];
    // 展示用的是路径列表，处理用的是成对明细，两边都补齐同一批副本，
    // 否则「份数」与「列出来的路径条数」会对不上，溢出提示也跟着算错
    final mergedPaths = <String>{
      ...carriedPaths,
      ...conflictCopyPaths,
      for (final copy in mergedCopies) copy.copyPath,
    }.toList(growable: false);
    return _copyWith(
      conflictCount: conflictCount + carriedCount,
      conflictCopyPaths: mergedPaths,
      conflictCopies: mergedCopies,
    );
  }

  /// 去掉用户已经确认过的失败条目
  ///
  /// 失败明细同样是留给用户收尾的记录：原因已经自己排查掉、或者
  /// 准备等下次同步再看的条目，不该每次都占着位置。这里只改动明细与
  /// 计数，[success] 保持原值——那次同步确实没有完整成功，不能因为
  /// 用户点了「已处理」就把历史结论改成成功
  SyncReport withoutFailures(Iterable<String> failureKeys) {
    final keys = failureKeys.toSet();
    if (keys.isEmpty || failures.isEmpty) return this;

    final remaining = [
      for (final failure in failures)
        if (!keys.contains(failure.key)) failure,
    ];
    if (remaining.length == failures.length) return this;

    return _copyWith(failures: remaining, failedCount: remaining.length);
  }

  /// 去掉用户已经确认过的「未能在云端确认」条目
  ///
  /// 与 [withoutFailures] 同理：条目由用户自己核对后勾销，
  /// 计数跟着剩下的条目走
  SyncReport withoutIntegrityIssues(Iterable<String> keys) {
    final target = keys.toSet();
    if (target.isEmpty || integrityMissingKeys.isEmpty) return this;

    final remaining = [
      for (final key in integrityMissingKeys)
        if (!target.contains(key)) key,
    ];
    if (remaining.length == integrityMissingKeys.length) return this;

    return _copyWith(
      integrityMissingKeys: remaining,
      integrityIssueCount: remaining.length,
    );
  }

  /// 去掉用户已经确认过的「待下次同步」待办
  ///
  /// 因限流没轮到的文件不是失败，只是排到了下次；用户看过这一批之后
  /// 就没有必要每次都列出来。明细只留了前若干项，数量却是整批的，
  /// 因此按实际勾掉的条数递减，避免把剩余数算成 0
  SyncReport withoutAborted(Iterable<String> keys) {
    final target = keys.toSet();
    if (target.isEmpty || abortedKeys.isEmpty) return this;

    final remaining = [
      for (final key in abortedKeys)
        if (!target.contains(key)) key,
    ];
    final removed = abortedKeys.length - remaining.length;
    if (removed == 0) return this;

    return _copyWith(
      abortedKeys: remaining,
      abortedCount: abortedCount > removed ? abortedCount - removed : 0,
    );
  }

  /// 复制一份报告并替换指定字段
  ///
  /// 明细消减只影响自己那一段，其余统计与结论原样带走；
  /// 集中在一处改，避免每加一种可消减明细就复制一遍全部字段
  SyncReport _copyWith({
    int? conflictCount,
    int? failedCount,
    int? abortedCount,
    List<String>? abortedKeys,
    int? integrityIssueCount,
    List<String>? integrityMissingKeys,
    List<String>? conflictCopyPaths,
    List<SyncConflictCopy>? conflictCopies,
    List<SyncReportFailure>? failures,
  }) {
    return SyncReport(
      finishedAt: finishedAt,
      success: success,
      message: message,
      trigger: trigger,
      elapsed: elapsed,
      cancelled: cancelled,
      rateLimited: rateLimited,
      uploadCount: uploadCount,
      downloadCount: downloadCount,
      deleteRemoteCount: deleteRemoteCount,
      conflictCount: conflictCount ?? this.conflictCount,
      failedCount: failedCount ?? this.failedCount,
      abortedCount: abortedCount ?? this.abortedCount,
      abortedKeys: abortedKeys ?? this.abortedKeys,
      integrityIssueCount: integrityIssueCount ?? this.integrityIssueCount,
      integrityMissingKeys:
          integrityMissingKeys ?? this.integrityMissingKeys,
      conflictCopyPaths: conflictCopyPaths ?? this.conflictCopyPaths,
      conflictCopies: conflictCopies ?? this.conflictCopies,
      failures: failures ?? this.failures,
    );
  }

  /// 是否还有值得展开给用户看的明细
  ///
  /// 计数还在、明细却被勾完或按 [maxDetailCount] 截断时也要能展开：
  /// 否则摘要行显示「待下次同步 12 个」却点不进去，用户找不到这 12 项
  bool get hasDetails =>
      failures.isNotEmpty ||
      integrityMissingKeys.isNotEmpty ||
      abortedKeys.isNotEmpty ||
      conflictCopyPaths.isNotEmpty ||
      failedCount > 0 ||
      abortedCount > 0 ||
      integrityIssueCount > 0 ||
      conflictCount > 0;

  Map<String, dynamic> toJson() => {
    'finishedAt': finishedAt.toIso8601String(),
    // 来源按枚举名落盘：文案改动不该让历史读不出旧记录
    'trigger': trigger.name,
    'elapsedMs': elapsed?.inMilliseconds,
    'success': success,
    'cancelled': cancelled,
    'rateLimited': rateLimited,
    'uploadCount': uploadCount,
    'downloadCount': downloadCount,
    'deleteRemoteCount': deleteRemoteCount,
    'conflictCount': conflictCount,
    'failedCount': failedCount,
    'abortedCount': abortedCount,
    'abortedKeys': abortedKeys,
    'integrityIssueCount': integrityIssueCount,
    'integrityMissingKeys': integrityMissingKeys,
    'conflictCopyPaths': conflictCopyPaths,
    'conflictCopies': [
      for (final copy in conflictCopies)
        {'copyPath': copy.copyPath, 'originalPath': copy.originalPath},
    ],
    'failures': failures.map((failure) => failure.toJson()).toList(),
    'message': message,
  };

  /// 从配置中还原报告
  ///
  /// 缺字段或类型不符时按默认值处理：单个字段脏掉不该让整份配置读不出来
  factory SyncReport.fromJson(Map<String, dynamic> json) {
    final rawFinishedAt = json['finishedAt'];
    final parsedFinishedAt = rawFinishedAt is String
        ? DateTime.tryParse(rawFinishedAt)
        : null;

    final rawAbortedKeys = json['abortedKeys'];
    final rawMissingKeys = json['integrityMissingKeys'];
    final rawConflictCopies = json['conflictCopyPaths'];
    final rawConflictPairs = json['conflictCopies'];
    final rawFailures = json['failures'];

    return SyncReport(
      finishedAt: parsedFinishedAt ?? DateTime.now(),
      trigger: _readSyncTrigger(json['trigger']),
      elapsed: _readReportElapsed(json['elapsedMs']),
      success: json['success'] == true,
      cancelled: json['cancelled'] == true,
      rateLimited: json['rateLimited'] == true,
      uploadCount: _readReportInt(json['uploadCount']),
      downloadCount: _readReportInt(json['downloadCount']),
      deleteRemoteCount: _readReportInt(json['deleteRemoteCount']),
      conflictCount: _readReportInt(json['conflictCount']),
      failedCount: _readReportInt(json['failedCount']),
      abortedCount: _readReportInt(json['abortedCount']),
      // 旧版本配置没有这个字段，缺失时按空列表处理
      abortedKeys: rawAbortedKeys is List
          ? rawAbortedKeys.whereType<String>().toList(growable: false)
          : const [],
      integrityIssueCount: _readReportInt(json['integrityIssueCount']),
      integrityMissingKeys: rawMissingKeys is List
          ? rawMissingKeys.whereType<String>().toList(growable: false)
          : const [],
      // 旧版本配置没有这个字段，缺失时按空列表处理即可
      conflictCopyPaths: rawConflictCopies is List
          ? rawConflictCopies.whereType<String>().toList(growable: false)
          : const [],
      conflictCopies: _readReportConflictCopies(
        rawConflictPairs,
        rawConflictCopies,
      ),
      failures: rawFailures is List
          ? [
              for (final raw in rawFailures)
                if (raw is Map<String, dynamic>)
                  SyncReportFailure.fromJson(raw),
            ]
          : const [],
      message: json['message'] is String ? json['message'] as String : '',
    );
  }
}

/// 还原同步报告里的触发来源
///
/// 旧版本配置没有这个字段，未知取值也一并按「未记录」处理：
/// 猜一个来源比留空更误导人
SyncTrigger _readSyncTrigger(Object? value) {
  if (value is String) {
    for (final trigger in SyncTrigger.values) {
      if (trigger.name == value) return trigger;
    }
  }
  return SyncTrigger.unknown;
}

/// 还原同步报告里的耗时
///
/// 缺失或不是数字时返回 null，交给界面显示「耗时未知」；
/// 0 是合法取值（一轮几乎没有改动），不能和缺失混为一谈
Duration? _readReportElapsed(Object? value) {
  if (value is int) return Duration(milliseconds: value);
  if (value is num) return Duration(milliseconds: value.toInt());
  return null;
}

/// 还原同步报告里的冲突副本
///
/// 优先读成对保存的字段；旧版本配置只有副本路径，按副本命名规则把原文件
/// 位置反解出来，反解不出来的项直接丢弃：宁可少一条可操作入口，
/// 也不能让「用副本替换当前文件」落到错误的路径上
List<SyncConflictCopy> _readReportConflictCopies(
  Object? rawPairs,
  Object? rawPaths,
) {
  if (rawPairs is List) {
    final parsed = <SyncConflictCopy>[];
    for (final raw in rawPairs) {
      if (raw is! Map) continue;
      final copyPath = raw['copyPath'];
      final originalPath = raw['originalPath'];
      if (copyPath is String &&
          copyPath.isNotEmpty &&
          originalPath is String &&
          originalPath.isNotEmpty) {
        parsed.add(
          SyncConflictCopy(copyPath: copyPath, originalPath: originalPath),
        );
      }
    }
    if (parsed.isNotEmpty) return List.unmodifiable(parsed);
  }

  if (rawPaths is List) {
    final restored = <SyncConflictCopy>[];
    for (final raw in rawPaths.whereType<String>()) {
      final originalPath = _originalPathOfConflictCopy(raw);
      if (originalPath == null) continue;
      restored.add(
        SyncConflictCopy(copyPath: raw, originalPath: originalPath),
      );
    }
    return List.unmodifiable(restored);
  }
  return const [];
}

/// 由冲突副本路径还原正式文件路径
///
/// 副本命名为「原文件名(冲突-设备名-时间).扩展名」，与源文件同目录，
/// 因此去掉中间这段括号即为正式文件；找不到标记时返回 null
String? _originalPathOfConflictCopy(String copyPath) {
  const marker = '(冲突-';
  final start = copyPath.lastIndexOf(marker);
  if (start <= 0) return null;
  // 副本名形如「原名(冲突-设备名-时间)扩展名」。设备名取自系统主机名，
  // 可能自带括号（如「Galaxy (5G)」），因此必须取最后一个右括号：
  // 取第一个会把设备名的括号当成分隔符，反解出一条并不存在的路径，
  // 用户点「用副本替换」时就把内容写到了错误位置
  final end = copyPath.lastIndexOf(')');
  if (end <= start) return null;
  return copyPath.substring(0, start) + copyPath.substring(end + 1);
}

/// 同步报告中记录的单条失败明细
class SyncReportFailure {
  /// 逻辑键
  final String key;

  /// 计划执行的动作
  final SyncAction action;

  /// 失败原因
  final String message;

  /// 该条失败是否由服务端限流导致
  final bool rateLimited;

  const SyncReportFailure({
    required this.key,
    required this.action,
    required this.message,
    this.rateLimited = false,
  });

  Map<String, dynamic> toJson() => {
    'key': key,
    'action': action.name,
    'message': message,
    'rateLimited': rateLimited,
  };

  factory SyncReportFailure.fromJson(Map<String, dynamic> json) {
    final rawAction = json['action'];
    final action = SyncAction.values.firstWhere(
      (value) => value.name == rawAction,
      orElse: () => SyncAction.upload,
    );
    return SyncReportFailure(
      key: json['key'] is String ? json['key'] as String : '',
      action: action,
      message: json['message'] is String ? json['message'] as String : '未知原因',
      rateLimited: json['rateLimited'] == true,
    );
  }
}

/// 同步预演结果
///
/// 预演只做比对并列清单，不传输也不删除任何文件；
/// 界面据此在真正同步前把「将动到哪些文件」摊开给用户确认
class SyncPreviewResult {
  /// 是否成功完成比对
  final bool success;

  /// 比对得出的计划，失败时为 null
  final SyncPlan? plan;

  /// 展示给用户的一句话结论
  final String message;

  const SyncPreviewResult._({
    required this.success,
    required this.message,
    this.plan,
  });

  /// 比对成功
  factory SyncPreviewResult.done({
    required SyncPlan plan,
    required String message,
  }) {
    return SyncPreviewResult._(success: true, plan: plan, message: message);
  }

  /// 比对失败（未连接、引擎未就绪或比对过程出错）
  factory SyncPreviewResult.failed(String message) {
    return SyncPreviewResult._(success: false, message: message);
  }

  /// 是否存在待处理内容
  bool get hasChanges => plan?.hasChanges ?? false;

  /// 计划项总数
  int get totalCount => plan?.totalCount ?? 0;

  /// 预计上传数量
  int get uploadCount => plan?.uploadCount ?? 0;

  /// 预计下载数量
  int get downloadCount => plan?.downloadCount ?? 0;

  /// 预计清理的伴生文件数量
  int get deleteRemoteCount => plan?.deleteCount ?? 0;

  /// 预计保留双份的数量
  int get conflictCount => plan?.conflictCount ?? 0;

  /// 按动作取计划项样本，最多 [limit] 条
  List<SyncPlanItem> samplesOf(SyncAction action, {int limit = 6}) =>
      plan?.previewOf(action, limit: limit) ?? const [];
}

/// 读取报告中的整数字段（缺失或类型不符时按 0 处理）
int _readReportInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return 0;
}

/// 译文缓存备份的逻辑键
///
/// 译文缓存是独立的一整份 JSON，由翻译设置页直接上传、下载、删除，
/// 不参与同步差分：同步引擎看到这个键直接跳过，避免每次同步都把它
/// 卷进三方比对，也避免它被当成「本地缺失」的远端文件反复下载。
const String kTranslationCacheSyncKey = 'app/translation_cache.json';
