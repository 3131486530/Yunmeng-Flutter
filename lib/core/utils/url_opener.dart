import 'package:flutter/foundation.dart';
import 'package:yunmeng/core/utils/android_native.dart';

/// 外部链接工具类
///
/// 通过原生 Intent 交给系统默认浏览器打开链接
class UrlOpener {
  UrlOpener._();

  /// 在系统默认浏览器中打开指定链接
  ///
  /// [url] 需要打开的链接地址，返回是否成功发起打开操作
  static Future<bool> open(String url) async {
    try {
      return await AndroidNative.openUrl(url);
    } catch (e) {
      debugPrint('打开链接失败: $e');
      return false;
    }
  }
}
