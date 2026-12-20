// 云同步正文传输集成测试
//
// 这里不 mock 同步逻辑本身，而是用内存版远端存储驱动真实的
// SyncTransfer + SyncStateStore，把「远端与本地两侧的文件状态」
// 当作输入，验证上传、下载、冲突保留双份、删除伴生文件、
// 下载完整性校验等链路在真实代码上的行为。
//
// 之所以能在纯单元测试里跑通：SyncTransfer 只用到 SyncStateStore
// 的内存方法（recordSynced / baselineOf / markDeleted），
// 不触碰 load / save，因此不需要 AppPaths、path_provider 与数据库。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunmeng/core/services/cloud_sync/remote_storage.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_models.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_state_store.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_transfer.dart';
import 'package:yunmeng/core/services/cloud_sync/workspace_indexer.dart';

/// 内存版远端存储
///
/// 以逻辑键为唯一索引保存字节内容，同时记录调用序列，
/// 便于断言「先写临时名再移动」这类协议级行为。
class FakeRemoteStorage extends RemoteStorage {
  FakeRemoteStorage({this.remoteDir = 'qw_sync'});

  @override
  final String remoteDir;

  final Map<String, Uint8List> files = {};
  final List<String> calls = [];

  String _key(String path) {
    final normalized = path.replaceAll('\\', '/');
    final prefix = '$remoteDir/';
    return normalized.startsWith(prefix)
        ? normalized.substring(prefix.length)
        : normalized;
  }

  static String _etagOf(Uint8List bytes) => 'etag-${bytes.length}';

  @override
  String remotePathOf(String key) => '$remoteDir/$key';

  @override
  Future<void> ping() async {}

  @override
  Future<void> ensureDirectory(String path) async {}

  @override
  void resetDirectoryCache() {}

  @override
  Future<List<RemoteSyncFile>> listFilesRecursive() async => [
    for (final entry in files.entries)
      RemoteSyncFile(
        key: entry.key,
        etag: _etagOf(entry.value),
        size: entry.value.length,
      ),
  ];

  @override
  Future<void> uploadFile(String localPath, String remotePath) async {
    calls.add('upload:${_key(remotePath)}');
    files[_key(remotePath)] = await File(localPath).readAsBytes();
  }

  @override
  Future<void> uploadBytes(Uint8List bytes, String remotePath) async {
    calls.add('uploadBytes:${_key(remotePath)}');
    files[_key(remotePath)] = bytes;
  }

  @override
  Future<Uint8List> downloadBytes(String remotePath) async {
    final data = files[_key(remotePath)];
    if (data == null) {
      throw StateError('远端不存在: $remotePath');
    }
    return data;
  }

  @override
  Future<Uint8List?> downloadBytesIfExists(String remotePath) async =>
      files[_key(remotePath)];

  @override
  Future<void> downloadFile(String remotePath, String localPath) async {
    final data = files[_key(remotePath)];
    if (data == null) {
      throw StateError('远端不存在: $remotePath');
    }
    calls.add('download:${_key(remotePath)}');
    await File(localPath).writeAsBytes(data, flush: true);
  }

  @override
  Future<List<String>> listFileNames(String remotePath) async => const [];

  @override
  Future<List<String>> listDirectoryNames(String remotePath) async => const [];

  @override
  Future<void> moveFile(
    String fromPath,
    String toPath, {
    bool overwrite = true,
  }) async {
    calls.add('move:${_key(fromPath)}->${_key(toPath)}');
    final from = _key(fromPath);
    final to = _key(toPath);
    final data = files.remove(from);
    if (data == null) {
      throw StateError('源文件不存在: $fromPath');
    }
    if (!overwrite && files.containsKey(to)) {
      throw StateError('目标已存在: $toPath');
    }
    files[to] = data;
  }

  @override
  Future<void> deleteFile(String remotePath) async {
    calls.add('delete:${_key(remotePath)}');
    files.remove(_key(remotePath));
  }

  @override
  Future<void> deleteDirectoryRecursive(String remotePath) async {}

  @override
  Future<void> clearDirectory(String remotePath) async {}

  @override
  Future<RemoteSyncFile> fileInfo(String key) async {
    final data = files[_key(key)];
    if (data == null) {
      throw StateError('远端不存在: $key');
    }
    return RemoteSyncFile(
      key: _key(key),
      etag: _etagOf(data),
      size: data.length,
    );
  }

  @override
  Future<bool> exists(String key) async => files.containsKey(_key(key));

  @override
  void dispose() {}
}

