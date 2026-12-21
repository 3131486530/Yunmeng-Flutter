import 'dart:convert';

/// 画布类型
///
/// 只保留白板一种：节点自由摆放、手动连线，思维导图与人物关系图、地图
/// 都可以直接在白板上画出来，不再单独区分模板。旧文件里的其它类型标识
/// 解析时统一回退为白板。
enum GraphKind {
  whiteboard('whiteboard', '白板');

  final String id;
  final String label;

  const GraphKind(this.id, this.label);

  /// 根据标识解析类型，未知标识（含旧版人物关系图/地图文件）回退为白板
  static GraphKind fromId(String id) =>
      values.firstWhere((k) => k.id == id, orElse: () => GraphKind.whiteboard);
}

/// 关系图中的一个节点
///
/// 坐标是画布坐标系下的左上角位置，与缩放平移无关；
/// 文本节点只有一行主文本，长文本由界面按省略号截断。
class GraphNode {
  GraphNode({
    required this.id,
    required this.text,
    required this.x,
    required this.y,
    this.width = 150,
    this.height = 56,
    this.colorHex = '',
    this.parentId = '',
    this.settingUuid = '',
    this.detail = '',
    this.shape = '',
  });

  /// 节点形状：普通卡片
  static const String shapeCard = '';

  /// 节点形状：区域框（地图上的国家、城池范围等，可自由拉伸）
  static const String shapeArea = 'area';

  /// 节点唯一标识
  final String id;

  /// 节点文本
  String text;

  /// 画布坐标 X（左上角）
  double x;

  /// 画布坐标 Y（左上角）
  double y;

  /// 节点宽度
  double width;

  /// 节点高度
  double height;

  /// 节点底色（#RRGGBB，空表示使用主题色）
  String colorHex;

  /// 父节点标识（空表示根节点）
  ///
  /// 只有思维导图使用：父子关系同时决定连线与自动布局的层级，
  /// 白板等模板的节点该字段为空，按自由摆放处理。
  String parentId;

  /// 关联的设定项 uuid（空表示纯手写节点）
  ///
  /// 由图鉴「角色卡生成节点」写入，便于回查书籍设定，
  /// 不参与画布渲染逻辑，只用于标识来源。
  String settingUuid;

  /// 节点详情（地图图钉的补充说明：人口、特产、剧情线索等）
  ///
  /// 为空时界面不显示详情入口；详情只在点开图钉时展示，
  /// 不参与布局与渲染计算。
  String detail;

  /// 节点形状（空表示普通卡片，[shapeArea] 表示区域框）
  ///
  /// 区域框按自身宽高铺在地图底图上，用来圈出国家、城池范围。
  String shape;

  /// 是否为区域框
  bool get isArea => shape == shapeArea;

  /// 复制一份节点
  GraphNode copy() => GraphNode(
    id: id,
    text: text,
    x: x,
    y: y,
    width: width,
    height: height,
    colorHex: colorHex,
    parentId: parentId,
    settingUuid: settingUuid,
    detail: detail,
    shape: shape,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'text': text,
    'x': x,
    'y': y,
    'w': width,
    'h': height,
    if (colorHex.isNotEmpty) 'color': colorHex,
    if (parentId.isNotEmpty) 'parent': parentId,
    if (settingUuid.isNotEmpty) 'setting': settingUuid,
    if (detail.isNotEmpty) 'detail': detail,
    if (shape.isNotEmpty) 'shape': shape,
  };

  factory GraphNode.fromJson(Map<String, dynamic> json) => GraphNode(
    id: json['id'] as String? ?? '',
    text: json['text'] as String? ?? '',
    x: _doubleOf(json['x']),
    y: _doubleOf(json['y']),
    width: _doubleOf(json['w'], 150),
    height: _doubleOf(json['h'], 56),
    colorHex: json['color'] as String? ?? '',
    parentId: json['parent'] as String? ?? '',
    settingUuid: json['setting'] as String? ?? '',
    detail: json['detail'] as String? ?? '',
    shape: json['shape'] as String? ?? '',
  );
}

/// 关系图中的一条连线
class GraphEdge {
  GraphEdge({
    required this.id,
    required this.fromId,
    required this.toId,
    this.label = '',
  });

  /// 连线唯一标识
  final String id;

  /// 起点节点标识
  final String fromId;

  /// 终点节点标识
  final String toId;

