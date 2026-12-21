import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:crypto/crypto.dart' as crypto;
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 发布资产（Release 中上传的文件）
class UpdateAsset {
  const UpdateAsset({
    required this.name,
    required this.downloadUrl,
    required this.size,
    required this.sourceName,
    this.sha256 = '',
  });

  /// 文件名
  final String name;

  /// 下载地址
  final String downloadUrl;

  /// 文件大小（字节）
  final int size;

  /// 资产所属更新源的名称，用于当前源下载失败时切换到其他源兜底
  final String sourceName;

  /// 资产的 SHA-256 摘要（小写十六进制）
  ///
  /// 发布接口未提供摘要时为空串，此时只能按文件长度校验。
  /// 加速镜像在通道异常时可能返回错误页或被中间层替换的内容，
  /// 长度校验挡不住「长度恰好一致」的情况，摘要才是最终依据
  final String sha256;

  /// 是否具备可校验的摘要
  bool get hasDigest => sha256.isNotEmpty;
}

/// 更新源描述
///
/// 每个源提供最新发布查询接口
class _UpdateSource {
  const _UpdateSource({
    required this.name,
    required this.latestApi,
    this.headers,
  });

  /// 源名称
  final String name;

  /// 最新发布查询接口
  final String latestApi;

  /// 访问该源接口时附加的请求头
  final Map<String, String>? headers;
}

/// 更新检查结果
class UpdateCheckResult {
  const UpdateCheckResult({
    required this.hasUpdate,
    required this.latestVersion,
    required this.releaseUrl,
    required this.releaseNotes,
    this.asset,
  });

  /// 是否存在比当前版本更新的版本
  final bool hasUpdate;

  /// 最新版本号（已去掉前缀 v）
  final String latestVersion;

  /// 最新版本对应的发布页地址
  final String releaseUrl;

  /// 更新说明（Release 正文）
  final String releaseNotes;

  /// 适配当前平台的安装包，未匹配到时为 null
  final UpdateAsset? asset;
}

/// 更新检查异常
class UpdateException implements Exception {
  const UpdateException(this.message);

  /// 面向用户的错误说明
  final String message;

  @override
  String toString() => message;
}

/// 用户主动取消下载
class UpdateCancelledException implements Exception {
  const UpdateCancelledException();
}

/// 下载中止令牌
///
/// 包装底层网络库的中止能力，使界面层无须直接依赖网络库
class UpdateCancelToken {
  final CancelToken _token = CancelToken();

  /// 界面侧记录的中止标记
  ///
  /// 底层中止要等网络层把这一轮数据收完才反映到异常上，
  /// 这里先自己记一份，供各处 await 之间即时判断，避免取消后还在写盘或改名
  bool _cancelled = false;

  /// 是否已被请求中止
  bool get isCancelled => _cancelled || _token.isCancelled;

  /// 中止对应的下载任务
  ///
  /// 重复调用无副作用：取消按钮可能被连点，底层令牌重复中止没有意义
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _token.cancel();
  }

  /// 底层网络库的中止令牌
  CancelToken get raw => _token;
}

/// 应用更新服务
///
/// 通过发布仓库 API 检查最新版本，并支持下载当前平台对应的安装包。
/// 检查走 GitHub 接口（失败时用代理镜像转发同一个地址），
/// 下载只走 gh-proxy.org 与 GitHub 直连两条通道，镜像失败或判慢后回落直连；
/// 成品安装包按发布资产的 SHA-256 校验后才交给安装流程。
class UpdateService {
  UpdateService._();

  /// 仓库所有者
  static const String _owner = '3131486530';

  /// GitHub 仓库名称
  static const String _githubRepo = 'Yunmeng';

  /// 构建发布使用的 tag
  static const String _releaseTag = 'android-debug';

  /// 版本发布页地址
  static const String releasesPageUrl =
      'https://github.com/$_owner/$_githubRepo/releases/tag/$_releaseTag';

  /// GitHub 发布包的加速镜像前缀
  ///
  /// 只保留实测长期稳定的 gh-proxy.org：其余镜像（gh-proxy.com、
  /// hk.gh-proxy.com、ghfast.top）按时段经常限速、排队甚至域名解析失败，
  /// 留着只会让下载在几条慢通道之间反复切换、越切越慢
  ///
  /// 通道总共两条：先走本镜像，失败或判慢后回落到 GitHub 直连
  static const List<String> _downloadMirrors = [
    'https://gh-proxy.org/',
  ];

  /// 判为慢通道的阈值（512KB/s）
  ///
  /// 实测正常通道 3 秒能跑到 8MB 以上，低于该值说明通道被限速或排队，
  /// 继续等下去不如换一个；阈值取 512KB/s 兼顾弱网环境
  static const int _slowChannelBytesPerSecond = 512 * 1024;

  /// 通道无响应的判定时长：10 秒收不到任何字节就换下一条
  ///
  /// 速率判据挂在数据块回调上，通道彻底卡死时压根没有数据块，判慢永远触发不了，
  /// 只能干等 receiveTimeout 的 30 分钟。这里单独为「没反应」计时：
  /// 建连后等响应头、以及响应头之后等下一个数据块，两个阶段都用这个阈值
  static const Duration _stallTimeout = Duration(seconds: 10);

  /// 通道活动检查间隔
  ///
  /// 看门狗按此间隔轮询「距上次有动静过了多久」，250ms 足以让 10 秒阈值
  /// 精确生效，又不至于带来可见的定时器开销
  static const Duration _activityPollInterval = Duration(milliseconds: 250);

