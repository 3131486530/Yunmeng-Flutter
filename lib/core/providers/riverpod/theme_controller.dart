import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/settings_controller.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/services/font_service.dart';
import 'package:yunmeng/core/services/settings_service.dart';
import 'package:yunmeng/core/theme/app_theme.dart';
import 'package:yunmeng/core/theme/builtin_themes.dart';
import 'package:yunmeng/core/theme/custom_theme.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';
import 'package:yunmeng/core/utils/color_utils.dart';

/// 主题状态（不可变）
///
/// 由 [ThemeController] 持有，涵盖主题模式、自定义主题列表、界面字体与
/// 界面字体颜色；所有字段只在 [ThemeController] 内通过 [copyWith] 更新。
@immutable
class ThemeState {
  const ThemeState({
    this.themeMode = ThemeMode.light,
    this.customThemes = const [],
    this.activeCustomThemeId,
    this.appFontFamily,
    this.appFontScale = 1.2,
    this.uiFontColorLight,
    this.uiFontColorDark,
    this.uiIconColor,
  });

  /// 当前主题模式
  final ThemeMode themeMode;

  /// 已保存的自定义主题列表
  final List<CustomTheme> customThemes;

  /// 当前激活的自定义主题 ID（null 表示使用内置主题）
  final String? activeCustomThemeId;

  /// 当前应用界面字体名称（null 表示跟随系统默认字体）
  final String? appFontFamily;

  /// 当前应用界面字号缩放倍数（1.2 表示默认大小）
  final double appFontScale;

  /// 亮色模式下的界面字体颜色（null 表示跟随主题文字颜色）
  final String? uiFontColorLight;

  /// 暗色模式下的界面字体颜色（null 表示跟随主题文字颜色）
  final String? uiFontColorDark;

  /// 界面图标颜色（null 表示跟随当前配色方案）
  final String? uiIconColor;

  /// 当前激活的主题
  ///
  /// 未激活时返回 null（表示使用默认配色）；依次在自定义主题与内置主题预设中
  /// 查找，均未匹配时返回 null
  CustomTheme? get activeCustomTheme {
    final String? id = activeCustomThemeId;
    if (id == null) return null;
    for (final CustomTheme theme in customThemes) {
      if (theme.id == id) return theme;
    }
    return BuiltinThemes.byId(id);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ThemeState &&
        other.themeMode == themeMode &&
        listEquals(other.customThemes, customThemes) &&
        other.activeCustomThemeId == activeCustomThemeId &&
        other.appFontFamily == appFontFamily &&
        other.appFontScale == appFontScale &&
        other.uiFontColorLight == uiFontColorLight &&
        other.uiFontColorDark == uiFontColorDark &&
        other.uiIconColor == uiIconColor;
  }

  @override
  int get hashCode => Object.hash(
        themeMode,
        Object.hashAll(customThemes),
        activeCustomThemeId,
        appFontFamily,
        appFontScale,
        uiFontColorLight,
        uiFontColorDark,
        uiIconColor,
      );
}

/// 未传参标记，用于 [ThemeState.copyWith] 区分「不修改」与「显式置空」
const Object _unset = Object();

extension on ThemeState {
  /// 生成新状态；可空字段用 [_unset] 占位判断，支持显式置空
  ThemeState copyWithState({
    ThemeMode? themeMode,
    List<CustomTheme>? customThemes,
    Object? activeCustomThemeId = _unset,
    Object? appFontFamily = _unset,
    double? appFontScale,
    Object? uiFontColorLight = _unset,
    Object? uiFontColorDark = _unset,
    Object? uiIconColor = _unset,
  }) {
    return ThemeState(
      themeMode: themeMode ?? this.themeMode,
      customThemes: customThemes ?? this.customThemes,
      activeCustomThemeId: identical(activeCustomThemeId, _unset)
          ? this.activeCustomThemeId
          : activeCustomThemeId as String?,
      appFontFamily:
          identical(appFontFamily, _unset) ? this.appFontFamily : appFontFamily as String?,
      appFontScale: appFontScale ?? this.appFontScale,
      uiFontColorLight: identical(uiFontColorLight, _unset)
          ? this.uiFontColorLight
          : uiFontColorLight as String?,
      uiFontColorDark: identical(uiFontColorDark, _unset)
          ? this.uiFontColorDark
          : uiFontColorDark as String?,
      uiIconColor:
          identical(uiIconColor, _unset) ? this.uiIconColor : uiIconColor as String?,
    );
  }
}

