import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/home_state_controller.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/core/utils/url_opener.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 帮助页条目数据
///
/// 功能指南与常见问题共用同一结构：标题、图标、若干要点，
/// 以及若干要点。
class _HelpEntry {
  const _HelpEntry({
    required this.icon,
    required this.title,
    required this.points,
  });

  final IconData icon;
  final String title;
  final List<String> points;
}

/// 快速上手步骤
class _HelpStep {
  const _HelpStep({required this.title, required this.description});

  final String title;
  final String description;
}

/// 帮助页面
///
/// 面向使用者的自助说明页：顶部搜索框可按关键词过滤条目，向下依次为
/// 快速上手、功能指南、常见问题与问题反馈入口。
class HelpPage extends ConsumerStatefulWidget {
  const HelpPage({super.key, this.embedded = true});

  /// 是否作为首页的内嵌页面展示
  ///
  /// 为 true 时返回按钮回到首页根页面；为 false 表示由其他页面
  /// （如编辑页工具卡）以路由方式打开，返回按钮直接关闭当前页面。
  final bool embedded;

  @override
  ConsumerState<HelpPage> createState() => _HelpPageState();
}

class _HelpPageState extends ConsumerState<HelpPage> {
  /// 问题反馈地址（Issue）
  static const String _issuesUrl =
      'https://github.com/3131486530/Yunmeng/issues';

  /// 搜索输入控制器
  final TextEditingController _searchController = TextEditingController();

  /// 当前搜索关键词（已去空格并转小写）
  String _keyword = '';

  /// 快速上手步骤
  static const List<_HelpStep> _steps = [
    _HelpStep(
      title: '新建作品',
      description: '在书架页点「新建作品」，填好书名即可创建；已有文稿也可以用「导入书籍」直接带进来。',
    ),
    _HelpStep(
      title: '写下第一章',
      description: '进入作品后在左侧目录「章节」中新建章节，点开正文就能开始写作，内容会自动保存。',
    ),
    _HelpStep(
      title: '搭好设定与大纲',
      description: '左侧「设定」里维护人物、地点、势力等设定项；工具栏「白板」可以梳理人物关系与剧情走向。',
    ),
    _HelpStep(
      title: '备份你的稿子',
      description: '在工具页配置「云同步」，或定期用工具栏「备份」导出一份本地备份，换设备也不会丢。',
    ),
  ];

