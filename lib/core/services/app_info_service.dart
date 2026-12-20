import 'package:package_info_plus/package_info_plus.dart';

/// 应用信息
///
/// 启动时读取应用包信息并缓存，供界面展示与更新检查直接取用版本号
class AppInfoService {
  AppInfoService._();

  /// 全局单例
  static final AppInfoService instance = AppInfoService._();

  /// 应用版本号（形如 1.0.0）
  String _version = '0.0.0';

  /// 构建号
  String _buildNumber = '0';

  /// 应用版本号
  String get version => _version;

  /// 打包版本号中用于递增发布的尾部序号位数
  ///
  /// 为了在不改变主版本的前提下让每次构建都能被更新检测识别，patch 段
  /// 末尾追加固定位数的递增序号（如 5.3.9900001 表示主版本 5.3.99 的第 1 次发布）；
  /// 界面上隐藏这段序号，仍然展示 5.3.99
  static const int _releaseSuffixDigits = 5;

  /// 界面上展示的版本号（隐藏发布序号）
  String get displayVersion => formatDisplayVersion(_version);

  /// 把完整版本号格式化为界面展示用的版本号
  ///
  /// patch 段长度超过「1 位主版本 + 序号位数」时截掉尾部序号，其余情况原样返回
  static String formatDisplayVersion(String version) {
    final segments = version.split('.');
    if (segments.length < 3) return version;
    final patch = segments[2];
    if (patch.length <= _releaseSuffixDigits + 1) return version;
    segments[2] = patch.substring(0, patch.length - _releaseSuffixDigits);
    return segments.join('.');
  }

  /// 构建号
  String get buildNumber => _buildNumber;

  /// 读取应用包信息
  Future<void> initialize() async {
    final info = await PackageInfo.fromPlatform();
    // 版本资源缺失时 PackageInfo 会返回空串，
    // 此时保留默认值，避免界面出现空版本号
    if (info.version.isNotEmpty) _version = info.version;
    if (info.buildNumber.isNotEmpty) _buildNumber = info.buildNumber;
  }
}