/// 主题控制器
///
/// 迁移自原 ThemeProvider（ChangeNotifier）：状态收敛为不可变 [ThemeState]，
/// 写入统一走 [state] 赋值，靠 [ThemeState] 的 == 判重；跨模块的
/// SettingsService 变更通过监听同步进 Riverpod，并在销毁时移除监听。
class ThemeController extends Notifier<ThemeState> {
  /// 主题构建需要读取最新状态，故保留 controller 侧的派生 getter
  ThemeMode get themeMode => state.themeMode;

  List<CustomTheme> get customThemes => state.customThemes;

  String? get activeCustomThemeId => state.activeCustomThemeId;

  CustomTheme? get activeCustomTheme => state.activeCustomTheme;

  String? get appFontFamily => state.appFontFamily;

  double get appFontScale => state.appFontScale;

  String? get uiIconColor => state.uiIconColor;

  /// 获取亮色主题数据
  ///
  /// 激活了自定义主题时返回基于自定义关键色构建的主题，否则返回内置亮色主题
  ThemeData get lightTheme {
    final CustomTheme? custom = state.activeCustomTheme;
    final ThemeData base = custom == null
        ? AppTheme.lightTheme(fontFamily: state.appFontFamily)
        : AppTheme.buildCustom(custom, Brightness.light, fontFamily: state.appFontFamily);
    return _applyIconColor(_applyUiFontColor(base, isDark: false));
  }

  /// 获取暗色主题数据
  ///
  /// 激活了自定义主题时返回基于自定义关键色构建的主题，否则返回内置暗色主题
  ThemeData get darkTheme {
    final CustomTheme? custom = state.activeCustomTheme;
    final ThemeData base = custom == null
        ? AppTheme.darkTheme(fontFamily: state.appFontFamily)
        : AppTheme.buildCustom(custom, Brightness.dark, fontFamily: state.appFontFamily);
    return _applyIconColor(_applyUiFontColor(base, isDark: true));
  }

  /// 将自定义界面字体颜色应用到主题文字样式
  ///
  /// 未设置颜色时原样返回主题，保证默认跟随主题文字颜色
  ThemeData _applyUiFontColor(ThemeData base, {required bool isDark}) {
    final String? hex = isDark ? state.uiFontColorDark : state.uiFontColorLight;
    if (hex == null || hex.isEmpty) return base;
    final Color color = ColorUtils.parseHex(hex);
    return base.copyWith(
      textTheme: base.textTheme.apply(bodyColor: color, displayColor: color),
      primaryTextTheme: base.primaryTextTheme.apply(bodyColor: color, displayColor: color),
    );
  }

  /// 将单独设置的界面图标颜色应用到主题
  ///
  /// 保持当前配色方案不变，只替换图标相关的组件主题：
  /// 通用图标、顶部栏图标、列表项图标与底部导航图标。
  /// 未设置图标颜色时原样返回主题，默认观感与之前一致。
  ThemeData _applyIconColor(ThemeData base) {
    final String? hex = state.uiIconColor;
    if (hex == null || hex.isEmpty) return base;
    final Color color = ColorUtils.parseHex(hex);
    final AppBarTheme appBar = base.appBarTheme;
    final BottomNavigationBarThemeData bottomNav = base.bottomNavigationBarTheme;
    final IconThemeData tinted = IconThemeData(color: color);
    return base.copyWith(
      iconTheme: base.iconTheme.copyWith(color: color),
      primaryIconTheme: base.primaryIconTheme.copyWith(color: color),
      appBarTheme: appBar.copyWith(
        iconTheme: (appBar.iconTheme ?? const IconThemeData()).copyWith(color: color),
        actionsIconTheme:
            (appBar.actionsIconTheme ?? const IconThemeData()).copyWith(color: color),
      ),
      listTileTheme: base.listTileTheme.copyWith(iconColor: color),
      navigationBarTheme: base.navigationBarTheme.copyWith(
        iconTheme: WidgetStatePropertyAll<IconThemeData?>(tinted),
      ),
      bottomNavigationBarTheme: bottomNav.copyWith(
        selectedIconTheme:
            (bottomNav.selectedIconTheme ?? const IconThemeData()).copyWith(color: color),
        unselectedIconTheme:
            (bottomNav.unselectedIconTheme ?? const IconThemeData()).copyWith(color: color),
      ),
      extensions: <ThemeExtension<dynamic>>[
        QwThemeExtension(
          tabColors: base.extension<QwThemeExtension>()?.tabColors,
          iconTint: color,
        ),
      ],
    );
  }