  /// 功能指南条目
  static const List<_HelpEntry> _guides = [
    _HelpEntry(
      icon: Icons.auto_stories_rounded,
      title: '作品与章节管理',
      points: [
        '书架页集中展示全部作品，支持新建作品、导入书籍与批量操作（全选、批量删除等）。',
        '进入作品后，左侧目录分为「章节」与「设定」两个标签页，可在其中新建、重命名与拖动排序。',
        '目录顶部可以切换正序 / 倒序，也可以进入批量管理，一次处理多个章节或设定项。',
      ],
    ),
    _HelpEntry(
      icon: Icons.edit_note_rounded,
      title: '写作与编辑',
      points: [
        '正文编辑区支持加粗、斜体、下划线、字号、字体、字色与对齐等基础格式。',
        '工具栏「查找替换」用于定位并替换正文中的词句，「全文搜索」可跨全书章节查找内容。',
        '「段落整理」按统一规则整理段落缩进与空行，「复制本章」可一次带走整章正文。',
      ],
    ),
    _HelpEntry(
      icon: Icons.tune_rounded,
      title: '排版与高亮设置',
      points: [
        '工具栏「排版」可调字号、字体、字色、页边距与节点间距，并能开关「句子首字加粗放大」。',
        '排版面板中还提供字间距、行间距、使用空格缩进、首行缩进、自动空行与行间线条（实线 / 虚线）。',
        '「高亮设置」里可开关对话高亮、选择高亮颜色、管理自定义高亮，以及控制高亮文字是否加粗。',
      ],
    ),
    _HelpEntry(
      icon: Icons.account_tree_outlined,
      title: '大纲、白板与设定',
      points: [
        '设定项按分组管理，导出时可以按目录结构分文件夹保存。',
        '「白板」用节点与连线展示人物关系、剧情脉络，适合动笔前先把结构理清。',
        '章节与大纲都保留历史版本，误改后可以在历史版本面板中恢复到之前的备份。',
      ],
    ),
    _HelpEntry(
      icon: Icons.casino_outlined,
      title: '取材工具',
      points: [
        '「随机取名」按姓氏、名字、前缀等维度组合生成人名，词条可以在设置的「自定义词典」中补充。',
        '「敏感词检测」会扫描正文并标出命中的词条，发布前先自查一遍更稳妥。',
      ],
    ),
    _HelpEntry(
      icon: Icons.menu_book_rounded,
      title: '阅读模式与朗读',
      points: [
        '「阅读模式」把正文排成整页阅读版式，可调字号与显示效果，方便通读全章。',
        '阅读模式支持朗读（TTS），校对或跟读时不必一直盯着屏幕。',
      ],
    ),
    _HelpEntry(
      icon: Icons.ios_share_rounded,
      title: '导出与备份',
      points: [
        '「导出本章」导出当前章节；书籍导出支持整本、分卷或按分组导出设定项。',
        '导出格式可选文档格式或纯文本格式，也能选择合并为一个文件或按目录结构分文件保存。',
        '工具栏「备份」生成一份本地备份文件，适合换设备前手动存档。',
      ],
    ),
    _HelpEntry(
      icon: Icons.bar_chart_rounded,
      title: '字数统计',
      points: [
        '底部导航「统计」汇总每日与每部作品的码字量，可以回看自己的更新节奏。',
        '工具栏「字数统计」随时查看当天进度，不必离开工作台。',
      ],
    ),
    _HelpEntry(
      icon: Icons.cloud_outlined,
      title: '云同步（WebDAV）',
      points: [
        '在工具页「云同步」选择服务提供商并填写 WebDAV 地址、账号、密码，测试连接通过后即可同步。',
        '用坚果云时，密码填「安全选项」中生成的应用密码，而不是登录密码。',
        '连接后即按固定 15 分钟间隔自动同步，没有开关；应用启动时会补同步一次，退出应用时不做同步。'
        '想暂停后台同步，可到「服务连接」里断开云盘；需要单独同步一次时点「立即同步」。',
        '同步因网络等原因失败时，会在一分钟后自动重试一次；被云端限流时需等冷却结束。',
        '「同步历史」保留最近 5 次同步的结果，点条目可查看当次明细（只读，勾销与替换仍走「上次同步」）；'
        '「本月请求次数」是按本机实际发出的请求估算的参考值，偏多时状态区会变色提醒，真实用量以云盘服务端为准。',
        '同步按章节增量上传，只传输改动过的章节；改动较大时会先弹出确认，确认后才执行。',
        '本机与云端都改过同一文件时会保留「冲突副本」，可在冲突文件对比中选择用副本替换当前文件；'
        '上一轮没处理完的副本会带到下一次同步的结果里，不会因为又同步了一轮就找不到了。'
        '副本较多时可一次「全部用副本替换」或「全部保留当前」，不必逐个点开对比。',
        '「清空云端数据」会同时清掉本机的同步历史与上次结果：那些记录指向的内容已经不存在，留着只会误导。'
        '本机处理完冲突副本后，云端那份仍会留着，可用「云端数据管理 - 清理云端冲突副本」统一删除。',
      ],
    ),
    _HelpEntry(
      icon: Icons.delete_outline_rounded,
      title: '回收站',
      points: ['删除的作品与章节会先进入回收站，在工具页进入回收站即可恢复。', '在回收站中再次清除后无法找回，删稿前建议先做一次备份。'],
    ),
    _HelpEntry(
      icon: Icons.dashboard_customize_rounded,
      title: '界面与常用入口',
      points: [
        '首页底部导航分为书架、统计、工具与我的，云同步、回收站等全局功能集中在工具页。',
        '编辑页顶部「工具」打开工具卡：编辑区是查找替换、全文搜索与段落整理，工具区是历史版本、导出、白板等，设置区是备份、其它与帮助。',
        '顶栏「排版」入口会打开格式设置卡片，排版、高亮与字体等选项都在其中。',
        '正文按屏幕宽度连续排版；需要 A4 版式时，导出文档即可获得分页效果。',
      ],
    ),
  ];