  /// 判定通道卡死后，等待这一次尝试收尾的宽限时长
  ///
  /// 取消底层请求后要等它把写盘句柄关掉，否则下一条通道会和它同时写同一个
  /// .part 文件；宽限期到了仍未退出就带放弃标记强制丢弃这次尝试
  static const Duration _stallGrace = Duration(seconds: 2);

  /// 检查更新可用作兜底的代理前缀
  ///
  /// 移动网络直连 api.github.com 偶发超时，代理可直接转发同一个 API 地址。
  /// 与下载通道保持一致，只留 gh-proxy.org 一条，避免检查阶段在失效镜像上耗时间
  static const List<String> _apiMirrors = [
    'https://gh-proxy.org/',
  ];

  /// 更新源列表
  ///
  /// 只保留自建安卓构建仓库的固定 tag，避免误报上游版本
  static const List<_UpdateSource> _sources = [
    _UpdateSource(
      name: 'GitHub',
      latestApi: 'https://api.github.com/repos/$_owner/$_githubRepo/releases/tags/$_releaseTag',
      headers: {'Accept': 'application/vnd.github+json'},
    ),
  ];

  /// 查询更新所用的网络客户端
  static final Dio _apiDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 12),
      headers: {'User-Agent': 'Yunmeng'},
    ),
  );

  // ================= 检查更新 =================

  /// 检查是否有新版本
  ///
  /// [currentVersion] 为当前应用版本号；按优先级依次尝试各更新源，
  /// 全部失败时抛出 [UpdateException]
  static Future<UpdateCheckResult> checkForUpdate(String currentVersion) async {
    // 每次检查更新顺手把以前下过、没装成的安装包清掉，避免越攒越多
    unawaited(cleanupStalePackages(currentVersion: currentVersion));
    UpdateException? lastError;

    for (final source in _sources) {
      try {
        final response = await _requestLatest(source);
        final data = response.data;
        if (data == null) throw const UpdateException('未获取到版本信息');
        return _buildResult(source, data, currentVersion);
      } on UpdateException catch (e) {
        lastError = e;
      }
    }

    throw lastError ?? const UpdateException('请求失败，请稍后重试');
  }

  /// 将某一更新源返回的发布信息转换为检查结果
  static UpdateCheckResult _buildResult(
    _UpdateSource source,
    Map<String, dynamic> data,
    String currentVersion,
  ) {
    final tag = (data['tag_name'] as String?)?.trim() ?? '';
    if (tag.isEmpty) throw const UpdateException('未获取到版本号');

    var latestVersion = _normalizeVersion(tag);
    // 固定构建 tag（android-debug）不含版本号时，退回到安装包文件名，
    // 形如 Yunmeng-5.2.0-android-debug.apk；历史安装包会一并留在发布页，
    // 因此取文件名中最大的版本号，避免误报成旧版本
    if (!RegExp(r'^\d').hasMatch(latestVersion)) {
      final String names = ((data['assets'] as List?) ?? const [])
          .whereType<Map>()
          .map((asset) => (asset['name'] as String?) ?? '')
          .join(' ');
      final Iterable<RegExpMatch> matches = RegExp(r'(\d+\.\d+\.\d+)').allMatches(names);
      for (final match in matches) {
        final candidate = match.group(1)!;
        if (compareVersion(candidate, latestVersion) > 0) {
          latestVersion = candidate;
        }
      }
    }

    return UpdateCheckResult(
      hasUpdate: compareVersion(latestVersion, currentVersion) > 0,
      latestVersion: latestVersion,
      releaseUrl: releasesPageUrl,
      releaseNotes: (data['body'] as String?)?.trim() ?? '',
      asset: _pickPlatformAsset(data['assets'], source.name, latestVersion),
    );
  }

  /// 请求指定更新源的最新发布
  ///
  /// 直连 api.github.com 在部分移动网络下会超时，失败后先重试一次，
  /// 仍失败则改用镜像代理转发同一个 API 地址，避免「检查更新失败」
  static Future<Response<Map<String, dynamic>>> _requestLatest(_UpdateSource source) async {
    final endpoints = <String>[
      source.latestApi,
      for (final mirror in _apiMirrors) '$mirror${source.latestApi}',
    ];

    UpdateException? lastError;
    for (var i = 0; i < endpoints.length; i++) {
      // 直连重试一次，镜像各试一次即可，避免检查更新耗时过长
      final attempts = i == 0 ? 2 : 1;
      for (var attempt = 0; attempt < attempts; attempt++) {
        try {
          return await _apiDio.get<Map<String, dynamic>>(
            endpoints[i],
            options: Options(headers: source.headers),
          );
        } on DioException catch (e) {
          if (CancelToken.isCancel(e)) throw const UpdateCancelledException();
          lastError = UpdateException(_describeError(e));
          // 资源不存在说明地址本身无效，换下一个地址
          if (e.response?.statusCode == 404) break;
          if (attempt + 1 < attempts) {
            await Future<void>.delayed(const Duration(milliseconds: 300));
          }
        }
      }
    }

    throw lastError ?? const UpdateException('请求失败，请稍后重试');
  }

  // ================= 下载安装包 =================

  /// 下载指定资产到本地
  ///
  /// [asset] 待下载的发布资产；[onProgress] 为进度回调（0~1，总大小未知时传 null）；
  /// [onChannel] 在切换到新的下载通道时回调，参数为通道展示名（镜像域名 / GitHub 直连）；
  /// [cancelToken] 可用于中止下载。返回下载完成后的本地文件路径；
  /// 本地已有同名且校验通过的安装包时直接复用，不再重复下载；
  /// 当前源下载失败时自动改用其他源的同名资产重试；
  /// 失败抛出 [UpdateException]，被中止抛出 [UpdateCancelledException]
  static Future<String> downloadAsset(
    UpdateAsset asset, {
    void Function(double? progress)? onProgress,
    void Function(String channel)? onChannel,
    UpdateCancelToken? cancelToken,
  }) async {
    try {
      final String path = await _downloadToFile(
        asset,
        onProgress: onProgress,
        onChannel: onChannel,
        cancelToken: cancelToken,
      );
      _throwIfCancelled(cancelToken);
      await _rememberPackage(path);
      return path;
    } on UpdateException {
      // 已取消就不要再去找兜底源，否则取消后还会多打一次发布接口
      _throwIfCancelled(cancelToken);
      // 当前源不可用时，改用其他源的同名资产重试
      final fallback = await _resolveFallbackAsset(asset);
      if (fallback == null) rethrow;
      _throwIfCancelled(cancelToken);
      final String path = await _downloadToFile(
        fallback,
        onProgress: onProgress,
        onChannel: onChannel,
        cancelToken: cancelToken,
      );
      _throwIfCancelled(cancelToken);
      await _rememberPackage(path);
      return path;
    }
  }

  /// 在可中断的 await 之间确认是否已被取消
  ///
  /// 网络层只有收到下一个数据块时才会感知中止，而写盘、算摘要、改名
  /// 这些阶段本身可能持续数秒；不主动判断的话，用户点了取消还会看到
  /// 进度条继续走，甚至最后跳出「下载完成」
  static void _throwIfCancelled(UpdateCancelToken? cancelToken) {
    if (cancelToken?.isCancelled ?? false) {
      throw const UpdateCancelledException();
    }
  }

  /// 上一次下载但可能还没安装的安装包路径
  static const String _pendingPackageKey = 'update.pendingPackage';

  /// 上一次下载的安装包对应的版本号
  static const String _pendingVersionKey = 'update.pendingVersion';

  /// 记下这次下到的包，供下次启动清理时判断留还是删
  static Future<void> _rememberPackage(String path) async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setString(_pendingPackageKey, path);
      await prefs.setString(_pendingVersionKey, _versionOfPackage(path));
    } catch (error) {
      debugPrint('记录安装包路径失败: $error');
    }
  }

  /// 从安装包文件名里取版本号，形如 Yunmeng-5.3.9900388-android-arm64.apk
  static String _versionOfPackage(String path) {
    final String name = path.split(Platform.pathSeparator).last;
    final RegExp pattern = RegExp(r'(?:quick-write|Yunmeng)-([0-9][^-]*)-');
    final RegExpMatch? match = pattern.firstMatch(name);
    return match?.group(1) ?? '';
  }

  /// 清理历史安装包
  ///
  /// 下载了却没安装的包会一直躺在下载目录里，下几次就攒成几百兆。
  /// 这里只删自己下的 `Yunmeng-*.apk`（含历史 `quick-write-*.apk`）与半截的 `.part`：
  /// 最新那份、且版本比当前应用高（说明还没装上）的留着，其余都清掉；
  /// 记录里的那份如果版本已经等于当前版本，说明装完了，同样清掉。
  /// 返回清掉的字节数。
  static Future<int> cleanupStalePackages({String? currentVersion}) async {
    int freed = 0;
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final String pending = prefs.getString(_pendingPackageKey) ?? '';
      final String pendingVersion = prefs.getString(_pendingVersionKey) ?? '';
      final String current = (currentVersion ?? '').trim();
      // 装完了：记录的版本和当前版本一致，那份包已经是垃圾
      final bool installed =
          pendingVersion.isNotEmpty && pendingVersion == current;
      for (final Directory dir in await _candidateDirectories()) {
        if (!await dir.exists()) continue;
        try {
          await for (final FileSystemEntity entity
              in dir.list(followLinks: false)) {
            if (entity is! File) continue;
            final String name = entity.path.split(Platform.pathSeparator).last;
            final bool isPackage =
                (name.startsWith('Yunmeng-') || name.startsWith('quick-write-')) &&
                (name.endsWith('.apk') || name.endsWith('.apk.part'));
            if (!isPackage) continue;
            if (!installed && entity.path == pending) continue;
            try {
              final int size = await entity.length();
              await entity.delete();
              freed += size;
            } catch (error) {
              debugPrint('删除安装包失败: ${entity.path}, $error');
            }
          }
        } catch (error) {
          debugPrint('列举下载目录失败: ${dir.path}, $error');
        }
      }
      if (installed && pending.isNotEmpty) {
        await prefs.remove(_pendingPackageKey);
        await prefs.remove(_pendingVersionKey);
      }
    } catch (error) {
      debugPrint('清理历史安装包失败: $error');
    }
    return freed;
  }

  /// 下载专用网络客户端
  ///
  /// 全流程复用同一实例，连接池中的连接会被后续请求直接复用
  static Dio? _downloadClient;

  /// 各镜像的实测持续下载速率（字节/秒）
  ///
  /// 首片探测受 TCP 慢启动影响极大，测出的数字没有参考价值，
  /// 所以只记录真实下载过程中的平均速率，用于下次直接挑快的通道
  static final Map<String, double> _measuredSpeeds = <String, double>{};

  /// 将资产下载到本地并返回保存路径
  ///
  /// 本地已有同名完整安装包时直接复用，省掉一次几十兆的重复下载；
  /// 否则按历史实测速率排出通道顺序后直接开下，慢通道由限速判定淘汰；
  /// 全程单连接下载，任何时刻只有一路数据在写 `.part`，
  /// 下载过程写入 `.part` 临时文件，换通道或中断后可断点续传
  static Future<String> _downloadToFile(
    UpdateAsset asset, {
    void Function(double? progress)? onProgress,
    void Function(String channel)? onChannel,
    UpdateCancelToken? cancelToken,
  }) async {
    _throwIfCancelled(cancelToken);
    final savePath = await _resolveSavePath(asset.name);

    // 已经下过同一个包（上次没装成或重复点了下载），校验通过就不再重下一遍。
    // 不带摘要时只能按长度判断，带摘要时必须过摘要校验，避免复用被替换的旧包
    final cached = await _reusablePackage(savePath, asset);
    if (cached) {
      _throwIfCancelled(cancelToken);
      onChannel?.call('本地缓存');
      onProgress?.call(1);
      return savePath;
    }

    final partPath = '$savePath.part';
    // 先把上次成功通道的速率读回来，冷启动也能直接命中快通道
    await _loadMeasuredSpeeds();
    final urls = _rankDownloadUrls(asset.downloadUrl);
    final dio = _downloadClientFor();

    // 通道之间循环切换：加速镜像与 GitHub 直连按顺序轮流接力，
    // 每次切换都靠 Range 续传已下载的部分，一条卡住就换另一条接着下；
    // 不设切换次数上限，也不因「慢」就放弃：只要用户没取消就一直接力到下载完成；
    // 两条通道都一点数据都下不到时只做短暂退避，等网络恢复后自动继续，不向界面报错
    if (urls.isEmpty) {
      throw const UpdateException('没有可用的下载地址，请稍后重新检查更新。');
    }
    var attempts = 0;
    var idleStreak = 0;
    var lastBytes = await _partBytes(partPath);
    // 每条通道连续「一点数据都没下到」的次数：连续空转的通道排到后面，
    // 让还活着的通道连续接力，避免两条通道把时间平分给一条死通道
    final Map<String, int> zeroStreak = <String, int>{
      for (final String candidate in urls) candidate: 0,
    };
    List<String> orderedUrls() {
      final List<String> order = List<String>.of(urls);
      order.sort((String a, String b) {
        final int streakA = zeroStreak[a] ?? 0;
        final int streakB = zeroStreak[b] ?? 0;
        if (streakA != streakB) return streakA.compareTo(streakB);
        return urls.indexOf(a).compareTo(urls.indexOf(b));
      });
      return order;
    }

    while (true) {
      _throwIfCancelled(cancelToken);

      final String url = orderedUrls()[attempts % urls.length];
      attempts++;
      // 界面上要看得见程序在干活：除了通道名还带上这是第几次尝试，
      // 用户能区分「正在换通道」和「彻底卡死」
      onChannel?.call(
        attempts <= 1
            ? channelLabel(url)
            : '${channelLabel(url)}（第 $attempts 次尝试）',
      );
      try {
        await _downloadWithResume(
          dio: dio,
          url: url,
          partPath: partPath,
          targetPath: savePath,
          asset: asset,
          onProgress: onProgress,
          cancelToken: cancelToken,
        );
        return savePath;
      } on UpdateCancelledException {
        rethrow;
      } on UpdateException catch (_) {
        // 换下一个通道续传，已下载的部分保留
        final int bytes = await _partBytes(partPath);
        if (bytes > lastBytes) {
          // 这次虽然中断，但数据确实往前推了，马上换通道接着下
          lastBytes = bytes;
          idleStreak = 0;
          zeroStreak[url] = 0;
        } else {
          zeroStreak[url] = (zeroStreak[url] ?? 0) + 1;
          idleStreak++;
          // 完全空转时短暂退避，避免疯狂重连；退避期间依然可以取消
          final int waitMs = idleStreak > urls.length * 2 ? 5000 : 400 * idleStreak;
          await _sleepUnlessCancelled(cancelToken, Duration(milliseconds: waitMs));
        }
      }
    }
  }

  /// 读取已下载分片的字节数，用于判断一次通道尝试有没有实际进展
  static Future<int> _partBytes(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return 0;
      return await file.length();
    } catch (_) {
      return 0;
    }
  }

  /// 退避等待期间仍然响应取消，避免空转时点取消没反应
  static Future<void> _sleepUnlessCancelled(
    UpdateCancelToken? cancelToken,
    Duration duration,
  ) async {
    var remaining = duration.inMilliseconds;
    while (remaining > 0) {
      _throwIfCancelled(cancelToken);
      final int step = remaining < 100 ? remaining : 100;
      await Future<void>.delayed(Duration(milliseconds: step));
      remaining -= step;
    }
  }

  /// 断点续传下载单个地址
  ///
  /// 已下载的分片以 `Range` 请求续传，镜像不支持时自动从头重来；
  /// 整条链路超过 [_stallTimeout] 没有任何字节进展就主动中断，交给外层换下一条通道；
  /// 完成后校验文件长度与摘要再改名，避免留下半截安装包
  static Future<void> _downloadWithResume({
    required Dio dio,
    required String url,
    required String partPath,
    required String targetPath,
    required UpdateAsset asset,
    void Function(double? progress)? onProgress,
    UpdateCancelToken? cancelToken,
  }) async {
    _throwIfCancelled(cancelToken);
    final partFile = File(partPath);
    final int initialLength =
        await partFile.exists() ? await partFile.length() : 0;
    var existing = initialLength;

    if (existing > 0 && asset.size > 0 && existing >= asset.size) {
      // 半截文件已经攒满：摘要对不上说明这段数据不可信，清掉重下
      if (await _digestMatches(partPath, asset)) {
        onProgress?.call(1);
        await partFile.rename(targetPath);
        return;
      }
      await partFile.writeAsBytes(const <int>[], flush: true);
      existing = 0;
    }

    // 本次尝试的独立状态：请求令牌、最近一次有动静的时刻、放弃标记
    final CancelToken requestToken = CancelToken();
    var abandoned = false;
    var finished = false;
    var lastActivityAt = DateTime.now();
    final Completer<void> stalled = Completer<void>();

    void markActivity() {
      lastActivityAt = DateTime.now();
    }

    // 用户点取消时同步断掉内部令牌，别让看门狗把取消响应拖到十秒之后
    final CancelToken? outerToken = cancelToken?.raw;
    if (outerToken != null) {
      if (outerToken.isCancelled) {
        throw const UpdateCancelledException();
      }
      unawaited(outerToken.whenCancel.then((_) {
        if (!requestToken.isCancelled) requestToken.cancel();
      }));
    }

    // 统一活动看门狗：不管卡在建连、等响应头、等数据块还是写盘，
    // 只要整条链路 [_stallTimeout] 内没有任何字节进展就判这条通道失效。
    // 只挂数据块回调不够——通道彻底卡死时压根没有数据块，判速永远不触发；
    // 只靠流上的 timeout 也不够——等响应头、写盘这些阶段都不在它的计时范围内，
    // 通道能建连却迟迟不回响应头时，界面会一直停在原地等 receiveTimeout 的半小时
    final Timer watchdog = Timer.periodic(_activityPollInterval, (_) {
      if (finished || stalled.isCompleted) return;
      if (DateTime.now().difference(lastActivityAt) < _stallTimeout) return;
      abandoned = true;
      if (!requestToken.isCancelled) requestToken.cancel();
      if (!stalled.isCompleted) stalled.complete();
    });

    final Future<void> work = _streamToPart(
      dio: dio,
      url: url,
      partFile: partFile,
      targetPath: targetPath,
      asset: asset,
      baseline: initialLength,
      existing: existing,
      requestToken: requestToken,
      cancelToken: cancelToken,
      onProgress: onProgress,
      markActivity: markActivity,
      isAbandoned: () => abandoned,
    );

    try {
      // 两个 future 竞速，谁先到用谁的结果：
      // 下载主体先完成就是这一遍下完了；看门狗先到说明通道没响应，
      // 立刻按「换通道」向上抛可重试异常，不等网络层自己超时
      await Future.any<void>(<Future<void>>[
        work,
        stalled.future.then<void>((_) {
          throw const UpdateException('通道没有响应，正在切换通道');
        }),
      ]);
    } finally {
      finished = true;
      watchdog.cancel();
      if (abandoned) {
        // 宽限期内等这次尝试自己退出，避免和下一条通道同时写同一个分片文件；
        // 超时也照常继续，内部已置放弃标记，后续每个写盘点都会自行退出
        try {
          await work.timeout(_stallGrace);
        } catch (_) {
          // 放弃中的尝试抛什么都无所谓，结果已经作废
        }
      }
    }
  }

  /// 单次通道尝试的下载主体：发请求、收数据块、写盘、校验、改名
  ///
  /// 只负责一次尝试，通道是否还活着由外层看门狗判定；
  /// [isAbandoned] 置位后每个写盘点立刻退出，避免被判定失效的尝试继续写盘
  static Future<void> _streamToPart({
    required Dio dio,
    required String url,
    required File partFile,
    required String targetPath,
    required UpdateAsset asset,
    required int baseline,
    required int existing,
    required CancelToken requestToken,
    required UpdateCancelToken? cancelToken,
    required void Function(double?)? onProgress,
    required void Function() markActivity,
    required bool Function() isAbandoned,
  }) async {
    RandomAccessFile? raf;
    var received = existing;
    final Stopwatch overall = Stopwatch()..start();

    try {
      final Response<ResponseBody> response = await dio.get<ResponseBody>(
        url,
        cancelToken: requestToken,
        options: Options(
          responseType: ResponseType.stream,
          headers: existing > 0 ? {'Range': 'bytes=$existing-'} : null,
          receiveTimeout: const Duration(minutes: 30),
          validateStatus: (int? status) => status != null && status < 400,
        ),
      );
      // 响应头到了：算一次有动静，之后改按数据块与写盘进度计时
      markActivity();
      if (isAbandoned()) {
        throw const UpdateException('通道没有响应，正在切换通道');
      }

      final int status = response.statusCode ?? 0;
      if (existing > 0 && status != 206) {
        // 服务端不支持断点续传，丢弃已有的半截文件
        existing = 0;
        received = 0;
        await partFile.writeAsBytes(const <int>[], flush: true);
      }

      raf = await partFile.open(
        mode: existing > 0 ? FileMode.append : FileMode.write,
      );
      markActivity();

      final ResponseBody? body = response.data;
      if (body == null) {
        throw const UpdateException('下载响应为空，请稍后重试');
      }

      final int totalBytes = asset.size > 0 ? asset.size : 0;
      var windowBytes = 0;
      final Stopwatch window = Stopwatch()..start();

      // 块间断流再单独计一层时：流上没有新事件时 timeout 才会触发，
      // 比 receiveTimeout 的三十分钟快得多，和看门狗互为兜底
      final Stream<List<int>> bodyStream = body.stream.timeout(_stallTimeout);

      await for (final List<int> chunk in bodyStream) {
        _throwIfCancelled(cancelToken);
        if (isAbandoned()) {
          throw const UpdateException('通道没有响应，正在切换通道');
        }

        await raf.writeFrom(chunk);
        markActivity();
        received += chunk.length;
        windowBytes += chunk.length;
        if (totalBytes > 0) onProgress?.call(received / totalBytes);

        // 每 3 秒结一次速，过慢就换通道，别把时间耗在慢镜像上
        if (window.elapsedMilliseconds >= 3000) {
          final double rate = windowBytes * 1000 / window.elapsedMilliseconds;
          if (rate < _slowChannelBytesPerSecond) {
            throw const UpdateException('当前下载通道过慢，正在切换');
          }
          windowBytes = 0;
          window.reset();
        }
      }

      await raf.close();
      raf = null;

      // 收尾校验要读几十兆、算一遍摘要，期间点了取消就不该继续走完
      _throwIfCancelled(cancelToken);
      final int length = await partFile.length();
      if (asset.size > 0 && length != asset.size) {
        await partFile.writeAsBytes(const <int>[], flush: true);
        throw UpdateException('安装包不完整（$length/${asset.size} 字节），请重试');
      }

      // 长度对上不代表内容对：镜像偶尔会回一段等长的错误内容，
      // 摘要不符就丢掉这个包，交给外层换通道重下
      if (!await _digestMatches(partFile.path, asset)) {
        await partFile.writeAsBytes(const <int>[], flush: true);
        throw const UpdateException('安装包校验失败，正在切换通道重试');
      }

      // 摘要算完到改名之间还可能被点取消，别让取消后仍把文件改名交付出去
      _throwIfCancelled(cancelToken);
      onProgress?.call(1);
      await partFile.rename(targetPath);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        // 内部令牌只由看门狗和用户取消触发：用户取消照实上报，
        // 看门狗触发说明通道没响应，得按「换通道」往上抛，别让界面以为用户点了取消
        _throwIfCancelled(cancelToken);
        throw const UpdateException('通道没有响应，正在切换通道');
      }
      throw UpdateException(_describeError(e));
    } on TimeoutException {
      // 响应头之后数据块断流，同样按通道没响应处理，交给外层换下一条续传
      throw const UpdateException('通道没有响应，正在切换通道');
    } finally {
      await raf?.close();
      _recordSpeed(url, received - baseline, overall.elapsedMilliseconds);
    }
  }

  /// 生成候选下载地址
  ///
  /// 仅 GitHub 发布包可套用加速镜像，其余地址原样使用
  static List<String> _candidateDownloadUrls(String url) {
    final isGithub = url.startsWith('https://github.com/') ||
        url.startsWith('http://github.com/');
    if (!isGithub) return [url];
    return [
      for (final mirror in _downloadMirrors) '$mirror$url',
      url,
    ];
  }

  /// 给出下载顺序：历史速率快的优先，直连放最后兜底
  ///
  /// 镜像速度一天内能从 20MB/s 掉到 50KB/s，且同一时刻各家快慢完全随机，
  /// 与其花几秒预探测（探测结果也未必代表持续速率），不如直接开下：
  /// 第一个通道跑满 3 秒若达不到阈值，由下载处自动换下一个接续
  static List<String> _rankDownloadUrls(String url) {
    final candidates = _candidateDownloadUrls(url);
    if (candidates.length <= 1) return candidates;

    final mirrors = <String>[];
    final direct = <String>[];
    for (final candidate in candidates) {
      final isDirect = candidate.startsWith('http://github.com/') ||
          candidate.startsWith('https://github.com/');
      if (isDirect) {
        direct.add(candidate);
      } else {
        mirrors.add(candidate);
      }
    }

    // 并列时按配置里的先后顺序排，不能直接拿 indexOf 现算：
    // sort 过程中列表元素一直在被交换，indexOf 取到的是当时的排位，
    // 比较结果自相矛盾，排序后的通道顺序会变得随机
    final Map<String, int> configuredOrder = <String, int>{
      for (var i = 0; i < mirrors.length; i++) mirrors[i]: i,
    };
    mirrors.sort((a, b) {
      final speedA = _speedOf(a);
      final speedB = _speedOf(b);
      if (speedA != speedB) return speedB.compareTo(speedA);
      return (configuredOrder[a] ?? 0).compareTo(configuredOrder[b] ?? 0);
    });

    return [...mirrors, ...direct];
  }

  /// 取某个候选地址所属镜像的实测速率
  ///
  /// 速率按镜像前缀记账（同一个镜像要服务不同版本的安装包，按完整地址记
  /// 下次换了文件名就查不到），这里把候选地址映射回它的镜像前缀；
  /// 没有记录的返回 -1，排序时排在有记录的之后
  static double _speedOf(String url) {
    for (final mirror in _downloadMirrors) {
      if (url.startsWith(mirror)) return _measuredSpeeds[mirror] ?? -1;
    }
    return -1;
  }

  /// 记录镜像的真实下载速率，供下次排序参考
  ///
  /// 同时落盘保存：镜像快慢在数小时内相对稳定，进程重启后仍应沿用
  /// 上次跑出来的结论，而不是每次都从配置里的第一个通道重新试
  static void _recordSpeed(String url, int bytes, int elapsedMs) {
    if (bytes <= 0 || elapsedMs < 1000) return;

    for (final mirror in _downloadMirrors) {
      if (url.startsWith(mirror)) {
        _measuredSpeeds[mirror] = bytes * 1000 / elapsedMs;
        unawaited(_persistMeasuredSpeeds());
        return;
      }
    }
  }

  /// 通道展示名：镜像取域名，GitHub 直连单独标注
  ///
  /// 供界面显示「正在走哪条线路」，方便用户判断下载变慢是网络问题还是镜像问题
  static String channelLabel(String url) {
    final Uri? uri = Uri.tryParse(url);
    final String host = uri?.host ?? '';
    if (host.isEmpty) return '未知通道';
    if (host == 'github.com' || host.endsWith('githubusercontent.com')) {
      return 'GitHub 直连';
    }
    return host;
  }

  /// 计算文件的 SHA-256 摘要（小写十六进制）
  static Future<String> fileSha256(String path) {
    // 安装包三十多兆，摘要计算放在主 isolate 上会占住 UI 线程几百毫秒起，
    // 期间进度条不动、点击也不跟手；丢到后台 isolate 算，主线程只管刷新界面
    return Isolate.run(() async {
      final crypto.Digest digest =
          await crypto.sha256.bind(File(path).openRead()).first;
      return digest.toString();
    });
  }

  /// 校验文件摘要是否与资产声明一致
  ///
  /// 资产没有摘要时一律视为通过（此时只能依赖长度校验）；
  /// 任何读取异常同样视为不通过，宁可重下也不要留下来路不明的安装包
  static Future<bool> verifyDigest(String path, String expected) async {
    final String want = expected.trim().toLowerCase();
    if (want.isEmpty) return true;
    try {
      if (!await File(path).exists()) return false;
      return await fileSha256(path) == want;
    } catch (error) {
      debugPrint('校验安装包摘要失败: $error');
      return false;
    }
  }

  /// 校验 `.part` 或成品文件是否满足资产声明的摘要
  static Future<bool> _digestMatches(String path, UpdateAsset asset) {
    if (!asset.hasDigest) return Future<bool>.value(true);
    return verifyDigest(path, asset.sha256);
  }

  /// 判断本地已有安装包能否直接复用
  ///
  /// 长度必须与资产一致；有摘要时摘要也必须一致，否则删除该文件重下，
  /// 避免把上次下载被污染或镜像替换过的包当成可用安装包
  static Future<bool> _reusablePackage(String path, UpdateAsset asset) async {
    try {
      final File file = File(path);
      if (!await file.exists()) return false;
      final int length = await file.length();
      if (asset.size > 0 && length != asset.size) return false;
      if (!asset.hasDigest) return true;
      if (await verifyDigest(path, asset.sha256)) return true;
      try {
        await file.delete();
      } catch (error) {
        debugPrint('删除校验失败的旧安装包失败: $error');
      }
      return false;
    } catch (error) {
      debugPrint('检查本地安装包失败: $error');
      return false;
    }
  }

  /// 实测速率的持久化键
  static const String _mirrorSpeedKey = 'update.mirrorSpeeds';

  /// 是否已经从本地读过一次速率记录
  static bool _speedsLoaded = false;

  /// 读取上次运行留下的通道速率
  static Future<void> _loadMeasuredSpeeds() async {
    if (_speedsLoaded) return;
    _speedsLoaded = true;
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final String raw = prefs.getString(_mirrorSpeedKey) ?? '';
      if (raw.isEmpty) return;
      final dynamic decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      decoded.forEach((dynamic key, dynamic value) {
        if (key is String && value is num && value > 0) {
          _measuredSpeeds[key] = value.toDouble();
        }
      });
    } catch (error) {
      debugPrint('读取通道速率记录失败: $error');
    }
  }

  /// 保存通道速率，供下次启动直接挑快通道
  static Future<void> _persistMeasuredSpeeds() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setString(_mirrorSpeedKey, jsonEncode(_measuredSpeeds));
    } catch (error) {
      debugPrint('保存通道速率记录失败: $error');
    }
  }

  /// 探测与下载共用的网络客户端
  static Dio _downloadClientFor() {
    return _downloadClient ??= Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(minutes: 30),
        headers: {'User-Agent': 'Yunmeng'},
      ),
    );
  }

  /// 在其他更新源中查找与 [asset] 同名的资产
  ///
  /// 供下载兜底使用：找不到或源不可用时返回 null
  static Future<UpdateAsset?> _resolveFallbackAsset(UpdateAsset asset) async {
    for (final source in _sources) {
      if (source.name == asset.sourceName) continue;
      try {
        final response = await _requestLatest(source);
        final data = response.data;
        if (data == null) continue;
        for (final candidate in _parseAssets(data['assets'], source.name)) {
          if (candidate.name == asset.name) return candidate;
        }
      } on UpdateException {
        // 兜底源不可用时跳过，继续尝试其他源
      }
    }
    return null;
  }

  // ================= 版本比较 =================

  /// 比较两个版本号
  ///
  /// 返回正数表示 [a] 比 [b] 新，负数表示更旧，0 表示相同
  static int compareVersion(String a, String b) {
    final segmentsA = _versionSegments(a);
    final segmentsB = _versionSegments(b);
    final length = segmentsA.length > segmentsB.length ? segmentsA.length : segmentsB.length;

    for (var i = 0; i < length; i++) {
      final valueA = i < segmentsA.length ? segmentsA[i] : 0;
      final valueB = i < segmentsB.length ? segmentsB[i] : 0;
      if (valueA != valueB) return valueA > valueB ? 1 : -1;
    }
    return 0;
  }

  /// 将版本号拆分为可比较的整数序列，忽略非数字后缀
  static List<int> _versionSegments(String version) {
    return version.split('.').map((segment) {
      final digits = RegExp(r'^\d+').firstMatch(segment)?.group(0);
      // 版本号段异常长时（外部工具改过的 tag、拼错的文件名）int.parse 会
      // 抛 FormatException，让整个检查更新直接失败，这里按 0 处理
      return digits == null ? 0 : int.tryParse(digits) ?? 0;
    }).toList();
  }

  /// 规范化版本号：去掉前缀 v 与预发布/构建元数据
  static String _normalizeVersion(String raw) {
    var version = raw.trim();
    if (version.startsWith('v') || version.startsWith('V')) {
      version = version.substring(1);
    }
    final cutIndex = version.indexOf(RegExp(r'[-+]'));
    return cutIndex >= 0 ? version.substring(0, cutIndex) : version;
  }

  // ================= 内部辅助 =================

  /// 解析发布资产列表
  static List<UpdateAsset> _parseAssets(dynamic rawAssets, String sourceName) {
    if (rawAssets is! List) return const [];

    final assets = <UpdateAsset>[];
    for (final item in rawAssets) {
      if (item is! Map) continue;
      final name = item['name'] as String?;
      final url = item['browser_download_url'] as String?;
      if (name == null || url == null) continue;
      assets.add(UpdateAsset(
        name: name,
        downloadUrl: url,
        size: (item['size'] as num?)?.toInt() ?? 0,
        sourceName: sourceName,
        sha256: _parseDigest(item['digest']),
      ));
    }
    return assets;
  }

  /// 从发布资产的 digest 字段解析 SHA-256
  ///
  /// 接口给的格式是 `sha256:xxxx`，历史版本或第三方镜像可能给纯十六进制、
  /// 也可能完全没有该字段；只接受 64 位十六进制的值，其余一律按「无摘要」处理
  static String _parseDigest(dynamic raw) {
    if (raw is! String) return '';
    final String value = raw.trim().toLowerCase();
    final int index = value.indexOf('sha256:');
    final String hex = index >= 0 ? value.substring(index + 7).trim() : value;
    return RegExp(r'^[0-9a-f]{64}$').hasMatch(hex) ? hex : '';
  }

  /// 从发布资产中挑选适配当前平台的文件
  ///
  /// 优先按平台关键词匹配；发布页会保留历史安装包，因此再优先选文件名里
  /// 带 [preferredVersion] 的那个，避免下载到旧版本；
  /// 仅有单个资产且未命中关键词时直接使用该资产。
  static UpdateAsset? _pickPlatformAsset(
    dynamic rawAssets,
    String sourceName, [
    String? preferredVersion,
  ]) {
    final assets = _parseAssets(rawAssets, sourceName);
    if (assets.isEmpty) return null;

    final keywords = _platformKeywords();
    final matched = assets
        .where((asset) => keywords.any(asset.name.toLowerCase().contains))
        .toList(growable: false);
    if (matched.isNotEmpty) {
      if (preferredVersion != null && preferredVersion.isNotEmpty) {
        for (final asset in matched) {
          if (asset.name.contains(preferredVersion)) return asset;
        }
      }
      // 未命中目标版本时不能直接取第一个：发布页保留着历史安装包，
      // 接口返回的资产顺序不保证由新到旧，取首个可能把旧包当成新包下载。
      return _latestVersionAsset(matched);
    }

    return assets.length == 1 ? assets.first : null;
  }

  /// 在候选资产中挑出文件名里版本号最大的一个
  ///
  /// 用于未命中目标版本时的兜底挑选；文件名不含版本号时退回列表首个，
  /// 保持与旧行为一致。
  static UpdateAsset _latestVersionAsset(List<UpdateAsset> assets) {
    UpdateAsset? latest;
    var latestVersion = '';
    for (final asset in assets) {
      final match = RegExp(r'(\d+\.\d+\.\d+)').firstMatch(asset.name);
      if (match == null) continue;
      final version = match.group(1)!;
      if (latest == null || compareVersion(version, latestVersion) > 0) {
        latest = asset;
        latestVersion = version;
      }
    }
    return latest ?? assets.first;
  }

  /// 安装包资产的文件名关键词
  static List<String> _platformKeywords() => const ['android', 'apk'];

  /// 解析安装包的保存路径
  ///
  /// 优先保存到系统下载目录，取不到或不可写时退回到文档目录；两者都不可写
  /// 时直接抛出可读提示，避免下载器在写入阶段才失败
  static Future<String> _resolveSavePath(String fileName) async {
    final candidates = await _candidateDirectories();

    for (final dir in candidates) {
      if (await _ensureWritableDir(dir)) {
        return '${dir.path}${Platform.pathSeparator}$fileName';
      }
    }

    throw const UpdateException('没有可写入的存储目录，请检查存储权限后重试');
  }

  /// 候选保存目录：系统下载目录优先，文档目录兜底
  static Future<List<Directory>> _candidateDirectories() async {
    final dirs = <Directory>[];
    try {
      final downloads = await getDownloadsDirectory();
      if (downloads != null) dirs.add(downloads);
    } catch (e) {
      debugPrint('获取下载目录失败: $e');
    }
    try {
      final documents = await getApplicationDocumentsDirectory();
      if (!dirs.any((d) => d.path == documents.path)) {
        dirs.add(documents);
      }
    } catch (e) {
      debugPrint('获取文档目录失败: $e');
    }
    return dirs;
  }

  /// 确保目录存在且可写
  ///
  /// 通过临时文件探测真实写入权限，探测文件用完即删。
  static Future<bool> _ensureWritableDir(Directory dir) async {
    final probe = File('${dir.path}${Platform.pathSeparator}.write_probe');
    try {
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      await probe.writeAsString('ok', flush: true);
      return true;
    } catch (e) {
      debugPrint('目录不可写: ${dir.path}, $e');
      return false;
    } finally {
      try {
        if (await probe.exists()) {
          await probe.delete();
        }
      } catch (_) {
        // 探测文件清理失败不影响下载流程
      }
    }
  }

  /// 将网络异常转换为面向用户的提示
  static String _describeError(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return '连接超时，请检查网络后重试';
      case DioExceptionType.connectionError:
        return '网络连接失败，请检查网络后重试';
      case DioExceptionType.badResponse:
        final code = e.response?.statusCode;
        if (code == 404) return '仓库尚未发布任何版本';
        return '服务器返回异常（$code）';
      default:
        if (e.error is FileSystemException) {
          return '保存安装包失败，请检查存储空间与文件权限后重试';
        }
        return '请求失败，请稍后重试';
    }
  }
}