  @override
  ThemeState build() {
    final SettingsService settingsService = SettingsService.instance;
    final ThemeState initial = settingsService.isInitialized
        ? ThemeState(
            themeMode: ThemeMode.light,
            customThemes: settingsService.customThemes,
            activeCustomThemeId: settingsService.activeCustomThemeId,
            appFontFamily: settingsService.appFontFamily,
            appFontScale: settingsService.appFontScale,
            uiFontColorLight: settingsService.uiFontColorLight,
            uiFontColorDark: settingsService.uiFontColorDark,
            uiIconColor: settingsService.uiIconColor,
          )
        : ThemeState(
            uiFontColorLight: settingsService.uiFontColorLight,
            uiFontColorDark: settingsService.uiFontColorDark,
            uiIconColor: settingsService.uiIconColor,
          );
    if (settingsService.isInitialized) {
      debugPrint('从设置服务加载主题: ${initial.themeMode}');
    }
    // 设置变更由 Riverpod 广播（设置被其他地方修改也算），变更后同步进状态
    ref.listen<int>(
      settingsProvider.select((state) => state.revision),
      (previous, next) => _onSettingsChanged(),
    );
    return initial;
  }

  /// 当设置服务中的设置发生变化时同步进状态
  void _onSettingsChanged() {
    final SettingsService settingsService = SettingsService.instance;
    ThemeState next = state;

    if (settingsService.themeMode != next.themeMode) {
      next = next.copyWithState(themeMode: settingsService.themeMode);
      debugPrint('主题设置已更新: ${settingsService.themeMode}');
    }
    if (settingsService.activeCustomThemeId != next.activeCustomThemeId) {
      next = next.copyWithState(activeCustomThemeId: settingsService.activeCustomThemeId);
    }
    if (!listEquals(settingsService.customThemes, next.customThemes)) {
      next = next.copyWithState(customThemes: settingsService.customThemes);
    }
    if (settingsService.appFontFamily != next.appFontFamily) {
      next = next.copyWithState(appFontFamily: settingsService.appFontFamily);
    }
    if (settingsService.appFontScale != next.appFontScale) {
      next = next.copyWithState(appFontScale: settingsService.appFontScale);
    }
    if (settingsService.uiFontColorLight != next.uiFontColorLight) {
      next = next.copyWithState(uiFontColorLight: settingsService.uiFontColorLight);
    }
    if (settingsService.uiFontColorDark != next.uiFontColorDark) {
      next = next.copyWithState(uiFontColorDark: settingsService.uiFontColorDark);
    }
    if (settingsService.uiIconColor != next.uiIconColor) {
      next = next.copyWithState(uiIconColor: settingsService.uiIconColor);
    }

    if (next != state) {
      state = next;
    }
  }

  /// 安卓端为单窗口应用，主题配置变更无需跨窗口广播
  void _broadcastThemeConfig() {}

  /// 设置主题模式
  ///
  /// 应用只保留浅色模式，非浅色的输入一律忽略，避免任何路径把界面切到深色。
  Future<void> setThemeMode(ThemeMode mode) async {
    if (mode != ThemeMode.light) {
      debugPrint('已移除深色模式，忽略主题模式设置: $mode');
      return;
    }
    if (state.themeMode == ThemeMode.light) {
      debugPrint('主题模式未变化，跳过设置');
      return;
    }
    state = state.copyWithState(themeMode: ThemeMode.light);
    // 保存到设置服务（会自动持久化到配置文件）
    await SettingsService.instance.updateThemeMode(ThemeMode.light);
    debugPrint('主题模式已固定为浅色');
  }