  /// 常见问题条目
  static const List<_HelpEntry> _faqs = [
    _HelpEntry(
      icon: Icons.lock_outline_rounded,
      title: '我的稿子会被上传到服务器吗？',
      points: [
        '不会。作品、章节、设定等创作数据默认保存在本机，不联网也能正常写作。',
        '只有在你主动配置并开启「云同步」后，数据才会按设置上传到你指定的 WebDAV 网盘。',
      ],
    ),
    _HelpEntry(
      icon: Icons.phonelink_setup_rounded,
      title: '换手机后怎么把作品带过去？',
      points: [
        '推荐先在旧设备完成一次云同步，再在新设备用同一个 WebDAV 账号连接并同步。',
        '也可以直接传输导出的备份文件或书籍文件，在新设备上用「导入书籍」带进来。',
      ],
    ),
    _HelpEntry(
      icon: Icons.cloud_off_rounded,
      title: '云同步一直连接失败怎么办？',
      points: [
        '先确认服务器地址是完整的、以 https:// 开头的地址，账号与密码没有多余空格。',
        '坚果云等网盘需在「安全选项」中生成应用密码，第三方客户端一般不能直接用登录密码。',
        '只支持 https:// 地址，服务器证书不被系统信任时会直接连接失败。',
      ],
    ),
    _HelpEntry(
      icon: Icons.merge_type_rounded,
      title: '同步后出现「冲突副本」是什么？',
      points: [
        '表示同一文件在本机与云端都被改动过。应用会把其中一版另存为冲突副本，不会直接覆盖你的内容。',
        '在云同步页的冲突对比里查看两版内容，再决定用副本替换当前文件，或定位副本文件另行处理。',
      ],
    ),
    _HelpEntry(
      icon: Icons.format_bold_rounded,
      title: '高亮文字不想要加粗怎么办？',
      points: [
        '在排版面板的「高亮设置」中关闭「高亮加粗」，对话高亮与自定义高亮会恢复常规字重。',
        '底色高亮与敏感词删除线不受该开关影响，仍按原有样式显示。',
      ],
    ),
    _HelpEntry(
      icon: Icons.text_fields_rounded,
      title: '句子首字太抢眼，能调小或关掉吗？',
      points: [
        '可以。工具栏「排版」里有「句子首字加粗放大」开关，关闭后正文按常规字重显示。',
        '该效果只改变句首首字的字重与字号，不改动正文内容本身。',
      ],
    ),
    _HelpEntry(
      icon: Icons.restore_from_trash_rounded,
      title: '误删的章节还能找回来吗？',
      points: [
        '能。被删除的作品与章节会先进入「回收站」，在工具页进入回收站即可恢复。',
        '若已在回收站中彻底清除，则无法找回，重要稿件建议先做一次备份。',
      ],
    ),
    _HelpEntry(
      icon: Icons.save_outlined,
      title: '写作时内容会自动保存吗？',
      points: [
        '移动端没有手动保存按钮，正文改动会自动保存到本机。',
        '担心丢失时，确认云同步处于「已连接」状态，并定期用「备份」导出一份存档。',
      ],
    ),
    _HelpEntry(
      icon: Icons.forum_outlined,
      title: '想反馈问题或建议怎么联系？',
      points: [
        '在「关于」页点「反馈建议」可跳转到项目 Issue 页提交，也可以使用本页底部的反馈按钮。',
        '附上复现步骤、系统版本与截图，会更方便定位问题。',
      ],
    ),
    _HelpEntry(
      icon: Icons.description_outlined,
      title: '纸张模式在哪里打开？',
      points: [
        '纸张模式会把正文按 A4 分页显示，需要足够的横向空间，手机屏幕放不下，因此端内不提供。',
        '正文按屏幕宽度连续排版，字号、边距等设置照常生效；需要 A4 版式时改用导出文档。',
      ],
    ),
    _HelpEntry(
      icon: Icons.help_center_outlined,
      title: '不会用的功能去哪里查？',
      points: [
        '首页工具页「帮助」与编辑页工具卡「帮助」进入的是同一页面，可以按使用场景查阅。',
        '顶部搜索框输入关键词（如「同步」「高亮」「导出」）会即时过滤条目并自动展开命中项。',
      ],
    ),
  ];

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  /// 判断条目是否命中当前关键词
  bool _matches(_HelpEntry entry) {
    if (_keyword.isEmpty) return true;
    final keyword = _keyword.toLowerCase();
    if (entry.title.toLowerCase().contains(keyword)) return true;
    return entry.points.any((point) => point.toLowerCase().contains(keyword));
  }

