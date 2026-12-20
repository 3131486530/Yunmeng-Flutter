import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/settings_controller.dart';
import 'package:yunmeng/core/services/settings_service.dart';

/// 封面图片组件
/// 
/// 根据当前主题模式和设置，自动决定是否为封面添加暗色遮罩：
/// - 暗色模式 + 开启设置：添加暗色遮罩
/// - 亮色模式 或 关闭设置：不添加遮罩
class ThemedCoverImage extends StatelessWidget {
  /// 封面图片路径
  final String coverPath;
  
  /// 图片填充模式
  final BoxFit fit;
  
  /// 图片加载失败时的回调
  final Widget Function(BuildContext, Object, StackTrace?)? errorBuilder;
  
  /// 用于强制刷新图片的键值（如时间戳）
  final String? cacheKey;

  const ThemedCoverImage({
    super.key,
    required this.coverPath,
    this.fit = BoxFit.cover,
    this.errorBuilder,
    this.cacheKey,
  });

  @override
  Widget build(BuildContext context) {
    final settingsService = SettingsService.instance;
    
    // 监听设置代次变化后重建
    return Consumer(
      builder: (context, ref, child) {
        ref.watch(settingsProvider.select((state) => state.revision));
        // 判断是否需要添加暗色遮罩
        final shouldDimCover = Theme.of(context).brightness == Brightness.dark && 
                               settingsService.dimCoverInDarkMode;
        
        Widget imageWidget;
        
        if (coverPath.isEmpty) {
          // 如果没有封面路径，返回空占位
          imageWidget = const SizedBox.expand();
        } else {
          // 按实际布局尺寸解码封面：原图常是相机直出的大图，
          // 不限制解码尺寸会按原分辨率占内存并在主线程集中解码，
          // 书架一次铺满屏幕时，那一下卡顿就出在这里。
          // 解码宽度取布局物理像素，另给一个下限，避免格子特别小时把
          // 原图解得比屏上还粗糙
          imageWidget = LayoutBuilder(
            builder: (context, constraints) {
              final double dpr = MediaQuery.devicePixelRatioOf(context);
              final double layoutWidth = constraints.maxWidth;
              final int? cacheWidth =
                  layoutWidth.isFinite && layoutWidth > 0
                      ? math
                          .max((layoutWidth * dpr).ceil(), 320)
                          .clamp(320, 2048)
                      : null;
              // 用 ResizeImage 指定解码宽度：引擎按目标尺寸解码，
              // 而不是先按原图分辨率占满内存再缩放下来
              final ImageProvider provider = cacheWidth != null
                  ? ResizeImage(
                      FileImage(File(coverPath)),
                      width: cacheWidth,
                      allowUpscaling: true,
                    )
                  : FileImage(File(coverPath));
              return Image(
                key: cacheKey != null
                    ? ValueKey('${coverPath}_$cacheKey')
                    : ValueKey(coverPath),
                image: provider,
                fit: fit,
                // 默认的 low 采样在缩放时会把原图糊掉，中档采样才跟原图一致
                filterQuality: ui.FilterQuality.medium,
                gaplessPlayback: true,
                errorBuilder: errorBuilder,
              );
            },
          );
        }
        
        // 如果需要暗色遮罩，用 ColorFiltered 包裹
        if (shouldDimCover) {
          return ColorFiltered(
            colorFilter: ColorFilter.mode(
              Colors.black.withValues(alpha: 0.25),
              BlendMode.darken,
            ),
            child: imageWidget,
          );
        }
        
        return imageWidget;
      },
    );
  }
}
