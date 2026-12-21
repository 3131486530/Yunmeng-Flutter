import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/services/cloud_sync/cloud_sync_service.dart';
import 'package:yunmeng/core/services/translation/agnes_config_store.dart';
import 'package:yunmeng/core/services/translation/agnes_translator.dart';
import 'package:yunmeng/core/services/translation/translation_cache.dart';
import 'package:yunmeng/core/services/translation/translation_exception.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 轻小说正文翻译：Agnes 在线大模型为唯一通道。
///
/// 免费额度每分钟约 10 次请求，所以这里是"整块批量 + 队列串行"：
/// 未命中的段落进待译队列，一次请求译一批，译文写缓存后刷新 [revision]。
class TranslationService with WidgetsBindingObserver {
  TranslationService._();

  static final TranslationService instance = TranslationService._();

  /// 译文变化计数，界面监听它重绘
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static const String _enabledKey = 'translation.agnes.enabled';
  /// 一次请求最多送多少段（防御上限，真正的闸门是 [_maxBatchChars]）
  ///
  /// 轻小说正文对话行很短，按段数卡会浪费额度：几百行 10 字的对话凑不满
  /// 字数预算就先被段数截断，白白多花一次请求。段数只作防爆保护，
  /// 与 [AgnesTranslator.maxBatchSegments] 对齐。
  static const int _maxBatchSegments = AgnesTranslator.maxBatchSegments;
  /// 一次请求的原文字数预算，与 [AgnesTranslator.chunkLimit] 对齐
  static const int _maxBatchChars = AgnesTranslator.chunkLimit;
  /// 超时降批的下限：再小就贴到凑料线，一批装不下几句，请求次数反而暴涨
  static const int _minBatchCharBudget = 400;
  /// 一批低于这个字数就值得先等一等再发
  ///
  /// 请求按次占额度，几十字也吃掉一次完整额度；队列太瘦时先等新段落进队，
  /// 等不到就照发，不能让段落一直挂在队列里。
  static const int _minBatchChars = 300;
  /// 凑料最多等多久
  static const Duration _minBatchWait = Duration(milliseconds: 1200);
  /// 凑料期间的重试间隔
  static const Duration _minBatchPoll = Duration(milliseconds: 200);
  /// 同一段译不出来最多连试几次，试满就先进放弃列表
  ///
  /// 公开给设置页引用：说明文案里的次数直接取这个常量，
  /// 以后调整数字不会出现“说明说三次、实际改了”的对不上。
  static const int maxAttemptsPerSegment = 3;
  /// 放弃的段落还能被自动放回队列重试几轮
  ///
  /// “试满就放弃”只是当轮的判决：模型偶尔整批跑偏，换个时间、换个体量
  /// 往往就译得出来。队列排空、额度还有余量时把放弃的段落按老顺序放回
  /// 几段重试，正文里的日文才会自己变成中文，不必等用户点「立刻重试」。
  static const int maxRevivals = 2;
  /// 两次自动复活之间至少隔多久，避免译不出来的段落反复吃额度
  static const Duration _reviveInterval = Duration(seconds: 90);
  /// 每次自动复活最多放回几段
  static const int _reviveChunk = 2;
  /// 传输失败（断网、切网、连接重置）的首次冷却时长
  ///
  /// 这类失败与段落本身无关，曾经和内容失败共用三次放弃额度：手机切一次网
  /// 就连撞几批，整批段落被永久丢进放弃列表，正文停在日文只能手动重试。
  /// 现在改成不丢段落，只按连续失败次数拉长冷却（15→30→60→120 秒封顶），
  /// 网一恢复队列自己就接着往前跑。
  static const Duration _networkCooldown = Duration(seconds: 15);
  /// 网络持续不通时冷却的上限，避免退避到用户以为卡死
  static const Duration _maxNetworkCooldown = Duration(minutes: 2);
  static const int _maxConsecutiveFailures = 3;
  /// 队列里排在前面的段数不超过它时不做优先提升，避免同一页反复重排队列
  static const int _promoteThreshold = 12;
  /// 入队后等一小会儿再开跑，让整页段落先攒齐再发
  static const Duration _drainDelay = Duration(milliseconds: 180);
  /// 失败后下一次尝试的间隔：额度内不设限速，失败才退一步再试，避免空转
  static const Duration _retryDelay = AgnesTranslator.retryDelay;
  static const Duration _failureCooldown = Duration(seconds: 60);
  /// 单次排水允许的最长静默时间
  ///
  /// 请求挂住（服务端不断连、也不回正文）时 Dio 的分项超时可能永不触发，
  /// 排水协程会永远停在 await 上：界面一直是"正在翻译，队列还剩 N 段"，
  /// 额度显示又可立即发送，点「立刻重试」也被 _running 挡住。超过这个时长
  /// 没有任何进展就强制复位，让队列重新跑起来。
  static const Duration _drainWatchdog = Duration(minutes: 4);
  /// 单次翻译请求的整体超时
  ///
  /// Dio 的 receiveTimeout 只约束"两次数据之间的间隔"，服务端不断连又不回正文时
  /// 它永远不会触发；这里给整次调用兜一个上限。单批 2000 字生成时间仍比小批长，
  /// 超时留足 150 秒，比它短会把正常的大批请求判成失败。
  static const Duration _translateTimeout = Duration(seconds: 180);
  /// 用户点「立刻重试」时允许强制复位运行标记的阈值
  static const Duration _retryResetThreshold = Duration(seconds: 20);
  /// 排水静默多久后，状态行改说"没有响应"
  ///
  /// 十五秒：正常小批十几秒就回来了，静默超过这个时长多半是通道卡住或排队，
  /// 先让状态行说实话，省得用户对着不动的进度条干等半分钟。
  /// 只影响提示文案，不会掐断请求。
  static const Duration _stalledHintAfter = Duration(seconds: 15);
  /// 回到前台后最多再等多久就重新开跑
  ///
  /// 安卓切到后台会冻结 Dart 定时器，冷却、重试、看门狗三个定时器在后台
  /// 都是"到点不响"；用户切回来时冷却可能还挂着几十秒，看门狗也要四分钟
  /// 才复位。既然人已经回到界面上，就别再让他干等，把冷却压到几秒内重排。
  static const Duration _foregroundResumeGrace = Duration(seconds: 3);
  /// 排水时同时挂起的批次数
  ///
  /// 一次请求的往返要十几秒，串行发等于把每分钟的额度白放着；两批并行能把
  /// 窗口额度吃满，又不至于撞穿服务端限流。队列凑不出第二批时仍按单路发。
  static const int _maxConcurrentBatches = 2;
  /// 批内判重的最小译文长度：短句本来就容易撞在一起
  static const int _duplicateMinTranslation = 12;
  /// 批内判重的原文字数门槛：原文够长才敢认定是复制
  static const int _duplicateMinSource = 20;

  final AgnesTranslator _translator = AgnesTranslator();
  final TranslationCache _cache = TranslationCache();
  final AgnesConfigStore _store = AgnesConfigStore();

  final Map<String, String> _pending = <String, String>{};
  final Map<String, int> _attempts = <String, int>{};
  /// 进过后台的次数
  ///
  /// 安卓切后台会把在途请求掐断，回来时通常收到一条"超时"，段落因此被记一次
  /// 失败；来回切几次后台就能把正常段落按"试满三次"放弃掉。批次发起时记下当时
  /// 的计数，失败时若已经变了，说明这次是被系统掐断的，不该算段落的失败。
  int _backgroundSeq = 0;
  /// 连续传输失败次数：只用来算退避时长，不参与段落放弃判定
  ///
  /// 段落级计数会随着切网累计，几次抖动就能把一批正常段落判成"译不出来"
  /// 而永久放弃；网络问题就该只影响发送节奏，不该影响段落命运。
  int _networkFailures = 0;
  /// 试满次数被放弃的段落（键 → 原文）
  ///
  /// 界面每次刷新都会重新调 [translateSync]，如果放弃的段落还能再次入队，
  /// 「入队 → 失败 → 放弃 → 下次刷新再入队」会一直循环，把额度全烧在
  /// 译不出来的句子上。这里连原文一起记下来，用户点「立刻重试」时可以
  /// 原样放回队列，不用等界面刷新重新喂一遍。
  final Map<String, String> _abandoned = <String, String>{};