  /// 更新搜索关键词
  void _onSearchChanged(String value) {
    final keyword = value.trim().toLowerCase();
    if (keyword == _keyword) return;
    setState(() => _keyword = keyword);
  }

  /// 清空搜索
  void _clearSearch() {
    _searchController.clear();
    setState(() => _keyword = '');
  }

  /// 打开问题反馈页
  Future<void> _openIssues(BuildContext context) async {
    final success = await UrlOpener.open(_issuesUrl);
    if (!context.mounted) return;
    SnackBarService.show(
      context,
      success ? '已在浏览器中打开反馈页' : '打开链接失败：$_issuesUrl',
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final guides = _guides.where(_matches).toList();
    final faqs = _faqs.where(_matches).toList();
    final hasSearch = _keyword.isNotEmpty;

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 48),
      children: [
        _buildBackButton(context),
        const SizedBox(height: 16),
        _buildHeader(context),
        const SizedBox(height: 22),
        _buildSearchField(context, colorScheme),
        const SizedBox(height: 28),

        if (!hasSearch) ...[
          _buildSectionTitle(context, '快速上手'),
          const SizedBox(height: 16),
          _buildStepList(context, colorScheme),
          const SizedBox(height: 32),
        ],

        if (!hasSearch || guides.isNotEmpty) ...[
          _buildSectionTitle(context, '功能指南'),
          const SizedBox(height: 16),
          ..._buildEntryList(context, guides),
          const SizedBox(height: 32),
        ],

        if (!hasSearch || faqs.isNotEmpty) ...[
          _buildSectionTitle(context, '常见问题'),
          const SizedBox(height: 16),
          ..._buildEntryList(context, faqs),
          const SizedBox(height: 32),
        ],

        if (hasSearch && guides.isEmpty && faqs.isEmpty) ...[
          _buildNoResult(context),
          const SizedBox(height: 32),
        ],

        _buildFeedbackCard(context),
      ],
    );
  }

  /// 顶部返回按钮：回到进入帮助页之前的根页面
  Widget _buildBackButton(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Align(
      alignment: Alignment.centerLeft,
      child: IconButton(
        icon: const Icon(Icons.arrow_back, size: 20),
        tooltip: '返回',
        style: IconButton.styleFrom(
          backgroundColor: colorScheme.surfaceContainerHigh.withValues(
            alpha: 0.2,
          ),
          foregroundColor: colorScheme.onSurfaceVariant,
          shape: const CircleBorder(),
          minimumSize: const Size(36, 36),
          maximumSize: const Size(36, 36),
          padding: EdgeInsets.zero,
        ),
        onPressed: () {
          if (!widget.embedded && Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
            return;
          }
          ref.read(homeStateProvider.notifier).setPage(HomePageEnum.settings);
        },
      ),
    );
  }

  /// 页面标题区
  Widget _buildHeader(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '帮助',
          style: context.headlineMedium?.copyWith(
            fontWeight: FontWeight.bold,
            letterSpacing: 0.2,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          '从快速上手到常见问题，遇到困惑先在这里找答案',
          style: context.bodyMedium?.copyWith(
            color: colorScheme.onSurfaceVariant,
            height: 1.5,
          ),
        ),
      ],
    );
  }

  /// 关键词搜索框
  Widget _buildSearchField(BuildContext context, ColorScheme colorScheme) {
    return TextField(
      controller: _searchController,
      onChanged: _onSearchChanged,
      textInputAction: TextInputAction.search,
      style: context.bodyMedium?.copyWith(color: colorScheme.onSurface),
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: colorScheme.surfaceContainerLowest,
        hintText: '搜索功能或问题关键词',
        hintStyle: context.bodyMedium?.copyWith(
          color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
        ),
        prefixIcon: Icon(
          Icons.search_rounded,
          size: 20,
          color: context.iconTintOr(colorScheme.onSurfaceVariant),
        ),
        suffixIcon: _keyword.isEmpty
            ? null
            : IconButton(
                icon: const Icon(Icons.close_rounded, size: 18),
                tooltip: '清空',
                onPressed: _clearSearch,
              ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 14,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: 0.6),
          ),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: 0.6),
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
            color: colorScheme.primary.withValues(alpha: 0.7),
          ),
        ),
      ),
    );
  }

  /// 分组标题行
  Widget _buildSectionTitle(BuildContext context, String title) {
    final colorScheme = Theme.of(context).colorScheme;

    return Row(
      children: [
        Text(
          title,
          style: context.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: 0.4,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Container(
            height: 1,
            color: colorScheme.outlineVariant.withValues(alpha: 0.5),
          ),
        ),
      ],
    );
  }

  /// 快速上手步骤卡片列表
  Widget _buildStepList(BuildContext context, ColorScheme colorScheme) {
    return Column(
      children: List.generate(_steps.length, (index) {
        final step = _steps[index];
        return Padding(
          padding: EdgeInsets.only(bottom: index == _steps.length - 1 ? 0 : 12),
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: colorScheme.outlineVariant.withValues(alpha: 0.6),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: colorScheme.primary.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: Text(
                    '${index + 1}',
                    style: context.bodySmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: colorScheme.primary,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        step.title,
                        style: context.bodyLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        step.description,
                        style: context.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          height: 1.55,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      }),
    );
  }

  /// 条目卡片列表（功能指南与常见问题共用）
  List<Widget> _buildEntryList(BuildContext context, List<_HelpEntry> entries) {
    return List.generate(entries.length, (index) {
      return Padding(
        padding: EdgeInsets.only(bottom: index == entries.length - 1 ? 0 : 12),
        child: _buildEntryCard(context, entries[index]),
      );
    });
  }

  Widget _buildEntryCard(BuildContext context, _HelpEntry entry) {
    final colorScheme = Theme.of(context).colorScheme;

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.6),
        ),
      ),
      child: ExpansionTile(
        key: ValueKey(entry.title + _keyword),
        initiallyExpanded: _keyword.isNotEmpty,
        shape: const Border(),
        collapsedShape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        iconColor: colorScheme.primary,
        collapsedIconColor: colorScheme.onSurfaceVariant,
        leading: Container(
          width: 34,
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: colorScheme.primary.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(entry.icon, size: 18, color: colorScheme.primary),
        ),
        title: Text(
          entry.title,
          style: context.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
        ),
        children: [
          ...entry.points.map((point) => _buildPoint(context, point)),
        ],
      ),
    );
  }

  Widget _buildPoint(BuildContext context, String text) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Container(
              width: 4,
              height: 4,
              decoration: BoxDecoration(
                color: colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
                shape: BoxShape.circle,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: context.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                height: 1.6,
                fontSize: 13,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNoResult(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.6),
        ),
      ),
      child: Column(
        children: [
          Icon(
            Icons.search_off_rounded,
            size: 28,
            color: context.iconTintOr(colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 10),
          Text(
            '没有找到相关内容',
            style: context.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Text(
            '换个关键词试试，或清空搜索查看全部说明',
            textAlign: TextAlign.center,
            style: context.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 12),
          TextButton(onPressed: _clearSearch, child: const Text('清空搜索')),
        ],
      ),
    );
  }

  Widget _buildFeedbackCard(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colorScheme.primaryContainer.withValues(alpha: 0.32),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.lightbulb_outline_rounded,
                size: 18,
                color: colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Text(
                '没有找到答案？',
                style: context.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '把你的疑问或建议提交到项目 Issue，附上使用场景与复现步骤会更容易被定位。',
            style: context.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
              height: 1.55,
            ),
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: () => _openIssues(context),
            icon: const Icon(Icons.forum_outlined, size: 18),
            label: const Text('反馈建议'),
          ),
        ],
      ),
    );
  }
}
