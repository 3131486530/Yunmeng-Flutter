import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/settings_controller.dart';
import 'package:yunmeng/core/providers/riverpod/font_service_controller.dart';
import 'package:yunmeng/core/utils/bottom_overlay.dart';
import 'package:yunmeng/core/constants/quick_input_action.dart';
import 'package:yunmeng/core/constants/word_count_floating_mode.dart';
import 'package:yunmeng/core/services/backup_service.dart';
import 'package:yunmeng/core/services/font_service.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/utils/color_utils.dart';
import 'package:yunmeng/shared/dialogs/color_picker_dialog.dart';
import 'package:yunmeng/shared/widgets/qw_dropdown.dart';
import 'package:yunmeng/shared/widgets/qw_snackbar.dart';
import 'package:yunmeng/shared/widgets/segmented_control.dart';
import '../widgets/right_sidebar_widgets.dart';
import '../widgets/auto_replace_dialog.dart';
import '../widgets/quick_input_symbols_dialog.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 其他设置面板的区块范围
///
/// 移动端「备份设置」与「其他」两个入口共用同一面板，各自只展示对应区块：
/// 「备份设置」仅展示备份设置，「其他」仅展示编辑器设置
enum OtherPanelScope {
  /// 展示全部区块
  all,

  /// 仅展示备份设置区块
  backup,

  /// 仅展示编辑器设置区块
  editor,
}

/// 其他设置面板
/// 
/// 包含其他相关的设置项：自动保存、自动备份、查看快捷键等
/// [scope] 决定展示的区块范围，供移动端按入口拆分区块
class OtherPanel extends ConsumerStatefulWidget {
  /// 区块展示范围
  final OtherPanelScope scope;

  const OtherPanel({super.key, this.scope = OtherPanelScope.all});

  @override
  ConsumerState<OtherPanel> createState() => _OtherPanelState();
}

class _OtherPanelState extends ConsumerState<OtherPanel> {
  /// 字数浮窗字体下拉框重建标记（选择字体文件后强制回显当前字体）
  int _wordCountFontDropdownNonce = 0;

