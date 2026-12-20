import 'dart:io';

import 'package:yunmeng/core/services/cloud_sync/remote_storage.dart';

/// 把同步失败的异常翻译成用户能看懂的一句话
///
/// 远端与网络层的原因（状态码、超时、证书、配额）统一交给
/// describeRemoteError 处理；本地磁盘的问题它看不到，这里补齐：
/// 空间不足、没有权限、文件被占用时，用户需要的是「该清理什么」
/// 而不是一串英文异常名
String describeSyncError(Object error) {
  if (error is FileSystemException) {
    final code = error.osError?.errorCode;
    if (code == 28) return '本地存储空间不足，清理设备空间后再同步';
    if (code == 13) return '没有本地文件读写权限，请检查应用的存储权限';
    return '本地文件读写失败：' + error.message;
  }
  return describeRemoteError(error);
}