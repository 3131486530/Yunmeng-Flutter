/// 远端请求次数统计
///
/// 坚果云按请求次数计费（免费账号每 30 分钟约 600 次、每月还有总量上限），
/// 用户需要知道本月大概花掉了多少请求，才能判断当前同步频率是否会把配额吃光。
/// 服务端不提供用量查询，只能在每次真实发起请求时本地累加，
/// 因此这里统计的是「本机本月发起的请求数」，重试也计入（重试一样消耗配额）。
///
/// 计数只留在内存，由配置存储在合适的时机一并落盘：请求发生在每次传输中，
/// 若每发一次请求就写一遍配置文件，等于给同步过程加上额外的磁盘写入
class SyncRequestCounter {
  // ================= 单例模式 =================

  static final SyncRequestCounter instance = SyncRequestCounter._internal();
  SyncRequestCounter._internal();

  // ================= 状态属性 =================

  /// 当前统计所属月份（yyyy-MM）
  String _month = '';

  /// 当月已发起的请求数
  int _count = 0;

  // ================= 读写方法 =================

  /// 记录一次远端请求
  void noteRequest({DateTime? now}) {
    final monthKey = _monthKeyOf(now ?? DateTime.now());
    // 跨月后第一次请求从零开始计
    if (monthKey != _month) {
      _month = monthKey;
      _count = 0;
    }
    _count++;
  }

  /// 本月已发起的请求数
  ///
  /// 读取时同样按当前月份判断：跨月后即使还没有新请求，也不能把上月用量
  /// 当成这个月的数字显示出来
  int get monthCount {
    final monthKey = _monthKeyOf(DateTime.now());
    return monthKey == _month ? _count : 0;
  }

  /// 当前统计所属月份
  ///
  /// 落盘时与计数一起保存，重启后据此判断存下的数字是否还属于本月
  String get month => _month;

  /// 当月计数的原始值（不做跨月判断）
  int get rawCount => _count;

  /// 从配置还原计数
  ///
  /// 保存的月份不是本月时直接按零处理，避免把上月剩余用量显示成当月用量
  void restore({required String month, required int count}) {
    _month = month;
    _count = count < 0 ? 0 : count;
  }

  // ================= 内部实现 =================

  /// 生成月份标识
  String _monthKeyOf(DateTime time) =>
      '${time.year}-${time.month.toString().padLeft(2, '0')}';
}