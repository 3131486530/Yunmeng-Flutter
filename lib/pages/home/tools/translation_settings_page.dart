import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/providers/riverpod/home_state_controller.dart';
import 'package:yunmeng/core/services/translation/agnes_translator.dart';
import 'package:yunmeng/core/services/translation/translation_exception.dart';
import 'package:yunmeng/core/services/translation/translation_service.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yunmeng/pages/home/cloud_sync/widgets/setting_input_tile.dart';

/// 在线翻译设置页（工具页入口进入）
///
/// 轻小说阅读页的日文翻译走 Agnes 在线大模型通道。
/// 页面给出开关、运行状态、缓存清理与数据去向说明。
class TranslationSettingsPage extends ConsumerStatefulWidget {
  const TranslationSettingsPage({super.key});

  @override
  ConsumerState<TranslationSettingsPage> createState() =>
      _TranslationSettingsPageState();
}

class _TranslationSettingsPageState
    extends ConsumerState<TranslationSettingsPage> {
  TranslationService get _service => TranslationService.instance;

  /// 刚清过缓存时给一句提示，切换页面或重新进入就消失
  bool _cleared = false;
  bool _saved = false;
  bool _testing = false;
  bool _testFailed = false;
  String? _testMessage;
  /// 云端备份/恢复的结果提示
  String? _cloudMessage;

  /// 上一次测试连接的结果落在偏好里，重进页面、覆盖安装后都还能看到
  static const String _testResultKey = 'translation.agnes.lastTest';
  static const String _testOkKey = 'translation.agnes.lastTestOk';
  static const String _testAtKey = 'translation.agnes.lastTestAt';
  final TextEditingController _keyController = TextEditingController();
  final TextEditingController _modelController = TextEditingController();
  final TextEditingController _baseController = TextEditingController();
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(milliseconds: 600), (_) {
      if (mounted) setState(() {});
    });
    unawaited(_warmUp());
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _keyController.dispose();
    _modelController.dispose();
    _baseController.dispose();
    super.dispose();
  }

  Future<void> _warmUp() async {
    try {
      await _service.warmUp();
    } catch (error) {
      debugPrint('初始化翻译服务失败: $error');
    }
    await _restoreTestResult();
    if (!mounted) return;
    // 无论读取成败都把拿到的值回填：覆盖安装后安全存储解不开时，
    // 界面至少能显示“读失败”的原因，而不是一片空白让人以为配置丢了
    setState(() {
      _keyController.text = _service.apiKey;
      _modelController.text = _service.modelName;
      _baseController.text = _service.baseUrl;
      final String? error = _service.configError;
      if (error != null && _testMessage == null) {
        _testFailed = true;
        _testMessage = error;
      }
    });
  }

  /// 恢复上一次测试连接的结果
  Future<void> _restoreTestResult() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final String? message = prefs.getString(_testResultKey);
      if (message == null || message.isEmpty) return;
      final bool ok = prefs.getBool(_testOkKey) ?? false;
      final String at = prefs.getString(_testAtKey) ?? '';
      _testFailed = !ok;
      _testMessage = at.isEmpty ? message : '$message（$at）';
    } catch (error) {
      debugPrint('恢复测试结果失败: $error');
    }
  }

  /// 记下这次测试的结果，下次进页面直接显示
  Future<void> _rememberTestResult({
    required String message,
    required bool ok,
  }) async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setString(_testResultKey, message);
      await prefs.setBool(_testOkKey, ok);
      await prefs.setString(_testAtKey, _formatTime(DateTime.now()));
    } catch (error) {
      debugPrint('保存测试结果失败: $error');
    }
  }

  String _formatTime(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.month}月${two(time.day)}日 ${two(time.hour)}:${two(time.minute)}';
  }

  Future<void> _retryNow() async {
    await _service.retryNow();
  }

  Future<void> _clearCache() async {
    // 只清本地等于白清：下一轮同步会顺着云端备份把译文拉回来
    final bool remoteCleared = await _service.clearCache();
    if (!mounted) return;
    setState(() {
      _cleared = true;
      _cloudMessage = remoteCleared
          ? '本地与云端译文缓存都已清空'
          : '本地已清空；云端没有备份或云同步未连接';
    });
  }

  /// 把本地译文缓存整份传到云端
  Future<void> _backupCloud() async {
    final bool ok = await _service.backupCacheToCloud();
    if (!mounted) return;
    setState(() {
      _cloudMessage = ok
          ? '已备份到云端，换设备或重装后可以恢复'
          : '备份失败，请先到云同步里连上账号';
    });
  }

  /// 从云端备份补回本地缺的译文
  Future<void> _restoreCloud() async {
    final int added = await _service.restoreCacheFromCloud();
    if (!mounted) return;
    String text;
    if (added == -2) {
      text = '云同步还没连上，先连上再来恢复';
    } else if (added == -1) {
      text = '云端还没有译文备份';
    } else if (added == 0) {
      text = '云端备份里的译文本地都有，不用补';
    } else {
      text = '已从云端补回 $added 条译文';
    }
    setState(() => _cloudMessage = text);
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: <Widget>[
        _buildHeader(context, colorScheme),
        const SizedBox(height: 16),
        _buildConfigCard(context, colorScheme),
        const SizedBox(height: 12),
        _buildSwitchCard(context, colorScheme),
        const SizedBox(height: 12),
        _buildStatusCard(context, colorScheme),
        const SizedBox(height: 12),
        _buildNoteCard(context, colorScheme),
      ],
    );
  }

  Widget _buildHeader(BuildContext context, ColorScheme colorScheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            IconButton(
              icon: const Icon(Icons.arrow_back_rounded),
              tooltip: '返回',
              onPressed: () => ref
                  .read(homeStateProvider.notifier)
                  .setPage(HomePageEnum.settings),
            ),
            const SizedBox(width: 4),
            Text(
              HomePageEnum.translation.title,
              style: context.headlineMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.only(left: 8),
          child: Text(
            '轻小说 的日文正文走在线大模型翻译，地址、访问串、模型都可自己填，译文缓存在本地',
            style: context.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  /// 翻译总开关
  Future<void> _saveConfig() async {
    await _service.saveConfig(
      key: _keyController.text,
      model: _modelController.text,
      base: _baseController.text,
    );
    if (!mounted) return;
    setState(() => _saved = true);
  }

  /// 用输入框里的配置发一次最小请求，把结果直接写在卡片里
  Future<void> _testConnection() async {
    setState(() {
      _testing = true;
      _testFailed = false;
      _testMessage = null;
    });
    try {
      await _service.saveConfig(
        key: _keyController.text,
        model: _modelController.text,
        base: _baseController.text,
      );
      final String message = await _service.testConnection();
      await _rememberTestResult(message: message, ok: true);
      if (!mounted) return;
      setState(() {
        _testing = false;
        _testMessage = message;
      });
    } catch (error) {
      if (!mounted) return;
      final String detail =
          error is TranslationException ? error.message : error.toString();
      await _rememberTestResult(message: '连接失败：$detail', ok: false);
      if (!mounted) return;
      setState(() {
        _testing = false;
        _testFailed = true;
        _testMessage = '连接失败：$detail';
      });
    }
  }

  Widget _buildConfigCard(BuildContext context, ColorScheme colorScheme) {
    return Material(
      color: colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
            child: Text(
              '通道配置',
              style: context.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          SettingInputTile(
            icon: Icons.link_rounded,
            title: '接口地址',
            subtitle: 'OpenAI 兼容地址，不带 /chat/completions；留空用默认',
            controller: _baseController,
            hintText: AgnesTranslator.defaultBaseUrl,
          ),
          SettingInputTile(
            icon: Icons.key_rounded,
            title: '访问串',
            subtitle: '填接口的 API Key，也就是调用凭据，只存在本机',
            controller: _keyController,
            hintText: '粘贴访问串',
            obscureText: true,
          ),
          SettingInputTile(
            icon: Icons.memory_rounded,
            title: '模型',
            subtitle: '可填任意可用模型名，留空用默认',
            controller: _modelController,
            hintText: AgnesTranslator.defaultModel,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    FilledButton.icon(
                      onPressed: _testing ? null : _saveConfig,
                      icon: const Icon(Icons.check_rounded, size: 18),
                      label: const Text('保存'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _testing ? null : _testConnection,
                      icon: _testing
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                              ),
                            )
                          : const Icon(Icons.wifi_tethering_rounded, size: 18),
                      label: Text(_testing ? '测试中…' : '测试连接'),
                    ),
                    if (_saved && !_testing)
                      Text(
                        '已保存',
                        style: context.bodySmall?.copyWith(
                          color: colorScheme.primary,
                        ),
                      ),
                  ],
                ),
                if (_testMessage != null) ...<Widget>[
                  const SizedBox(height: 10),
                  Text(
                    _testMessage!,
                    style: context.bodySmall?.copyWith(
                      color: _testFailed
                          ? colorScheme.error
                          : colorScheme.primary,
                      height: 1.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSwitchCard(BuildContext context, ColorScheme colorScheme) {
    return Material(
      color: colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: SwitchListTile(
        value: _service.enabled,
        onChanged: (bool value) {
          unawaited(_toggle(value));
        },
        title: Text(
          '阅读时翻译为中文',
          style: context.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          '打开后，轻小说 里的标题、简介与章节正文在联网时译成中文；关闭则显示站点原文',
          style: context.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant.withValues(alpha: 0.8),
            height: 1.4,
          ),
        ),
        isThreeLine: true,
      ),
    );
  }

  Future<void> _toggle(bool value) async {
    await _service.setEnabled(value);
    if (mounted) setState(() {});
  }

  /// 运行状态：缓存条数、请求数、失败数与暂停提示
  Widget _buildStatusCard(BuildContext context, ColorScheme colorScheme) {
    final bool paused = _service.paused;
    return Material(
      color: colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '运行状态',
              style: context.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            _statRow(
              context,
              colorScheme,
              '通道',
              'Agnes 在线翻译',
            ),
            _statRow(
              context,
              colorScheme,
              '模型',
              _service.modelName.trim().isEmpty
                  ? AgnesTranslator.defaultModel
                  : _service.modelName,
            ),
            _statRow(
              context,
              colorScheme,
              '接口地址',
              _service.baseUrl.isEmpty
                  ? AgnesTranslator.defaultBaseUrl
                  : _service.baseUrl,
            ),
            _statRow(
              context,
              colorScheme,
              '本地限速',
              '每分钟最多 ${AgnesTranslator.localRequestsPerWindow} 次，'
                  '额度内不限间隔、连发即可；满 '
                  '${AgnesTranslator.localRequestsPerWindow} 次后停发，'
                  '等窗口重置（从窗口内第一条请求起算，满 60 秒整窗恢复）',
            ),
            _statRow(
              context,
              colorScheme,
              '单批预算',
              '原文 ${AgnesTranslator.chunkLimit} 字，'
                  '最多 ${AgnesTranslator.maxBatchSegments} 段，'
                  '输出上限 ${AgnesTranslator.maxOutputTokens} tokens',
            ),
            _statRow(
              context,
              colorScheme,
              '运行状态',
              _service.statusSummary,
            ),
            _statRow(
              context,
              colorScheme,
              '本分钟额度',
              '已用 ${_service.quotaUsed}/${_service.quotaLimit} 次，'
                  '${_service.quotaWaitSeconds == 0 ? '可立即发送' : '${_service.quotaWaitSeconds} 秒后可发下一次'}',
            ),
            _statRow(
              context,
              colorScheme,
              '已缓存译文',
              '${_service.cacheSize} 条，约 ${(_service.cacheChars / 10000).toStringAsFixed(1)} 万字；'
                  '不设上限，看过的译文一直保留，重看不重新翻',
            ),
            _statRow(
              context,
              colorScheme,
              '本次请求',
              '${_service.httpRequestCount} 次（含降级重发）',
            ),
            _statRow(
              context,
              colorScheme,
              '待译队列',
              '${_service.pendingCount} 段',
            ),
            _statRow(
              context,
              colorScheme,
              '失败',
              '${_service.failureCount} 次',
            ),
            _statRow(
              context,
              colorScheme,
              '已放弃',
              _service.abandonedCount == 0
                  ? '0 段'
                  : '${_service.abandonedCount} 段，其中 ${_service.revivableCount} 段还会自动再试'
                      '（同一段连试 ${TranslationService.maxAttemptsPerSegment} 次仍译不出会先放下，'
                      '队列空闲且额度有余时每段最多再试 ${TranslationService.maxRevivals} 轮；'
                      '点「立刻重试」或清空缓存可立刻重排）',
            ),
            _statRow(
              context,
              colorScheme,
              '最近错误',
              !_service.available
                  ? '未填访问串'
                  : (_service.lastError ?? '无'),
            ),
            if (paused) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                '通道临时不可用，${_service.pausedSeconds} 秒后自动重试'
                '${_service.lastError == null ? '' : '：${_service.lastError}'}',
                style: context.bodySmall?.copyWith(
                  color: colorScheme.error,
                  height: 1.4,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                // 有段落被放弃或处于冷却时，给一个不等倒计时的出口
                OutlinedButton.icon(
                  onPressed: _service.pendingCount == 0 &&
                          _service.abandonedCount == 0
                      ? null
                      : () {
                          unawaited(_retryNow());
                        },
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('立刻重试'),
                ),
                OutlinedButton.icon(
                  onPressed: _service.cacheSize == 0
                      ? null
                      : () {
                          unawaited(_backupCloud());
                        },
                  icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                  label: const Text('备份到云端'),
                ),
                OutlinedButton.icon(
                  onPressed: () {
                    unawaited(_restoreCloud());
                  },
                  icon: const Icon(Icons.cloud_download_outlined, size: 18),
                  label: const Text('从云端恢复'),
                ),
                OutlinedButton.icon(
                  onPressed: _service.cacheSize == 0
                      ? null
                      : () {
                          unawaited(_clearCache());
                        },
                  icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                  label: const Text('清空译文缓存'),
                ),
              ],
            ),
            if (_cleared)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  '已清空，读过的章节下次打开会重新请求翻译',
                  style: context.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (_cloudMessage != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _cloudMessage!,
                  style: context.bodySmall?.copyWith(
                    color: colorScheme.primary,
                    height: 1.4,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _statRow(
    BuildContext context,
    ColorScheme colorScheme,
    String label,
    String value,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            label,
            style: context.bodyMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 12),
          // 值可能很长（接口地址、模型名、错误原因），
          // 用 Flexible 让它换行，别被右侧裁掉。
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: context.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 数据去向与降级说明
  Widget _buildNoteCard(BuildContext context, ColorScheme colorScheme) {
    return Material(
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '关于这条通道',
              style: context.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '· 在线大模型单通道（OpenAI 兼容接口，默认接 Agnes），接口地址、访问串与模型名都可自行填写\n'
              '· 免费额度每分钟约 10 次请求，额度按分钟整窗重置（从第一条请求起算，'
              '满 60 秒才复原），所以本地压到每分钟 '
              '${AgnesTranslator.localRequestsPerWindow} 次，'
              '按整块批量发送，撞上限自动退避重试\n'
              '· 模型返回条数和请求条数对不上时，会自动换成带编号的提示重发，'
              '再不行就拆小批、逐段发，不会整章卡住\n'
              '· 要译的日文会发送到第三方服务器，介意内容外发就把开关关掉\n'
              '· 断网、访问串失效或额度用尽时正文显示日文原文，本地没有词表兜底\n'
              '· 译文按原文缓存在本机，读过的章节再读直接用缓存，不重复请求',
              style: context.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                height: 1.6,
              ),
            ),
          ],
        ),
      ),
    );
  }
}