/// 空索引，章节归档相关字段保持为空
WorkspaceIndex emptyIndex({
  List<LocalSyncFile> files = const [],
  Map<String, String> plainPaths = const {},
  Map<String, String> dirMappings = const {},
}) {
  return WorkspaceIndex(
    files: files,
    plainPaths: plainPaths,
    archiveMembers: const {},
    dirMappings: dirMappings,
    chapterHashCache: const {},
  );
}

String sha256Of(List<int> bytes) => sha256.convert(bytes).toString();

void main() {
  late Directory tmp;
  late FakeRemoteStorage storage;
  late SyncTransfer transfer;
  final stateStore = SyncStateStore.instance;

  setUp(() async {
    stateStore.clearSyncBaselines();
    tmp = await Directory.systemTemp.createTemp('qw_cloud_sync_it');
    storage = FakeRemoteStorage();
    transfer = SyncTransfer(storage: storage, stateStore: stateStore);
  });

  tearDown(() async {
    if (await tmp.exists()) {
      await tmp.delete(recursive: true);
    }
  });

  group('普通文件上传', () {
    test('先写临时名再移动到正式路径，远端内容与本地一致', () async {
      const key = 'books/u1/settings/s1.json';
      final localPath = '${tmp.path}/s1.json';
      final bytes = utf8.encode('{"a":1}');
      await File(localPath).writeAsBytes(bytes, flush: true);
      final stat = await File(localPath).stat();

      final item = SyncPlanItem(
        key: key,
        action: SyncAction.upload,
        local: LocalSyncFile(
          key: key,
          localPath: localPath,
          size: stat.size,
          modifiedAt: stat.modified,
          contentHash: sha256Of(bytes),
        ),
      );

      await transfer.run(item, emptyIndex());

      expect(storage.calls, [
        'upload:$key$kSyncTempSuffix',
        'move:$key$kSyncTempSuffix->$key',
      ]);
      expect(storage.files.containsKey(key), isTrue);
      expect(storage.files[key], equals(bytes));
      // 临时名不应残留
      expect(storage.files.containsKey('$key$kSyncTempSuffix'), isFalse);
    });
  });

  group('普通文件下载', () {
    test('本地无记录时按目录映射落地，并写入同步基线', () async {
      const key = 'books/u1/settings/s2.json';
      final bytes = utf8.encode('remote-payload');
      storage.files[key] = bytes;
      final targetDir = Directory('${tmp.path}/settings');
      await targetDir.create(recursive: true);

      final item = SyncPlanItem(
        key: key,
        action: SyncAction.download,
        remote: RemoteSyncFile(
          key: key,
          etag: 'etag-1',
          size: bytes.length,
        ),
      );

      await transfer.run(
        item,
        emptyIndex(dirMappings: {'books/u1/settings/': targetDir.path}),
      );

      final target = File('${targetDir.path}/s2.json');
      expect(await target.exists(), isTrue);
      expect(await target.readAsBytes(), equals(bytes));

      final baseline = stateStore.baselineOf(key);
      expect(baseline, isNotNull);
      expect(baseline!.localHash, sha256Of(bytes));
      expect(baseline.localSize, bytes.length);
      expect(baseline.remoteContentId, 'etag-1');

      // 下载用的临时文件与续传元数据都应清理干净
      expect(await File('${target.path}$kSyncTempSuffix').exists(), isFalse);
      expect(await File('${target.path}.part-meta$kSyncTempSuffix').exists(), isFalse);
    });

    test('远端实际字节数与声明大小不符时抛错，且不落地半截文件', () async {
      const key = 'books/u1/settings/s3.json';
      final bytes = utf8.encode('short');
      storage.files[key] = bytes;
      final targetDir = Directory('${tmp.path}/settings3');
      await targetDir.create(recursive: true);

      final item = SyncPlanItem(
        key: key,
        action: SyncAction.download,
        remote: RemoteSyncFile(key: key, etag: 'etag-x', size: bytes.length + 10),
      );

      await expectLater(
        transfer.run(
          item,
          emptyIndex(dirMappings: {'books/u1/settings/': targetDir.path}),
        ),
        throwsA(isA<StateError>()),
      );
      expect(await File('${targetDir.path}/s3.json').exists(), isFalse);
    });

    test('本地在生成计划后被改动时抛错，不覆盖用户新内容', () async {
      const key = 'books/u1/settings/s4.json';
      final targetDir = Directory('${tmp.path}/settings4');
      await targetDir.create(recursive: true);
      final target = File('${targetDir.path}/s4.json');
      final oldBytes = utf8.encode('old');
      await target.writeAsBytes(oldBytes, flush: true);
      final oldStat = await target.stat();

      // 计划里记录的是改动前的状态
      final planned = LocalSyncFile(
        key: key,
        localPath: target.path,
        size: oldStat.size,
        modifiedAt: oldStat.modified,
        contentHash: sha256Of(oldBytes),
      );

      // 同步期间用户又改了一次
      final newBytes = utf8.encode('newer-content-from-user');
      await target.writeAsBytes(newBytes, flush: true);

      storage.files[key] = utf8.encode('remote-version');
      final item = SyncPlanItem(
        key: key,
        action: SyncAction.download,
        local: planned,
        remote: RemoteSyncFile(
          key: key,
          etag: 'etag-2',
          size: utf8.encode('remote-version').length,
        ),
      );

      await expectLater(
        transfer.run(item, emptyIndex(plainPaths: {key: target.path})),
        throwsA(isA<StateError>()),
      );

      expect(await target.readAsBytes(), equals(newBytes));
      expect(await File('${target.path}$kSyncTempSuffix').exists(), isFalse);
      expect(stateStore.baselineOf(key), isNull);
    });
  });

  group('两端同时修改', () {
    test('保留双份：远端内容落正式路径，本地版本另存冲突副本', () async {
      const key = 'books/u1/settings/s5.json';
      final targetDir = Directory('${tmp.path}/settings5');
      await targetDir.create(recursive: true);
      final target = File('${targetDir.path}/s5.json');
      final localBytes = utf8.encode('local-edit');
      await target.writeAsBytes(localBytes, flush: true);
      final stat = await target.stat();

      final remoteBytes = utf8.encode('remote-edit-longer');
      storage.files[key] = remoteBytes;

      final item = SyncPlanItem(
        key: key,
        action: SyncAction.keepBoth,
        local: LocalSyncFile(
          key: key,
          localPath: target.path,
          size: stat.size,
          modifiedAt: stat.modified,
          contentHash: sha256Of(localBytes),
        ),
        remote: RemoteSyncFile(
          key: key,
          etag: 'etag-3',
          size: remoteBytes.length,
        ),
      );

      final conflicts = await transfer.run(
        item,
        emptyIndex(plainPaths: {key: target.path}),
      );

      expect(conflicts.length, 1);
      final copy = File(conflicts.single.copyPath);
      expect(await copy.exists(), isTrue);
      expect(await copy.readAsBytes(), equals(localBytes));
      expect(await target.readAsBytes(), equals(remoteBytes));
      expect(conflicts.single.originalPath, target.path);
      expect(stateStore.baselineOf(key)?.localHash, sha256Of(remoteBytes));
    });

    test('两端内容实际一致时不产生冲突副本', () async {
      const key = 'books/u1/settings/s6.json';
      final targetDir = Directory('${tmp.path}/settings6');
      await targetDir.create(recursive: true);
      final target = File('${targetDir.path}/s6.json');
      final bytes = utf8.encode('same-content');
      await target.writeAsBytes(bytes, flush: true);
      final stat = await target.stat();
      storage.files[key] = bytes;

      final item = SyncPlanItem(
        key: key,
        action: SyncAction.keepBoth,
        local: LocalSyncFile(
          key: key,
          localPath: target.path,
          size: stat.size,
          modifiedAt: stat.modified,
          contentHash: sha256Of(bytes),
        ),
        remote: RemoteSyncFile(
          key: key,
          etag: 'etag-4',
          size: bytes.length,
        ),
      );

      final conflicts = await transfer.run(
        item,
        emptyIndex(plainPaths: {key: target.path}),
      );

      expect(conflicts, isEmpty);
      expect(await target.readAsBytes(), equals(bytes));
      expect(stateStore.baselineOf(key)?.localHash, sha256Of(bytes));
    });
  });

  group('删除远端伴生文件', () {
    test('删除远端文件并登记删除状态', () async {
      const key = 'books/u1/settings/s7.json.keywords';
      storage.files[key] = utf8.encode('keywords');

      final item = SyncPlanItem(key: key, action: SyncAction.deleteRemote);
      await transfer.run(item, emptyIndex());

      expect(storage.calls, ['delete:$key']);
      expect(await storage.exists(key), isFalse);
      final baseline = stateStore.baselineOf(key);
      expect(baseline, isNotNull);
      expect(baseline!.deleted, isTrue);
    });
  });
}
