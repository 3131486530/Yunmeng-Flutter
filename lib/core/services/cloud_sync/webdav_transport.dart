import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

/// 远端 WebDAV 条目
///
/// 由 PROPFIND 的 multistatus 响应解析得到，字段保持服务端原样，
/// 是否可用由上层按业务语义判断
class WebDavEntry {
  const WebDavEntry({
    required this.name,
    required this.path,
    required this.isDir,
    this.size,
    this.modified,
    this.eTag,
  });

  /// 条目名（路径最后一段，已解码）
  final String name;

  /// 服务端返回的绝对路径（已解码，以 / 开头）
  final String path;

  /// 是否为集合（目录）
  final bool isDir;

  /// 内容长度，服务端未返回时为 null
  final int? size;

  /// 最后修改时间，服务端未返回或无法解析时为 null
  final DateTime? modified;

  /// ETag，服务端未返回时为 null
  final String? eTag;
}

/// 基于 dio 的 WebDAV 传输层
///
/// 只提供本项目用到的能力：原始请求透传、单层列举、单文件属性读取。
/// 状态码一律交由调用方判断（所有响应都按正常结果返回），
/// 这样上层的限流识别、退避重试与业务分支可以统一处理。
class WebDavTransport {
  WebDavTransport.basicAuth({
    required String url,
    required String user,
    required String pwd,
  }) : _baseUrl = _trimTrailingSlash(url) {
    final token = base64Encode(utf8.encode('$user:$pwd'));
    _dio = Dio(
      BaseOptions(
        headers: {'authorization': 'Basic $token'},
        // 3xx/4xx/5xx 也作为正常响应返回，状态校验放在调用点，
        // 重试与限流判断才能统一走同一套逻辑
        validateStatus: (_) => true,
      ),
    );
  }

  static const String _propfindBody =
      '<?xml version="1.0" encoding="utf-8"?>'
      '<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/>'
      '<d:getcontentlength/><d:getlastmodified/><d:getetag/></d:prop></d:propfind>';

  static final RegExp _responseBlockPattern = RegExp(
    r'<(?:[A-Za-z0-9_.\-]+:)?response[\s>][\s\S]*?</(?:[A-Za-z0-9_.\-]+:)?response>',
  );

  static final RegExp _collectionTagPattern = RegExp(
    r'<(?:[A-Za-z0-9_.\-]+:)?collection\s*/?>',
  );

  late final Dio _dio;

  /// 服务器地址（已去掉结尾斜杠）
  final String _baseUrl;

  /// 服务器地址，供上层拼接资源绝对地址
  Uri get url => Uri.parse('$_baseUrl/');

  void setConnectTimeout(int milliseconds) {
    _dio.options.connectTimeout = Duration(milliseconds: milliseconds);
  }

  void setSendTimeout(int milliseconds) {
    _dio.options.sendTimeout = Duration(milliseconds: milliseconds);
  }

  void setReceiveTimeout(int milliseconds) {
    _dio.options.receiveTimeout = Duration(milliseconds: milliseconds);
  }

  /// 释放底层连接
  void close({bool force = false}) => _dio.close(force: force);


  /// 发起原始请求
  ///
  /// 状态码不做校验（全部按正常响应返回），由调用方判断成败；
  /// 请求体可能是一次性流，调用方每次重试都会重新生成。
  Future<Response<dynamic>> rawRequest<T>(
    String method,
    String path, {
    dynamic data,
    void Function(Options options)? optionsHandler,
    ProgressCallback? onSendProgress,
    ProgressCallback? onReceiveProgress,
  }) async {
    final options = Options(
      method: method.toUpperCase(),
      responseType: ResponseType.plain,
      // 预置 headers 容器：调用方通过 optionsHandler 追加的头部才能生效
      headers: <String, dynamic>{},
    );
    optionsHandler?.call(options);
    return _dio.request<dynamic>(_resolve(path),
      onSendProgress: onSendProgress,
      options: options,
      onReceiveProgress: onReceiveProgress,
      data: data,
    );
  }

  /// 拼接请求地址：逐段编码，中文与空格能正确转义，
  /// 已编码的 %XX 不会被二次编码
  String _resolve(String path) {
    var relative = path;
    while (relative.startsWith('/')) {
      relative = relative.substring(1);
    }
    if (relative.isEmpty) return '$_baseUrl/';
    final encoded = relative
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .map(Uri.encodeComponent)
        .join('/');
    return '$_baseUrl/$encoded';
  }