  /// 设置应用界面字体
  ///
  /// [fontFamily] 新的界面字体名称，传入 null 表示跟随系统默认字体
  Future<void> setAppFontFamily(String? fontFamily) async {
    if (state.appFontFamily == fontFamily) return;
    // 先把字体注册进引擎再切换：否则主题已引用未注册的字体，
    // 界面会先沿用默认字体，等延迟启动的字体服务加载完成才生效，
    // 表现为切换后隔了近十秒字体才变过来
    if (fontFamily != null && fontFamily.isNotEmpty) {
      await FontService().ensureFontRegistered(fontFamily);
    }
    state = state.copyWithState(appFontFamily: fontFamily);
    // 保存到设置服务（会自动持久化到配置文件）
    await SettingsService.instance.updateAppFontFamily(fontFamily);
    debugPrint('应用界面字体已设置为: $fontFamily');
  }

  /// 设置应用界面字号缩放倍数
  ///
  /// [scale] 新的缩放倍数，1.2 表示默认大小
  Future<void> setAppFontScale(double scale) async {
    if (state.appFontScale == scale) return;
    state = state.copyWithState(appFontScale: scale);
    // 保存到设置服务（会自动持久化到配置文件）
    await SettingsService.instance.updateAppFontScale(scale);
    debugPrint('应用界面字号已设置为: $scale');
  }

  /// 设置界面图标颜色
  ///
  /// [colorHex] 为十六进制颜色字符串，传入 null 表示恢复跟随配色方案。
  /// 只影响图标颜色，不会改动当前激活的配色方案。
  Future<void> setUiIconColor(String? colorHex) async {
    if (state.uiIconColor == colorHex) return;
    state = state.copyWithState(uiIconColor: colorHex);
    await SettingsService.instance.updateUiIconColor(colorHex);
    debugPrint('界面图标颜色已设置为: $colorHex');
  }

  /// 新增一套自定义主题
  Future<void> addCustomTheme(CustomTheme theme) async {
    final List<CustomTheme> themes = [...state.customThemes, theme];
    state = state.copyWithState(customThemes: themes);
    await SettingsService.instance.updateCustomThemes(themes);
    _broadcastThemeConfig();
  }

  /// 更新一套自定义主题（按 id 匹配）
  Future<void> updateCustomTheme(CustomTheme theme) async {
    final List<CustomTheme> themes = state.customThemes
        .map((CustomTheme item) => item.id == theme.id ? theme : item)
        .toList();
    state = state.copyWithState(customThemes: themes);
    await SettingsService.instance.updateCustomThemes(themes);
    _broadcastThemeConfig();
  }

  /// 删除一套自定义主题
  ///
  /// 若删除的是当前激活主题，则回落为内置主题
  Future<void> removeCustomTheme(String id) async {
    final List<CustomTheme> themes =
        state.customThemes.where((CustomTheme item) => item.id != id).toList();
    final bool wasActive = state.activeCustomThemeId == id;
    state = state.copyWithState(
      customThemes: themes,
      activeCustomThemeId: wasActive ? null : state.activeCustomThemeId,
    );
    await SettingsService.instance.updateCustomThemes(themes);
    if (wasActive) {
      await SettingsService.instance.updateActiveCustomThemeId(null);
    }
    _broadcastThemeConfig();
  }

  /// 设置当前激活的自定义主题
  ///
  /// [id] 传入 null 表示切换回内置主题
  Future<void> setActiveCustomTheme(String? id) async {
    if (state.activeCustomThemeId == id) return;
    state = state.copyWithState(activeCustomThemeId: id);
    await SettingsService.instance.updateActiveCustomThemeId(id);
    _broadcastThemeConfig();
  }

  /// 从主窗口接收主题变化（子窗口调用）
  ///
  /// [themeModeName] 主题模式名称（已不再区分明暗，统一保持浅色）
  void updateThemeFromMain(String themeModeName) {
    if (state.themeMode != ThemeMode.light) {
      state = state.copyWithState(themeMode: ThemeMode.light);
      debugPrint('从主窗口更新主题: 浅色');
    }
  }