  /// 放弃段落已被自动复活过的轮数（键 → 轮数），到顶就不再放回
  ///
  /// 译不出来的段落若无限复活，等于每分钟的额度都被同一批坏段吃掉；
  /// 记下轮数后每段最多自动试 [maxRevivals] 轮，剩下的交给用户手动重试。
  final Map<String, int> _revivals = <String, int>{};
  /// 上次自动复活的时间，配合 [_reviveInterval] 节流
  DateTime? _lastReviveAt;

  /// 本轮排水里已经产出的译文（译文 → 原文），用来判模型复制上一段的结果
  ///
  /// 两批并行时每批各写各的判重表，对方那批的译文根本看不见，跨批复制就漏
  /// 过去了；这张表挂在服务上按轮清空，并行的两批共用同一份。
  final Map<String, String> _seenOutputs = <String, String>{};

  /// 界面骨架文本的优先键（书名、简介、标签、目录标题这类短文本）
  ///
  /// 每分钟只有 9 次请求，整页几十段一起排队要等好几分钟；这些短文本决定
  /// 页面一眼看上去是不是中文，所以排在正文前面先翻。
  final Set<String> _priority = <String>{};

  bool _enabled = true;
  bool _ready = false;
  /// 是否已挂上前后台监听（[warmUp] 里挂一次，重复调用不再重复注册）
  bool _lifecycleBound = false;
  bool _running = false;
  /// 排水轮次号：每起一轮递增，被强制复位的旧轮次凭它判断自己已过期
  int _runSeq = 0;
  /// 看门狗：排水卡在请求里时靠它把队列救回来
  Timer? _watchdogTimer;
  /// 读取配置时出的错，设置页直接显示给用户看
  String? _configError;
  /// 上次把译文缓存备份到云端的时间，用来节流
  DateTime? _lastCloudBackup;
  /// 上次备份时的缓存条数，条数没变就跳过整份重传
  int _lastBackupLength = 0;
  DateTime? _pausedUntil;
  Timer? _timer;
  Timer? _drainTimer;
  /// 排水协程最近一次有进展的时间，配合 [_drainWatchdog] 判卡死
  DateTime? _lastProgressAt;

  String? _fpRaw;
  String? _fpCache;

  int _requestCount = 0;
  /// 当前单批字数预算，请求超时后减半，成功一批再放开
  ///
  /// 一整批两千字超时后原样重发，往往还是超时，试满三次就把整批段落丢掉；
  /// 减半后再试更容易在时限内返回，代价只是多花一次请求。
  int _batchCharBudget = _maxBatchChars;
  /// 当前这批的请求时限，用来判断"多久没动静才算没响应"
  ///
  /// 固定按 30 秒喊"没有响应"，大批本来就要一两分钟，会在正常翻译时
  /// 反过来吓用户；跟着本批时限走，只有真的超出预期才提示。
  Duration _currentBatchTimeout = _translateTimeout;
  /// 预算天花板：被截断过一次就不再回到满额
  ///
  /// 原来成功一批就把预算弹回满额，下一批又被同样截断，减半、弹回、再截断
  /// 来回拉锯，每个来回都白烧一次请求，段落还一直译不完。现在天花板由截断
  /// 决定，预算只在成功时小步往回升，涨到天花板为止。
  int _batchCharCeiling = _maxBatchChars;
  /// 连续成功的批数：攒够几批才敢把天花板抬高一点
  int _successStreak = 0;
  /// 上一次缩预算的时刻，用来防止并行两批同时失败时连缩两档
  DateTime? _lastShrinkAt;
  int _failureCount = 0;
  int _consecutiveFailures = 0;
  String? _lastError;

  bool get enabled => _enabled;
  int get cacheSize => _cache.length;
  /// 缓存占用的字符数，设置页用来解释“缓存会不会越攒越大”
  int get cacheChars => _cache.charCount;
  /// 读取配置时的错误，没有错误返回 null
  String? get configError => _configError;
  int get requestCount => _requestCount;
  /// 真正发出去的请求次数（降级重发也算一次），额度按它计算
  int get httpRequestCount => _translator.requestCount;
  /// 本分钟窗口内已用掉的额度
  int get quotaUsed => _translator.usedInWindow;
  /// 距离下一次可发请求还有几秒，0 表示现在就能发
  int get quotaWaitSeconds => _translator.nextSlotSeconds;
  /// 本分钟窗口内的请求上限
  int get quotaLimit => AgnesTranslator.localRequestsPerWindow;
  int get failureCount => _failureCount;
  int get pendingCount => _pending.length;
  /// 试满次数后放弃、不再自动重排的段落数
  int get abandonedCount => _abandoned.length;
  /// 放弃段落里还有多少段允许再自动试一次，设置页与状态行据此解释“会不会自己恢复”
  int get revivableCount {
    int count = 0;
    for (final String key in _abandoned.keys) {
      if ((_revivals[key] ?? 0) < maxRevivals) count++;
    }
    return count;
  }
  String get channelName => _translator.statusText;
  String get apiKey => AgnesTranslator.apiKey;
  String get modelName => AgnesTranslator.model;
  String get baseUrl => AgnesTranslator.baseUrl;
  String? get lastError => _lastError;
  bool get available => _translator.available;

  bool get paused {
    final DateTime? until = _pausedUntil;
    if (until == null) return false;
    return DateTime.now().isBefore(until);
  }

  /// 距离解除暂停还有多少秒，0 表示没在暂停
  int get pausedSeconds {
    final DateTime? until = _pausedUntil;
    if (until == null) return 0;
    final int ms = until.difference(DateTime.now()).inMilliseconds;
    return ms > 0 ? (ms / 1000).ceil() : 0;
  }

  /// 一句话运行状态，给设置页直接展示
  ///
  /// 按“关闭 → 未配置 → 暂停中 → 正在翻 → 排队 → 空闲”的优先级降级，
  /// 每种状态都能看出下一步会自己发生什么，不用猜为什么不动。
  String get statusSummary {
    if (!_enabled) return '已关闭，正文显示日文原文';
    if (!available) return '未填访问串，正文显示日文原文';
    final int wait = pausedSeconds;
    if (wait > 0) {
      // 网络退避最长会到两分钟，只说"暂停 N 秒"像卡死；把原因一并说出来，
      // 用户才知道是网的事还是段的事、要不要等。
      final String? error = _lastError;
      if (_networkFailures > 0 && error != null && error.isNotEmpty) {
        // 底层错误信息可能很长，状态栏只留一句能看懂的短句
        final String brief =
            error.length > 24 ? '${error.substring(0, 24)}…' : error;
        return '网络不通（$brief），$wait 秒后自动重试';
      }
      if (_consecutiveFailures > 0) {
        return '连续 $_consecutiveFailures 批没译成，$wait 秒后自动重试';
      }
      return '暂停 $wait 秒后自动重试';
    }
    if (_running) {
      // 额度用满时队列只是在等窗口重置，直接说出来，别让人以为翻译卡死
      final int quotaWait = quotaWaitSeconds;
      if (quotaWait > 0) {
        return '本分钟额度已满，$quotaWait 秒后自动继续，队列还剩 ${_pending.length} 段';
      }
      // 请求挂住时不能一直显示"正在翻译"，否则用户只看到队列不动
      final DateTime? lastAt = _lastProgressAt;
      if (lastAt != null &&
          DateTime.now().difference(lastAt) > _stallHintLimit) {
        return '翻译请求没有响应，队列还剩 ${_pending.length} 段，稍后自动重试';
      }
      return '正在翻译，队列还剩 ${_pending.length} 段';
    }
    if (_pending.isNotEmpty) return '排队 ${_pending.length} 段，等待发送';
    if (_abandoned.isNotEmpty) {
      // 还有段落够得上自动重试时把这件事说出来，用户才知道不必手动点
      final int again = revivableCount;
      if (again > 0) {
        return '空闲，${_abandoned.length} 段暂未译出，其中 $again 段稍后自动再试';
      }
      return '空闲，${_abandoned.length} 段连试多次仍译不出来，已停止自动重试';
    }
    return '空闲，可正常翻译';
  }

