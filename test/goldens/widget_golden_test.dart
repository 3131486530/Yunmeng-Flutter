// widget golden（像素级快照）测试
//
// golden 测试需要一份基准图才能比对，而基准图和字体渲染、默认主题、
// 设备像素比强相关，只能在固定环境里生成一次后随仓库提交。CI 的
// ubuntu + Flutter 3.50.3 就是这里约定的固定环境。
//
// 基准图存在 → 正常比对；不存在 → 跳过（避免没有基准时 CI 永远红灯）。
// 更新基准图（结果写入 test/goldens/goldens/ 下的 PNG）：
//   flutter test --update-goldens --dart-define=GOLDEN_UPDATE=true test/goldens
// CI 上可通过 workflow_dispatch 的 update_goldens 输入一键重生成。

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunmeng/core/services/cloud_sync/sync_models.dart';
import 'package:yunmeng/pages/home/bookshelf/widgets/empty_bookshelf.dart';
import 'package:yunmeng/pages/home/cloud_sync/widgets/sync_preview_dialog.dart';

/// 生成模式下强制不跳过，其余情况按基准图是否落地决定
const bool _forceGoldenUpdate = bool.fromEnvironment('GOLDEN_UPDATE');

bool _skipIfNoBaseline(String fileName) =>
    !_forceGoldenUpdate && !File('test/goldens/goldens/$fileName').existsSync();

void main() {
  testWidgets('书架空态外观快照', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 892));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(const MaterialApp(home: EmptyBookshelf()));
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(EmptyBookshelf),
      matchesGoldenFile('goldens/bookshelf_empty.png'),
    );
  }, skip: _skipIfNoBaseline('bookshelf_empty.png'));

  testWidgets('同步预演弹窗外观快照', (tester) async {
    await tester.binding.setSurfaceSize(const Size(720, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final plan = SyncPlan(<SyncPlanItem>[
      SyncPlanItem(
        key: 'books/1/chapters/a.json',
        action: SyncAction.upload,
        local: LocalSyncFile(
          key: 'books/1/chapters/a.json',
          localPath: '/data/local/books/1/chapters/a.json',
          size: 1024,
          modifiedAt: DateTime(2026, 1, 1),
          contentHash: 'hash-a',
        ),
      ),
      SyncPlanItem(
        key: 'books/1/chapters/b.json',
        action: SyncAction.keepBoth,
        remote: RemoteSyncFile(
          key: 'books/1/chapters/b.json',
          etag: 'etag-b',
          size: 2048,
          modifiedAt: DateTime(2026, 1, 1),
        ),
      ),
    ]);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SyncPreviewDialog(
              result: SyncPreviewResult.done(plan: plan, message: '预演完成'),
              canSync: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(SyncPreviewDialog),
      matchesGoldenFile('goldens/sync_preview_dialog.png'),
    );
  }, skip: _skipIfNoBaseline('sync_preview_dialog.png'));
}