  /// 从主窗口接收界面字体变化（子窗口调用）
  ///
  /// [rawFontFamily] 界面字体名称，空字符串表示跟随系统默认字体
  void updateAppFontFromMain(String rawFontFamily) {
    final String? fontFamily = rawFontFamily.isEmpty ? null : rawFontFamily;
    if (state.appFontFamily != fontFamily) {
      state = state.copyWithState(appFontFamily: fontFamily);
      debugPrint('从主窗口更新界面字体: $fontFamily');
    }
  }

  /// 从主窗口接收界面字号变化（子窗口调用）
  ///
  /// [scale] 界面字号缩放倍数，1.2 表示默认大小
  void updateAppFontScaleFromMain(double scale) {
    if (state.appFontScale != scale) {
      state = state.copyWithState(appFontScale: scale);
      debugPrint('从主窗口更新界面字号: $scale');
    }
  }

  /// 从主窗口接收自定义主题配置变化（子窗口调用）
  ///
  /// [json] 主题配置 JSON（含激活主题 ID 与自定义主题列表）
  void updateThemeConfigFromMain(String json) {
    try {
      final Map<String, dynamic> map = jsonDecode(json) as Map<String, dynamic>;
      final List<CustomTheme> themes = (map['customThemes'] as List<dynamic>? ?? [])
          .map((dynamic e) => CustomTheme.fromJson(e as Map<String, dynamic>))
          .toList();
      final String? activeId = map['activeCustomThemeId'] as String?;
      if (activeId != state.activeCustomThemeId || !listEquals(themes, state.customThemes)) {
        state = state.copyWithState(activeCustomThemeId: activeId, customThemes: themes);
        debugPrint('从主窗口更新自定义主题配置');
      }
    } catch (e) {
      debugPrint('解析自定义主题配置失败: $e');
    }
  }

  /// 切换主题模式
  ///
  /// 应用只保留浅色模式，明暗切换入口已移除，调用时保持浅色。
  Future<void> toggleTheme() async {
    await setThemeMode(ThemeMode.light);
  }
}

/// 主题状态 provider（全局单例，由根部 ProviderScope 提供）
final NotifierProvider<ThemeController, ThemeState> themeProvider =
    NotifierProvider<ThemeController, ThemeState>(ThemeController.new);

/// 主题的「读取 + 修改」统一入口
///
/// [ThemeHandle.state] 来自 `ref.watch`，保证消费方随主题变化重建；
/// 写方法转发给 [ThemeController]，让 UI 组件无需同时持有两个对象。
class ThemeHandle {
  const ThemeHandle(this.state, this._controller);

  final ThemeState state;
  final ThemeController _controller;

  ThemeMode get themeMode => state.themeMode;

  List<CustomTheme> get customThemes => state.customThemes;

  String? get activeCustomThemeId => state.activeCustomThemeId;

  CustomTheme? get activeCustomTheme => state.activeCustomTheme;

  String? get appFontFamily => state.appFontFamily;

  double get appFontScale => state.appFontScale;

  String? get uiIconColor => state.uiIconColor;

  ThemeData get lightTheme => _controller.lightTheme;

  ThemeData get darkTheme => _controller.darkTheme;

  Future<void> setThemeMode(ThemeMode mode) => _controller.setThemeMode(mode);

  Future<void> setAppFontFamily(String? fontFamily) => _controller.setAppFontFamily(fontFamily);

  Future<void> setAppFontScale(double scale) => _controller.setAppFontScale(scale);

  Future<void> setUiIconColor(String? colorHex) => _controller.setUiIconColor(colorHex);

  Future<void> addCustomTheme(CustomTheme theme) => _controller.addCustomTheme(theme);

  Future<void> updateCustomTheme(CustomTheme theme) => _controller.updateCustomTheme(theme);

  Future<void> removeCustomTheme(String id) => _controller.removeCustomTheme(id);

  Future<void> setActiveCustomTheme(String? id) => _controller.setActiveCustomTheme(id);

  Future<void> toggleTheme() => _controller.toggleTheme();
}

/// 构造 [ThemeHandle]：订阅主题状态并在同一帧取到修改入口
ThemeHandle themeHandle(WidgetRef ref) =>
    ThemeHandle(ref.watch(themeProvider), ref.read(themeProvider.notifier));