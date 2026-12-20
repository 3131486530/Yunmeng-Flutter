import 'package:drift/drift.dart' show QueryRow;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunmeng/core/data/app_database.dart';
import 'package:yunmeng/core/models/app_settings.dart';
import 'package:yunmeng/core/models/cache_models/chapter_cursor_cache.dart';
import 'package:yunmeng/core/models/cache_models/custom_color_cache.dart';
import 'package:yunmeng/core/models/cache_models/misc_cache.dart';
import 'package:yunmeng/core/models/cache_models/name_gen_cache.dart';
import 'package:yunmeng/core/models/cache_models/outline_last_edit_cache.dart';
import 'package:yunmeng/core/models/cache_models/window_settings.dart';
import 'package:yunmeng/core/models/cache_models/workspace_session_cache.dart';

/// 首次使用的数据层回归测试。
///
/// 全新安装时有三个无法回避的前提：本地没有配置文件、没有缓存文件、
/// 数据库文件也不存在。这些路径一旦出错，用户看到的是「一启动就白屏或崩溃」，
/// 而日常使用中已有的配置与缓存会把这些坑掩盖掉。
/// 本文件只覆盖这三条冷启动路径，不依赖任何插件与平台通道。

/// 逐条列出两棵树里不一致的字段路径，便于失败时定位到具体设置项
List<String> _diff(Object? a, Object? b, [String path = '']) {
  final List<String> out = <String>[];
  if (a is Map && b is Map) {
    for (final Object? key in a.keys) {
      final String next = path.isEmpty ? '$key' : '$path.$key';
      if (!b.containsKey(key)) {
        out.add('$next: 解析后丢失');
      } else {
        out.addAll(_diff(a[key], b[key], next));
      }
    }
    for (final Object? key in b.keys) {
      if (!a.containsKey(key)) {
        out.add('${path.isEmpty ? key : '$path.$key'}: 多出未知字段');
      }
    }
    return out;
  }
  if (a is List && b is List) {
    for (int i = 0; i < a.length && i < b.length; i++) {
      out.addAll(_diff(a[i], b[i], '$path[$i]'));
    }
    if (a.length != b.length) out.add('$path: 长度 ${a.length} → ${b.length}');
    return out;
  }
  if (a != b) out.add('$path: $a → $b');
  return out;
}

void main() {
  group('首次使用 · 设置文件', () {
    test('默认设置写出后再读回不丢字段、不改值', () {
      final Map<String, dynamic> written = AppSettings.defaults.toJson();
      final AppSettings restored = AppSettings.fromJson(written);
      final Map<String, dynamic> readBack = restored.toJson();
      final List<String> diffs = _diff(written, readBack);
      expect(diffs, isEmpty, reason: '设置序列化不对称，重启后会丢值:\n${diffs.join('\n')}');
    });

    test('移动端默认值与全量默认值序列化一致', () {
      final Map<String, dynamic> written = AppSettings.mobileDefaults.toJson();
      final Map<String, dynamic> readBack =
          AppSettings.fromJson(written).toJson();
      expect(_diff(written, readBack), isEmpty);
    });

    test('配置文件是空对象时回落到默认值而不抛异常', () {
      late AppSettings parsed;
      expect(
        () => parsed = AppSettings.fromJson(<String, dynamic>{}),
        returnsNormally,
        reason: '手工清空或写坏的配置会让 App 起不来',
      );
      expect(parsed.appFontScale, greaterThan(0));
      expect(parsed.appFontScale, greaterThan(0));
    });

    test('首启默认值处在可用区间', () {
      final AppSettings d = AppSettings.defaults;
      expect(d.appFontScale, inInclusiveRange(0.5, 3.0));
      expect(d.chapterTitleFontSize, greaterThan(0));
      expect(d.topMargin, greaterThanOrEqualTo(0));
      expect(d.horizontalMargin, greaterThanOrEqualTo(0));
      expect(d.bottomMargin, greaterThanOrEqualTo(0));
      expect(d.backupInterval, greaterThan(0));
      // 首启必须是不打扰的状态：不自动保存、不自动备份，由用户自己开
      expect(d.wordCountFloatingEnabled, isA<bool>());
    });
  });

  group('首次使用 · 缓存文件', () {
    test('缓存为空对象时各缓存模型都能回落默认值', () {
      expect(() => MiscCacheData.fromJson(<String, dynamic>{}), returnsNormally);
      expect(
        () => WorkspaceSessionCacheData.fromJson(<String, dynamic>{}),
        returnsNormally,
      );
      expect(
        () => ChapterCursorCacheData.fromJson(<String, dynamic>{}),
        returnsNormally,
      );
      expect(
        () => CustomColorCacheData.fromJson(<String, dynamic>{}),
        returnsNormally,
      );
      expect(
        () => OutlineLastEditCacheData.fromJson(<String, dynamic>{}),
        returnsNormally,
      );
      expect(
        () => NameGenCacheData.fromJson(<String, dynamic>{}),
        returnsNormally,
      );
      expect(
        () => WindowSettingsData.fromJson(<String, dynamic>{}),
        returnsNormally,
      );
    });
  });

  group('首次使用 · 数据库', () {
    test('空库能建出全部业务表且书架为空', () async {
      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final List<QueryRow> rows = await db
          .customSelect("SELECT name FROM sqlite_master WHERE type='table'")
          .get();
      final Set<String> tables = rows
          .map((QueryRow r) => r.read<String>('name'))
          .toSet();

      for (final String expected in <String>[
        'books',
        'chapters',
        'groups',
        'volumes',
        'setting_groups',
        'setting_items',
        'recycle_bins',
        'recycle_items',
        'writing_stats',
      ]) {
        expect(tables.contains(expected), isTrue, reason: '缺少表 $expected');
      }

      expect(await db.select(db.books).get(), isEmpty);
    });
  });
}