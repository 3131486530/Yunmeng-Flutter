import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/models/book.dart';
import 'package:yunmeng/core/providers/riverpod/bookshelf_controller.dart';
import 'package:yunmeng/core/providers/riverpod/settings_controller.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/pages/home/settings/setting_widgets.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';

/// 启动与恢复设置分组
///
/// 包含启动时自动打开上次编辑的作品、打开作品时恢复章节与设定两个开关。
/// 两个开关互不依赖：前者决定启动后落在哪个页面，后者决定打开作品时恢复哪些标签页。
///
/// 分组内额外展示最近编辑的作品：开启启动直入后到底进哪本书由最近编辑时间
/// 决定，把结果直接写出来，用户不必回到书架确认。
class StartupSection extends StatelessWidget {
  const StartupSection({super.key});

  @override
  Widget build(BuildContext context) {
    final settingsService = SettingsService.instance;

    return Consumer(
      builder: (context, ref, _) {
        ref.watch(settingsProvider.select((state) => state.revision));
        // 书架状态决定「启动直入」落到哪本书，未初始化时单独提示
        final BookshelfState shelf = ref.watch(bookshelfProvider);
        return SettingSectionCard(
          title: '启动与恢复',
          children: [
            _buildSummaryTile(settingsService),
            _buildRecentWorkTile(shelf),
            _buildAutoOpenTile(settingsService, shelf),
            _buildRestoreTabsTile(settingsService),
            _buildResetTile(context, settingsService),
          ],
        );
      },
    );
  }

  /// 恢复默认启动设置
  ///
  /// 默认值为「启动进入工作台、打开作品时恢复章节与设定」；
  /// 已经是默认值时禁用入口，避免点了没反应。
  Widget _buildResetTile(BuildContext context, SettingsService settingsService) {
    final bool isDefault = !settingsService.autoOpenLastWorkOnStartup &&
        settingsService.restoreTabsOnOpenWork;

    return SettingTile(
      icon: Icons.settings_backup_restore,
      title: '恢复默认启动设置',
      subtitle: isDefault
          ? '当前已是默认设置：启动进入工作台，打开作品时恢复章节与设定'
          : '把启动落点与打开作品时的恢复行为一并还原为默认值',
      enabled: !isDefault,
      trailing: isDefault ? null : const Icon(Icons.chevron_right, size: 20),
      onTap: isDefault ? null : () => _confirmReset(context, settingsService),
    );
  }

  /// 显示恢复默认启动设置的确认对话框
  void _confirmReset(BuildContext context, SettingsService settingsService) {
    showConfirmDialog(
      context: context,
      title: '恢复默认启动设置',
      description: '将把「启动时打开上次编辑的作品」关闭，'
          '并重新开启「打开作品时恢复章节与设定」，不影响书籍内容与其他设置。',
      type: ConfirmType.warning,
      confirmText: '恢复',
      cancelText: '取消',
      onConfirm: () async {
        await settingsService.updateAutoOpenLastWorkOnStartup(false);
        await settingsService.updateRestoreTabsOnOpenWork(true);
        if (!context.mounted) return;
        SnackBarService.showSuccess(context, '启动与恢复设置已恢复默认');
      },
    );
  }

  /// 当前启动行为摘要
  ///
  /// 把两个开关的组合结果直接翻译成一句话，避免用户只看开关猜不到实际效果。
  Widget _buildSummaryTile(SettingsService settingsService) {
    final bool autoOpen = settingsService.autoOpenLastWorkOnStartup;
    final bool restoreTabs = settingsService.restoreTabsOnOpenWork;

    final String startupDesc = autoOpen
        ? '启动后自动进入上次编辑的作品'
        : '启动后进入工作台首页';
    // 恢复的对象只有章节与设定两类标签，说「标签页」容易被理解成
    // 浏览器那种任意页签，这里直接点名恢复的是什么
    final String tabsDesc = restoreTabs
        ? '打开作品时恢复上次的章节与设定'
        : '打开作品时只打开作品首页标签';

    return SettingTile(
      icon: Icons.info_outline,
      title: '当前启动行为',
      subtitle: '$startupDesc，$tabsDesc',
    );
  }

  /// 上次编辑的作品
  ///
  /// 「启动直入」进入哪本书由最近编辑时间决定，这里把书名、字数与最后
  /// 编辑时间一并列出，开关是否按预期生效一眼可辨。
  Widget _buildRecentWorkTile(BookshelfState shelf) {
    final BookModel? recent = shelf.recentBook;

    String subtitle;
    if (!shelf.isInitialized) {
      subtitle = '正在读取书架信息…';
    } else if (recent == null) {
      subtitle = '书架暂无作品，开启启动直入后仍会停在首页';
    } else {
      subtitle = '${_bookName(recent)} · ${recent.displayWordCount} · '
          '${recent.displayLastEditTime}';
    }

    return SettingTile(
      icon: Icons.menu_book_rounded,
      title: '上次编辑的作品',
      subtitle: subtitle,
    );
  }

  /// 书名兜底：新建后尚未命名的作品书名可能为空串
  String _bookName(BookModel book) {
    return book.title.isEmpty ? '未命名作品' : book.title;
  }

  /// 构建"启动时自动打开上一次编辑的作品"设置项
  Widget _buildAutoOpenTile(SettingsService settingsService, BookshelfState shelf) {
    final bool enabled = settingsService.autoOpenLastWorkOnStartup;
    final BookModel? recent = shelf.recentBook;
    // 书架尚未读出或为空时给不出书名，只能说明仍会停在首页
    final String? bookName = recent == null ? null : _bookName(recent);

    String subtitle;
    if (enabled) {
      subtitle = bookName == null
          ? '已开启：但书架暂无可打开的作品，启动后仍会停在首页'
          : '已开启：下次启动直接进入《$bookName》';
    } else {
      subtitle = bookName == null
          ? '已关闭：每次启动都停留在工作台首页'
          : '已关闭：每次启动停留在首页，最近编辑的是《$bookName》';
    }

    return SettingTile(
      icon: Icons.restart_alt,
      title: '启动时打开上次编辑的作品',
      subtitle: subtitle,
      trailing: QwSwitch(
        value: enabled,
        onChanged: (value) {
          settingsService.updateAutoOpenLastWorkOnStartup(value);
        },
      ),
    );
  }

  /// 构建"打开作品时恢复上一次退出时的标签页"设置项
  Widget _buildRestoreTabsTile(SettingsService settingsService) {
    final bool enabled = settingsService.restoreTabsOnOpenWork;
    final bool autoOpen = settingsService.autoOpenLastWorkOnStartup;

    String subtitle;
    if (enabled) {
      subtitle = autoOpen
          ? '已开启：启动打开的作品与手动打开的作品都会回到上次的章节与设定'
          : '已开启：手动打开作品时回到上次退出时所在的章节与设定';
    } else {
      subtitle = '已关闭：打开作品时只显示作品首页，之前打开的章节与设定需要重新打开';
    }

    return SettingTile(
      icon: Icons.tab_unselected,
      title: '打开作品时恢复章节与设定',
      subtitle: subtitle,
      trailing: QwSwitch(
        value: enabled,
        onChanged: (value) {
          settingsService.updateRestoreTabsOnOpenWork(value);
        },
      ),
    );
  }
}