/// 布局缓存数据模型
///
/// 纯数据类，用于存储界面布局的临时性数据
/// 包括：侧边栏展开状态、右侧面板类型与侧边栏宽度
///
/// 该类与主配置文件（settings.json）完全分离，通过独立的缓存文件（window.cache）持久化
class WindowSettingsData {
  // ================= 侧边栏状态 =================

  /// 主界面左侧栏是否展开
  final bool homeSidebarExpanded;

  /// 工作台左侧栏是否展开
  final bool workspaceLeftSidebarExpanded;

  /// 工作台左侧边栏宽度（单位：像素）
  final double workspaceLeftSidebarWidth;

  /// 工作台右侧边栏面板类型索引（-1 表示关闭，0+ 对应 RightSidebarType 枚举索引）
  final int workspaceRightSidebarTypeIndex;

  /// 工作台右侧边栏宽度（单位：像素）
  final double workspaceRightSidebarWidth;

  // ================= 默认值常量 =================

  /// 默认布局设置（首次启动时使用）
  static const WindowSettingsData defaults = WindowSettingsData();

  // ================= 构造函数 =================

  const WindowSettingsData({
    this.homeSidebarExpanded = false,
    this.workspaceLeftSidebarExpanded = true,
    this.workspaceLeftSidebarWidth = 250.0,
    this.workspaceRightSidebarTypeIndex = -1,
    this.workspaceRightSidebarWidth = 280.0,
  });

  // ================= JSON 序列化 =================

  /// 从 JSON Map 创建实例
  factory WindowSettingsData.fromJson(Map<String, dynamic> json) {
    return WindowSettingsData(
      homeSidebarExpanded: json['homeSidebarExpanded'] as bool? ?? defaults.homeSidebarExpanded,
      workspaceLeftSidebarExpanded: json['workspaceLeftSidebarExpanded'] as bool? ?? defaults.workspaceLeftSidebarExpanded,
      workspaceLeftSidebarWidth: (json['workspaceLeftSidebarWidth'] as num?)?.toDouble() ?? defaults.workspaceLeftSidebarWidth,
      workspaceRightSidebarTypeIndex: (json['workspaceRightSidebarTypeIndex'] as num?)?.toInt() ?? defaults.workspaceRightSidebarTypeIndex,
      workspaceRightSidebarWidth: (json['workspaceRightSidebarWidth'] as num?)?.toDouble() ?? defaults.workspaceRightSidebarWidth,
    );
  }

  /// 转换为 JSON Map
  Map<String, dynamic> toJson() {
    return {
      'homeSidebarExpanded': homeSidebarExpanded,
      'workspaceLeftSidebarExpanded': workspaceLeftSidebarExpanded,
      'workspaceLeftSidebarWidth': workspaceLeftSidebarWidth,
      'workspaceRightSidebarTypeIndex': workspaceRightSidebarTypeIndex,
      'workspaceRightSidebarWidth': workspaceRightSidebarWidth,
    };
  }

  // ================= 辅助方法 =================

  /// 创建副本，用于更新部分字段
  WindowSettingsData copyWith({
    bool? homeSidebarExpanded,
    bool? workspaceLeftSidebarExpanded,
    double? workspaceLeftSidebarWidth,
    int? workspaceRightSidebarTypeIndex,
    double? workspaceRightSidebarWidth,
  }) {
    return WindowSettingsData(
      homeSidebarExpanded: homeSidebarExpanded ?? this.homeSidebarExpanded,
      workspaceLeftSidebarExpanded: workspaceLeftSidebarExpanded ?? this.workspaceLeftSidebarExpanded,
      workspaceLeftSidebarWidth: workspaceLeftSidebarWidth ?? this.workspaceLeftSidebarWidth,
      workspaceRightSidebarTypeIndex: workspaceRightSidebarTypeIndex ?? this.workspaceRightSidebarTypeIndex,
      workspaceRightSidebarWidth: workspaceRightSidebarWidth ?? this.workspaceRightSidebarWidth,
    );
  }

  @override
  String toString() {
    return 'WindowSettingsData('
        'homeSidebar: $homeSidebarExpanded, '
        'workspaceSidebar: $workspaceLeftSidebarExpanded, '
        'workspaceLeftSidebarWidth: $workspaceLeftSidebarWidth, '
        'workspaceRightSidebarTypeIndex: $workspaceRightSidebarTypeIndex, '
        'workspaceRightSidebarWidth: $workspaceRightSidebarWidth'
        ')';
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is WindowSettingsData &&
           other.homeSidebarExpanded == homeSidebarExpanded &&
           other.workspaceLeftSidebarExpanded == workspaceLeftSidebarExpanded &&
           other.workspaceLeftSidebarWidth == workspaceLeftSidebarWidth &&
           other.workspaceRightSidebarTypeIndex == workspaceRightSidebarTypeIndex &&
           other.workspaceRightSidebarWidth == workspaceRightSidebarWidth;
  }

  @override
  int get hashCode {
    return Object.hash(
      homeSidebarExpanded,
      workspaceLeftSidebarExpanded,
      workspaceLeftSidebarWidth,
      workspaceRightSidebarTypeIndex,
      workspaceRightSidebarWidth,
    );
  }
}
