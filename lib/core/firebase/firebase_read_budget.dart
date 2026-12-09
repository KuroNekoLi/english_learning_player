import 'dart:async';
import 'dart:convert';

import '../sync/sync_contracts.dart';

/// A conservative reservation of client-side Firestore document reads.
/// This is deliberately not a billing meter: index entries, server-side
/// transactions, security-rule dependencies and other clients are excluded.
final class FirebaseReadBudget {
  FirebaseReadBudget({
    required this.maxReservedReads,
    required this.maxRequests,
  });

  static const _key = #elpFirebaseReadBudget;
  static const exhaustedCode = 'firestore_read_budget_exhausted';
  static const automaticCooldown = Duration(minutes: 15);

  static FirebaseReadBudget? get current =>
      Zone.current[_key] as FirebaseReadBudget?;

  final int maxReservedReads;
  final int maxRequests;
  int reservedReads = 0;
  int requests = 0;
  bool exhausted = false;

  static Future<T> run<T>(
    String trigger,
    Future<T> Function() action, {
    FirebaseReadBudget? budget,
  }) {
    if (current != null) return action();
    final manual = trigger == 'manual' || trigger == 'manual_retrieval';
    return runZoned(
      action,
      zoneValues: {
        _key:
            budget ??
            FirebaseReadBudget(
              maxReservedReads: manual ? 5000 : 1500,
              maxRequests: manual ? 300 : 100,
            ),
      },
    );
  }

  Never _stop() {
    exhausted = true;
    throw const SyncFailure(SyncFailureKind.transient, exhaustedCode);
  }

  /// Reserve the maximum requested page size before the network call.
  /// Do not refund: empty queries, missing documents and failed requests can
  /// still incur cost. Concurrent calls reserve synchronously in the same zone.
  void reserve(String method, Uri uri, List<int>? bytes) {
    final segments = uri.pathSegments;
    final index = segments.indexOf('documents');
    if (index < 0 ||
        !segments.contains('databases') ||
        !segments.contains('projects')) {
      return;
    }
    final verb = method.toUpperCase();
    final path = segments.skip(index + 1).toList();
    final query = path.any((part) => part.endsWith(':runQuery'));
    final isRead = verb == 'GET' || (verb == 'POST' && query);
    if (!isRead) return;
    if (exhausted) _stop();
    int? amount;
    if (query) {
      try {
        final envelope = jsonDecode(utf8.decode(bytes ?? const []));
        final structured = envelope is Map ? envelope['structuredQuery'] : null;
        final limit = structured is Map ? structured['limit'] : null;
        if (limit is int && limit > 0) amount = limit;
      } on FormatException {
        // An unbounded or malformed query cannot reserve a finite amount.
      }
    } else if (path.length.isOdd) {
      amount = int.tryParse(uri.queryParameters['pageSize'] ?? '');
    } else if (path.isNotEmpty) {
      amount = 1;
    }
    if (amount == null ||
        amount <= 0 ||
        requests >= maxRequests ||
        amount > maxReservedReads - reservedReads) {
      _stop();
    }
    requests++;
    reservedReads += amount;
  }
}

/// An in-process account-scoped cooldown, independent of connectivity backoff.
/// Manual repair is a separately budgeted action; it does not clear this gate.
final class FirebaseReadCircuit {
  DateTime? _until;

  bool isOpen(DateTime now) => _until?.isAfter(now) ?? false;

  void recordExhaustion(DateTime now) {
    _until = now.add(FirebaseReadBudget.automaticCooldown);
  }

  void resetForAccount() => _until = null;
}