  /// 连线说明（如「师徒」「敌对」）
  String label;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'from': fromId,
    'to': toId,
    if (label.isNotEmpty) 'label': label,
  };

  factory GraphEdge.fromJson(Map<String, dynamic> json) => GraphEdge(
    id: json['id'] as String? ?? '',
    fromId: json['from'] as String? ?? '',
    toId: json['to'] as String? ?? '',
    label: json['label'] as String? ?? '',
  );
}

/// 一份完整的关系图文档
///
/// 一个文件即一份图谱：节点、连线与视图参数一起保存，
/// 与章节正文相互独立，不进入章节归档包。
class GraphDocument {
  GraphDocument({
    required this.id,
    required this.title,
    required this.kind,
    required this.createdAt,
    required this.updatedAt,
    List<GraphNode>? nodes,
    List<GraphEdge>? edges,
  }) : nodes = nodes ?? <GraphNode>[],
       edges = edges ?? <GraphEdge>[];

  /// 图谱唯一标识（同时作为文件名）
  final String id;

  /// 图谱标题
  String title;

  /// 图谱类型
  final GraphKind kind;

  /// 创建时间
  final DateTime createdAt;

  /// 最近修改时间
  DateTime updatedAt;

  /// 全部节点
  final List<GraphNode> nodes;

  /// 全部连线
  final List<GraphEdge> edges;

  /// 按标识查找节点，找不到返回 null
  GraphNode? findNode(String id) {
    for (final node in nodes) {
      if (node.id == id) return node;
    }
    return null;
  }

  /// 取与指定节点相连的全部连线
  List<GraphEdge> edgesOf(String nodeId) =>
      edges.where((e) => e.fromId == nodeId || e.toId == nodeId).toList();

  /// 取指定节点的直接子节点（按文档内顺序）
  List<GraphNode> childrenOf(String id) =>
      nodes.where((n) => n.parentId == id).toList(growable: false);

  /// 根节点：没有父节点，或父节点已不存在的节点
  List<GraphNode> get roots => nodes
      .where((n) => n.parentId.isEmpty || findNode(n.parentId) == null)
      .toList(growable: false);

  /// [ancestorId] 是否为 [nodeId] 的祖先（含自身）
  bool isAncestorOf(String ancestorId, String nodeId) {
    String cursor = nodeId;
    for (int guard = 0; guard <= nodes.length; guard++) {
      if (cursor == ancestorId) return true;
      final node = findNode(cursor);
      if (node == null || node.parentId.isEmpty) return false;
      cursor = node.parentId;
    }
    return false;
  }

  /// 序列化为 JSON 文本
  String encode() => jsonEncode(<String, dynamic>{
    'version': 1,
    'id': id,
    'title': title,
    'kind': kind.id,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'nodes': nodes.map((n) => n.toJson()).toList(),
    'edges': edges.map((e) => e.toJson()).toList(),
  });

  /// 从 JSON 文本还原，格式不合法时抛出 [FormatException]
  factory GraphDocument.decode(String source) {
    Object? raw;
    try {
      raw = jsonDecode(source);
    } on FormatException {
      throw const FormatException('关系图文件格式不正确');
    }
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('关系图文件格式不正确');
    }
    final List<GraphNode> nodes = <GraphNode>[];
    final Object? rawNodes = raw['nodes'];
    if (rawNodes is List) {
      for (final item in rawNodes) {
        if (item is Map<String, dynamic>) nodes.add(GraphNode.fromJson(item));
      }
    }
    final List<GraphEdge> edges = <GraphEdge>[];
    final Object? rawEdges = raw['edges'];
    if (rawEdges is List) {
      for (final item in rawEdges) {
        if (item is Map<String, dynamic>) edges.add(GraphEdge.fromJson(item));
      }
    }
    return GraphDocument(
      id: raw['id'] as String? ?? '',
      title: raw['title'] as String? ?? '未命名图谱',
      kind: GraphKind.fromId(raw['kind'] as String? ?? GraphKind.whiteboard.id),
      createdAt: _dateOf(raw['createdAt']),
      updatedAt: _dateOf(raw['updatedAt']),
      nodes: nodes,
      edges: edges,
    );
  }
}

/// 宽容读取浮点数
double _doubleOf(Object? value, [double fallback = 0]) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value) ?? fallback;
  return fallback;
}

/// 宽容读取时间，缺失时取当前时间
DateTime _dateOf(Object? value) {
  if (value is String) return DateTime.tryParse(value) ?? DateTime.now();
  return DateTime.now();
}
