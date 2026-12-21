part of re_editor;

typedef IsolateRunnable<Req, Res> = Res Function(Req req);
typedef IsolateCallback<Res> = void Function(Res res);

class _IsolateTasker<Req, Res> {
  final String name;
  late bool _closed;

  late IsolateManager<Res, Req>? _isolateManager;

  _IsolateTasker(this.name, IsolateRunnable<Req, Res> runnable) {
    _closed = false;
    _isolateManager = IsolateManager.create(
      runnable,
      concurrent: 1, // one is enough
    );
  }

  void run(Req req, IsolateCallback<Res> callback) async {
    if (_closed) {
      return;
    }
    try {
      await _isolateManager?.compute(req, callback: (message) async {
        if (_closed) {
          return false;
        }
        callback(message);
        return true;
      });
    } catch (_) {
      // 管理器已停止或任务被丢弃时不向上抛，避免把异步异常打到全局
    }
  }

  void close() {
    _closed = true;
    final IsolateManager<Res, Req>? manager = _isolateManager;
    _isolateManager = null;
    // isolate_manager 6.x 的 stop 在管理器已停止时会抛异常，关闭动作不该波及调用方
    manager?.stop().catchError((Object _) {});
  }
}
