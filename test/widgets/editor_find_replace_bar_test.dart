// 编辑器 - 查找替换栏 widget 测试
//
// 查找替换栏是编辑器里唯一常驻的浮层，匹配计数、替换区展开收起、
// 只读标签页隐藏替换入口这几条表现直接影响写作手感，这里把它们固定下来。

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunmeng/pages/workspace/editor/widgets/find_replace_bar.dart';

/// 把被测组件放进最小可运行环境，给定宽度避免行内元素溢出
///
/// 查找框沿用全局 QwTextField，其光标表现依赖 Riverpod 的设置快照，
/// 因此宿主必须提供 ProviderScope
Widget _host(Widget child) {
  return ProviderScope(
    child: MaterialApp(
      home: Scaffold(
        body: SizedBox(width: 720, height: 260, child: child),
      ),
    ),
  );
}

/// 按 tooltip 关键词定位图标按钮
///
/// 快捷键提示文案由 formatShortcutKeys 生成，不同平台写法可能不同，
/// 因此只匹配关键词而不写死整串
Finder _buttonWithTooltip(String keyword) {
  return find.byWidgetPredicate(
    (widget) => widget is Tooltip && (widget.message ?? '').contains(keyword),
  );
}

void main() {
  testWidgets('查找框为空时匹配计数显示无结果', (tester) async {
    await tester.pumpWidget(_host(const FindReplaceBar()));
    await tester.pump();

    expect(find.text('无结果'), findsOneWidget);
  });

  testWidgets('有匹配时显示当前序号与总数', (tester) async {
    await tester.pumpWidget(
      _host(
        const FindReplaceBar(
          initialFindText: '龙族',
          currentMatchIndex: 2,
          totalMatchCount: 5,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('2/5'), findsOneWidget);
    expect(find.text('无结果'), findsNothing);
  });

  testWidgets('当前所在位置未确定时显示问号占位', (tester) async {
    await tester.pumpWidget(
      _host(
        const FindReplaceBar(
          initialFindText: '龙族',
          currentMatchIndex: 0,
          totalMatchCount: 5,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('?/5'), findsOneWidget);
  });

  testWidgets('点击展开按钮后显示替换入口并上报展开状态', (tester) async {
    bool? expanded;
    await tester.pumpWidget(
      _host(
        FindReplaceBar(
          initialFindText: '龙族',
          currentMatchIndex: 1,
          totalMatchCount: 3,
          onShowReplaceChanged: (value) => expanded = value,
        ),
      ),
    );
    await tester.pump();

    // 收起状态下不占位置
    expect(find.text('替换全部'), findsNothing);
    expect(_buttonWithTooltip('展开替换'), findsOneWidget);

    await tester.tap(_buttonWithTooltip('展开替换'));
    await tester.pump();

    expect(expanded, isTrue);
    expect(_buttonWithTooltip('替换全部'), findsOneWidget);
    expect(_buttonWithTooltip('替换'), findsWidgets);
  });

  testWidgets('外部展开时点击收起同样上报状态', (tester) async {
    bool? expanded;
    await tester.pumpWidget(
      _host(
        FindReplaceBar(
          initialFindText: '龙族',
          totalMatchCount: 3,
          showReplace: true,
          onShowReplaceChanged: (value) => expanded = value,
        ),
      ),
    );
    await tester.pump();

    expect(_buttonWithTooltip('替换全部'), findsOneWidget);

    await tester.tap(_buttonWithTooltip('收起替换'));
    await tester.pump();

    expect(expanded, isFalse);
    expect(find.text('替换全部'), findsNothing);
  });

  testWidgets('只读标签页不提供替换入口', (tester) async {
    await tester.pumpWidget(
      _host(
        const FindReplaceBar(
          initialFindText: '龙族',
          totalMatchCount: 3,
          canReplace: false,
        ),
      ),
    );
    await tester.pump();

    expect(_buttonWithTooltip('展开替换'), findsNothing);
    expect(_buttonWithTooltip('收起替换'), findsNothing);
    // 查找本身仍然可用（区分大小写走 ToggleToolButton，不生成 Flutter Tooltip，按图标断言）
    expect(find.byIcon(Icons.text_fields_rounded), findsOneWidget);
    expect(find.text('?/3'), findsOneWidget);
  });

  testWidgets('上一下一个与关闭按钮把动作抛给编辑器', (tester) async {
    var nextCalls = 0;
    var previousCalls = 0;
    var closeCalls = 0;

    await tester.pumpWidget(
      _host(
        FindReplaceBar(
          initialFindText: '龙族',
          currentMatchIndex: 1,
          totalMatchCount: 3,
          onFindNext: () => nextCalls++,
          onFindPrevious: () => previousCalls++,
          onClose: () => closeCalls++,
        ),
      ),
    );
    await tester.pump();

    await tester.tap(_buttonWithTooltip('下一个'));
    await tester.pump();
    await tester.tap(_buttonWithTooltip('上一个'));
    await tester.pump();
    await tester.tap(_buttonWithTooltip('关闭'));
    await tester.pump();

    expect(nextCalls, 1);
    expect(previousCalls, 1);
    expect(closeCalls, 1);
  });

  testWidgets('查找文本变更会回调出去', (tester) async {
    final typed = <String>[];
    await tester.pumpWidget(
      _host(
        FindReplaceBar(
          currentMatchIndex: 1,
          totalMatchCount: 2,
          onFindTextChanged: typed.add,
        ),
      ),
    );
    await tester.pump();

    await tester.enterText(find.byType(EditableText).first, '萧炎');
    await tester.pump();

    expect(typed.last, '萧炎');
  });
}