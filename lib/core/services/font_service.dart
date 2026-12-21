import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:yunmeng/core/services/app_paths.dart';
import 'package:yunmeng/core/utils/font_parser.dart';

/// 字体服务
///
/// 只负责读取手机系统字体与解析用户手动导入的字体文件，
/// 不内置、不下载任何字体，避免字体文件把安装包撑大
class FontService {
  static final FontService _instance = FontService._internal();
  factory FontService() => _instance;

  /// 引擎内部状态变化时的回调
  ///
  /// 由 Riverpod 的字体状态控制器挂载，把字体列表同步进状态快照；
  /// 引擎自身不再维护监听者列表
  VoidCallback? onChanged;

  /// 通知状态发生变化
  void _notify() => onChanged?.call();
  
  FontService._internal();
  
  List<FontInfo> _systemFonts = [];
  bool _isLoading = false;
  Completer<void>? _loadCompleter;

  /// 用户导入的字体列表
  List<FontInfo> _userFonts = [];


  /// 已注册到字体引擎的字体家族名，避免同一字体被重复注册
  final Set<String> _registeredFamilies = {};

  /// 正在注册中的字体家族，避免同一字体被并发注册多次
  final Map<String, Future<void>> _registeringFamilies = {};
  
  /// 系统字体列表
  List<FontInfo> get systemFonts => _systemFonts;

  /// 用户导入的字体列表
  List<FontInfo> get userFonts => _userFonts;

  /// 用户字体存放目录（应用私有目录下的 fonts 文件夹）
  String get _userFontDir => '${AppPaths.instance.appRootPath}${Platform.pathSeparator}fonts';
  
  /// 是否正在加载字体
  bool get isLoading => _isLoading;
  
  /// 初始化字体服务
  Future<void> initialize() async {
    if (_isLoading) {
      // 如果正在加载，等待加载完成
      return _loadCompleter?.future;
    }
    
    if (_systemFonts.isNotEmpty) {
      // 已经加载过，直接返回
      return;
    }
    
    _isLoading = true;
    _loadCompleter = Completer<void>();
    
    try {
      // 加载系统字体（走已缓存结果，避免每次启动重复解析大量字体文件）
      _systemFonts = await _loadSystemFonts();
      // 加载用户导入的字体，使已保存的自定义字体在启动后依然可用
      await loadUserFonts();
      _loadCompleter?.complete();
    } catch (e) {
      // 加载失败，使用空列表
      _systemFonts = [];
      _loadCompleter?.complete();
    } finally {
      _isLoading = false;
      _loadCompleter = null;
    }
  }
  
  /// 加载系统字体
  ///
  /// 安卓端只解析应用自带与可读的系统字体文件，无需平台专属缓存层
  Future<List<FontInfo>> _loadSystemFonts() async {
    return SystemFontParser.getSystemFonts();
  }

  /// 加载用户导入的字体
  ///
  /// 扫描用户字体目录，逐个解析并注册到字体引擎，
  /// 使用户之前导入的字体在应用重新启动后依然可用
  Future<void> loadUserFonts() async {
    final dir = Directory(_userFontDir);
    if (!await dir.exists()) {
      _userFonts = [];
      return;
    }

    final files = dir
        .listSync()
        .whereType<File>()
        .where(_isFontFile)
        .toList(growable: false);
    if (files.isEmpty) {
      _userFonts = [];
      return;
    }

    // 各字体文件互相独立，并发解析并注册，避免逐个 await 串起长耗时
    final List<FontInfo?> infos = await Future.wait(
      files.map(_parseAndRegister),
    );
    _userFonts = infos.whereType<FontInfo>().toList();
  }

  /// 确保指定字体家族已注册到字体引擎
  ///
  /// 用户切换界面字体时调用：已注册或命中系统字体立即返回 true；
  /// 命中用户导入字体则现场注册；字体清单尚未加载时按需扫描字体目录。
  /// 返回 false 表示本机没有该字体，调用方应回落到默认字体。
  Future<bool> ensureFontRegistered(String? fontFamily) async {
    final String? family = fontFamily;
    if (family == null || family.isEmpty) return false;
    if (_registeredFamilies.contains(family)) return true;
    if (_systemFonts.any((font) => font.fontFamily == family)) return true;

    // 命中已知的用户字体：注册对应文件即可，无需重扫目录
    final FontInfo? known = _findUserFont(family);
    if (known != null) {
      await _registerFont(known.fontFamily, File(known.filePath));
      return _registeredFamilies.contains(family);
    }

    // 用户字体清单尚未加载（字体服务处于延迟启动队列）时按需扫描，
    // 避免切换字体要等延迟服务跑完才生效
    await loadUserFonts();
    final FontInfo? loaded = _findUserFont(family);
    if (loaded != null) {
      await _registerFont(loaded.fontFamily, File(loaded.filePath));
      return _registeredFamilies.contains(family);
    }

    return _systemFonts.any((font) => font.fontFamily == family);
  }