  Future<void> warmUp() async {
    if (_ready) return;
    _ready = true;
    _bindLifecycle();
    _configError = null;
    try {
      await _cache.load();
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      _enabled = prefs.getBool(_enabledKey) ?? true;
    } catch (error) {
      debugPrint('读取翻译开关失败: $error');
    }
    // 配置分散在三处（安全存储、偏好、旧版默认基址），任何一处抛异常都不该
    // 让设置页整页变成空白：逐项兜住，读到什么用什么，失败的那项留空并记录原因。
    String key = '';
    String model = '';
    String base = '';
    try {
      key = await _store.readKey();
    } catch (error) {
      _configError = '读取访问串失败，可能需要在设置里重新填一次：$error';
      debugPrint(_configError!);
    }
    try {
      model = await _store.readModel();
    } catch (error) {
      debugPrint('读取模型名失败: $error');
    }
    try {
      base = await _store.readBase();
    } catch (error) {
      debugPrint('读取接口地址失败: $error');
    }
    AgnesTranslator.applyConfig(key: key, model: model, base: base);
  }

  /// 保存配置：写入安全存储并立即生效
  Future<void> saveConfig({
    required String key,
    required String model,
    required String base,
  }) async {
    await _store.writeKey(key);
    await _store.writeModel(model);
    await _store.writeBase(base);
    AgnesTranslator.applyConfig(key: key, model: model, base: base);
    _cancelDrain();
    _pending.clear();
    _attempts.clear();
    _networkFailures = 0;
    _resetBatchChars();
    _priority.clear();
    // 换配置等于换了一条路：之前放弃的段落允许重新试一次
    _abandoned.clear();
    _revivals.clear();
    _lastReviveAt = null;
    _consecutiveFailures = 0;
    _lastError = null;
    _pausedUntil = null;
    // 配置换了等于换了一条通道：把翻译器的窗口计数一起清掉，
    // 否则旧配置吃掉的额度会继续压着新配置的前几次请求
    _translator.resetStats();
    revision.value++;
  }

  /// 连通性自检：用当前配置发一次最小请求
  ///
  /// 成功返回一句可读结果，失败直接把异常抛给调用方展示。
  Future<String> testConnection() async {
    await warmUp();
    final Stopwatch watch = Stopwatch()..start();
    try {
      final String reply = await _translator.testConnection();
      watch.stop();
      _lastError = null;
      _consecutiveFailures = 0;
      _pausedUntil = null;
      _requestCount++;
      revision.value++;
      return '连接成功，耗时 ${watch.elapsedMilliseconds} 毫秒，回显：$reply';
    } catch (error) {
      watch.stop();
      _failureCount++;
      _lastError = error is TranslationException
          ? error.message
          : error.toString();
      revision.value++;
      rethrow;
    }
  }

  /// 立刻重试：清冷却再跑队列
  Future<void> retryNow() async {
    // 上一轮排水若是卡在请求里没回来，运行标记还挂着，这次重试会被直接挡掉；
    // 静默超过阈值就强制复位，让用户点一下就能立刻动起来。
    final DateTime? lastAt = _lastProgressAt;
    if (_running &&
        (lastAt == null ||
            DateTime.now().difference(lastAt) >= _retryResetThreshold)) {
      debugPrint('立刻重试：复位疑似卡死的排水协程');
      _running = false;
      _lastProgressAt = null;
      _runSeq++;
    }
    _cancelDrain();
    _pausedUntil = null;
    _consecutiveFailures = 0;
    _lastError = null;
    _translator.resetStats();
    // 用户主动点「立刻重试」：之前放弃的段落原样放回队列，尝试次数也清零
    _pending.addAll(_abandoned);
    _abandoned.clear();
    _revivals.clear();
    _lastReviveAt = null;
    _attempts.clear();
    _networkFailures = 0;
    _resetBatchChars();
    revision.value++;
    if (_enabled && _pending.isNotEmpty) unawaited(_drain());
  }

