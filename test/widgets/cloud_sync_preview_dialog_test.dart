// 云同步状态 - 预演明细弹窗 widget 测试
//
// 预演弹窗是用户点「立即同步」前唯一能核对规模的地方：待处理条数、
// 需要传输的字节量、按动作分组的分组标题，以及能不能就地发起同步，
// 都直接影响用户会不会误删或误传，这里逐条固定下来。

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_models.dart';
import 'package:yunmeng/pages/home/cloud_sync/widgets/sync_preview_dialog.dart';

LocalSyncFile _localFile(String key, int size) {
  return LocalSyncFile(
    key: key,
    localPath: '/data/local/$key',
    size: size,
    modifiedAt: DateTime(2026, 1, 1),
    contentHash: 'hash-$key',
  );
}

RemoteSyncFile _remoteFile(String key, int size) {
  return RemoteSyncFile(
    key: key,
    etag: 'etag-$key',
    size: size,
    modifiedAt: DateTime(2026, 1, 1),
  );
}

/// 打开预演弹窗
///
/// 返回一个容器：弹窗关闭后调用方的选择会被追加进去，便于断言回传值
Future<List<bool?>> _openDialog(
  WidgetTester tester,
  SyncPreviewResult result, {
  bool canSync = false,
}) async {
  final outcome = <bool?>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              outcome.add(
                await showSyncPreviewDialog(context, result, canSync: canSync),
              );
            },
            child: const Text('打开预演'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开预演'));
  await tester.pumpAndSettle();
  return outcome;
}

void main() {
  testWidgets('预演失败时只展示原因不展示同步入口', (tester) async {
    final outcome = await _openDialog(
      tester,
      SyncPreviewResult.failed('远端不可达，请检查服务器地址'),
      canSync: true,
    );

    expect(find.text('同步预演'), findsOneWidget);
    expect(find.text('远端不可达，请检查服务器地址'), findsOneWidget);
    expect(find.text('立即同步'), findsNothing);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(outcome, <bool?>[false]);
  });

  testWidgets('两端一致时提示没有待处理项且不给同步入口', (tester) async {
    await _openDialog(
      tester,
      SyncPreviewResult.done(
        plan: const SyncPlan(<SyncPlanItem>[]),
        message: '预演完成',
      ),
      canSync: true,
    );

    expect(find.text('本地与云端内容一致，没有待处理的项目'), findsOneWidget);
    // 一致时点同步只是空转一轮，还白耗一次请求额度，因此不摆按钮
    expect(find.text('立即同步'), findsNothing);
  });

  testWidgets('有待处理项时列出条数、传输量与分组', (tester) async {
    final plan = SyncPlan(<SyncPlanItem>[
      SyncPlanItem(
        key: 'books/1/chapters/a.json',
        action: SyncAction.upload,
        local: _localFile('books/1/chapters/a.json', 1024),
      ),
      SyncPlanItem(
        key: 'books/1/chapters/b.json',
        action: SyncAction.download,
        remote: _remoteFile('books/1/chapters/b.json', 1024),
      ),
      SyncPlanItem(
        key: 'books/1/chapters/c.json',
        action: SyncAction.deleteRemote,
        remote: _remoteFile('books/1/chapters/c.json', 4096),
      ),
    ]);

    await _openDialog(
      tester,
      SyncPreviewResult.done(plan: plan, message: '预演完成'),
      canSync: true,
    );

    expect(find.textContaining('共 3 项待处理'), findsOneWidget);
    // 上传取本地大小、下载取远端大小，清理云端不产生正文传输
    expect(find.textContaining('需要传输约 2.0 KB'), findsOneWidget);
    expect(find.text('将要上传 · 1 个'), findsOneWidget);
    expect(find.text('将要下载 · 1 个'), findsOneWidget);
    expect(find.text('将清理云端伴生文件 · 1 个'), findsOneWidget);
    expect(find.text('预演只比对差异，没有上传、下载或删除任何文件'), findsOneWidget);
  });

  testWidgets('待处理项超过样本上限时提示剩余条数', (tester) async {
    final items = <SyncPlanItem>[
      for (var i = 0; i < 9; i++)
        SyncPlanItem(
          key: 'books/1/chapters/$i.json',
          action: SyncAction.keepBoth,
          remote: _remoteFile('books/1/chapters/$i.json', 10),
        ),
    ];

    await _openDialog(
      tester,
      SyncPreviewResult.done(plan: SyncPlan(items), message: '预演完成'),
      canSync: true,
    );

    expect(find.text('将保留双份 · 9 个'), findsOneWidget);
    // 每组最多列 6 条样本，剩下的用一行汇总，避免上百条撑爆弹窗
    expect(find.text('另有 3 个未列出'), findsOneWidget);
  });

  testWidgets('冷却期内即使有差异也不给同步入口', (tester) async {
    final plan = SyncPlan(<SyncPlanItem>[
      SyncPlanItem(
        key: 'books/1/chapters/a.json',
        action: SyncAction.upload,
        local: _localFile('books/1/chapters/a.json', 512),
      ),
    ]);

    await _openDialog(
      tester,
      SyncPreviewResult.done(plan: plan, message: '预演完成'),
      canSync: false,
    );

    expect(find.text('将要上传 · 1 个'), findsOneWidget);
    expect(find.text('立即同步'), findsNothing);
  });

  testWidgets('在明细里直接同步会把选择回传给调用方', (tester) async {
    final plan = SyncPlan(<SyncPlanItem>[
      SyncPlanItem(
        key: 'books/1/chapters/a.json',
        action: SyncAction.upload,
        local: _localFile('books/1/chapters/a.json', 512),
      ),
    ]);

    bool? outcome;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                outcome = await showSyncPreviewDialog(
                  context,
                  SyncPreviewResult.done(plan: plan, message: '预演完成'),
                  canSync: true,
                );
              },
              child: const Text('打开预演'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开预演'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('立即同步'));
    await tester.pumpAndSettle();

    expect(outcome, isTrue);
    expect(find.text('同步预演'), findsNothing);
  });
}