import 'dart:async';

/// Do not retire a local material ID between importing its audio and sidecars.
/// Reconciliation waits for a later retry rather than holding an upload lease
/// across an entire folder scan. New imports wait only for a short SQLite merge.
final class MaterialImportGate {
  int _imports = 0;
  Completer<void>? _reconciling;

  Future<T> importing<T>(Future<T> Function() work) async {
    while (_reconciling != null) {
      await _reconciling!.future;
    }
    _imports++;
    try {
      return await work();
    } finally {
      _imports--;
    }
  }

  Future<T?> reconcileIfIdle<T>(Future<T> Function() work) async {
    if (_imports != 0 || _reconciling != null) return null;
    final done = _reconciling = Completer<void>();
    try {
      return await work();
    } finally {
      _reconciling = null;
      done.complete();
    }
  }
}
