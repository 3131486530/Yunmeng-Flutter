import 'package:material_ui/material_ui.dart';

/// 移动端页面容器
///
/// 与 IndexedStack 一样始终保留全部页面的状态，但主页面与子页面之间切换时
/// 直接替换显示，不播放滑动动效：进入子页面、返回主页面都是瞬时完成。
class MobilePageStack extends StatefulWidget {
  const MobilePageStack({
    super.key,
    required this.index,
    required this.subPageIndices,
    required this.children,
  });

  /// 当前显示的页面索引
  final int index;

  /// 子页面在 [children] 中的索引集合
  final Set<int> subPageIndices;

  /// 全部页面，下标与 [index] 对应
  final List<Widget> children;

  @override
  State<MobilePageStack> createState() => _MobilePageStackState();
}

class _MobilePageStackState extends State<MobilePageStack> {
  /// 当前显示的页面索引
  late int _currentIndex;

  /// 各页面的绘制顺序：主页面在下、子页面在上，
  /// 顺序固定，保证页面组件在重建中被复用
  late final List<int> _paintOrder = [
    for (var i = 0; i < widget.children.length; i++)
      if (!widget.subPageIndices.contains(i)) i,
    for (var i = 0; i < widget.children.length; i++)
      if (widget.subPageIndices.contains(i)) i,
  ];

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.index;
  }

  @override
  void didUpdateWidget(covariant MobilePageStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 无动画：索引变化时直接替换当前页面，不保留上一页面、不启动进度控制
    _currentIndex = widget.index;
  }

  @override
  Widget build(BuildContext context) {
    // 各页面自身不绘制背景，统一取页面底色为每层铺底
    final Color pageBackground = Theme.of(context).scaffoldBackgroundColor;

    return IgnorePointer(
      // 无动画期间也保持可点击，索引切换当帧即完成
      ignoring: false,
      child: Stack(
        children: [
          for (final index in _paintOrder) _buildLayer(index, pageBackground),
        ],
      ),
    );
  }

  /// 构建单个页面层
  ///
  /// 隐藏的页面同样保留在组件树中，避免丢失滚动位置等页面状态；
  /// 仅当前页显示并接收焦点，其余页面以 Offstage 摘离绘制。
  Widget _buildLayer(int index, Color background) {
    final bool isVisible = index == _currentIndex;

    return Offstage(
      offstage: !isVisible,
      // 仅当前页保留动画时钟：隐藏页仍在树中，若不关掉 ticker，
      // 页面里的加载圈、图表与呼吸动效会一直按帧推进，白白占用绘制与布局时间
      child: TickerMode(
        enabled: index == _currentIndex,
        // 仅当前显示的页面可获得焦点：切换页面时立即释放旧页面内输入框的焦点，
        // 避免离屏页面的输入框仍持有焦点，在焦点恢复时重新弹出键盘
        child: ExcludeFocus(
          excluding: index != _currentIndex,
          // 页面内容加绘制隔离：页面切换只更换显示层，可直接复用已缓存的图层
          child: RepaintBoundary(
            // 为页面铺上底色，同时作为页面内水波纹的绘制载体
            child: Material(color: background, child: widget.children[index]),
          ),
        ),
      ),
    );
  }
}