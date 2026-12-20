import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:yunmeng/core/utils/android_native.dart';

/// 剪贴板内容快照
class RichClipboardContent {
  const RichClipboardContent({this.text, this.html});

  /// 纯文本内容
  final String? text;

  /// HTML 片段（null 表示剪贴板不含富文本）
  final String? html;

  /// 是否没有任何内容
  bool get isEmpty =>
      (text == null || text!.isEmpty) && (html == null || html!.isEmpty);
}

/// 富文本剪贴板服务
///
/// 安卓端通过原生剪贴板的 `text/html` 类型读写富文本，
/// 原生通道不可用时退回 [Clipboard] 的纯文本能力。
class RichClipboard {
  RichClipboard._();

  /// 写入剪贴板
  ///
  /// [htmlFragment] 非空时优先写入纯文本与 HTML，
  /// 写入失败或通道不可用时仅写入纯文本。
  static Future<void> write({
    required String plainText,
    String? htmlFragment,
  }) async {
    if (htmlFragment != null && htmlFragment.isNotEmpty) {
      try {
        final bool ok = await AndroidNative.writeClipboardHtml(
          text: plainText,
          html: htmlFragment,
        );
        if (ok) return;
      } catch (e) {
        debugPrint('写入富文本剪贴板失败，退回纯文本: $e');
      }
    }
    await Clipboard.setData(ClipboardData(text: plainText));
  }

  /// 读取剪贴板内容
  ///
  /// 同时返回纯文本与 HTML 片段（剪贴板不含富文本时 html 为 null）
  static Future<RichClipboardContent> read() async {
    final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);

    String? html;
    try {
      html = await AndroidNative.readClipboardHtml();
    } catch (e) {
      debugPrint('读取富文本剪贴板失败，仅使用纯文本: $e');
    }

    return RichClipboardContent(text: data?.text, html: html);
  }
}