  @override
  Widget build(BuildContext context) {
    // 设置变化后重建，以应用新的设置值
    ref.watch(settingsProvider.select((state) => state.revision));
    // 字体导入完成后同步字体候选列表
    ref.watch(fontProvider.select((state) => state.revision));
    final settingsService = SettingsService.instance;
    final colorScheme = Theme.of(context).colorScheme;
    
    // 从 SettingsService 读取当前设置值
    final autoBackupEnabled = settingsService.autoBackupEnabled;
    final backupInterval = settingsService.backupInterval;
    final historyRetentionDays = settingsService.historyRetentionDays;
    final openChapterCursorMode = settingsService.openChapterCursorMode;
    final previewModeEnabled = settingsService.previewModeEnabled;
    final quickInputBarEnabled = settingsService.quickInputBarEnabled;
    final punctuationAutoCompleteEnabled = settingsService.punctuationAutoCompleteEnabled;
    final pairedSymbolEnterJumpEnabled = settingsService.pairedSymbolEnterJumpEnabled;
    final quickInputBarLeftAction = settingsService.quickInputBarLeftAction;
    final quickInputBarRightAction = settingsService.quickInputBarRightAction;
    final quickInputBarThirdAction = settingsService.quickInputBarThirdAction;
    final quickInputBarFourthAction = settingsService.quickInputBarFourthAction;
    final quickInputBarFifthAction = settingsService.quickInputBarFifthAction;
    final wordCountFloatingEnabled = settingsService.wordCountFloatingEnabled;
    final wordCountFloatingPosition = settingsService.wordCountFloatingPosition;
    final wordCountFloatingSpeedEnabled = settingsService.wordCountFloatingSpeedEnabled;
    final wordCountFloatingMode = settingsService.wordCountFloatingMode;
    final wordCountFloatingWordCountEnabled = settingsService.wordCountFloatingWordCountEnabled;
    final wordCountFloatingHideWordSuffix = settingsService.wordCountFloatingHideWordSuffix;
    final bottomStatusBarEnabled = settingsService.bottomStatusBarEnabled;
    
    // 使用 Column 布局，确保内容区域自适应填充剩余空间
    return Container(
      color: colorScheme.surface.withValues(alpha: 0.3),
      child: Column(
        children: [
          // 内容区域使用 Expanded + SingleChildScrollView 防止溢出
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 保存设置区块（移动端自动保存常开，不提供该设置项）
                  
                  
                  // 备份设置区块（「其他」入口下隐藏）
                  if (widget.scope != OtherPanelScope.editor)
                    _buildBackupSettingsSection(context, autoBackupEnabled, backupInterval, historyRetentionDays),

                  // 两区块同时展示时的间距
                  if (widget.scope == OtherPanelScope.all)
                    const SizedBox(height: 20),

                  // 编辑器行为设置区块（「备份设置」入口下隐藏）
                  if (widget.scope != OtherPanelScope.backup)
                    _buildEditorBehaviorSection(context, openChapterCursorMode, previewModeEnabled),

                  // 编辑器背景设置区块（原「布局设置」面板的背景项，归入其它设置）
                  if (widget.scope != OtherPanelScope.backup) ...[
                    const SizedBox(height: 20),
                    _buildEditorBackgroundSection(context),
                  ],

                  // 界面显示设置区块（「备份设置」入口下隐藏）
                  if (widget.scope != OtherPanelScope.backup) ...[
                    const SizedBox(height: 20),
                    _buildInterfaceSection(context, bottomStatusBarEnabled),
                  ],

                  // 输入习惯设置区块（「备份设置」入口下隐藏）

                  // 快捷输入设置区块（移动端专属，「备份设置」入口下隐藏）
                  if (widget.scope != OtherPanelScope.backup) ...[
                    const SizedBox(height: 20),
                    _buildQuickInputSection(
                      context,
                      quickInputBarEnabled,
                      punctuationAutoCompleteEnabled,
                      pairedSymbolEnterJumpEnabled,
                      quickInputBarLeftAction,
                      quickInputBarRightAction,
                      quickInputBarThirdAction,
                      quickInputBarFourthAction,
                      quickInputBarFifthAction,
                    ),
                  ],

                  // 字数浮窗设置区块（移动端专属，「备份设置」入口下隐藏）
                  if (widget.scope != OtherPanelScope.backup) ...[
                    const SizedBox(height: 20),
                    _buildWordCountFloatingSection(
                      context,
                      wordCountFloatingEnabled,
                      wordCountFloatingPosition,
                      wordCountFloatingSpeedEnabled,
                      wordCountFloatingWordCountEnabled,
                      wordCountFloatingHideWordSuffix,
                      wordCountFloatingMode,
                    ),
                  ],

                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 构建备份设置区块
  Widget _buildBackupSettingsSection(BuildContext context, bool autoBackupEnabled, int backupInterval, int historyRetentionDays) {
    // 滑块值：1~365 对应天数，366 对应永久保留（映射到 historyRetentionDays = 0）
    final sliderValue = historyRetentionDays == 0 ? 366.0 : historyRetentionDays.toDouble();

    return SettingsSection(
      title: '备份设置',
      icon: Icons.backup_outlined,
      children: [
        SwitchSettingItem(
          icon: Icons.auto_mode_outlined,
          label: '自动备份',
          value: autoBackupEnabled,
          onChanged: (value) {
            SettingsService.instance.updateAutoBackupEnabled(value);
            if (value) {
              // 重新开启时必须补回计时器：关闭期间计时器已被取消且不会自行重建，
              // 不在此恢复则本次会话内自动备份将不再触发
              BackupService.instance.restartAllBackupTimers();
            } else {
              // 暂停而非停止：保留各标签页登记信息，供重新开启时恢复
              BackupService.instance.pauseAllBackupTimers();
            }
            setState(() {});
          },
        ),
        if (autoBackupEnabled) ...[
          SliderSettingItem(
            icon: Icons.timer_outlined,
            label: '备份间隔',
            value: backupInterval.toDouble(),
            min: 1,
            max: 120,
            divisions: 119,
            unit: ' 分钟',
            decimalPlaces: 0,
            onChanged: (value) {
              SettingsService.instance.updateBackupInterval(value.toInt(), debounce: true);
              BackupService.instance.restartAllBackupTimers();
              setState(() {});
            },
          ),
          _buildRetentionDaysSlider(context, sliderValue),
        ],
      ],
    );
  }

  /// 构建历史记录保存天数滑块
  ///
  /// 滑块范围 1~366，其中 1~365 对应天数，366 对应"永久保留"
  Widget _buildRetentionDaysSlider(BuildContext context, double sliderValue) {
    final colorScheme = Theme.of(context).colorScheme;

    // 显示文本：1~365 显示"X 天"，366 显示"永久"
    final displayText = sliderValue == 366 ? '永久' : '${sliderValue.toInt()} 天';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 第一行：图标 + 标签 + 当前数值显示
          Row(
            children: [
              Icon(Icons.history_outlined, size: 18, color: context.iconTintOr(colorScheme.onSurfaceVariant)),
              const SizedBox(width: 10),
              Text(
                '保存天数',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(color: colorScheme.onSurface),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: colorScheme.primaryContainer.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  displayText,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colorScheme.primary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // 第二行：滑块控件
          SliderTheme(
            data: SliderThemeData(
              trackHeight: 2,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              activeTrackColor: colorScheme.primary,
              inactiveTrackColor: colorScheme.surfaceContainerHighest,
              thumbColor: colorScheme.primary,
              overlayColor: colorScheme.primary.withValues(alpha: 0.12),
            ),
            child: Slider(
              value: sliderValue,
              min: 1,
              max: 366,
              divisions: 365,
              onChanged: (value) {
                // 366 映射为 0（永久保留），1~365 映射为对应天数
                final days = value == 366 ? 0 : value.toInt();
                SettingsService.instance.updateHistoryRetentionDays(days, debounce: true);
                setState(() {});
              },
            ),
          ),
        ],
      ),
    );
  }

  /// 构建编辑器背景设置区块
  ///
  /// 原「布局设置」面板中的背景相关设置，随布局面板撤并入其它设置。
  Widget _buildEditorBackgroundSection(BuildContext context) {
    final settings = SettingsService.instance;
    final colorScheme = Theme.of(context).colorScheme;
    // 背景色模式与分段索引的映射
    const modeList = ['default', 'custom'];
    final int rawIndex = modeList.indexOf(settings.editorBackgroundMode);
    final int selectedIndex = rawIndex < 0 ? 0 : rawIndex;

    return SettingsSection(
      title: '编辑器背景',
      icon: Icons.format_color_fill_rounded,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const SizedBox(width: 2),
                  Icon(Icons.color_lens_outlined, size: 16, color: context.iconTintOr(colorScheme.onSurfaceVariant)),
                  const SizedBox(width: 10),
                  Text(
                    '背景色',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          color: colorScheme.onSurface,
                        ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              SegmentedControl(
                labels: const ['跟随主题', '自定义'],
                selectedIndex: selectedIndex,
                onChanged: (index) {
                  settings.updateEditorBackgroundMode(modeList[index]);
                  setState(() {});
                },
              ),
              const SizedBox(height: 6),
            ],
          ),
        ),
        // 自定义模式下显示颜色选择项
        if (settings.editorBackgroundMode == 'custom') ...[
          const SettingDivider(),
          SettingItem(
            icon: Icons.palette_outlined,
            label: '背景颜色',
            trailing: ColorIndicator(
              color: ColorUtils.getEditorBackgroundColorForTheme(context),
            ),
            onTap: () => _showEditorBackgroundColorPicker(context),
          ),
        ],
        // 纸张模式背景淡化开关（移动端不提供纸张模式，隐藏此项）
        
      ],
    );
  }

  /// 显示编辑器背景颜色选择器对话框
  void _showEditorBackgroundColorPicker(BuildContext context) {
    ColorPickerDialog.show(
      context: context,
      title: '选择编辑器背景颜色',
      initialColorHex: ColorUtils.getEditorBackgroundColorHexForTheme(context),
      onColorSelected: (colorHex) {
        ColorUtils.updateEditorBackgroundColorForTheme(context, colorHex);
        setState(() {});
      },
    );
  }

  /// 构建编辑器行为设置区块
  Widget _buildEditorBehaviorSection(BuildContext context, String openChapterCursorMode, bool previewModeEnabled) {
    // 打开文件时光标定位模式的选项列表
    const cursorModeItems = [
      DropdownItem(displayText: '默认', value: 'default'),
      DropdownItem(displayText: '定位至文末', value: 'end'),
      DropdownItem(displayText: '上一次编辑', value: 'lastEdit'),
    ];

    return SettingsSection(
      title: '编辑器设置',
      icon: Icons.edit_outlined,
      children: [
        // 标签文字和下拉框分行显示
        _buildDropdownSettingItem(
          context,
          icon: Icons.open_in_new,
          label: '打开文件时',
          value: openChapterCursorMode,
          items: cursorModeItems,
          onChanged: (value) {
            SettingsService.instance.updateOpenChapterCursorMode(value);
            setState(() {});
          },
        ),
        // 光标颜色：默认跟随主题主色，可自定义
        _buildCursorColorItem(context),
        // 静态光标开关：开启后正文光标常亮、不做闪烁动画
        SwitchSettingItem(
          icon: Icons.border_color_outlined,
          label: '静态光标',
          value: SettingsService.instance.staticCursorEnabled,
          onChanged: (value) {
            SettingsService.instance.updateStaticCursorEnabled(value);
            setState(() {});
          },
        ),
        // 呼吸式顺滑光标开关：光标透明度平滑过渡，不做硬切换式闪烁
        // 与静态光标互为开关，关闭其一即自动开启另一个，不会回落到系统闪烁光标
        SwitchSettingItem(
          icon: Icons.opacity_outlined,
          label: '呼吸式顺滑光标',
          value: SettingsService.instance.breathingCursorEnabled,
          onChanged: (value) {
            SettingsService.instance.updateBreathingCursorEnabled(value);
            setState(() {});
          },
        ),
        // 预览模式开关（移动端不提供预览模式，隐藏此项）
        
      ],
    );
  }

  /// 快捷输入栏右侧操作区图标的候选项（由动作枚举统一生成，含「无」）
  ///
  /// 关键词高亮已改为常驻开启且不再提供开关，故从候选项中剔除该项，
  /// 避免用户选中后得到空白图标位（枚举仍保留以兼容旧配置的持久化取值）。
  static final List<DropdownItem> _quickInputActionItems = QuickInputAction.values
      .where((action) => action != QuickInputAction.keywordToggle)
      .map((action) => DropdownItem(displayText: action.label, value: action.id))
      .toList();

  /// 构建快捷输入设置区块（移动端专属）
  ///
  /// 管理键盘上方的快捷输入栏、标点自动补全与成对符号回车跳出，
  /// 并支持自定义快捷输入栏右侧操作区两个图标的种类与左右顺序（可选「无」隐藏），
  /// 以及编辑快捷输入栏显示的符号列表与自动替换规则
  Widget _buildQuickInputSection(
    BuildContext context,
    bool quickInputBarEnabled,
    bool punctuationAutoCompleteEnabled,
    bool pairedSymbolEnterJumpEnabled,
    QuickInputAction leftAction,
    QuickInputAction rightAction,
    QuickInputAction thirdAction,
    QuickInputAction fourthAction,
    QuickInputAction fifthAction,
  ) {
    final colorScheme = Theme.of(context).colorScheme;

    return SettingsSection(
      title: '快捷输入',
      icon: Icons.bolt_outlined,
      children: [
        SwitchSettingItem(
          icon: Icons.keyboard_alt_outlined,
          label: '快捷输入栏',
          value: quickInputBarEnabled,
          onChanged: (value) {
            SettingsService.instance.updateQuickInputBarEnabled(value);
            setState(() {});
          },
        ),
        // 图标配置与符号列表仅在快捷输入栏开启后可调
        if (quickInputBarEnabled) ...[
          // 符号列表编辑入口
          InkWellSettingItem(
            icon: Icons.format_quote_rounded,
            label: '符号列表',
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 15),
            trailing: Icon(Icons.chevron_right_rounded, size: 18, color: context.iconTintOr(colorScheme.onSurfaceVariant)),
            onTap: () => showQuickInputSymbolsDialog(context: context),
          ),
          _buildDropdownSettingItem(
            context,
            icon: leftAction.icon,
            label: '右侧图标一',
            value: leftAction.id,
            items: _quickInputActionItems,
            onChanged: (value) => _updateQuickInputAction(
              slot: 0,
              action: QuickInputAction.fromId(value, fallback: leftAction),
            ),
          ),
          _buildDropdownSettingItem(
            context,
            icon: rightAction.icon,
            label: '右侧图标二',
            value: rightAction.id,
            items: _quickInputActionItems,
            onChanged: (value) => _updateQuickInputAction(
              slot: 1,
              action: QuickInputAction.fromId(value, fallback: rightAction),
            ),
          ),
          _buildDropdownSettingItem(
            context,
            icon: thirdAction.icon,
            label: '右侧图标三',
            value: thirdAction.id,
            items: _quickInputActionItems,
            onChanged: (value) => _updateQuickInputAction(
              slot: 2,
              action: QuickInputAction.fromId(value, fallback: thirdAction),
            ),
          ),
          _buildDropdownSettingItem(
            context,
            icon: fourthAction.icon,
            label: '右侧图标四',
            value: fourthAction.id,
            items: _quickInputActionItems,
            onChanged: (value) => _updateQuickInputAction(
              slot: 3,
              action: QuickInputAction.fromId(value, fallback: fourthAction),
            ),
          ),
          _buildDropdownSettingItem(
            context,
            icon: fifthAction.icon,
            label: '右侧图标五',
            value: fifthAction.id,
            items: _quickInputActionItems,
            onChanged: (value) => _updateQuickInputAction(
              slot: 4,
              action: QuickInputAction.fromId(value, fallback: fifthAction),
            ),
          ),
        ],
        SwitchSettingItem(
          icon: Icons.auto_fix_high_outlined,
          label: '标点自动补全',
          value: punctuationAutoCompleteEnabled,
          onChanged: (value) {
            SettingsService.instance.updatePunctuationAutoCompleteEnabled(value);
            setState(() {});
          },
        ),
        SwitchSettingItem(
          icon: Icons.keyboard_return,
          label: '成对符号回车跳出',
          value: pairedSymbolEnterJumpEnabled,
          onChanged: (value) {
            SettingsService.instance.updatePairedSymbolEnterJumpEnabled(value);
            setState(() {});
          },
        ),
        // 自动替换规则配置入口
        InkWellSettingItem(
          icon: Icons.repeat_rounded,
          label: '自动替换',
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 15),
          trailing: Icon(Icons.chevron_right_rounded, size: 18, color: context.iconTintOr(colorScheme.onSurfaceVariant)),
          onTap: () => showAutoReplaceRulesDialog(context: context),
        ),
      ],
    );
  }

  /// 更新快捷输入栏右侧操作区某一个图标槽位的动作
  ///
  /// [slot] 0/1/2/3/4 依次对应「右侧图标一/二/三/四/五」。
  /// 普通动作在全部槽位中互斥：所选动作已出现在其它槽位时与当前槽位交换位置；
  /// 「无」允许重复设置（该槽位不显示图标），不参与互斥交换。
  void _updateQuickInputAction({required int slot, required QuickInputAction action}) {
    final service = SettingsService.instance;
    final List<QuickInputAction> slots = <QuickInputAction>[
      service.quickInputBarLeftAction,
      service.quickInputBarRightAction,
      service.quickInputBarThirdAction,
      service.quickInputBarFourthAction,
      service.quickInputBarFifthAction,
    ];
    if (slot < 0 || slot >= slots.length) return;

    if (!action.isNone) {
      // 同一动作只允许出现一次：与已占用该动作的槽位互换
      final int occupied = slots.indexWhere((QuickInputAction item) => item == action && item != QuickInputAction.none);
      if (occupied >= 0 && occupied != slot) {
        final QuickInputAction old = slots[slot];
        slots[slot] = action;
        slots[occupied] = old;
        service.updateQuickInputBarActions(slots[0], slots[1], slots[2], slots[3], slots[4]);
        setState(() {});
        return;
      }
    }

    slots[slot] = action;
    service.updateQuickInputBarActions(slots[0], slots[1], slots[2], slots[3], slots[4]);
    setState(() {});
  }

  /// 构建带图标标签与下拉框的设置项
  ///
  /// 标签与下拉框分行显示，下拉框独占一行以充分利用面板宽度；
  /// [icon] 传 null 时（如快捷输入图标被设为「无」）以等宽空白占位保持文字对齐
  Widget _buildDropdownSettingItem(
    BuildContext context, {
    required IconData? icon,
    required String label,
    required String value,
    required List<DropdownItem> items,
    required ValueChanged<String> onChanged,
    Key? dropdownKey,
  }) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 标签行：图标 + 文字（无图标时保留 18 宽的空白占位）
          Row(
            children: [
              if (icon == null)
                const SizedBox(width: 18)
              else
                Icon(icon, size: 18, color: context.iconTintOr(colorScheme.onSurfaceVariant)),
              const SizedBox(width: 10),
              Text(
                label,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(color: colorScheme.onSurface),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // 下拉框独占一行
          CustomDropdown(
            key: dropdownKey,
            width: double.infinity,
            value: value,
            items: items,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  /// 字数浮窗显示样式的候选项（由模式枚举统一生成）
  static final List<DropdownItem> _wordCountFloatingModeItems = WordCountFloatingMode.values
      .map((mode) => DropdownItem(displayText: mode.label, value: mode.id))
      .toList();

  /// 字数浮窗字号候选项（6~24 号，纯数字）
  static final List<DropdownItem> _wordCountFloatingFontSizeItems = List<DropdownItem>.generate(
    19,
    (index) {
      final int size = 6 + index;
      return DropdownItem(displayText: '$size', value: '$size');
    },
  );

  /// 字数浮窗字体下拉框中「选择字体文件…」选项的取值
  static const String _pickWordCountFontValue = '__pick_word_count_font__';

  /// 字数浮窗可选字体列表（用户自行导入的自定义字体）
  ///
  /// 字数浮窗字体完全由用户自定义：默认跟随系统，
  /// 也可在此导入任意 ttf/otf/ttc 字体文件后独立使用
  List<DropdownItem> _buildWordCountFloatingFontItems() {
    final fonts = FontService().userFonts;
    if (fonts.isEmpty) return const [];
    return fonts
        .map((font) => DropdownItem(displayText: font.displayName, value: font.fontFamily))
        .toList();
  }

  /// 导入自定义字体文件并应用到字数浮窗
  Future<void> _pickWordCountFloatingFont() async {
    // 先重建下拉框，避免其把「选择字体文件」当作已选项停留在触发器上
    setState(() => _wordCountFontDropdownNonce++);

    PlatformFile? result;
    try {
      result = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['ttf', 'otf', 'ttc'],
      );
    } catch (e) {
      if (mounted) SnackBarService.show(context, '无法打开文件选择器');
      return;
    }

    // 选择器可能返回空列表，此时取 single 会抛 StateError，按「未选择」处理
    final String? path =
        result?.path;
    if (path == null) return; // 用户取消了选择

    final info = await ref.read(fontProvider.notifier).importFontFile(path);
    if (!mounted) return;
    if (info == null) {
      SnackBarService.show(context, '字体文件无法解析，请更换字体文件');
      return;
    }
    await SettingsService.instance.updateWordCountFloatingFontFamily(info.fontFamily);
    if (mounted) setState(() {});
  }

  /// 构建字数浮窗字体颜色设置项
  ///
  /// 未自定义时跟随主题文字颜色，自定义后单独作用于浮窗文字
  Widget _buildWordCountFloatingFontColorItem(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final String? hex = isDark
        ? SettingsService.instance.wordCountFloatingFontColorDark
        : SettingsService.instance.wordCountFloatingFontColorLight;
    final bool isCustom = hex != null && hex.isNotEmpty;
    final Color previewColor = isCustom ? ColorUtils.parseHex(hex) : colorScheme.onSurface;

    return InkWellSettingItem(
      icon: Icons.color_lens_outlined,
      label: '字体颜色',
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 15),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 18,
            height: 18,
            decoration: BoxDecoration(
              color: previewColor,
              shape: BoxShape.circle,
              border: Border.all(color: colorScheme.outlineVariant),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            isCustom ? hex.toUpperCase() : '跟随主题',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
          ),
          const SizedBox(width: 4),
          Icon(Icons.chevron_right_rounded, size: 18, color: context.iconTintOr(colorScheme.onSurfaceVariant)),
        ],
      ),
      onTap: () => _showWordCountFloatingFontColorSheet(context),
    );
  }

  /// 弹出字数浮窗字体颜色选择面板
  Future<void> _showWordCountFloatingFontColorSheet(BuildContext context) async {
    final colorScheme = Theme.of(context).colorScheme;
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final String? currentHex = isDark
        ? SettingsService.instance.wordCountFloatingFontColorDark
        : SettingsService.instance.wordCountFloatingFontColorLight;

    await showFocusSafeBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: Icon(Icons.palette_outlined, color: context.iconTintOr(colorScheme.onSurfaceVariant)),
                title: const Text('跟随主题'),
                subtitle: const Text('使用当前主题的文字颜色'),
                trailing: currentHex == null || currentHex.isEmpty
                    ? const Icon(Icons.check_rounded, size: 20)
                    : null,
                onTap: () async {
                  Navigator.of(sheetContext).pop();
                  await SettingsService.instance.updateWordCountFloatingFontColorLight(null);
                  await SettingsService.instance.updateWordCountFloatingFontColorDark(null);
                  if (mounted) setState(() {});
                },
              ),
              ListTile(
                leading: Icon(Icons.colorize_outlined, color: context.iconTintOr(colorScheme.onSurfaceVariant)),
                title: const Text('自定义颜色'),
                subtitle: const Text('从调色板中选择浮窗文字颜色'),
                onTap: () async {
                  Navigator.of(sheetContext).pop();
                  await ColorPickerDialog.show(
                    context: context,
                    title: '字体颜色',
                    initialColorHex: currentHex,
                    onColorSelected: (colorHex) async {
                      if (isDark) {
                        await SettingsService.instance.updateWordCountFloatingFontColorDark(colorHex);
                      } else {
                        await SettingsService.instance.updateWordCountFloatingFontColorLight(colorHex);
                      }
                      if (mounted) setState(() {});
                    },
                  );
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  /// 构建字数浮窗设置区块（移动端专属）
  ///
  /// 管理叠加在编辑器上的字数浮窗：开关、显示位置、显示样式、字数与码字速度
  Widget _buildWordCountFloatingSection(
    BuildContext context,
    bool enabled,
    String position,
    bool speedEnabled,
    bool wordCountEnabled,
    bool hideWordSuffix,
    WordCountFloatingMode mode,
  ) {
    // 浮窗显示位置选项
    const positionItems = [
      DropdownItem(displayText: '左上', value: 'topLeft'),
      DropdownItem(displayText: '右上', value: 'topRight'),
      DropdownItem(displayText: '左下', value: 'bottomLeft'),
      DropdownItem(displayText: '右下', value: 'bottomRight'),
    ];

    return SettingsSection(
      title: '字数浮窗',
      icon: Icons.picture_in_picture_alt_outlined,
      children: [
        SwitchSettingItem(
          icon: Icons.visibility_outlined,
          label: '开启',
          value: enabled,
          onChanged: (value) {
            SettingsService.instance.updateWordCountFloatingEnabled(value);
            setState(() {});
          },
        ),
        // 显示位置、显示样式与码字速度在浮窗开启后才可配置
        if (enabled) ...[
          _buildDropdownSettingItem(
            context,
            icon: Icons.pin_drop_outlined,
            label: '显示位置',
            value: position,
            items: positionItems,
            onChanged: (value) {
              SettingsService.instance.updateWordCountFloatingPosition(value);
              setState(() {});
            },
          ),
          _buildDropdownSettingItem(
            context,
            icon: Icons.text_fields_outlined,
            label: '显示样式',
            value: mode.id,
            items: _wordCountFloatingModeItems,
            onChanged: (value) {
              SettingsService.instance.updateWordCountFloatingMode(WordCountFloatingMode.fromId(value));
              setState(() {});
            },
          ),
          _buildDropdownSettingItem(
            context,
            icon: Icons.font_download_outlined,
            label: '字体',
            value: SettingsService.instance.wordCountFloatingFontFamily ?? '',
            dropdownKey: ValueKey('word-count-font-$_wordCountFontDropdownNonce'),
            items: [
              const DropdownItem(displayText: '跟随系统', value: ''),
              ..._buildWordCountFloatingFontItems(),
              const DropdownItem(
                displayText: '选择字体文件…',
                value: _pickWordCountFontValue,
              ),
            ],
            onChanged: (value) {
              if (value == _pickWordCountFontValue) {
                _pickWordCountFloatingFont();
                return;
              }
              SettingsService.instance
                  .updateWordCountFloatingFontFamily(value.isEmpty ? null : value);
              setState(() {});
            },
          ),
          _buildDropdownSettingItem(
            context,
            icon: Icons.format_size,
            label: '字号',
            value: '${SettingsService.instance.wordCountFloatingFontSize.round()}',
            items: _wordCountFloatingFontSizeItems,
            onChanged: (value) {
              final size = double.tryParse(value);
              if (size == null) return;
              SettingsService.instance.updateWordCountFloatingFontSize(size);
              setState(() {});
            },
          ),
          _buildWordCountFloatingFontColorItem(context),
          SwitchSettingItem(
            icon: Icons.text_fields_outlined,
            label: '字数统计',
            value: wordCountEnabled,
            onChanged: (value) {
              SettingsService.instance.updateWordCountFloatingWordCountEnabled(value);
              setState(() {});
            },
          ),
          SwitchSettingItem(
            icon: Icons.short_text_outlined,
            label: '隐藏「字」后缀',
            value: hideWordSuffix,
            onChanged: (value) {
              SettingsService.instance.updateWordCountFloatingHideWordSuffix(value);
              setState(() {});
            },
          ),
          SwitchSettingItem(
            icon: Icons.speed_outlined,
            label: '码字速度',
            value: speedEnabled,
            onChanged: (value) {
              SettingsService.instance.updateWordCountFloatingSpeedEnabled(value);
              setState(() {});
            },
          ),
        ],
      ],
    );
  }

  /// 构建界面显示设置区块
  ///
  /// 控制编辑器底部信息栏的显隐，章节编辑器与大纲编辑器同时生效
  Widget _buildInterfaceSection(BuildContext context, bool bottomStatusBarEnabled) {
    return SettingsSection(
      title: '界面显示',
      icon: Icons.dashboard_customize_outlined,
      children: [
        SwitchSettingItem(
          icon: Icons.view_agenda_outlined,
          label: '底部信息栏',
          value: bottomStatusBarEnabled,
          onChanged: (value) {
            SettingsService.instance.updateBottomStatusBarEnabled(value);
            setState(() {});
          },
        ),
      ],
    );
  }

  /// 构建光标颜色设置项
  ///
  /// 未自定义时跟随主题主色；点击后可选择跟随主题或自定义颜色
  Widget _buildCursorColorItem(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final String? hex = ColorUtils.getCursorColorHexForTheme(context);
    final Color previewColor = ColorUtils.getCursorColorForTheme(context, colorScheme.primary);
    final bool isCustom = hex != null && hex.isNotEmpty;

    return InkWellSettingItem(
      icon: Icons.colorize_outlined,
      label: '光标颜色',
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 15),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 18,
            height: 18,
            decoration: BoxDecoration(
              color: previewColor,
              shape: BoxShape.circle,
              border: Border.all(color: colorScheme.outlineVariant),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            isCustom ? hex.toUpperCase() : '跟随主题',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
          ),
          const SizedBox(width: 4),
          Icon(Icons.chevron_right_rounded, size: 18, color: context.iconTintOr(colorScheme.onSurfaceVariant)),
        ],
      ),
      onTap: () => _showCursorColorSheet(context, previewColor, isCustom),
    );
  }

  /// 弹出光标颜色的选择面板
  ///
  /// 提供「跟随主题」与「自定义颜色」两个入口，自定义走调色板对话框
  Future<void> _showCursorColorSheet(BuildContext context, Color previewColor, bool isCustom) async {
    final colorScheme = Theme.of(context).colorScheme;

    // 统一走底部面板焦点保护，避免面板被输入法顶起、关闭后焦点被正文抢走
    await showFocusSafeBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: Icon(Icons.palette_outlined, color: context.iconTintOr(colorScheme.onSurfaceVariant)),
                title: const Text('跟随主题'),
                subtitle: const Text('使用当前主题的主色作为光标颜色'),
                trailing: isCustom ? null : const Icon(Icons.check_rounded, size: 20),
                onTap: () async {
                  Navigator.of(sheetContext).pop();
                  await ColorUtils.updateCursorColorForTheme(context, null);
                  if (mounted) setState(() {});
                },
              ),
              ListTile(
                leading: Icon(Icons.colorize_outlined, color: context.iconTintOr(colorScheme.onSurfaceVariant)),
                title: const Text('自定义颜色'),
                subtitle: const Text('从调色板中选择光标颜色'),
                onTap: () async {
                  Navigator.of(sheetContext).pop();
                  await ColorPickerDialog.show(
                    context: context,
                    title: '光标颜色',
                    initialColorHex: ColorUtils.getCursorColorHexForTheme(context),
                    onColorSelected: (colorHex) async {
                      await ColorUtils.updateCursorColorForTheme(context, colorHex);
                      if (mounted) setState(() {});
                    },
                  );
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }
}
