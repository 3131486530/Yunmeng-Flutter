// 大纲编辑器键盘事件处理（自 outline_editor.dart 拆出）。
//
// 本 mixin 只承载键盘事件分发与按键语义解析，不持有任何状态；
// 树结构与编辑状态由宿主 OutlineEditorState 提供，通过下方抽象成员访问。

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:yunmeng/core/models/outline_models.dart';
import 'package:yunmeng/core/utils/text_style_range.dart';

import 'outline_editor.dart';
import 'utils/outline_shortcut_keys.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/workspace_controller.dart';

mixin OutlineEditorKeyboardMixin on ConsumerState<OutlineEditor> {
  // ================= 宿主能力（由 OutlineEditorState 实现） =================

  String? get currentActiveNodeId;
  void applyColorToNodes(
    List<String> nodeIds, {
    Color? foregroundColor,
    Color? backgroundColor,
    bool clearForeground = false,
    bool clearBackground = false,
  });
  void applyStyleToSiblings(String nodeId);
  void clearSelectionAndRefocus();
  bool copyNodeTextSelection(String nodeId);
  void copySelectedNodes();
  void createSibling(String nodeId);
  bool cutNodeTextSelection(String nodeId);
  void cutSelectedNodes();
  void deleteNode(String nodeId);
  void deleteSelectedNodes();
  Map<String, TextEditingController> get editingControllers;
  Set<String> expandWithDescendants(Iterable<String> ids);
  OutlineNode? findNode(String id);
  List<FlatNode> flattenNodes();
  List<String> getSiblingNodeIds(String nodeId);
  void handleSelectAll(String focusedNodeId);
  void indentNode(String nodeId);
  void insertTableForNode(String nodeId);
  void mergeWithPreviousNode(String nodeId);
  bool moveCaretAcrossLink(String nodeId, {required bool forward});
  bool moveCaretAcrossNodeBoundary(String nodeId, {required bool forward});
  void moveCaretVertically(String nodeId, {required bool forward});
  void outdentNode(String nodeId);
  Future<void> pasteIntoNode(String nodeId);
  Future<void> pasteNodes();
  Future<void> pickImageForNode(String nodeId);
  double? get preferredCaretX;
  set preferredCaretX(double? value);
  bool removeLinkAtCaret(String nodeId, {required bool forward});
  int get selectAllLevel;
  set selectAllLevel(int value);
  Set<String> get selectedNodeIds;
  int? get selectionAnchorIndex;
  set selectionAnchorIndex(int? value);
  void setNodeHeadingLevel(List<String> nodeIds, int level);
  Future<void> showKeywordCard(String nodeId);
  Future<void> showLinkDialog(String? nodeId);
  void startNoteEditing(String nodeId);
  FocusNode get titleFocusNode;
  void toggleTextStyleOnNodes(List<String> nodeIds, TextStyleFlags Function(TextStyleFlags) toggleFn);

  // 以下 public 能力由 OutlineEditorState 直接实现，此处仅声明依赖。
  void indentSelectedNodes();

  void outdentSelectedNodes();

  /// 判断按键是否为方向键
  static bool _isArrowKey(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.arrowUp ||
      key == LogicalKeyboardKey.arrowDown ||
      key == LogicalKeyboardKey.arrowLeft ||
      key == LogicalKeyboardKey.arrowRight;

  /// 节点级键盘事件处理
  ///
  /// 拦截特定按键并执行对应的节点操作，返回 handled 阻止 TextField 默认行为
  KeyEventResult onOutlineKeyEvent(
    FocusNode node,
    KeyEvent event,
    String nodeId,
  ) {
    // 只读模式（如大纲备份预览）下不允许通过键盘修改内容
    if (widget.readOnly) return _handleOutlineReadOnlyKey(event, nodeId);

    final repeatResult = _handleOutlineRepeatEvents(event);
    if (repeatResult != null) return repeatResult;

    final arrowResult = _handleOutlineArrowNavigation(event, nodeId);
    if (arrowResult != null) return arrowResult;

    // 除方向键外的按键都会重新定位光标，之前记录的横向坐标不再适用
    preferredCaretX = null;

    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    // 主修饰键：Ctrl 与 Command 均视为快捷键前缀（外接键盘）
    final isCommand =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final isAlt = HardwareKeyboard.instance.isAltPressed;

    final globalResult = _handleEditorGlobalShortcuts(
      event,
      isCommand: isCommand,
      isAlt: isAlt,
    );
    if (globalResult != null) return globalResult;

    final escapeFindResult = _handleOutlineEscapeFindBar(event);
    if (escapeFindResult != null) return escapeFindResult;

    final editResult = _handleOutlineEditShortcuts(event, nodeId);
    if (editResult != null) return editResult;

    return KeyEventResult.ignored;
  }

  /// 只读模式下的节点级按键处理
  ///
  /// 只读节点仍可获得焦点，若不加拦截，Enter/Tab/Backspace/粘贴以及样式、
  /// 标题级别等快捷键会直接改动内容（大纲备份预览会被改得与备份不一致）。
  /// 这里只保留光标导航、全局快捷键（查找/保存/退出）与复制，其余按键一律放行给输入框。
  KeyEventResult _handleOutlineReadOnlyKey(KeyEvent event, String nodeId) {
    final arrowResult = _handleOutlineArrowNavigation(event, nodeId);
    if (arrowResult != null) return arrowResult;

    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    final isCommand =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final isAlt = HardwareKeyboard.instance.isAltPressed;

    final globalResult = _handleEditorGlobalShortcuts(
      event,
      isCommand: isCommand,
      isAlt: isAlt,
    );
    if (globalResult != null) return globalResult;

    final escapeFindResult = _handleOutlineEscapeFindBar(event);
    if (escapeFindResult != null) return escapeFindResult;

    // 只读下仍允许复制节点内选中的文字
    if (isCommand &&
        !isAlt &&
        event.logicalKey == LogicalKeyboardKey.keyC &&
        copyNodeTextSelection(nodeId)) {
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  /// 拦截 Enter 的重复事件
  KeyEventResult? _handleOutlineRepeatEvents(KeyEvent event) {
    // 拦截 Enter 键的重复事件，防止 TextField 插入换行符
    if (event is KeyRepeatEvent &&
        event.logicalKey == LogicalKeyboardKey.enter) {
      return KeyEventResult.handled;
    }
    return null;
  }

  /// 方向键：上下键在节点内的可视行之间移动、位于首行/末行时切换相邻节点；
  /// 左右键在节点文本首/末位置时切换相邻节点，其余情况交由输入框默认处理。
  /// 长按方向键产生的重复事件按同样规则处理，保证连续步进一致
  KeyEventResult? _handleOutlineArrowNavigation(KeyEvent event, String nodeId) {
    if (!_isArrowKey(event.logicalKey)) return null;
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      // 带修饰键的方向键交由输入框默认行为处理（扩展选区、按词/段跳转等）
      final bool plain =
          !HardwareKeyboard.instance.isShiftPressed &&
          !(HardwareKeyboard.instance.isControlPressed ||
              HardwareKeyboard.instance.isMetaPressed) &&
          !HardwareKeyboard.instance.isAltPressed;
      if (plain) {
        if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          moveCaretVertically(nodeId, forward: false);
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          moveCaretVertically(nodeId, forward: true);
          return KeyEventResult.handled;
        }
        // 左右移动属于横向移动，放弃垂直移动记录的目标列
        preferredCaretX = null;
        final bool forward = event.logicalKey == LogicalKeyboardKey.arrowRight;
        // 关联文本视为一个整体，左右移动时整段跳过
        if (moveCaretAcrossLink(nodeId, forward: forward)) {
          return KeyEventResult.handled;
        }
        final bool moved = moveCaretAcrossNodeBoundary(
          nodeId,
          forward: forward,
        );
        if (moved) return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  /// Escape：查找替换栏可见时优先关闭它
  KeyEventResult? _handleOutlineEscapeFindBar(KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.escape) return null;
    final provider = ref.read(workspaceStateProvider).instance;
    if (provider.isFindReplaceVisible) {
      provider.closeFindReplace();
      return KeyEventResult.handled;
    }
    return null;
  }

  /// 节点编辑类快捷键总调度（复制剪切、样式、Enter、Tab、退格、全选、粘贴、清除选区）
  KeyEventResult? _handleOutlineEditShortcuts(KeyEvent event, String nodeId) {
    final isShift = HardwareKeyboard.instance.isShiftPressed;
    final isCommand =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final isAlt = HardwareKeyboard.instance.isAltPressed;

    final clipboardResult = _handleOutlineClipboardText(
      event,
      nodeId,
      isCommand: isCommand,
      isAlt: isAlt,
    );
    if (clipboardResult != null) return clipboardResult;

    final styleResult = _handleOutlineTextStyleShortcuts(
      event,
      nodeId,
      isCommand: isCommand,
      isAlt: isAlt,
      isShift: isShift,
    );
    if (styleResult != null) return styleResult;

    final enterResult = _handleOutlineEnterKey(
      event,
      nodeId,
      isCommand: isCommand,
      isAlt: isAlt,
      isShift: isShift,
    );
    if (enterResult != null) return enterResult;

    final tabResult = _handleOutlineTabKey(
      event,
      nodeId,
      isShift: isShift,
    );
    if (tabResult != null) return tabResult;

    final backspaceResult = _handleOutlineBackspace(
      event,
      nodeId,
      isCommand: isCommand,
      isAlt: isAlt,
      isShift: isShift,
    );
    if (backspaceResult != null) return backspaceResult;

    final selectAllResult = _handleOutlineSelectAll(
      event,
      nodeId,
      isCommand: isCommand,
    );
    if (selectAllResult != null) return selectAllResult;

    final pasteResult = _handleOutlinePaste(
      event,
      nodeId,
      isCommand: isCommand,
    );
    if (pasteResult != null) return pasteResult;

    return _handleOutlineEscapeClearSelection(event);
  }

  /// 复制/剪切节点内选中的文本（只读模式下拦截修改类操作）
  KeyEventResult? _handleOutlineClipboardText(
    KeyEvent event,
    String nodeId, {
    required bool isCommand,
    required bool isAlt,
  }) {
    // Ctrl/Cmd+C：复制节点内选中的文本（含文字样式）
    if (isCommand && !isAlt && event.logicalKey == LogicalKeyboardKey.keyC) {
      if (copyNodeTextSelection(nodeId)) return KeyEventResult.handled;
    }

    // 只读模式下仅允许导航，禁用所有修改操作
    if (widget.readOnly) return KeyEventResult.ignored;

    // Ctrl/Cmd+X：剪切节点内选中的文本（含文字样式）
    if (isCommand && !isAlt && event.logicalKey == LogicalKeyboardKey.keyX) {
      if (cutNodeTextSelection(nodeId)) return KeyEventResult.handled;
    }
    return null;
  }

  /// 文字样式与关键词/关联/表格插入快捷键
  KeyEventResult? _handleOutlineTextStyleShortcuts(
    KeyEvent event,
    String nodeId, {
    required bool isCommand,
    required bool isAlt,
    required bool isShift,
  }) {
    // Ctrl/Cmd+B：加粗
    if (isCommand && !isAlt && event.logicalKey == LogicalKeyboardKey.keyB) {
      toggleTextStyleOnNodes([nodeId], TextStyleFlags.toggleBold);
      return KeyEventResult.handled;
    }
    // Ctrl/Cmd+I：斜体
    if (isCommand && !isAlt && event.logicalKey == LogicalKeyboardKey.keyI) {
      toggleTextStyleOnNodes([nodeId], TextStyleFlags.toggleItalic);
      return KeyEventResult.handled;
    }
    // Ctrl/Cmd+U：下划线
    if (isCommand && !isAlt && event.logicalKey == LogicalKeyboardKey.keyU) {
      toggleTextStyleOnNodes([nodeId], TextStyleFlags.toggleUnderline);
      return KeyEventResult.handled;
    }
    // Ctrl/Cmd+=：将当前节点的样式应用到全部同级节点
    if (isCommand && !isAlt && event.logicalKey == LogicalKeyboardKey.equal) {
      applyStyleToSiblings(nodeId);
      return KeyEventResult.handled;
    }

    // Alt+数字：设置标题级别
    // Shift 时作用于当前节点的所有同级节点，否则仅作用于当前节点
    if (isAlt && !isCommand) {
      final level = OutlineShortcutKeys.headingLevelFromEvent(event);
      if (level != null) {
        final targetIds = isShift ? getSiblingNodeIds(nodeId) : [nodeId];
        setNodeHeadingLevel(targetIds, level);
        return KeyEventResult.handled;
      }

      // Alt+字母：设置字体颜色（D 为清除）
      final foregroundResult = _handleOutlineColorShortcuts(
        event,
        nodeId,
        isCommand: isCommand,
        isAlt: isAlt,
      );
      if (foregroundResult != null) return foregroundResult;
    }

    final insertResult = _handleOutlineNodeInsertShortcuts(
      event,
      nodeId,
      isCommand: isCommand,
      isAlt: isAlt,
    );
    if (insertResult != null) return insertResult;

    // Ctrl/Cmd+Alt+字母：设置字底颜色（D 为清除）
    final backgroundResult = _handleOutlineColorShortcuts(
      event,
      nodeId,
      isCommand: isCommand,
      isAlt: isAlt,
    );
    if (backgroundResult != null) return backgroundResult;
    return null;
  }

  /// Alt+字母设置字体颜色、Ctrl/Cmd+Alt+字母设置字底颜色（D 为清除）
  KeyEventResult? _handleOutlineColorShortcuts(
    KeyEvent event,
    String nodeId, {
    required bool isCommand,
    required bool isAlt,
  }) {
    if (!OutlineShortcutKeys.isColorLetterKey(event.logicalKey)) return null;
    final bool clear = OutlineShortcutKeys.isClearColorKey(event.logicalKey);

    // Alt+字母：设置字体颜色
    if (isAlt && !isCommand) {
      if (clear) {
        applyColorToNodes([nodeId], clearForeground: true);
      } else {
        applyColorToNodes(
          [nodeId],
          foregroundColor: OutlineShortcutKeys.foregroundColor(
            event.logicalKey,
          ),
        );
      }
      return KeyEventResult.handled;
    }

    // Ctrl/Cmd+Alt+字母：设置字底颜色
    if (isCommand && isAlt) {
      if (clear) {
        applyColorToNodes([nodeId], clearBackground: true);
      } else {
        applyColorToNodes(
          [nodeId],
          backgroundColor: OutlineShortcutKeys.backgroundColor(
            event.logicalKey,
          ),
        );
      }
      return KeyEventResult.handled;
    }
    return null;
  }

  /// Ctrl/Cmd+K 关键词、Ctrl/Cmd+L 关联、Ctrl/Cmd+Alt+T 表格
  KeyEventResult? _handleOutlineNodeInsertShortcuts(
    KeyEvent event,
    String nodeId, {
    required bool isCommand,
    required bool isAlt,
  }) {
    // Ctrl/Cmd+K：打开当前节点的关键词绑定卡片
    if (isCommand &&
        !isAlt &&
        OutlineShortcutKeys.isKeywordKey(event.logicalKey)) {
      showKeywordCard(nodeId);
      return KeyEventResult.handled;
    }

    // Ctrl/Cmd+L：为当前节点选中的文字添加关联
    if (isCommand &&
        !isAlt &&
        OutlineShortcutKeys.isLinkKey(event.logicalKey)) {
      showLinkDialog(nodeId);
      return KeyEventResult.handled;
    }

    // Ctrl/Cmd+Alt+T：为当前节点插入表格
    if (isCommand &&
        isAlt &&
        OutlineShortcutKeys.isTableKey(event.logicalKey)) {
      insertTableForNode(nodeId);
      return KeyEventResult.handled;
    }
    return null;
  }

  /// Enter 系列按键：备注 / 插图 / 删除线 / 创建同级节点
  KeyEventResult? _handleOutlineEnterKey(
    KeyEvent event,
    String nodeId, {
    required bool isCommand,
    required bool isAlt,
    required bool isShift,
  }) {
    // Shift+Enter：添加/编辑备注；Alt+Enter：插入图片；Ctrl/Cmd+Enter：切换删除线
    if (event.logicalKey != LogicalKeyboardKey.enter) return null;
    if (isShift && !isCommand && !isAlt) {
      startNoteEditing(nodeId);
    } else if (isAlt && !isCommand && !isShift) {
      pickImageForNode(nodeId);
    } else if (isCommand || isAlt) {
      toggleTextStyleOnNodes([nodeId], TextStyleFlags.toggleStrikethrough);
    } else {
      createSibling(nodeId);
    }
    return KeyEventResult.handled;
  }

  /// Tab：缩进 / Shift+Tab：反缩进
  KeyEventResult? _handleOutlineTabKey(
    KeyEvent event,
    String nodeId, {
    required bool isShift,
  }) {
    if (event.logicalKey != LogicalKeyboardKey.tab) return null;
    if (isShift) {
      outdentNode(nodeId);
    } else {
      indentNode(nodeId);
    }
    return KeyEventResult.handled;
  }

  /// 退格/删除：先移除关联，再处理空节点删除与向上合并
  KeyEventResult? _handleOutlineBackspace(
    KeyEvent event,
    String nodeId, {
    required bool isCommand,
    required bool isAlt,
    required bool isShift,
  }) {
    // 关联文本视为一个整体：在关联文本右侧按退格、左侧按删除时先移除关联，
    // 文字保持不变，再次按下同样的按键才按普通文本处理
    if (!isCommand &&
        !isAlt &&
        !isShift &&
        (event.logicalKey == LogicalKeyboardKey.backspace ||
            event.logicalKey == LogicalKeyboardKey.delete)) {
      final bool forward = event.logicalKey == LogicalKeyboardKey.delete;
      if (removeLinkAtCaret(nodeId, forward: forward)) {
        return KeyEventResult.handled;
      }
    }

    // Backspace：空节点删除；有内容且光标在开头时仅合并到同级上一节点
    // 有子节点的节点视为非空，不删除也不合并
    // 仅响应首次按下：长按产生的重复事件继续删除节点会一次带走多个空节点，
    // 重复事件放行给输入框，只做连续删字
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.backspace) {
      final controller = editingControllers[nodeId];
      if (controller != null && controller.selection.isCollapsed) {
        final node = findNode(nodeId);
        final hasChildren = node != null && node.children.isNotEmpty;
        if (!hasChildren) {
          if (controller.text.isEmpty) {
            deleteNode(nodeId);
            return KeyEventResult.handled;
          } else if (controller.selection.baseOffset == 0) {
            mergeWithPreviousNode(nodeId);
            return KeyEventResult.handled;
          }
        }
      }
    }
    return null;
  }

  /// Ctrl/Cmd+A：全选当前主题，再次按下全选整个文档
  KeyEventResult? _handleOutlineSelectAll(
    KeyEvent event,
    String nodeId, {
    required bool isCommand,
  }) {
    if (!isCommand || event.logicalKey != LogicalKeyboardKey.keyA) return null;
    final controller = editingControllers[nodeId];
    // 无节点选区时：先检查当前输入框文本是否已全选
    // 未全选则放行默认行为（全选文本），已全选则进入主题选区
    if (selectedNodeIds.isEmpty && controller != null) {
      final sel = controller.selection;
      final isTextFullySelected =
          controller.text.isEmpty ||
          (!sel.isCollapsed &&
              sel.start == 0 &&
              sel.end == controller.text.length);
      if (!isTextFullySelected) {
        return KeyEventResult.ignored;
      }
    }
    handleSelectAll(nodeId);
    return KeyEventResult.handled;
  }

  /// Ctrl/Cmd+V：粘贴文本（多行转换为节点，缩进转换为子节点）
  KeyEventResult? _handleOutlinePaste(
    KeyEvent event,
    String nodeId, {
    required bool isCommand,
  }) {
    if (!isCommand || event.logicalKey != LogicalKeyboardKey.keyV) return null;
    pasteIntoNode(nodeId);
    return KeyEventResult.handled;
  }

  /// Escape：清除节点选区（仅有选区时拦截）
  KeyEventResult? _handleOutlineEscapeClearSelection(KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.escape) return null;
    if (selectedNodeIds.isNotEmpty || selectAllLevel != 0) {
      clearSelectionAndRefocus();
      return KeyEventResult.handled;
    }
    return null;
  }

  /// 编辑器级键盘事件处理（节点选区激活时接收键盘事件）
  KeyEventResult onEditorKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final isShift = HardwareKeyboard.instance.isShiftPressed;
    // 主修饰键：外接键盘的 Ctrl 与 Command 均视为快捷键前缀
    final isCommand =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final isAlt = HardwareKeyboard.instance.isAltPressed;

    final globalResult =
        _handleEditorGlobalShortcuts(event, isCommand: isCommand, isAlt: isAlt);
    if (globalResult != null) return globalResult;

    // 标题输入框聚焦时，其余按键交还给输入框默认处理，避免误作用到节点
    if (titleFocusNode.hasFocus) return KeyEventResult.ignored;

    // Escape：查找替换栏可见时优先关闭它
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      final provider = ref.read(workspaceStateProvider).instance;
      if (provider.isFindReplaceVisible) {
        provider.closeFindReplace();
        return KeyEventResult.handled;
      }
      // 查找替换栏未可见时，清除选区并恢复焦点
      clearSelectionAndRefocus();
      return KeyEventResult.handled;
    }

    // 只读模式下禁用所有修改操作
    if (widget.readOnly) {
      return _handleEditorReadOnlyMode(event, isCommand: isCommand);
    }

    final insertResult =
        _handleEditorInsertShortcuts(event, isCommand: isCommand, isAlt: isAlt);
    if (insertResult != null) return insertResult;

    final styleResult = _handleEditorTextStyleShortcuts(
      event,
      isCommand: isCommand,
      isAlt: isAlt,
    );
    if (styleResult != null) return styleResult;

    // Tab：缩进全部选中节点；Shift+Tab：提升全部选中节点的层级
    if (selectedNodeIds.isNotEmpty &&
        event.logicalKey == LogicalKeyboardKey.tab) {
      if (isShift) {
        outdentSelectedNodes();
      } else {
        indentSelectedNodes();
      }
      return KeyEventResult.handled;
    }

    final selectAllResult =
        _handleEditorSelectAllToggle(event, isCommand: isCommand);
    if (selectAllResult != null) return selectAllResult;

    final clipboardResult =
        _handleEditorClipboardShortcuts(event, isCommand: isCommand);
    if (clipboardResult != null) return clipboardResult;

    return KeyEventResult.ignored;
  }

  /// 保存与查找替换类全局快捷键
  KeyEventResult? _handleEditorGlobalShortcuts(
    KeyEvent event, {
    required bool isCommand,
    required bool isAlt,
  }) {
    // Ctrl+S / Cmd+S：保存
    if (isCommand && event.logicalKey == LogicalKeyboardKey.keyS) {
      widget.onSave?.call();
      return KeyEventResult.handled;
    }

    // Ctrl+F / Cmd+F：打开查找
    if (isCommand && !isAlt && event.logicalKey == LogicalKeyboardKey.keyF) {
      ref.read(workspaceStateProvider).instance.openFindReplace();
      return KeyEventResult.handled;
    }
    // Cmd+Option+F：打开查找替换（外接键盘）
    if (isCommand && isAlt && event.logicalKey == LogicalKeyboardKey.keyF) {
      ref.read(workspaceStateProvider).instance.openFindReplace(showReplace: true);
      return KeyEventResult.handled;
    }
    // Ctrl+H：打开查找替换（外接键盘）
    if (HardwareKeyboard.instance.isControlPressed &&
        event.logicalKey == LogicalKeyboardKey.keyH) {
      ref.read(workspaceStateProvider).instance.openFindReplace(showReplace: true);
      return KeyEventResult.handled;
    }
    return null;
  }

  /// 只读模式下的按键处理（仅放行复制）
  KeyEventResult _handleEditorReadOnlyMode(
    KeyEvent event, {
    required bool isCommand,
  }) {
    // Ctrl/Cmd+C：复制选中节点（只读模式下仍允许复制）
    if (isCommand && event.logicalKey == LogicalKeyboardKey.keyC) {
      if (selectedNodeIds.isNotEmpty) {
        copySelectedNodes();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  /// 关键词/关联/表格插入快捷键
  KeyEventResult? _handleEditorInsertShortcuts(
    KeyEvent event, {
    required bool isCommand,
    required bool isAlt,
  }) {
    // Ctrl/Cmd+K：为活动节点打开关键词绑定卡片（存在节点选区时不响应）
    if (isCommand &&
        !isAlt &&
        selectedNodeIds.isEmpty &&
        OutlineShortcutKeys.isKeywordKey(event.logicalKey)) {
      final String? activeNodeId = currentActiveNodeId;
      if (activeNodeId != null) {
        showKeywordCard(activeNodeId);
        return KeyEventResult.handled;
      }
    }

    // Ctrl/Cmd+L：为活动节点选中的文字添加关联（存在节点选区时不响应）
    if (isCommand &&
        !isAlt &&
        selectedNodeIds.isEmpty &&
        OutlineShortcutKeys.isLinkKey(event.logicalKey)) {
      final String? activeNodeId = currentActiveNodeId;
      if (activeNodeId != null) {
        showLinkDialog(activeNodeId);
        return KeyEventResult.handled;
      }
    }

    // Ctrl/Cmd+Alt+T：为活动节点插入表格（存在节点选区时不响应）
    if (isCommand &&
        isAlt &&
        selectedNodeIds.isEmpty &&
        OutlineShortcutKeys.isTableKey(event.logicalKey)) {
      final String? activeNodeId = currentActiveNodeId;
      if (activeNodeId != null) {
        insertTableForNode(activeNodeId);
        return KeyEventResult.handled;
      }
    }
    return null;
  }

  /// 文字样式快捷键（作用于节点选区）
  KeyEventResult? _handleEditorTextStyleShortcuts(
    KeyEvent event, {
    required bool isCommand,
    required bool isAlt,
  }) {
    if (selectedNodeIds.isEmpty) return null;
    final targetIds = selectedNodeIds.toList();

    // Ctrl/Cmd+B：加粗；Ctrl/Cmd+I：斜体；Ctrl/Cmd+U：下划线；Ctrl/Cmd+Enter：删除线
    if (isCommand && !isAlt) {
      if (event.logicalKey == LogicalKeyboardKey.keyB) {
        toggleTextStyleOnNodes(targetIds, TextStyleFlags.toggleBold);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.keyI) {
        toggleTextStyleOnNodes(targetIds, TextStyleFlags.toggleItalic);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.keyU) {
        toggleTextStyleOnNodes(targetIds, TextStyleFlags.toggleUnderline);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.enter) {
        toggleTextStyleOnNodes(targetIds, TextStyleFlags.toggleStrikethrough);
        return KeyEventResult.handled;
      }
    }

    // Alt+数字：设置标题级别
    if (isAlt && !isCommand) {
      final level = OutlineShortcutKeys.headingLevelFromEvent(event);
      if (level != null) {
        setNodeHeadingLevel(targetIds, level);
        return KeyEventResult.handled;
      }

      // Alt+字母：设置字体颜色（D 为清除）
      if (OutlineShortcutKeys.isColorLetterKey(event.logicalKey)) {
        if (OutlineShortcutKeys.isClearColorKey(event.logicalKey)) {
          applyColorToNodes(targetIds, clearForeground: true);
        } else {
          applyColorToNodes(
            targetIds,
            foregroundColor: OutlineShortcutKeys.foregroundColor(
              event.logicalKey,
            ),
          );
        }
        return KeyEventResult.handled;
      }
    }

    // Ctrl/Cmd+Alt+字母：设置字底颜色（D 为清除）
    if (isCommand &&
        isAlt &&
        OutlineShortcutKeys.isColorLetterKey(event.logicalKey)) {
      if (OutlineShortcutKeys.isClearColorKey(event.logicalKey)) {
        applyColorToNodes(targetIds, clearBackground: true);
      } else {
        applyColorToNodes(
          targetIds,
          backgroundColor: OutlineShortcutKeys.backgroundColor(
            event.logicalKey,
          ),
        );
      }
      return KeyEventResult.handled;
    }
    return null;
  }

  /// Ctrl/Cmd+A：在主题选区与文档选区间切换
  KeyEventResult? _handleEditorSelectAllToggle(
    KeyEvent event, {
    required bool isCommand,
  }) {
    if (!isCommand || event.logicalKey != LogicalKeyboardKey.keyA) return null;
    if (selectAllLevel == 1) {
      // 主题已选 → 全选文档
      final flatList = flattenNodes();
      selectedNodeIds
        ..clear()
        ..addAll(expandWithDescendants(flatList.map((f) => f.node.id)));
      selectAllLevel = 2;
      selectionAnchorIndex = 0;
      setState(() {});
      return KeyEventResult.handled;
    } else if (selectAllLevel == 2) {
      // 文档已选 → 取消全选
      clearSelectionAndRefocus();
      return KeyEventResult.handled;
    }
    // 无节点选区时放行，由输入框执行默认全选文本
    return KeyEventResult.ignored;
  }

  /// 复制/剪切/粘贴/删除选中节点
  KeyEventResult? _handleEditorClipboardShortcuts(
    KeyEvent event, {
    required bool isCommand,
  }) {
    // Ctrl/Cmd+C：复制选中节点
    if (isCommand && event.logicalKey == LogicalKeyboardKey.keyC) {
      if (selectedNodeIds.isNotEmpty) {
        copySelectedNodes();
        return KeyEventResult.handled;
      }
    }

    // Ctrl/Cmd+X：剪切选中节点
    if (isCommand && event.logicalKey == LogicalKeyboardKey.keyX) {
      if (selectedNodeIds.isNotEmpty) {
        cutSelectedNodes();
        return KeyEventResult.handled;
      }
    }

    // Ctrl/Cmd+V：粘贴节点
    if (isCommand && event.logicalKey == LogicalKeyboardKey.keyV) {
      if (selectedNodeIds.isNotEmpty) {
        pasteNodes();
        return KeyEventResult.handled;
      }
    }

    // Delete/Backspace：删除选中节点
    if (event.logicalKey == LogicalKeyboardKey.delete ||
        event.logicalKey == LogicalKeyboardKey.backspace) {
      if (selectedNodeIds.isNotEmpty) {
        deleteSelectedNodes();
        return KeyEventResult.handled;
      }
    }
    return null;
  }
}
