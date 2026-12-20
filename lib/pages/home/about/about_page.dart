import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/constants/constants.dart';
import 'package:yunmeng/core/providers/riverpod/home_state_controller.dart';
import 'package:yunmeng/core/services/app_info_service.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';

/// 开源许可页面
///
/// 只呈现与开源直接相关的信息：项目协议说明、直接依赖及其许可协议，
/// 以及由 Flutter 汇总的完整第三方许可清单。
/// 版本号与更新检查已上移到全局设置的「更多」分组，本页不再重复展示。
class AboutPage extends ConsumerWidget {
  const AboutPage({super.key});

  /// 开源协议名称
  static const String _licenseName = 'GPL-3.0';

  /// 作者 / 版权归属方与年份
  static const String _authorName = '3131486530';
  static const String _copyrightYear = '2026';

  /// 直接依赖的第三方组件、内置图标字体及其许可协议
  ///
  /// 与 pubspec.yaml 中的直接依赖以及项目内置的图标字体对应；间接依赖可通过
  /// "查看完整第三方许可"入口查看（由 Flutter 汇总全部已注册许可）
  static const List<({String name, String license})> _dependencies = [
    (name: 'Flutter SDK', license: 'BSD-3-Clause'),
    (name: 'flutter_localizations', license: 'BSD-3-Clause'),
    (name: 'Material Icons', license: 'Apache-2.0'),
    (name: 'Material Symbols', license: 'Apache-2.0'),
    (name: 'cupertino_icons', license: 'MIT'),
    (name: 'go_router', license: 'BSD-3-Clause'),
    (name: 'provider', license: 'MIT'),
    (name: 'flutter_reorderable_grid_view', license: 'BSD-3-Clause'),
    (name: 'path_provider', license: 'BSD-3-Clause'),
    (name: 'shared_preferences', license: 'BSD-3-Clause'),
    (name: 'uuid', license: 'MIT'),
    (name: 'file_picker', license: 'MIT'),
    (name: 'path', license: 'BSD-3-Clause'),
    (name: 'archive', license: 'MIT'),
    (name: 'flutter_colorpicker', license: 'MIT'),
    (name: 'webdav_client_plus', license: 'Apache-2.0'),
    (name: 'flutter_secure_storage', license: 'BSD-3-Clause'),
    (name: 'crypto', license: 'BSD-3-Clause'),
    (name: 'dio', license: 'MIT'),
    (name: 'ffi', license: 'BSD-3-Clause'),
    (name: 're_editor', license: 'MIT'),
    (name: 'flutter_launcher_icons', license: 'MIT'),
    (name: 'package_info_plus', license: 'BSD-3-Clause'),
    (name: 'androidx.core', license: 'Apache-2.0'),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
      children: [
        _buildHeader(context, ref),
        const SizedBox(height: 20),
        _buildLicense(context),
        const SizedBox(height: 28),
        _buildFooter(context),
      ],
    );
  }

  /// 页面标题行：返回入口在标题左侧
  Widget _buildHeader(BuildContext context, WidgetRef ref) {
    final colorScheme = Theme.of(context).colorScheme;

    return Row(
      children: [
        IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          tooltip: '返回全局设置',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          color: colorScheme.onSurfaceVariant,
          onPressed: () =>
              ref.read(homeStateProvider.notifier).setPage(HomePageEnum.settings),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            '开源许可',
            style: context.headlineMedium?.copyWith(
              fontWeight: FontWeight.bold,
              letterSpacing: 0.2,
            ),
          ),
        ),
      ],
    );
  }

  /// 开源协议说明、全部直接依赖清单与完整许可入口
  Widget _buildLicense(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 协议说明
        Text(
          '本项目基于 $_licenseName 协议开源，你可以自由地使用、修改与分发，'
          '但基于本项目的衍生作品须以相同协议开源，并保留原始版权声明。'
          '软件按“原样”提供，不附带任何明示或暗示的担保。',
          style: context.bodyMedium?.copyWith(
            height: 1.8,
            color: colorScheme.onSurface.withValues(alpha: 0.82),
          ),
        ),
        const SizedBox(height: 20),

        // 直接依赖清单：一行一项、宽度撑满可用区域
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var index = 0; index < _dependencies.length; index++) ...[
              if (index > 0) const SizedBox(height: 10),
              _buildDependencyCard(context, _dependencies[index]),
            ],
          ],
        ),
        const SizedBox(height: 14),

        // 完整许可入口：覆盖间接依赖在内的全部第三方许可
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => _showFullLicense(context),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            ),
            icon: const Icon(Icons.receipt_long_outlined, size: 16),
            label: const Text('查看完整第三方许可'),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '上方为直接依赖，完整清单还包含全部间接依赖。',
          style: context.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
          ),
        ),
      ],
    );
  }

  /// 单个依赖条目：组件名与许可协议标签
  Widget _buildDependencyCard(
    BuildContext context,
    ({String name, String license}) dependency,
  ) {
    final colorScheme = Theme.of(context).colorScheme;

    return Container(
      width: null,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colorScheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              dependency.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
            ),
          ),
          const SizedBox(width: 8),
          // 许可协议标签
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              dependency.license,
              style: context.labelSmall?.copyWith(
                fontSize: 10,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 页面底部版权信息
  Widget _buildFooter(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Divider(color: colorScheme.outlineVariant.withValues(alpha: 0.4)),
        const SizedBox(height: 12),
        Text(
          '© $_copyrightYear $_authorName · 保留所有权利',
          style: context.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '本软件基于 $_licenseName 协议开源。',
          style: context.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
          ),
        ),
      ],
    );
  }

  /// 展示由 Flutter 收集的完整第三方许可清单
  void _showFullLicense(BuildContext context) {
    showLicensePage(
      context: context,
      applicationName: GlobalConstants.appTitle,
      applicationVersion: AppInfoService.instance.version,
      applicationLegalese: '© $_copyrightYear $_authorName\n本软件基于 $_licenseName 协议开源',
    );
  }
}