  /// 发起 PROPFIND，非 2xx 响应统一转成 DioException
  Future<Response<dynamic>> _propfind(String path, String depth) async {
    final response = await _dio.request<dynamic>(
      _resolve(path),
      options: Options(
        method: 'PROPFIND',
        responseType: ResponseType.plain,
        headers: {
          'depth': depth,
          'content-type': 'application/xml; charset=utf-8',
        },
      ),
    );

    final status = response.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        type: DioExceptionType.badResponse,
        error: response.statusMessage,
      );
    }
    return response;
  }

  /// 列出目录下的直接子条目（Depth: 1），不包含目录自身
  Future<List<WebDavEntry>> readDir(String path) async {
    final response = await _propfind(path, '1');
    return _parseEntries(_bodyTextOf(response), path, skipSelf: true);
  }

  /// 读取单个资源的属性（Depth: 0），服务端未返回条目时返回 null
  Future<WebDavEntry?> readProps(String path) async {
    final response = await _propfind(path, '0');
    final entries = _parseEntries(_bodyTextOf(response), path, skipSelf: false);
    return entries.isEmpty ? null : entries.first;
  }

  /// 取响应正文文本，部分服务端会忽略 plain 返回字节流
  String _bodyTextOf(Response<dynamic> response) {
    final data = response.data;
    if (data is String) return data;
    if (data is List<int>) return utf8.decode(data, allowMalformed: true);
    return '';
  }

  /// 解析 multistatus 响应
  ///
  /// 逐个 response 块取 href 与属性，不依赖完整 XML 解析：
  /// 部分服务端会返回命名空间前缀不一致或夹杂非法字符的响应，
  /// 正则逐个块提取比整体解析更耐受。
  List<WebDavEntry> _parseEntries(
    String body,
    String requestPath, {
    required bool skipSelf,
  }) {
    if (body.isEmpty) return const <WebDavEntry>[];
    final selfPath =
        _normalizePath(_decodeHref(Uri.parse(_resolve(requestPath)).path));

    final entries = <WebDavEntry>[];
    for (final match in _responseBlockPattern.allMatches(body)) {
      final block = match.group(0) ?? '';
      final href = _propValueOf(block, 'href');
      if (href == null || href.isEmpty) continue;
      final decodedPath = _normalizePath(_decodeHref(href));
      if (skipSelf && decodedPath == selfPath) continue;
      final segments =
          decodedPath.split('/').where((segment) => segment.isNotEmpty).toList();
      final name = segments.isEmpty ? '' : segments.last;

      entries.add(
        WebDavEntry(
          name: name,
          path: decodedPath,
          isDir: _collectionTagPattern.hasMatch(block),
          size: int.tryParse(_propValueOf(block, 'getcontentlength') ?? ''),
          modified: _parseHttpDate(_propValueOf(block, 'getlastmodified')),
          eTag: _propValueOf(block, 'getetag'),
        ),
      );
    }
    return entries;
  }

  /// 从单个 response 块中取指定标签的文本
  static String? _propValueOf(String block, String tag) {
    final pattern = RegExp(
      '<(?:[A-Za-z0-9_.\\-]+:)?' + tag + r'[\s/>]([\s\S]*?)</(?:[A-Za-z0-9_.\-]+:)?' + tag + '>',
    );
    final match = pattern.firstMatch(block);
    final value = match?.group(1)?.trim();
    if (value == null || value.isEmpty) return null;
    return value;
  }

  /// 解码 href：先还原 XML 实体，再做 URL 转义解码
  static String _decodeHref(String raw) {
    final value = raw.trim().replaceAll('&amp;', '&');
    try {
      return Uri.decodeFull(value);
    } catch (_) {
      return value;
    }
  }

  /// 规范化路径：折叠重复斜杠、去掉结尾斜杠，统一补前导斜杠
  static String _normalizePath(String path) {
    var value = path.replaceAll(RegExp(r'/+'), '/');
    if (value.length > 1 && value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    if (value.isEmpty) return '';
    return value.startsWith('/') ? value : '/$value';
  }

  /// 解析 HTTP 日期，格式不合法时返回 null
  static DateTime? _parseHttpDate(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      return HttpDate.parse(raw).toLocal();
    } catch (_) {
      return null;
    }
  }

  static String _trimTrailingSlash(String value) {
    var result = value.trim();
    while (result.endsWith('/')) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }
}
