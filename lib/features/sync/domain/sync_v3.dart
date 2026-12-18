import '../../../core/sync/sync_contracts.dart';

enum SyncV3Domain {
  platformCatalog,
  catalog,
  progress,
  wordBank;

  bool get isPlatform => this == SyncV3Domain.platformCatalog;
  bool get isCatalog => isPlatform || this == SyncV3Domain.catalog;
  String get wireName => isPlatform ? 'catalog' : name;
  String get catalogScope => isPlatform ? 'platform' : 'private';
}

typedef SyncV3Cursor = ({int generation, int revision});
Never invalidV3() => throw const SyncFailure(
  SyncFailureKind.invalidData,
  'invalid_sync_v3_record',
);
Never gapV3() =>
    throw const SyncFailure(SyncFailureKind.transient, 'sync_v3_sequence_gap');
String syncV3EventId(int generation, int sequence) =>
    'g$generation-e${sequence.toString().padLeft(16, '0')}';
final v3Id = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

final class SyncV3State {
  const SyncV3State({
    required this.domain,
    required this.generation,
    required this.revision,
    required this.retentionFloor,
    required this.snapshotGeneration,
    required this.ready,
    this.partitionCount,
    this.baselineId,
    this.baselineRevision,
  });
  final SyncV3Domain domain;
  final int generation, revision, retentionFloor, snapshotGeneration;
  final bool ready;
  final int? partitionCount, baselineRevision;
  final String? baselineId;
  SyncV3Cursor get cursor => (generation: generation, revision: revision);
  factory SyncV3State.fromDocument(
    SyncV3Domain domain,
    Map<String, Object?> v,
  ) {
    final g = v['generation'],
        r = v['revision'],
        f = v['retentionFloor'],
        ready = v['ready'];
    final count = v['partitionCount'],
        base = v['baselineId'],
        br = v['baselineRevision'];
    if (v['protocolVersion'] != 3 ||
        v['domain'] != domain.wireName ||
        g is! int ||
        g < 1 ||
        r is! int ||
        r < 0 ||
        f is! int ||
        f < 0 ||
        f > r ||
        v['snapshotGeneration'] != g ||
        ready is! bool) {
      invalidV3();
    }
    if (domain.isCatalog &&
        !const [1, 2, 4, 8, 16, 32, 64].contains(count)) {
      invalidV3();
    }
    if (domain == SyncV3Domain.wordBank &&
        (base is! String ||
            !RegExp(r'^[a-f0-9]{32}$').hasMatch(base) ||
            br is! int ||
            br < f ||
            br > r)) {
      invalidV3();
    }
    return SyncV3State(
      domain: domain,
      generation: g,
      revision: r,
      retentionFloor: f,
      snapshotGeneration: g,
      ready: ready,
      partitionCount: domain.isCatalog ? count as int : null,
      baselineId: domain == SyncV3Domain.wordBank ? base as String : null,
      baselineRevision: domain == SyncV3Domain.wordBank ? br as int : null,
    );
  }
}

final class SyncV3Event {
  const SyncV3Event({
    required this.domain,
    required this.generation,
    required this.sequence,
    required this.scope,
    required this.id,
    required this.operation,
    required this.payload,
  });
  final SyncV3Domain domain;
  final int generation, sequence;
  final String scope, id, operation;
  final Map<String, Object?> payload;
  factory SyncV3Event.fromDocument(
    SyncV3State state,
    Map<String, Object?> v,
    String docId,
  ) {
    final g = v['generation'],
        s = v['sequence'],
        scope = v['entityScope'],
        id = v['entityId'],
        op = v['operation'],
        p = v['payload'];
    final scopes = switch (state.domain) {
      SyncV3Domain.platformCatalog || SyncV3Domain.catalog => const [
        'materials',
        'folders',
        'standaloneSubtitles',
      ],
      SyncV3Domain.progress => const ['progress'],
      SyncV3Domain.wordBank => const ['wordBank', 'wordContexts'],
    };
    if (v['protocolVersion'] != 3 ||
        v['domain'] != state.domain.wireName ||
        g != state.generation ||
        s is! int ||
        s < 1 ||
        s > state.revision ||
        docId != syncV3EventId(state.generation, s) ||
        scope is! String ||
        !scopes.contains(scope) ||
        id is! String ||
        id.isEmpty ||
        id.length > 128 ||
        id.contains('/') ||
        op is! String ||
        !const ['upsert', 'delete'].contains(op) ||
        p is! Map<String, Object?>) {
      invalidV3();
    }
    if (state.domain == SyncV3Domain.progress) {
      if (p['materialId'] != id) {
        invalidV3();
      }
    } else {
      if (p['scope'] != scope ||
          p['id'] != id ||
          (op == 'delete'
              ? p['record'] != null
              : p['record'] is! Map<String, Object?>) ||
          (state.domain == SyncV3Domain.wordBank && p['operation'] != op)) {
        invalidV3();
      }
    }
    return SyncV3Event(
      domain: state.domain,
      generation: state.generation,
      sequence: s,
      scope: scope,
      id: id,
      operation: op,
      payload: p,
    );
  }
}

final class SyncV3Baseline {
  const SyncV3Baseline(this.cursor, this.payload);
  final SyncV3Cursor cursor;
  final Object payload;
}

abstract interface class SyncV3Transport {
  Future<void> requireActive();
  Future<SyncV3State> state(SyncV3Domain domain);
  Future<SyncV3Baseline> baseline(SyncV3State state);
  Future<List<SyncV3Event>> events(
    SyncV3State state,
    int after, {
    int limit = 100,
  });
}

abstract interface class DualScopeSyncV3Transport {
  Future<void> requirePlatformActive();
  Future<void> requirePersonalActive();
}
