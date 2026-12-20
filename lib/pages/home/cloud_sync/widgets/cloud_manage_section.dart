import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/cloud_sync_controller.dart';
import 'package:yunmeng/pages/home/settings/setting_widgets.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';

/// 云同步 - 云端数据管理分组
///
/// 提供云端同步数据的清理操作
class CloudManageSection extends ConsumerWidget {
  const CloudManageSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(cloudSyncProvider);

    return SettingSectionCard(
      title: '云端数据管理',
      children: [
        _buildClearConflictCopiesTile(context, ref, state),
        _buildClearCloudTile(context, ref, state),
      ],
    );
  }

  /// 清理云端冲突副本：删除云端残留的「(冲突-…)」文件
  ///
  /// 本机处理完副本后只删本地那份，云端那份会一直留着，还会在下一轮同步
  /// 被当成「只在云端存在」的文件重新下载回来，副本就此复活
  Widget _buildClearConflictCopiesTile(
    BuildContext context,
    WidgetRef ref,
    CloudSyncState state,
  ) {
    return SettingTile(
      icon: Icons.copy_all_outlined,
      title: '清理云端冲突副本',
      subtitle: '删除云端残留的冲突副本，本地文件不受影响',
      enabled: state.isConnected && !state.isBusy,
      trailing: const Icon(Icons.chevron_right, size: 20),
      onTap: () => _clearRemoteConflictCopies(context, ref, state),
    );
  }

  /// 先扫描云端残留副本，再按结果决定提示还是确认
  Future<void> _clearRemoteConflictCopies(
    BuildContext context,
    WidgetRef ref,
    CloudSyncState state,
  ) async {
    List<String> keys;
    try {
      keys = await ref.read(cloudSyncProvider.notifier).scanRemoteConflictCopies();
    } catch (_) {
      if (!context.mounted) return;
      SnackBarService.show(context, '读取云端文件列表失败，请稍后重试');
      return;
    }
    if (!context.mounted) return;

    if (keys.isEmpty) {
      SnackBarService.show(context, '云端没有残留的冲突副本');
      return;
    }

    // 只列前几份，够让用户确认这是自己预期的那批文件即可
    final preview = keys.take(5).map(_fileNameOf).join('、');
    final rest = keys.length > 5 ? ' 等' : '';
    showConfirmDialog(
      context: context,
      title: '清理云端冲突副本',
      description:
          '云端还有 ${keys.length} 份冲突副本：$preview$rest。'
          '删除后这些副本不再占用云端空间，本地文件不受影响。'
          '若本机仍留着尚未处理的副本，下次同步会重新上传，'
          '届时可在冲突副本对比中决定保留哪一份。',
      type: ConfirmType.delete,
      confirmText: '删除',
      cancelText: '取消',
      onConfirm: () => _deleteRemoteConflictCopies(context, ref, state, keys),
    );
  }

  /// 执行删除并提示结果
  Future<void> _deleteRemoteConflictCopies(
    BuildContext context,
    WidgetRef ref,
    CloudSyncState state,
    List<String> keys,
  ) async {
    final result = await ref.read(cloudSyncProvider.notifier).deleteRemoteConflictCopies(keys);
    if (!context.mounted) return;
    SnackBarService.show(context, result.message);
  }

  /// 取远端路径里的文件名，便于确认框里让人认出是哪几份副本
  String _fileNameOf(String remoteKey) {
    final index = remoteKey.lastIndexOf('/');
    return index < 0 ? remoteKey : remoteKey.substring(index + 1);
  }

  /// 清空云端数据：删除云端存储的全部同步数据
  Widget _buildClearCloudTile(
    BuildContext context,
    WidgetRef ref,
    CloudSyncState state,
  ) {
    return SettingTile(
      icon: Icons.delete_forever_outlined,
      title: '清空云端数据',
      subtitle: '删除云端存储的全部同步数据，不影响本地文件',
      accentColor: Theme.of(context).colorScheme.error,
      enabled: state.isConnected && !state.isBusy,
      trailing: const Icon(Icons.chevron_right, size: 20),
      onTap: () => _confirmClearCloudData(context, ref, state),
    );
  }

  /// 显示清空云端数据的确认对话框
  void _confirmClearCloudData(
    BuildContext context,
    WidgetRef ref,
    CloudSyncState state,
  ) {
    showConfirmDialog(
      context: context,
      title: '清空云端数据',
      // 只说「不影响本地文件」会让用户以为云端被彻底清干净了，
      // 实际下次同步会把本机内容原样重新上传，云端又会长回来
      description:
          '将删除云端存储的全部同步数据，此操作不可恢复，且不影响本地文件。'
          '清空后本机内容会在下次同步时重新上传，其他设备也会随之更新云端副本。',
      type: ConfirmType.delete,
      confirmText: '清除',
      cancelText: '取消',
      onConfirm: () => _clearCloudData(context, ref, state),
    );
  }

  /// 执行清空云端数据并提示结果
  Future<void> _clearCloudData(
    BuildContext context,
    WidgetRef ref,
    CloudSyncState state,
  ) async {
    final result = await ref.read(cloudSyncProvider.notifier).clearRemoteData();
    if (!context.mounted) return;
    // 清空成功要顺带说明后续动作，否则用户会以为云端从此保持为空
    SnackBarService.show(
      context,
      result.success
          ? '已清空云端同步数据，本地内容会在下次同步时重新上传'
          : result.message,
    );
  }
}
