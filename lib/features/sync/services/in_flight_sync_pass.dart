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
