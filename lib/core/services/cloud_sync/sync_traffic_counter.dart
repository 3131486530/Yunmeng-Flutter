/// 当月上传 / 下载流量统计
///
/// 坚果云免费账号每月给 1 GB 上传、3 GB 下载，用超了要等到下个月 1 号才恢复。
/// 服务端不提供「本月还剩多少」的查询接口，只能在每次真实收发时本地累加字节数，
/// 因此这里统计的是「本机本月实际传输的字节」，重试、续传都按实际收到的增量计入。
///
/// 与请求次数统计一样只留在内存，由配置存储在合适时机一并落盘：
/// 传输过程中每写完一段就写一次配置文件，代价比统计本身还大。
class SyncTrafficCounter {
  // ================= 单例模式 =================

  static final SyncTrafficCounter instance = SyncTrafficCounter._internal();
  SyncTrafficCounter._internal();

  // ================= 额度常量 =================

  /// 坚果云免费账号每月的上传额度：1 GB
  static const int monthlyUploadQuota = 1024 * 1024 * 1024;

  /// 坚果云免费账号每月的下载额度：3 GB
  static const int monthlyDownloadQuota = 3 * 1024 * 1024 * 1024;

  // ================= 状态属性 =================

  /// 当前统计所属月份（yyyy-MM）
  String _month = '';

  /// 当月已上传的字节数
  int _upload = 0;

  /// 当月已下载的字节数
  int _download = 0;

  // ================= 读写方法 =================

  /// 记录一次上行的字节数
  ///
  /// 传的是本次请求体的长度：服务端限流后重发的次数也算流量，
  /// 少算会让用户以为还有余量，实际早已撞上限制
  void noteUpload(int bytes, {DateTime? now}) {
    if (bytes <= 0) return;
    _rollIfNeeded(now);
    _upload += bytes;
  }

  /// 记录一次下行的字节数
  ///
  /// 续传时只传本次真正收到的增量，避免把整个文件重复计一遍
  void noteDownload(int bytes, {DateTime? now}) {
    if (bytes <= 0) return;
    _rollIfNeeded(now);
    _download += bytes;
  }

  /// 本月已上传的字节数
  ///
  /// 读取时按当前月份判断：跨月后即使还没产生新的流量，也不能把上月的数字
  /// 当成这个月的用量显示，否则用户会在 1 号看到一屏已经用完的额度
  int get monthUploadBytes {
    return _month == _monthKeyOf(DateTime.now()) ? _upload : 0;
  }

  /// 本月已下载的字节数
  int get monthDownloadBytes {
    return _month == _monthKeyOf(DateTime.now()) ? _download : 0;
  }

  /// 当前统计所属月份（落盘时一起保存，重启后据此判断是否还属于本月）
  String get month => _month;

  /// 当月上传的原始值（不做跨月判断）
  int get rawUploadBytes => _upload;

  /// 当月下载的原始值（不做跨月判断）
  int get rawDownloadBytes => _download;

  /// 本月上传剩余额度（不会小于零）
  int get uploadRemaining {
    final rest = monthlyUploadQuota - monthUploadBytes;
    return rest > 0 ? rest : 0;
  }

  /// 本月下载剩余额度（不会小于零）
  int get downloadRemaining {
    final rest = monthlyDownloadQuota - monthDownloadBytes;
    return rest > 0 ? rest : 0;
  }

  /// 从配置还原统计
  ///
  /// 存下的月份不是本月时按零处理：新月份开始，额度自然也是满的
  void restore({
    required String month,
    required int uploadBytes,
    required int downloadBytes,
  }) {
    _month = month;
    _upload = uploadBytes < 0 ? 0 : uploadBytes;
    _download = downloadBytes < 0 ? 0 : downloadBytes;
  }

  // ================= 内部实现 =================

  /// 跨月时清零：每月 1 号额度恢复，本地计数跟着翻页
  void _rollIfNeeded(DateTime? now) {
    final monthKey = _monthKeyOf(now ?? DateTime.now());
    if (monthKey == _month) return;
    _month = monthKey;
    _upload = 0;
    _download = 0;
  }

  /// 生成月份标识
  String _monthKeyOf(DateTime time) =>
      '${time.year}-${time.month.toString().padLeft(2, '0')}';
}