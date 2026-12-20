// 书架 - 空态 widget 测试
//
// 空书架是用户第一次打开应用看到的第一屏，文案与两个入口按钮不能缺失；
// 这里只做渲染与按钮可用性验证，不触发弹窗（弹窗依赖数据库与 provider）。

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunmeng/pages/home/bookshelf/widgets/empty_bookshelf.dart';

void main() {
  testWidgets('空书架展示引导文案与插画', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: EmptyBookshelf()));
    await tester.pump();

    expect(find.text('你的书架空空如也'), findsOneWidget);
    expect(find.text('点击下方按钮，开始你的第一部旷世巨作吧！'), findsOneWidget);
    expect(find.byIcon(Icons.menu_book_rounded), findsOneWidget);
  });

  testWidgets('空书架提供新建与导入两个可点击入口', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: EmptyBookshelf()));
    await tester.pump();

    expect(find.text('新建小说'), findsOneWidget);
    expect(find.text('导入作品'), findsOneWidget);
    expect(find.byIcon(Icons.add), findsOneWidget);
    expect(find.byIcon(Icons.file_upload_outlined), findsOneWidget);

    // FilledButton.icon 生成的是 FilledButton 的私有子类，按精确类型查不到，
    // 因此用 is 判断取全部按钮，避免用例随实现细节误判
    final buttons = tester.widgetList<FilledButton>(
      find.byWidgetPredicate((widget) => widget is FilledButton),
    );
    expect(buttons.length, 2);
    expect(buttons.every((button) => button.onPressed != null), isTrue);
  });

  testWidgets('空书架铺满可用区域并且没有溢出', (tester) async {
    // 手机竖屏尺寸下渲染，Transform.scale 缩小内容后不应出现溢出
    await tester.binding.setSurfaceSize(const Size(412, 892));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(const MaterialApp(home: EmptyBookshelf()));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byType(Scaffold), findsOneWidget);
  });
}