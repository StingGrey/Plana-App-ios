/// 生成中止令牌(对齐 web 前端的 AbortController)。
///
/// [abort] 触发所有已注册的中止钩子。控制器通过 [aborted] 区分取消与失败。
class GenAbort {
  bool _aborted = false;
  final _hooks = <void Function()>[];

  bool get aborted => _aborted;

  /// 注册中止钩子;若已中止则立即执行(晚注册也能立刻收手)。
  void whenAbort(void Function() hook) {
    if (_aborted) {
      hook();
      return;
    }
    _hooks.add(hook);
  }

  void abort() {
    if (_aborted) return;
    _aborted = true;
    final hooks = List.of(_hooks);
    _hooks.clear();
    for (final h in hooks) {
      try {
        h();
      } catch (_) {}
    }
  }
}
