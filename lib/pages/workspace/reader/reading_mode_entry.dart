import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:yunmeng/core/models/chapter.dart';
import 'package:yunmeng/core/providers/workspace_provider.dart';
import 'package:yunmeng/core/utils/clipboard_state_cache.dart';
import 'package:yunmeng/core/utils/code_line_selection_utils.dart';
import 'package:yunmeng/pages/workspace/reader/reading_mode_page.dart';
import 'package:yunmeng/shared/widgets/qw_snackbar.dart';

/// 阅读模式与章节正文复制入口
///
/// 这两个能力挂在工具栏与工具卡片上，
/// 这里把它们收敛成与平台无关的函数，供工具栏、章节右键菜单等处调用。

/// 打开阅读模式
///
/// [chapterUuid] 指定初始阅读的章节；为空时优先取当前标签页对应的章节，
/// 都没有命中则从第一章开始。全书章节按需加载，不一次性读入内存。
Future<void> openReadingModeForChapter(
  BuildContext context,
  WorkspaceProvider provider, {
  String? chapterUuid,
}) async {
  final List<ChapterModel> chapters = provider.chapters;
  if (chapters.isEmpty) {
    SnackBarService.show(context, '本书还没有章节');
    return;
  }

  // 定位初始章节：显式指定的章节优先，其次当前标签页
  String? targetUuid = chapterUuid;
  if (targetUuid == null) {
    final tab = provider.currentTab;
    if (tab != null && tab.type == EditorTabType.chapter) targetUuid = tab.id;
  }
  int initialIndex = 0;
  if (targetUuid != null) {
    final int found = chapters.indexWhere((ChapterModel item) => item.uuid == targetUuid);
    if (found >= 0) initialIndex = found;
  }

  final List<ReaderChapter> readerChapters = chapters
      .map(
        (ChapterModel chapter) => ReaderChapter(
          title: chapter.title.isEmpty ? '未命名章节' : chapter.title,
          loadContent: () => _readChapterContentForReader(provider, chapter),
          // 阅读正文是纯读，直接复用给相邻章预取：翻过去不用再等一次读盘
          prefetchContent: () =>
              _readChapterContentForReader(provider, chapter),
          saveContent: (String content) => _writeChapterContentFromReader(provider, chapter, content),
        ),
      )
      .toList();

  FocusManager.instance.primaryFocus?.unfocus();
  await showReadingMode(
    context,
    bookTitle: provider.bookTitle,
    chapters: readerChapters,
    initialChapterIndex: initialIndex,
    // 没指定章节、当前标签也不是章节时，从上次读到的位置续读
    restoreProgress: targetUuid == null,
    customHighlightService: provider.customHighlightService,
    outlineKeywordService: provider.outlineKeywordService,
  );
}

/// 读取章节正文供阅读模式展示
///
/// 该章正在编辑器里打开时直接取文本控制器，包含尚未落盘的改动；
/// 其余章节走磁盘读取。
Future<String> _readChapterContentForReader(
  WorkspaceProvider provider,
  ChapterModel chapter,
) async {
  final tab = provider.currentTab;
  if (tab != null && tab.type == EditorTabType.chapter && tab.id == chapter.uuid) {
    final String? text = tab.textController?.text;
    if (text != null) return text;
  }
  return provider.readChapterContent(chapter);
}

/// 阅读模式中修改段落后的整章写回
///
/// 该章正在编辑器里打开时先同步文本控制器（含光标位置）再落盘，
/// 避免编辑器里留着旧文本、之后保存又把阅读模式的修改覆盖掉。
Future<bool> _writeChapterContentFromReader(
  WorkspaceProvider provider,
  ChapterModel chapter,
  String content,
) async {
  final tab = provider.currentTab;
  if (tab != null && tab.type == EditorTabType.chapter && tab.id == chapter.uuid) {
    final controller = tab.textController;
    if (controller != null && controller.text != content) {
      final oldSelection = CodeLineSelectionUtils.flatSelectionOf(
        controller.text,
        controller.selection,
      );
      final int offset = oldSelection.baseOffset < 0
          ? content.length
          : oldSelection.baseOffset.clamp(0, content.length);
      controller.text = content;
      controller.selection = CodeLineSelectionUtils.collapsedSelection(content, offset);
    }
  }
  try {
    return await provider.saveChapterContent(chapter, content);
  } catch (_) {
    return false;
  }
}

/// 复制章节正文到剪贴板
///
/// [chapterUuid] 指定要复制的章节；为空时复制当前标签页对应的章节。
/// 当前章节正在编辑器里打开时取文本控制器（含未落盘改动），否则读取章节文件。
Future<void> copyChapterContentToClipboard(
  BuildContext context,
  WorkspaceProvider provider, {
  String? chapterUuid,
}) async {
  final List<ChapterModel> chapters = provider.chapters;

  // 解析目标章节
  ChapterModel? chapter;
  if (chapterUuid != null) {
    for (final ChapterModel item in chapters) {
      if (item.uuid == chapterUuid) {
        chapter = item;
        break;
      }
    }
  } else {
    final tab = provider.currentTab;
    if (tab == null || tab.type != EditorTabType.chapter) {
      SnackBarService.show(context, '当前标签页不是章节，无法复制');
      return;
    }
    for (final ChapterModel item in chapters) {
      if (item.uuid == tab.id) {
        chapter = item;
        break;
      }
    }
  }

  if (chapter == null) {
    SnackBarService.show(context, '当前标签页不是章节，无法复制');
    return;
  }

  String text = '';
  final tab = provider.currentTab;
  if (tab != null && tab.type == EditorTabType.chapter && tab.id == chapter.uuid) {
    text = tab.textController?.text ?? '';
  } else {
    text = await provider.readChapterContent(chapter);
  }

  if (text.isEmpty) {
    if (!context.mounted) return;
    SnackBarService.show(context, '当前章节没有可复制的正文');
    return;
  }

  await Clipboard.setData(ClipboardData(text: text));
  // 应用内复制后同步标记剪贴板状态，避免右键菜单的「粘贴」项被误禁用
  ClipboardStateCache.markHasContent();
  if (!context.mounted) return;
  SnackBarService.show(context, '已复制本章');
}