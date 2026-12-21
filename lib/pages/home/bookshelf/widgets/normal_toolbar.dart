import 'package:material_ui/material_ui.dart';

/// 普通模式工具栏组件
///
/// 仅显示分组选择器
class NormalToolbar extends StatelessWidget {
  final Widget groupSelector;

  const NormalToolbar({super.key, required this.groupSelector});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 32),
      child: groupSelector,
    );
  }
}