  /// 在用户字体列表中按家族名查找
  FontInfo? _findUserFont(String family) {
    for (final FontInfo font in _userFonts) {
      if (font.fontFamily == family) return font;
    }
    return null;
  }

  /// 导入字体文件
  ///
  /// 将选中的字体文件复制到应用私有目录并注册到字体引擎，
  /// 返回解析出的字体信息；文件不存在或无法解析时返回 null
  Future<FontInfo?> importFontFile(String sourcePath) async {
    try {
      final source = File(sourcePath);
      if (!await source.exists()) return null;

      final dir = Directory(_userFontDir);
      if (!await dir.exists()) await dir.create(recursive: true);

      // 以原文件名为准复制到字体目录，重复导入同一字体时直接覆盖
      final target = File('$_userFontDir${Platform.pathSeparator}${source.uri.pathSegments.last}');
      await source.copy(target.path);

      final info = await _parseAndRegister(target);
      if (info == null) return null;

      _userFonts.removeWhere((font) => font.fontFamily == info.fontFamily);
      _userFonts.add(info);
      return info;
    } catch (e) {
      debugPrint('导入字体失败: $e');
      return null;
    }
  }

  /// 删除用户字体
  ///
  /// 移除字体文件与内存记录；已注册到字体引擎的字体无法即时注销，
  /// 会在应用重启后彻底失效
  Future<bool> deleteUserFont(String fontFamily) async {
    final index = _userFonts.indexWhere((font) => font.fontFamily == fontFamily);
    if (index < 0) return false;

    final font = _userFonts[index];
    try {
      final file = File(font.filePath);
      if (await file.exists()) await file.delete();
    } catch (e) {
      debugPrint('删除字体文件失败: ${font.filePath}, $e');
    }
    _userFonts.removeAt(index);
    _notify();
    return true;
  }

  /// 判断文件是否为可解析的字体文件
  bool _isFontFile(File file) {
    final path = file.path.toLowerCase();
    return path.endsWith('.ttf') || path.endsWith('.otf') || path.endsWith('.ttc');
  }

  /// 解析字体文件并注册到字体引擎
  Future<FontInfo?> _parseAndRegister(File file) async {
    try {
      final infos = await SystemFontParser.parseFontFile(file);
      if (infos.isEmpty) return null;
      final info = infos.first;
      await _registerFont(info.fontFamily, file);
      return info;
    } catch (e) {
      debugPrint('解析字体文件失败: ${file.path}, $e');
      return null;
    }
  }

  /// 将字体文件注册到字体引擎
  ///
  /// 同一字体家族只注册一次，注册后即可被 TextStyle 的 fontFamily 引用
  Future<void> _registerFont(String family, File file) async {
    if (_registeredFamilies.contains(family)) return;
    final Future<void>? pending = _registeringFamilies[family];
    if (pending != null) {
      await pending;
      return;
    }
    final Future<void> task = _doRegisterFont(family, file);
    _registeringFamilies[family] = task;
    try {
      await task;
    } finally {
      _registeringFamilies.remove(family);
    }
  }

  /// 实际执行字体注册
  Future<void> _doRegisterFont(String family, File file) async {
    try {
      final bytes = await file.readAsBytes();
      final loader = FontLoader(family)..addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
      _registeredFamilies.add(family);
    } catch (e) {
      debugPrint('注册字体失败: $family, $e');
    }
  }

  /// 判断字体家族名在本地是否可用
  ///
  /// 系统字体或用户导入字体任一命中即视为可用，
  /// 用于校验设置中引用的字体在本机是否存在
  bool isFontFamilyAvailable(String fontFamily) {
    return _systemFonts.any((font) => font.fontFamily == fontFamily) ||
        _userFonts.any((font) => font.fontFamily == fontFamily);
  }

}
