import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart' as flutter_l10n;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/constants/constants.dart';
import 'package:yunmeng/core/providers/riverpod/theme_controller.dart';
import 'package:yunmeng/core/providers/riverpod/settings_controller.dart';
import 'package:yunmeng/core/providers/riverpod/sensitive_word_controller.dart';
import 'package:yunmeng/core/providers/riverpod/update_controller.dart';
import 'package:yunmeng/core/router/router.dart';
import 'package:yunmeng/core/startup/deferred_bootstrap.dart';
import 'package:yunmeng/core/utils/color_utils.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_text.dart';

/// 将应用内容包裹在按界面字号缩放的 MediaQuery 中
///
/// [scale] 界面字号缩放倍数，1.0 表示默认大小；
/// 编辑器内容会在其所在位置排除该缩放，从而保持独立的字体大小设置
Widget _wrapWithAppFontScale(BuildContext context, Widget? child, double scale) {
  return MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: child ?? const SizedBox.shrink(),
  );
}

/// 让文本选择手柄（光标下方的水滴）跟随自定义光标颜色
///
/// 光标颜色由用户单独配置，系统默认的水滴取主题主色，两者不同色会显得割裂；
/// 这里在应用根部覆盖 textSelectionTheme 的 selectionHandleColor，
/// 并监听设置变化即时生效；未自定义光标颜色时仍回落到主题主色。
Widget _wrapWithCursorHandleColor(BuildContext context, Widget? child) {
  return Consumer(
    builder: (context, ref, _) {
      // 光标颜色属于设置项，设置变化后需重建以应用新的手柄颜色
      ref.watch(settingsProvider.select((state) => state.revision));
      final ThemeData theme = Theme.of(context);
      final Color handleColor = ColorUtils.getCursorColorForTheme(
        context,
        theme.colorScheme.primary,
      );
      return Theme(
        data: theme.copyWith(
          textSelectionTheme: theme.textSelectionTheme.copyWith(
            selectionHandleColor: handleColor,
          ),
        ),
        child: child ?? const SizedBox.shrink(),
      );
    },
  );
}

/// 主应用（书架页面）
class MyWriterApp extends ConsumerStatefulWidget {
  const MyWriterApp({super.key});

  @override
  ConsumerState<MyWriterApp> createState() => _MyWriterAppState();
}

class _MyWriterAppState extends ConsumerState<MyWriterApp> {
  @override
  void initState() {
    super.initState();
    // 启动检查更新：与原 lazy:false 的 ChangeNotifierProvider 创建时机一致，
    // 首帧挂载即触发一次，内部自己等首帧结束再发请求
    ref.read(updateProvider.notifier).checkOnStartup();
    // 敏感词词库由 Riverpod 控制器持有，把初始化入口注入延迟启动流程
    bindSensitiveWordInitializer(
      () => ref.read(sensitiveWordProvider.notifier).initialize(),
    );
    // 日文翻译是顶层函数，翻译服务是单例，先把本地译文缓存读出来
    unawaited(warmUpKakuyomuTranslation());
  }

  @override
  Widget build(BuildContext context) {
    return Consumer(
        builder: (context, ref, child) {
          final themeProvider = themeHandle(ref);
          return MaterialApp.router(
            // 本地化代理
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              flutter_l10n.GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            // 支持的语言
            supportedLocales: [
              const Locale('zh', 'CN'), // 简体中文
            ],
            // 强制中文
            locale: const Locale('zh', 'CN'),
            title: GlobalConstants.appTitle,
            theme: themeProvider.lightTheme,
            darkTheme: themeProvider.darkTheme,
            themeMode: themeProvider.themeMode,
            // 全局无动画：主题切换直接生效，不做颜色渐变过渡
            themeAnimationDuration: Duration.zero,
            debugShowCheckedModeBanner: false,
            routerConfig: appRouter,
            // 应用界面字号缩放：包裹整个界面，使界面文字按设定倍数显示
            builder: (context, child) => _wrapWithAppFontScale(
              context,
              _wrapWithCursorHandleColor(context, child),
              themeProvider.appFontScale,
            ),
          );
        },
      );
  }
}
