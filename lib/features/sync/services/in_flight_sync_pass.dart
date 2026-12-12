/// Joins concurrent sync requests for one material without caching results.
///
/// The cleanup callback must return void: Map.remove returns the stored
/// Future, which would make whenComplete wait for its own result forever.
Future<T> joinSyncPass<T>(
  Map<String, Future<T>> passes,
  String id,
  Future<T> Function() action,
) {
  return passes[id] ??= Future<T>.sync(action).whenComplete(() {
    passes.remove(id);
  });
}

/// Serializes scope-aware requests. Join only a pass covering the requested
/// scope; otherwise queue it behind the last pass. A failed predecessor
/// propagates its error, so consent failures never start queued work.
final class ScopedSyncPass<T> {
  final _pending = <({int scope, Future<T> future})>[];

  Future<T> run({required bool full, required Future<T> Function() action}) =>
      runScope(scope: full ? 3 : 1, action: action);

  Future<T> runScope({
    required int scope,
    required Future<T> Function() action,
  }) {
    if (scope <= 0) throw ArgumentError.value(scope, 'scope');
    for (final pass in _pending) {
      if ((pass.scope & scope) == scope) return pass.future;
    }
    final previous = _pending.isEmpty ? null : _pending.last.future;
    late final Future<T> future;
    future =
        (previous == null
                ? Future<T>.microtask(action)
                : previous.then((_) => action()))
            .whenComplete(() {
              _pending.removeWhere((pass) => identical(pass.future, future));
            });
    _pending.add((scope: scope, future: future));
    return future;
  }
}
