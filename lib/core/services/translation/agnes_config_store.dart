import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Agnes 通道配置：访问串存安全存储，模型与地址存轻量偏好。
class AgnesConfigStore {
  static const String _keySlot = 'translation.agnes.key';
  static const String _modelSlot = 'translation.agnes.model';
  static const String _baseSlot = 'translation.agnes.base';

  /// 旧版默认基址，读到即视为未设置，让设置页回落到新的默认地址
  static const String _legacyBase = 'https://apihub.agnes-ai.com/v1';

  /// 访问串的影子副本
  ///
  /// 覆盖安装、跨版本恢复备份之后，系统的密钥库和加密数据可能对不上，
  /// 安全存储读一次就抛异常，设置页的访问串于是显示成空白，用户以为配置
  /// 丢了、反复重填。写入时顺手留一份普通偏好副本，只在安全存储读不到时
  /// 兜底，读到后立刻回写安全存储自愈。
  static const String _keyMirrorSlot = 'translation.agnes.key.mirror';

  final FlutterSecureStorage _secure = const FlutterSecureStorage();

  Future<String> readKey() async {
    String secureValue = '';
    Object? secureError;
    try {
      final String? value = await _secure.read(key: _keySlot);
      secureValue = value == null ? '' : value.trim();
    } catch (error) {
      secureError = error;
      debugPrint('安全存储读取访问串失败，改用偏好副本: $error');
    }
    if (secureValue.isNotEmpty) return secureValue;
    final String mirror = await _readMirror();
    if (mirror.isEmpty) {
      // 副本也没有：把安全存储的失败原因往上抛，设置页会显示出来
      if (secureError != null) {
        throw StateError('访问串读取失败：$secureError');
      }
      return '';
    }
    try {
      await _secure.write(key: _keySlot, value: mirror);
    } catch (error) {
      debugPrint('回写访问串失败: $error');
    }
    return mirror;
  }

  Future<void> writeKey(String value) async {
    final String trimmed = value.trim();
    if (trimmed.isEmpty) {
      await _secure.delete(key: _keySlot);
      await _writeMirror('');
      return;
    }
    await _secure.write(key: _keySlot, value: trimmed);
    await _writeMirror(trimmed);
  }

  Future<String> _readMirror() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final String? value = prefs.getString(_keyMirrorSlot);
      return value == null ? '' : value.trim();
    } catch (error) {
      debugPrint('读取访问串副本失败: $error');
      return '';
    }
  }

  Future<void> _writeMirror(String value) async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      if (value.isEmpty) {
        await prefs.remove(_keyMirrorSlot);
      } else {
        await prefs.setString(_keyMirrorSlot, value);
      }
    } catch (error) {
      debugPrint('写入访问串副本失败: $error');
    }
  }

  Future<String> readModel() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String? value = prefs.getString(_modelSlot);
    return value == null ? '' : value.trim();
  }

  Future<void> writeModel(String value) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_modelSlot, value.trim());
  }

  Future<String> readBase() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String? value = prefs.getString(_baseSlot);
    final String base = value == null ? '' : value.trim();
    return base == _legacyBase ? '' : base;
  }

  Future<void> writeBase(String value) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_baseSlot, value.trim());
  }
}