  Future<void> setEnabled(bool value) async {
    if (_enabled == value) return;
    _enabled = value;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, value);
    if (!value) {
      _cancelDrain();
      _pending.clear();
      _attempts.clear();
      _networkFailures = 0;
      _resetBatchChars();
      _priority.clear();
      revision.value++;
      return;
    }
    _pausedUntil = null;
    revision.value++;
    unawaited(_drain());
  }

  /// 同步取译文：命中缓存返回译文，否则返回原文并把段落排进队列
  ///
  /// [priority] 用于书名、简介、标签、目录标题这类决定页面骨架的短文本，
  /// 它们会插到正文段落前面先翻。
  ///
  /// [force] 让"既没有假名也没有汉字"的短标签也进队列（SF、Web、SNS 这类
  /// 分类名与状态词）。它们默认被 [_needsTranslation] 挡在门外，界面上就一直
  /// 挂着英文原样；这类词取值有限、几十次就翻完，翻完进缓存不再花额度。
  String translateSync(
    String text, {
    bool priority = false,
    bool force = false,
  }) {
    final String source = text.trim();
    if (source.isEmpty) return text;
    if (!_enabled) return localizeSource(text);
    // 纯标点、符号分隔行、纯数字段落：没有可译的字，译了还是原样。这种段落
    // 入队只会烧掉一次请求额度，回来的"译文"和原文一字不差，又被判成未译，
    // 三次之后进放弃列表，把放弃段数弄得很难看。含拉丁字母的照译不误：状态
    // 面板、技能名整句写成英文的段落以前被这条挡在门外，界面就一直挂英文。
    if (!force && !_needsTranslation(source)) return localizeSource(text);
    final String hash = _hashOf(source);
    final String key = '$_fingerprint:$hash';
    // 读出来的译文先就地清洗（剥行首序号与列表符号、去首尾空白）：
    // 旧版本把这些前缀连同译文一起存过盘，命中就直接显示，正文每段前面
    // 会多一个数字或横杠。清洗结果顺手写回，旧缓存不用清也是干净的。
    final String? rawCached = _cache.get(key);
    final String? cached = _cleanCached(source, rawCached);
    if (cached != null) {
      if (rawCached != cached) _cache.put(key, cached);
      return cached;
    }
    // 已经试满次数被放弃的段落不再重复排队，避免刷新一次就重新排队一次
    if (!_abandoned.containsKey(key)) {
      _enqueue(key, source, priority: priority);
    }
    // 精确键没命中，但这段以前（换模型或改提示词之前）译过：先拿旧译文顶着，
    // 上面已经把它排进队列按当前配置重译。否则旧书重看一遍全是日文，
    // 等于把已经花掉的额度再花一次。
    final String? stale = _cleanCached(source, _cache.staleOf(hash));
    if (stale != null) return stale;
    // 译文还没到位：原文至少要先归一成简体。原文本身是繁体中文的作品很常见，
    // 直接吐原文就是满屏繁体，读者一样看不懂。
    return localizeSource(text);
  }

  /// 只查已有译文，不入队
  ///
  /// 列表页的简介这类"看得见但不急"的文本用它：详情页译过的完整简介在这里
  /// 直接命中，回到列表就是中文；没译过的就保持原文，不占用翻译额度。
  /// [force] 与 [translateSync] 同义：让英文分类名这类无 CJK 的短标签也能
  /// 读到缓存，否则它们永远只有原文一条路。
  String? peekTranslated(String text, {bool force = false}) {
    final String source = text.trim();
    if (source.isEmpty) return null;
    if (!force && !_needsTranslation(source)) return null;
    final String hash = _hashOf(source);
    final String key = '$_fingerprint:$hash';
    final String? rawCached = _cache.get(key);
    final String? cached = _cleanCached(source, rawCached);
    if (cached != null) {
      if (rawCached != cached) _cache.put(key, cached);
      return cached;
    }
    return _cleanCached(source, _cache.staleOf(hash));
  }

  /// 把指定原文的待译段落撤出队列，返回撤回段数
  ///
  /// 给「离开页面后这些正文不再有人看」用：额度按分钟窗口计（每分钟 9 次请求），
  /// 退出阅读模式后整章几百段若继续往下跑，等用户打开下一本书，额度已经被
  /// 没人看的正文吃掉。只撤还没发出去的部分：在途批次撤不回，已译好的缓存
  /// 也不动，重进时命中缓存直接是中文，没命中的重新入队，不多花一次请求。
  ///
  /// 这里刻意不推进 [revision]：通知会让还开着的页面重建并把同一批段落重新
  /// 排进队列，等于白撤。
  int dropPendingSources(Iterable<String> sources) {
    int removed = 0;
    for (final String text in sources) {
      final String source = text.trim();
      if (source.isEmpty) continue;
      final String key = '$_fingerprint:${_hashOf(source)}';
      if (_pending.remove(key) == null) continue;
      _attempts.remove(key);
      _priority.remove(key);
      removed += 1;
    }
    return removed;
  }

  /// 缓存读取时的就地清洗
  ///
  /// 只剥行首的序号与列表符号、去掉首尾空白，不动正文里的数字与破折号：
  /// 旧版本把模型自加的「1. 」「- 」前缀连同译文一起写进了缓存，界面每段
  /// 前面就多一个数字或横杠，以前只能清空缓存重译一遍。
  String? _cleanCached(String source, String? value) {
    if (value == null) return null;
    final String cleaned = AgnesTranslator.stripMarker(value);
    if (cleaned.isEmpty || cleaned == source) return null;
    if (_looksUntranslated(source, cleaned)) return null;
    return cleaned;
  }

  Future<void> flush() => _cache.flush();

  /// 清空译文缓存
  ///
  /// [alsoCloud] 为 true 时连云端备份一起删掉；否则下次同步会顺着云端备份
  /// 把刚清掉的译文又拉回来，用户看到的就是“清了但没清”。
  Future<bool> clearCache({bool alsoCloud = true}) async {
    await _cache.clear();
    _abandoned.clear();
    _revivals.clear();
    _lastReviveAt = null;
    _attempts.clear();
    _networkFailures = 0;
    _resetBatchChars();
    _priority.clear();
    _lastCloudBackup = null;
    _lastBackupLength = 0;
    revision.value++;
    if (!alsoCloud) return false;
    return CloudSyncService.instance.deleteTranslationCache();
  }

  /// 把当前译文缓存整份备份到云端
  Future<bool> backupCacheToCloud() async {
    await _cache.flush();
    final bool ok = await CloudSyncService.instance
        .backupTranslationCache(_cache.encodeBytes());
    if (ok) {
      _lastCloudBackup = DateTime.now();
      _lastBackupLength = _cache.length;
    }
    return ok;
  }

  /// 从云端备份合并回本地缓存
  ///
  /// 返回新增条数；云端没有备份返回 -1，云端没连上返回 -2。
  Future<int> restoreCacheFromCloud() async {
    if (!CloudSyncService.instance.connected) return -2;
    final Uint8List? bytes =
        await CloudSyncService.instance.fetchTranslationCache();
    if (bytes == null || bytes.isEmpty) return -1;
    final int added = _cache.mergeBytes(bytes);
    if (added > 0) revision.value++;
    return added;
  }

  /// 缓存有更新时顺手备份一次，最多每 10 分钟一次
  ///
  /// 云同步已经连上才做：没连云端就等于什么都不发生，不去打扰用户。
  void _maybeBackupCloud() {
    if (!CloudSyncService.instance.connected) return;
    final DateTime? last = _lastCloudBackup;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 10)) {
      return;
    }
    // 条数没变说明这十分钟里没有新译文，整份重传一遍纯属浪费
    if (_cache.length == _lastBackupLength) return;
    _lastCloudBackup = DateTime.now();
    unawaited(backupCacheToCloud());
  }

  /// 原文摘要，十六进制 sha256
  ///
  /// 缓存键是「配置指纹 + 原文摘要」：指纹含接口地址、模型与提示词版本，
  /// 换配置后旧键不再命中，避免继续用别的模型产出的译文；旧译文由缓存的
  /// 兜底索引按这里的摘要找回。
  String _hashOf(String text) => sha256.convert(utf8.encode(text)).toString();

  /// 当前配置指纹，取前 12 位十六进制
  String get _fingerprint {
    final String raw = '${AgnesTranslator.baseUrl}|'
        '${AgnesTranslator.model}|${AgnesTranslator.promptRevision}';
    final String? cached = _fpCache;
    if (cached != null && _fpRaw == raw) return cached;
    _fpRaw = raw;
    final String value =
        sha256.convert(utf8.encode(raw)).toString().substring(0, 12);
    _fpCache = value;
    return value;
  }

  void _enqueue(String key, String source, {bool priority = false}) {
    if (priority) _priority.add(key);
    if (_pending.containsKey(key)) {
      // 这段已在队列里，但用户此刻正看着它：提到队首，先翻正在读的这一页
      _promote(key);
      if (paused) {
        _scheduleResume();
      } else {
        _scheduleDrain();
      }
      return;
    }
    _pending[key] = source;
    if (paused) {
      _scheduleResume();
      return;
    }
    _scheduleDrain();
  }

  /// 把已在队列里的段落提到队首
  ///
  /// 每分钟只有 9 次机会，整章入队后默认按顺序翻，用户当前页要排到最后。
  /// 阅读页在译文变化时会重新加工当前页，命中的段落会再次走 [_enqueue]，
  /// 于是正在看的那一页自然被顶到队首，等的人不用等整章译完。
  /// 排在前面不足 [_promoteThreshold] 段时不动，避免同一页反复重排队列。
  void _promote(String key) {
    final List<String> keys = _pending.keys.toList(growable: false);
    final int index = keys.indexOf(key);
    if (index <= 0 || index < _promoteThreshold) return;
    final Map<String, String> rebuilt = <String, String>{
      key: _pending[key]!,
    };
    for (final MapEntry<String, String> entry in _pending.entries) {
      if (entry.key == key) continue;
      rebuilt[entry.key] = entry.value;
    }
    _pending
      ..clear()
      ..addAll(rebuilt);
  }

  /// 攒一小会儿再开跑
  ///
  /// 同步渲染会一次塞进整页段落，立刻 drain 只能取到第一段，
  /// 等于把一次请求额度浪费在单段上。
  void _scheduleDrain() {
    if (_drainTimer != null || _running) return;
    _drainTimer = Timer(_drainDelay, () {
      _drainTimer = null;
      unawaited(_drain());
    });
  }

  void _cancelDrain() {
    _drainTimer?.cancel();
    _drainTimer = null;
  }

  /// 看门狗：排水卡在 await 上时，没人会再来叫醒它
  ///
  /// 请求挂住时 `_running` 会一直是 true，`_scheduleDrain` 和「立刻重试」都会被挡，
  /// 界面就停在"正在翻译，队列还剩 N 段"再也不动。这里每隔一会儿查一次是否有进展，
  /// 超过 [_drainWatchdog] 就把这一轮作废并重新排程。
  void _startWatchdog() {
    _watchdogTimer?.cancel();
    _watchdogTimer =
        Timer.periodic(const Duration(seconds: 15), (Timer timer) {
      if (!_running) {
        timer.cancel();
        return;
      }
      final DateTime? last = _lastProgressAt;
      if (last == null) return;
      if (DateTime.now().difference(last) < _drainWatchdog) return;
      debugPrint('翻译排水卡死超过 ${_drainWatchdog.inSeconds} 秒，看门狗复位并重排');
      timer.cancel();
      _watchdogTimer = null;
      _running = false;
      _lastProgressAt = null;
      _runSeq++;
      revision.value++;
      if (!_enabled || _pending.isEmpty) return;
      if (paused) {
        _scheduleResume();
        return;
      }
      _scheduleRetry();
    });
  }

  /// 发一批并落库。异常就地处理，让并行的两批互不牵连。
  Future<void> _runBatch(List<String> keys) async {
    final List<String> sources = <String>[
      for (final String key in keys) _pending[key] ?? '',
    ];
    if (sources.every((String source) => source.trim().isEmpty)) return;
    _requestCount++;
    // 超时按这一批的体量给：四百字的小批也等两分半，用户只会看到状态行
    // 一动不动，退避恢复也慢。体量越大给得越宽，封顶仍是整体上限。
    final Duration limit = _timeoutFor(_charsOf(keys));
    _currentBatchTimeout = limit;
    // 额度用满时这批要先在窗口外等着排队，等待时间不算进请求超时，
    // 否则等窗口的那一分钟会把真正发出去的请求挤成"没响应"。
    // 再多留 5 秒给取槽轮询和建连，免得边界上被误判成超时
    final Duration budget =
        limit + Duration(seconds: _translator.nextSlotSeconds + 5);
    final int batchSeq = _backgroundSeq;
    try {
      final List<String> outputs =
          await _translator.translate(sources).timeout(
        budget,
        onTimeout: () => throw TranslationTimeoutException(
          '翻译请求超过 ' +
              limit.inSeconds.toString() +
              ' 秒没有返回，已放弃这一批',
        ),
      );
      _consecutiveFailures = 0;
      _lastError = null;
      _batchCharBudget = _growBatchChars();
      _applyResult(keys, outputs);
      // 这一批拿到了响应说明网络通了：网络退避计数清零，下次断网从最短冷却起步
      _networkFailures = 0;
    } on TranslationQuotaException catch (error) {
      _lastError = error.message;
      _pausedUntil = DateTime.now().add(error.retryAfter ?? _failureCooldown);
    } on TranslationTimeoutException catch (error) {
      // 这一批译不完就减半再试，别拿同一大体量重发三次把段落全丢掉
      _lastError = error.message;
      _successStreak = 0;
      // 两批并行可能同时超时，同一轮只认一次减半，别把预算直接砍到四分之一
      if (_acceptShrink()) _shrinkBatchChars();
      _consecutiveFailures++;
      // 期间进过后台说明这轮请求是被系统掐断的，不是段落自己译不出来：
      // 记失败会让正常段落被"试满三次"丢掉，只在一直停在前台时才算
      final bool cutByBackground = batchSeq != _backgroundSeq;
      if (!cutByBackground) _countAttempts(keys);
      _dropExhausted(keys);
      _rotateFailed(keys);
      if (_consecutiveFailures >= _maxConsecutiveFailures) {
        _pausedUntil = DateTime.now().add(_failureCooldown);
      }
    } on TranslationTruncatedException catch (error) {
      // 被长度上限截断说明这批给模型的回旋余地太小：预算减半再发，否则同一
      // 体量会一轮轮被截断，最后整批段落都被判失败、正文一直停在原文。
      _lastError = error.message;
      _successStreak = 0;
      // 天花板一起降：只降当前预算的话，这批成功后预算又会涨回去，
      // 下一批照样被截断，等于每批白烧一次请求。
      if (_acceptShrink()) {
        _lowerBatchCeiling();
        _shrinkBatchChars();
      }
      _consecutiveFailures++;
      _countAttempts(keys);
      _dropExhausted(keys);
      _rotateFailed(keys);
      if (_consecutiveFailures >= _maxConsecutiveFailures) {
        _pausedUntil = DateTime.now().add(_failureCooldown);
      }
    } on TranslationNetworkException catch (error) {
      // 断网、切网、连接被重置：段落本身没问题，不能拿内容失败的三次额度判死它。
      // 只按连续失败次数拉长冷却退避，段落全部留在队列里，网一恢复接着翻。
      _lastError = error.message;
      _networkFailures++;
      _rotateFailed(keys);
      final DateTime until = DateTime.now().add(_networkBackoff(_networkFailures));
      final DateTime? current = _pausedUntil;
      if (current == null || until.isAfter(current)) _pausedUntil = until;
    } on TranslationException catch (error) {
      _lastError = error.message;
      _successStreak = 0;
      _consecutiveFailures++;
      _countAttempts(keys);
      _dropExhausted(keys);
      // 这一批没译成：剩下没被丢弃的先挪到队尾，让别的段落接着试。
      // 否则队首那几段会连续重试、把每分钟 9 次的额度全吃掉，
      // 后面正常段落一段都译不出来。
      _rotateFailed(keys);
      if (_consecutiveFailures >= _maxConsecutiveFailures) {
        _pausedUntil = DateTime.now().add(_failureCooldown);
      }
    } finally {
      _failureCount = _translator.failureCount;
      // 两批并行时各自的往返时间不一样：谁先回来就先把译文推到界面，
      // 不必等慢的那一批，长文翻译才看得出进度在往前走
      revision.value++;
    }
  }

  /// 当前入队顺序：界面骨架短文本在前，其余按入队先后
  List<String> _orderedKeys() {
    return <String>[
      ..._priority,
      ..._pending.keys.where((String key) => !_priority.contains(key)),
    ];
  }

  /// 按顺序装一批：字数到预算或段数到上限就停
  ///
  /// 先装进这一段再判：单段超过预算也要独占一次请求发出去，
  /// 不能因为超长就永远留在队列里。
  List<String> _assembleKeys(List<String> ordered) {
    final List<String> keys = <String>[];
    final int cap = _batchCharBudget < _maxBatchChars
        ? _batchCharBudget
        : _maxBatchChars;
    int chars = 0;
    for (final String key in ordered) {
      final String? value = _pending[key];
      if (value == null) continue;
      keys.add(key);
      chars += value.length;
      if (chars >= cap) break;
      if (keys.length >= _maxBatchSegments) break;
    }
    return keys;
  }

  /// 一批段落的原文字数合计，用来判断这批值不值得发
  int _charsOf(List<String> keys) {
    int chars = 0;
    for (final String key in keys) {
      chars += _pending[key]?.length ?? 0;
    }
    return chars;
  }

  Future<void> _drain() async {
    if (_running) {
      final DateTime? last = _lastProgressAt;
      final bool stale =
          last == null || DateTime.now().difference(last) >= _drainWatchdog;
      if (!stale) return;
      // 上一次排水卡在请求里没回来：强制复位，否则后面的重试全被 _running 挡住
      debugPrint('翻译排水超过 ${_drainWatchdog.inSeconds} 秒没有进展，强制复位');
      _running = false;
      _lastProgressAt = null;
      _runSeq++;
    }
    if (!_enabled) return;
    if (paused) {
      _scheduleResume();
      return;
    }
    if (!_translator.available) {
      _lastError = '未配置访问串';
      revision.value++;
      return;
    }
    _running = true;
    final int myRun = ++_runSeq;
    // 判重表按轮清空：并行的两批共用同一份，跨批复制才拦得住
    _seenOutputs.clear();
    _lastProgressAt = DateTime.now();
    _startWatchdog();
    try {
      while (myRun == _runSeq && _pending.isNotEmpty && _enabled && !paused) {
        _lastProgressAt = DateTime.now();
        final int before = _pending.length;
        // 先丢掉已经不在队列里的优先键，再按“优先键 → 其余”的顺序装批次
        _priority.removeWhere((String key) => !_pending.containsKey(key));
        List<String> ordered = _orderedKeys();
        List<String> keys = _assembleKeys(ordered);
        int chars = _charsOf(keys);
        if (chars < _minBatchChars) {
          // 队列太瘦：几十字也照样吃掉一次完整额度，先等新段落进队凑一凑。
          // 等到 [_minBatchWait] 还没料就照发，不能让段落一直挂在队列里。
          final DateTime deadline = DateTime.now().add(_minBatchWait);
          while (chars < _minBatchChars &&
              DateTime.now().isBefore(deadline) &&
              myRun == _runSeq &&
              _enabled &&
              !paused) {
            await Future<void>.delayed(_minBatchPoll);
            _priority.removeWhere((String key) => !_pending.containsKey(key));
            ordered = _orderedKeys();
            keys = _assembleKeys(ordered);
            chars = _charsOf(keys);
          }
        }
        if (keys.isEmpty) continue;
        // 两路并行：一次请求往返要十几秒，串行发等于把每分钟的额度白放着。
        // 只并行互不重叠的两批，队列里凑不出第二批就照旧单路发。
        final List<List<String>> batches = <List<String>>[keys];
        // 上一批刚失败过就退回单路：两路一起撞超时或限流会把两批段落一起丢掉，
        // 等单路跑通、连续失败计数归零，再恢复并行。
        // 本分钟额度已满时同样只发一路：第二批一定卡在取槽处干等下一个窗口，
        // 那六十秒会吃进它自己的超时预算，回来就被判成"没响应"，段落白记一次
        // 失败、甚至被丢掉。等窗口这件事只让一批承担。
        if (_maxConcurrentBatches > 1 &&
            _consecutiveFailures == 0 &&
            _translator.nextSlotSeconds == 0) {
          final Set<String> taken = keys.toSet();
          final List<String> rest = <String>[
            for (final String key in ordered)
              if (!taken.contains(key)) key,
          ];
          final List<String> second = _assembleKeys(rest);
          if (_charsOf(second) >= _minBatchChars) batches.add(second);
        }
        await Future.wait(<Future<void>>[
          for (final List<String> batch in batches) _runBatch(batch),
        ]);
        revision.value++;
        await _cache.flush();
        _maybeBackupCloud();
        if (_pending.length >= before) break;
      }
    } finally {
      // 只有最新一轮排水才有资格清运行标记：
      // 被看门狗复位过的旧协程晚一步返回时，不能把新一轮的标记抹掉
      if (myRun == _runSeq) {
        _running = false;
        _watchdogTimer?.cancel();
        _watchdogTimer = null;
      }
    }
    if (myRun != _runSeq) return;
    if (_pending.isNotEmpty && _enabled) {
      if (paused) {
        _scheduleResume();
      } else {
        _scheduleRetry();
      }
      return;
    }
    // 队列排空：把之前放弃的段落放回几段重试。某一轮译不出来只代表那一刻，
    // 换个时间、换个体量往往就过了，别让正文永远停在日文。
    if (_enabled && _maybeReviveAbandoned()) _scheduleRetry();
  }

  /// 平假名与片假名
  static final RegExp _kanaPattern = RegExp(r'[\u3040-\u309F\u30A0-\u30FF]');

  /// 空白与全角空格，比对原样照抄时先去掉，避免换行差异影响命中
  static final RegExp _spacePattern = RegExp(r'[\s\u3000]+');

  /// 汉字与假名，用来算假名在译文里的占比
  static final RegExp _cjkPattern =
      RegExp(r'[\u4e00-\u9fff\u3040-\u309F\u30A0-\u30FF]');

  /// 连续这么多个假名只可能是日文没译干净
  ///
  /// 中文译文里偶尔会保留人名、拟声词（ドキドキ这种四个假名），
  /// 连续十个假名则基本只出现在原文残留里，按 10 起步避免误杀。
  static final RegExp _kanaRunPattern =
      RegExp(r'[\u3040-\u309F\u30A0-\u30FF]{10,}');

  /// 模型偷懒或拒译时的常见说法，配合字数骤减一起判
  static final RegExp _refusalPattern = RegExp(
    r'抱歉|很遗憾|无法完成|无法提供|无法翻译|不能完成|不能提供|不能翻译|作为一个AI|作为AI|I cannot|I am unable|As an AI',
    caseSensitive: false,
  );

  /// 两个以上连续的拉丁字母
  ///
  /// 轻小说里状态面板、技能名、数值说明常常整句写成英文（"Mild alcohol
  /// dependence"、"Physical strength is -2 from status."），源站就是这么写的，
  /// 日文原文里根本没有可译的假名。以前这类段落被当成"译了也不会变"，一律
  /// 留在英文，读者看到的就是整块看不懂的字母。要求至少两个连续字母：单字母
  /// 标记（「A」「x」）多半是表格符号，不值得为它花一次额度。
  static final RegExp _latinWordPattern = RegExp(r'[A-Za-z]{2,}');

  /// 段落里到底有没有可译的字
  ///
  /// 汉字、假名命中任一就值得发出去；整段只有拉丁字母时同样要译——读者只认
  /// 简体中文，英文段落留着就是看不懂。剩下的是纯标点（「……」）、符号分隔行
  /// （◆◇◆）与纯数字，译了也不会变，直接返回原文最省额度。
  static bool _needsTranslation(String source) =>
      _cjkPattern.hasMatch(source) || _latinWordPattern.hasMatch(source);

  /// 这段文本是否需要翻译
  ///
  /// 给轻小说侧的入队门槛复用：那边 [kakuTranslate] 以前自己拿假名正则判一遍，
  /// 两处规则一旦不同步，服务层放行的段落会在入口就被挡回去（纯英文段落就是
  /// 这么一直没进过队列）。
  static bool needsTranslation(String text) => _needsTranslation(text);

  /// 未译文本的原样兜底：繁体字形先归一成简体
  ///
  /// 译文没到位、或这段压根不值得送译时，界面显示的是原文。原文可能是繁体
  /// 中文（不少作品本来就用繁体写），也可能是英文。繁体先过一遍字形归一，
  /// 至少让读者能读；英文无从归一，只能靠送译解决。
  /// 含假名的先不动：那是真日文、正等着译文，把它的汉字改成中文字形只会让
  /// 日文变成半中半日的四不像。
  static String localizeSource(String source) {
    if (source.isEmpty) return source;
    if (_kanaPattern.hasMatch(source)) return source;
    return AgnesTranslator.normalizeGlyphs(source);
  }

  /// 判断“译了等于没译”
  ///
  /// 大模型偶尔把原文原样退回，或者只改了几个字；这种结果一旦写进缓存就会
  /// 永久显示日文，界面上看起来就是“这一段怎么都不更新”。这里按空串、
  /// 与原文相同、大段照抄原文、假名残留过多四种情况判掉，让它重新排队
  /// 而不是存成译文。假名占比阈值放宽到 0.3：人名、专有名词夹几个假名
  /// 属正常，但一段中文里假名占到三成，读起来就是日文没译干净。占比只对
  /// 十二个汉字以上的译文生效，短对白按占比算误判太多。
  /// 另外还拦两种：一段里冒出十个以上连续假名（原文没译干净），
  /// 以及译文相对原文骤减（模型用一句「无法翻译」顶掉正文）。
  static bool _looksUntranslated(String source, String output) {
    final String out = output.trim();
    if (out.isEmpty) return true;
    if (out == source.trim()) return true;
    if (_copiesSource(source, out)) return true;
    // 中文化后的正文不会出现一长串连续假名，出现就是这段日文还留着
    if (_kanaRunPattern.hasMatch(out)) return true;
    // 字数骤减：模型把两百字正文换成一句“抱歉，我无法完成”也会通过假名检查，
    // 这种结果一旦进缓存就永久显示这句废话，必须在写缓存前拦掉。
    final String src = source.trim();
    // 日译中通常还有原文六到九成长度，缩到四分之一基本是没译。英文原文的音节
    // 本来就比中文长，同一句话译成中文常常只剩三分之一，按四分之一判会把正常
    // 译文反复判成没译、三次后直接丢弃，那段状态面板就永远停在英文。原文里
    // 没有汉字与假名的（纯拉丁字母），门槛放宽到六分之一。
    final int shrinkLimit = _cjkPattern.hasMatch(src) ? 4 : 6;
    if (src.length >= 60 && out.length * shrinkLimit < src.length) return true;
    // 拒译措辞不看原文长度：模型对几十字的对白也可能只回一句「抱歉，我无法翻译」，
    // 这种结果假名是零、字数也不算离谱，只靠「原文够长」的门槛永远拦不到，
    // 一旦写进缓存那一段就永久显示这句废话。要求同时明显短于原文，避免误杀正文里
    // 正常出现的「抱歉」。
    if (out.length * 2 < src.length && _refusalPattern.hasMatch(out)) {
      return true;
    }
    final int kana = _kanaPattern.allMatches(out).length;
    if (kana == 0) return false;
    final int cjk = _cjkPattern.allMatches(out).length;
    // 整段只有假名，肯定没译
    if (cjk == 0) return true;
    // 短译文不按占比判：十几个字里夹一个「山田さん」就超过三成，按占比算会把
    // 正常短对白反复判成未译，试满三次直接被丢掉，界面上那几行永远是日文。
    if (cjk < 12) return false;
    return kana / cjk > 0.3;
  }

  /// 判定“半截没译”：译文里整块搬了原文的一段
  ///
  /// 模型有时只把首尾改一改，中间大段日文原样留下；这时假名占比未必超标，
  /// 前面的规则判不出来，但用户看到的就是“半截中文半截日文”。取原文的
  /// 几个 20 字窗口去译文里找，命中就算没译——正常中文译文不会原样保留
  /// 20 个连续日文字符。窗口取头、三分之一、中点、尾，覆盖常见的截断位置。
  static bool _copiesSource(String source, String output) {
    final String src = source.replaceAll(_spacePattern, '');
    final String out = output.replaceAll(_spacePattern, '');
    const int span = 20;
    if (src.length < span || out.isEmpty) return false;
    final int last = src.length - span;
    // 窗口按一个窗口宽度为步长滑过全段：只掐头、三分之一、中点、尾四处时，
    // 中间大段原文被原样搬过去（模型只改了开头结尾）就找不到证据，
    // 用户看到的仍是"半截中文半截日文"。步长等于窗口宽度，覆盖不留缝隙。
    for (int from = 0; from <= last; from += span) {
      if (out.contains(src.substring(from, from + span))) return true;
    }
    // 步长整除不了时最后一段可能没被覆盖到，单独补一次
    return out.contains(src.substring(last, last + span));
  }

  void _applyResult(List<String> keys, List<String> outputs) {
    final List<String> failed = <String>[];
    // 同一批里把两段不同的原文译成一模一样的中文：模型为省事直接复制上一段的
    // 结果。这种译文长度、假名比例全都正常，前面的规则一条都拦不住，写进缓存后
    // 两段正文就永久变成同一句话，只能靠用户清缓存才能重译。
    // 判重表是服务级的 [_seenOutputs]，并行的另一批刚产出的译文也算在内。
    void markFailed(String key) {
      // 返回里缺这一段，或者模型把日文原样退了回来：算一次尝试，到顶就丢弃。
      // 不计数会让同一批在队列里反复重发，界面一直卡在“待译”。
      final int used = (_attempts[key] ?? 0) + 1;
      if (used >= maxAttemptsPerSegment) {
        _abandoned[key] = _pending.remove(key) ?? '';
        _attempts.remove(key);
      } else {
        _attempts[key] = used;
      }
      failed.add(key);
    }

    for (int i = 0; i < keys.length; i++) {
      final String key = keys[i];
      final String value = i < outputs.length ? outputs[i] : '';
      final String source = _pending[key] ?? '';
      if (value.isEmpty || _looksUntranslated(source, value)) {
        markFailed(key);
        continue;
      }
      // 落库前把日文专用字形归一：漏成「図書館」这种的旧译文，界面照样是
      // 中文里夹日文字，写缓存前洗一遍，读的时候就不用再纠正。
      final String trimmed = AgnesTranslator.normalizeGlyphs(value.trim());
      final String? copiedFrom = _seenOutputs[trimmed];
      // 两段原文都够长、译文也够长时才判重：短句（「……」、人名列表）本来就会
      // 撞在一起，长正文整段一模一样只可能是复制
      if (copiedFrom != null &&
          trimmed.length >= _duplicateMinTranslation &&
          source.trim().length >= _duplicateMinSource &&
          copiedFrom.trim().length >= _duplicateMinSource &&
          copiedFrom.trim() != source.trim()) {
        debugPrint('翻译结果与另一段完全相同（可能来自并行的另一批），判为未译并重新排队');
        markFailed(key);
        continue;
      }
      _seenOutputs[trimmed] = source;
      _pending.remove(key);
      _attempts.remove(key);
      // 写缓存用 trim 过的版本：模型常在译文前后带回车或空白，
      // 原样存下来后正文段落前面就多一排空行，看起来像排版坏了。
      _cache.put(key, trimmed);
    }
    // 被判成没译的段落若留在队首，下一轮还会原样抽到同一批，
    // 额度全耗在它们身上、后面的段落一直轮不到；挪到队尾让正常段落先出译文。
    if (failed.isNotEmpty) _rotateFailed(failed);
  }

  void _countAttempts(List<String> keys) {
    for (final String key in keys) {
      _attempts[key] = (_attempts[key] ?? 0) + 1;
    }
  }

  /// "没响应"的判定时长：本批时限的一半，最少 [_stalledHintAfter]
  ///
  /// 小批六十秒时限就按三十秒提示，大批两分钟时限按一分钟提示，
  /// 既不早喊、也不让人对着不动的状态行干等。
  Duration get _stallHintLimit {
    final Duration half = _currentBatchTimeout ~/ 2;
    return half > _stalledHintAfter ? half : _stalledHintAfter;
  }

  /// 按本批字数给请求时限：60 秒起步，每 400 字加 20 秒，封顶 [_translateTimeout]
  ///
  /// 小批本该十几秒回来，却跟着大批一起等两分半，队列看着像卡死；
  /// 大批仍按原上限给足时间，不会把正常的长文请求判成超时。
  Duration _timeoutFor(int chars) {
    final int extra = (chars ~/ 400) * 20;
    final int seconds = 60 + extra;
    if (seconds >= _translateTimeout.inSeconds) return _translateTimeout;
    return Duration(seconds: seconds);
  }

  /// 成功一批后的预算回升：小步往上爬，绝不超过天花板
  ///
  /// 一步回到满额会让"减半—成功—弹满—再截断"反复发生；每批只涨八分之一，
  /// 天花板每连成五批才抬四分之一，逐步试探而不是一次赌满。
  int _growBatchChars() {
    _successStreak++;
    if (_successStreak % 5 == 0 && _batchCharCeiling < _maxBatchChars) {
      final int raise = _maxBatchChars ~/ 4;
      final int raised = _batchCharCeiling + raise;
      _batchCharCeiling =
          raised < _maxBatchChars ? raised : _maxBatchChars;
    }
    final int grown = _batchCharBudget + _maxBatchChars ~/ 8;
    return grown < _batchCharCeiling ? grown : _batchCharCeiling;
  }

  /// 同一轮里是否还允许再缩一次预算：两批并行会同时失败
  ///
  /// 两批各自减半，一轮就把预算砍到四分之一，之后要爬好几轮才回得来；
  /// 两秒内只认一次，等于一轮只缩一档。
  bool _acceptShrink() {
    final DateTime now = DateTime.now();
    final DateTime? last = _lastShrinkAt;
    if (last != null && now.difference(last) < const Duration(seconds: 2)) {
      return false;
    }
    _lastShrinkAt = now;
    return true;
  }

  /// 换配置、重试、清缓存时把预算回到满额重新试探
  void _resetBatchChars() {
    _batchCharBudget = _maxBatchChars;
    _batchCharCeiling = _maxBatchChars;
    _successStreak = 0;
    _lastShrinkAt = null;
    _currentBatchTimeout = _translateTimeout;
  }

  /// 超时或截断后把当前预算减半，兜底到最小预算
  void _shrinkBatchChars() {
    final int next = _batchCharBudget ~/ 2;
    _batchCharBudget =
        next > _minBatchCharBudget ? next : _minBatchCharBudget;
    if (_batchCharBudget < _batchCharCeiling) return;
    _batchCharCeiling = _batchCharBudget;
  }

  /// 被截断时把天花板一起降到当前预算水平，避免预算回升后再次撞截断
  void _lowerBatchCeiling() {
    final int next = _batchCharCeiling ~/ 2;
    _batchCharCeiling = next > _minBatchCharBudget ? next : _minBatchCharBudget;
    if (_batchCharBudget > _batchCharCeiling) {
      _batchCharBudget = _batchCharCeiling;
    }
  }

  /// 连续传输失败第 n 次的冷却时长：15 → 30 → 60 → 120 秒封顶
  ///
  /// 网络彻底断掉时，固定冷却会让界面每隔十几秒醒一次、反复撞墙；退避拉长
  /// 之后既不会空转耗额度，也不会退到用户以为卡住不动。
  Duration _networkBackoff(int failures) {
    final int steps = failures <= 1 ? 0 : (failures - 1).clamp(0, 3);
    final Duration backoff = _networkCooldown * (1 << steps);
    return backoff > _maxNetworkCooldown ? _maxNetworkCooldown : backoff;
  }

  void _dropExhausted(List<String> keys) {
    for (final String key in keys) {
      final int count = _attempts[key] ?? 0;
      if (count >= maxAttemptsPerSegment) {
        _abandoned[key] = _pending.remove(key) ?? '';
        _attempts.remove(key);
      }
    }
  }

  /// 把刚失败的一批段落挪到队尾（仍保留在队列里，尝试次数不清零）
  ///
  /// 失败段落留在队首时，下一轮 drain 会原样再发同一批，把宝贵的请求额度
  /// 连续投在同一批上；挪到队尾后其他段落能先翻出来，坏批次等下一轮。
  void _rotateFailed(List<String> keys) {
    final Set<String> survivors = <String>{};
    for (final String key in keys) {
      if (_pending.containsKey(key)) survivors.add(key);
    }
    if (survivors.isEmpty) return;
    final Map<String, String> rebuilt = <String, String>{};
    for (final MapEntry<String, String> entry in _pending.entries) {
      if (survivors.contains(entry.key)) continue;
      rebuilt[entry.key] = entry.value;
    }
    for (final String key in keys) {
      if (!survivors.contains(key)) continue;
      final String? source = _pending[key];
      if (source != null) rebuilt[key] = source;
    }
    _pending
      ..clear()
      ..addAll(rebuilt);
  }

  /// 队列排空后把放弃的段落按老顺序放回几段重试，返回是否真的放回了
  ///
  /// 只在“没在跑、没暂停、没连续失败、本分钟还有额度”时动手：否则等于拿
  /// 译不出来的段落去挤正常段落的额度。每段最多自动复活 [maxRevivals] 轮，
  /// 到顶就留在放弃列表里，交给「立刻重试」或清空缓存处理。
  bool _maybeReviveAbandoned() {
    if (_abandoned.isEmpty) return false;
    if (_pending.isNotEmpty || _running || paused) return false;
    if (_networkFailures > 0 || _consecutiveFailures > 0) return false;
    if (_translator.nextSlotSeconds > 0) return false;
    final DateTime? last = _lastReviveAt;
    if (last != null && DateTime.now().difference(last) < _reviveInterval) {
      return false;
    }
    int revived = 0;
    for (final String key in _abandoned.keys.toList(growable: false)) {
      if (revived >= _reviveChunk) break;
      final int used = _revivals[key] ?? 0;
      if (used >= maxRevivals) continue;
      final String? source = _abandoned.remove(key);
      if (source == null) continue;
      _revivals[key] = used + 1;
      _pending[key] = source;
      _attempts.remove(key);
      revived++;
    }
    if (revived == 0) return false;
    _lastReviveAt = DateTime.now();
    debugPrint('自动重试 ' + revived.toString() + ' 段此前放弃的段落');
    revision.value++;
    return true;
  }

  void _scheduleResume() {
    _timer?.cancel();
    final DateTime? until = _pausedUntil;
    Duration wait = _failureCooldown;
    if (until != null) {
      wait = until.difference(DateTime.now());
      if (wait.isNegative) wait = const Duration(seconds: 1);
    }
    _timer = Timer(wait, () {
      _pausedUntil = null;
      if (_enabled && _pending.isNotEmpty) unawaited(_drain());
    });
  }

  void _scheduleRetry() {
    _timer?.cancel();
    _timer = Timer(_retryDelay, () {
      if (!_enabled || _pending.isEmpty) return;
      // 排到点时若还在冷却里，必须改排到冷却结束，
      // 否则这一次 timer 用完就没人再叫醒排水，队列会一直停在"排队"。
      if (paused) {
        _scheduleResume();
        return;
      }
      unawaited(_drain());
    });
  }

  /// 挂上前后台监听，只挂一次
  void _bindLifecycle() {
    if (_lifecycleBound) return;
    _lifecycleBound = true;
    try {
      WidgetsBinding.instance.addObserver(this);
    } catch (error) {
      // 没有界面绑定（纯 Dart 环境、单测）就退回老行为：只靠定时器跑
      debugPrint('注册前后台监听失败: ' + error.toString());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state != AppLifecycleState.resumed) {
      // 只记下"进过后台"这一件事：在途请求会被系统掐断，
      // 回来时那条超时不该算在段落头上（见 _runBatch 的超时分支）
      _backgroundSeq++;
      return;
    }
    _wakeForForeground();
  }

  /// 回到前台把排水重新叫起来
  ///
  /// 后台期间系统会掐断网络请求，也会冻结 Dart 定时器：冷却到期没人重排、
  /// 看门狗到点不响，回到前台界面就停在"暂停 N 秒后自动重试"或"正在翻译"
  /// 上不动。这里把三件事一次收拾干净——作废被掐断的旧轮次、把剩余冷却压到
  /// 几秒、重新排程，队列里还有段落就立刻接着译。
  void _wakeForForeground() {
    if (!_ready || !_enabled) return;
    if (_pending.isEmpty) return;
    // 旧轮次若还挂在 await 上，它的结果回来后可能覆盖新一轮的进度；
    // 只有确实很久没有进展才作废，避免刚切出去又切回来时白丢一次在途请求。
    if (_running) {
      final DateTime? last = _lastProgressAt;
      final bool stalled = last == null ||
          DateTime.now().difference(last) >= _stalledHintAfter;
      if (stalled) {
        _runSeq++;
        _running = false;
        _watchdogTimer?.cancel();
        _watchdogTimer = null;
        _lastProgressAt = null;
        revision.value++;
      } else {
        // 在途请求还活着，等它自己回来即可，不打断
        return;
      }
    }
    // 后台已经等过了，剩下的冷却没必要再让用户干等
    final DateTime? until = _pausedUntil;
    if (until != null) {
      final Duration left = until.difference(DateTime.now());
      if (left > _foregroundResumeGrace) {
        _pausedUntil = DateTime.now().add(_foregroundResumeGrace);
        _scheduleResume();
        return;
      }
    }
    if (paused) {
      _scheduleResume();
      return;
    }
    _cancelDrain();
    _scheduleDrain();
  }
}
