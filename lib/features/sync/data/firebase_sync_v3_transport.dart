import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

import '../../../core/firebase/firebase_http.dart';
import '../../../core/sync/sync_contracts.dart';
import '../domain/account_snapshot.dart';
import '../domain/progress_snapshot.dart';
import '../domain/sync_v3.dart';
import 'firebase_documents.dart';

Object? _stable(Object? v) {
  if (v is Map<String, Object?>) {
    final keys = v.keys.toList()..sort();
    return {for (final k in keys) k: _stable(v[k])};
  }
  if (v is List) {
    return v.map(_stable).toList();
  }
  return v;
}

int _partition(String scope, String id, int count) {
  if (scope == 'subtitles' || scope == 'learning') {
    scope = 'materials';
    id = id.split(':').first;
  }
  final b = sha256.convert(utf8.encode('$scope\n$id')).bytes;
  return ((b[0] * 16777216 + b[1] * 65536 + b[2] * 256 + b[3]) % count);
}

final class FirebaseSyncV3Transport
    implements SyncV3Transport, DualScopeSyncV3Transport {
  const FirebaseSyncV3Transport({
    required this.documents,
    required this.uid,
    required this.checkConsent,
  });
  final FirebaseDocuments documents;
  final String uid;
  final Future<void> Function() checkConsent;
  List<String> _root(SyncV3Domain d) => d.isPlatform
      ? const ['platformCatalog', 'v1', 'syncV3']
      : ['users', uid, 'syncV3'];
  List<String> _path(SyncV3Domain d) => [..._root(d), '${d.wireName}State'];
  Future<void> _guard() async {
    if (documents.session.cloudUid != uid || documents.session.uid == null) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'account_changed',
      );
    }
    await checkConsent();
  }

  Future<Map<String, Object?>?> _readNullable(
    SyncV3Domain d,
    List<String> path,
  ) async {
    await _guard();
    final v = d.isPlatform
        ? await documents.readPlatformStructuredDocument(path)
        : await documents.readStructuredDocument(uid, path);
    await _guard();
    return v;
  }

  Future<Map<String, Object?>> _read(SyncV3Domain d, List<String> path) async {
    final v = await _readNullable(d, path);
    if (v == null) {
      gapV3();
    }
    return v;
  }

  @override
  Future<void> requireActive() async {
    await requirePlatformActive();
    await requirePersonalActive();
  }

  @override
  Future<void> requirePlatformActive() async {
    final m = await _readNullable(
      SyncV3Domain.platformCatalog,
      const ['platformCatalog', 'v1', 'syncV3', 'manifest'],
    );
    if (m == null || m['protocolVersion'] != 3 || m['status'] != 'ACTIVE') {
      throw const SyncFailure(
        SyncFailureKind.transient,
        'platform_catalog_not_ready',
      );
    }
  }

  @override
  Future<void> requirePersonalActive() async {
    final path = ['users', uid, 'syncV3', 'manifest'];
    var m = await _readNullable(SyncV3Domain.catalog, path);
    if (m == null && !documents.session.isReadOnly) {
      try {
        await documents.bootstrapUserSyncV3();
        m = await _readNullable(SyncV3Domain.catalog, path);
      } on SyncFailure catch (error) {
        if (error.kind == SyncFailureKind.unauthenticated ||
            error.kind == SyncFailureKind.permissionDenied) {
          rethrow;
        }
        throw const SyncFailure(
          SyncFailureKind.transient,
          'personal_sync_bootstrap_failed',
        );
      }
    }
    if (m == null) {
      throw const SyncFailure(
        SyncFailureKind.transient,
        'personal_sync_not_initialized',
      );
    }
    if (m['protocolVersion'] != 3 || m['status'] != 'ACTIVE') {
      throw const SyncFailure(SyncFailureKind.transient, 'sync_v3_not_active');
    }
  }

  @override
  Future<SyncV3State> state(SyncV3Domain domain) async {
    final doc = await _readNullable(domain, _path(domain));
    if (doc == null) {
      throw SyncFailure(
        SyncFailureKind.transient,
        domain.isPlatform
            ? 'platform_catalog_not_ready'
            : 'personal_sync_not_initialized',
      );
    }
    return SyncV3State.fromDocument(domain, doc);
  }

  @override
  Future<SyncV3Baseline> baseline(SyncV3State s) async {
    if (!s.ready) {
      gapV3();
    }
    switch (s.domain) {
      case SyncV3Domain.platformCatalog:
      case SyncV3Domain.catalog:
        return _catalog(s);
      case SyncV3Domain.progress:
        final p = SparseProgressSnapshot.fromDocument(
          await _read(s.domain, [
            ..._path(s.domain),
            'snapshots',
            'g${s.generation}',
          ]),
        );
        if (p.epoch != s.generation ||
            p.revision != s.revision ||
            p.entries.any((e) => e.checkpoint.stream.ownerId != uid)) {
          invalidV3();
        }
        final after = await state(s.domain);
        if (!after.ready || after.cursor != s.cursor) {
          gapV3();
        }
        return SyncV3Baseline(s.cursor, p);
      case SyncV3Domain.wordBank:
        return _word(s);
    }
  }

  Future<SyncV3Baseline> _catalog(SyncV3State s) async {
    final count = s.partitionCount!,
        rows = {
          for (final scope in [
            'folders',
            'materials',
            'standaloneSubtitles',
            'tombstones',
          ])
            scope: <Map<String, Object?>>[],
        };
    var maximum = 0;
    for (var start = 0; start < count; start += 4) {
      final docs = await Future.wait([
        for (var i = start; i < math.min(start + 4, count); i++)
          _read(s.domain, [
            ..._path(s.domain),
            'snapshots',
            'g${s.generation}-p${i.toString().padLeft(2, '0')}',
          ]),
      ]);
      for (var j = 0; j < docs.length; j++) {
        final d = docs[j], index = start + j, raw = d['snapshot'];
        if (d['protocolVersion'] != 3 ||
            d['domain'] != 'catalog' ||
            d['generation'] != s.generation ||
            d['partitionCount'] != count ||
            d['index'] != index ||
            raw is! Map<String, Object?>) {
          invalidV3();
        }
        final p = AccountSnapshot.fromDocument(
          raw,
          allowPartialHierarchy: true,
        );
        if (p.epoch != s.generation || p.highWater > s.revision) {
          invalidV3();
        }
        maximum = math.max(maximum, p.highWater);
        for (final entry in {
          'folders': p.folders,
          'materials': p.materials,
          'standaloneSubtitles': p.standaloneSubtitles,
          'tombstones': p.tombstones,
        }.entries) {
          for (final row in entry.value) {
            final scope = entry.key == 'tombstones'
                ? row['scope'] as String
                : entry.key;
            if (_partition(scope, row['id'] as String, count) != index) {
              invalidV3();
            }
            rows[entry.key]!.add(row);
          }
        }
      }
    }
    if (maximum != s.revision) {
      gapV3();
    }
    final catalog = AccountSnapshot.fromDocument({
      'schemaVersion': 1,
      'epoch': s.generation,
      'revision': s.revision,
      'highWater': s.revision,
      ...rows,
    });
    final folders = {for (final f in catalog.folders) f['id']: f};
    if (s.domain.isPlatform) {
      final roots = catalog.folders
          .where((f) => f['parentId'] == null)
          .toList();
      if (folders.isNotEmpty &&
          (roots.length != 1 || roots.single['name'] != '英文學習')) {
        invalidV3();
      }
    }
    for (final f in catalog.folders) {
      final visited = <Object?>{f['id']};
      var parent = f['parentId'];
      while (parent != null) {
        if (!visited.add(parent) || !folders.containsKey(parent)) {
          invalidV3();
        }
        parent = folders[parent]!['parentId'];
      }
    }
    for (final t in catalog.tombstones) {
      final live = rows[t['scope']];
      if (live != null && live.any((r) => r['id'] == t['id'])) {
        invalidV3();
      }
    }
    final after = await state(s.domain);
    if (!after.ready ||
        after.cursor != s.cursor ||
        after.partitionCount != count) {
      gapV3();
    }
    return SyncV3Baseline(s.cursor, catalog);
  }

  Future<SyncV3Baseline> _word(SyncV3State s) async {
    final id = s.baselineId!,
        revision = s.baselineRevision!,
        path = [..._path(s.domain), 'baselines', id];
    final m = await _read(s.domain, path),
        count = m['chunkCount'],
        entryCount = m['entryCount'];
    if (m['schemaVersion'] != 1 ||
        m['protocolVersion'] != 3 ||
        m['ownerId'] != uid ||
        m['generation'] != id ||
        m['syncGeneration'] != s.generation ||
        m['revision'] != revision ||
        count is! int ||
        count < 0 ||
        count > 10000 ||
        entryCount is! int ||
        entryCount < 0 ||
        m['digest'] is! String) {
      invalidV3();
    }
    final chunks = <Map<String, Object?>>[],
        entries = <Map<String, Object?>>[],
        seen = <String>{};
    for (var start = 0; start < count; start += 4) {
      final docs = await Future.wait([
        for (var i = start; i < math.min(start + 4, count); i++)
          _read(s.domain, [
            ...path,
            'chunks',
            '$id-${i.toString().padLeft(6, '0')}',
          ]),
      ]);
      for (var j = 0; j < docs.length; j++) {
        final c = docs[j], raw = c['entries'];
        if (c['schemaVersion'] != 1 ||
            c['protocolVersion'] != 3 ||
            c['ownerId'] != uid ||
            c['generation'] != id ||
            c['syncGeneration'] != s.generation ||
            c['revision'] != revision ||
            c['index'] != start + j ||
            raw is! List) {
          invalidV3();
        }
        chunks.add(c);
        for (final e in raw) {
          if (e is! Map<String, Object?> ||
              !const ['wordBank', 'wordContexts'].contains(e['scope']) ||
              e['id'] is! String ||
              (e['id'] as String).isEmpty ||
              (e['id'] as String).contains('/') ||
              !seen.add("${e['scope']}:${e['id']}") ||
              e['record'] is! Map<String, Object?>) {
            invalidV3();
          }
          final record = e['record'] as Map<String, Object?>;
          if (record['ownerId'] != uid ||
              record[e['scope'] == 'wordBank' ? 'word' : 'contextId'] !=
                  e['id']) {
            invalidV3();
          }
          entries.add(e);
        }
      }
    }
    if (entries.length != entryCount ||
        sha256.convert(utf8.encode(jsonEncode(_stable(chunks)))).toString() !=
            m['digest']) {
      invalidV3();
    }
    final after = await state(s.domain);
    if (!after.ready ||
        after.generation != s.generation ||
        after.baselineId != id ||
        after.retentionFloor > revision) {
      gapV3();
    }
    return SyncV3Baseline((
      generation: s.generation,
      revision: revision,
    ), entries);
  }

  @override
  Future<List<SyncV3Event>> events(
    SyncV3State s,
    int after, {
    int limit = 100,
  }) async {
    await _guard();
    if (after < s.retentionFloor ||
        after >= s.revision ||
        limit < 1 ||
        limit > 100) {
      gapV3();
    }
    final root = documents.endpoint.firestore(const []),
        path = _path(s.domain),
        end = math.min(s.revision, after + limit);
    String reference(int n) => [
      ...root.pathSegments.skip(1),
      ...path,
      'events',
      syncV3EventId(s.generation, n),
    ].join('/');
    final (decoded, response) = await _queryV3Events(
      uid,
      parent: path,
      body: {
            'structuredQuery': {
              'from': [
                {'collectionId': 'events'},
              ],
              'orderBy': [
                {
                  'field': {'fieldPath': '__name__'},
                  'direction': 'ASCENDING',
                },
              ],
              'startAt': {
                'values': [
                  {'referenceValue': reference(after + 1)},
                ],
                'before': true,
              },
              'endAt': {
                'values': [
                  {'referenceValue': reference(end)},
                ],
                'before': false,
              },
              'limit': limit,
            },
          },
        );
    await _guard();
    final events = <SyncV3Event>[];
    for (final row in decoded) {
      if (row is! Map<String, dynamic>) {
        invalidV3();
      }
      final d = row['document'];
      if (d == null) {
        if (row.containsKey('error')) {
          invalidV3();
        }
        continue;
      }
      final sequence = after + events.length + 1;
      if (d is! Map<String, dynamic> ||
          d['name'] != reference(sequence) ||
          d['fields'] is! Map<String, dynamic> ||
          sequence > end) {
        gapV3();
      }
      final e = SyncV3Event.fromDocument(
        s,
        FirebaseDocuments.decodeStructuredFields(
          d['fields'] as Map<String, dynamic>,
        ),
        syncV3EventId(s.generation, sequence),
      );
      if (e.sequence != sequence) {
        gapV3();
      }
      events.add(e);
    }
    if (events.length != end - after) {
      gapV3();
    }
    response.trace?.documentCount(events.length);
    return List.unmodifiable(events);
  }

  Future<(List<dynamic>, FirebaseResponse)> _queryV3Events(
    String uid, {
    required List<String> parent,
    required Map<String, Object?> body,
  }) async {
    final session = documents.session, caller = session.uid;
    final isPlatform =
        parent.length == 4 &&
        parent[0] == 'platformCatalog' &&
        parent[1] == 'v1' &&
        parent[2] == 'syncV3' &&
        parent[3] == 'catalogState';
    final isOwner =
        parent.length == 4 &&
        parent[0] == 'users' &&
        parent[1] == uid &&
        parent[2] == 'syncV3' &&
        const [
          'catalogState',
          'progressState',
          'wordBankState',
        ].contains(parent[3]);
    if (uid.isEmpty ||
        session.cloudUid != uid ||
        caller == null ||
        (!isPlatform && !isOwner)) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'account_changed',
      );
    }
    final query = body['structuredQuery'];
    if (query is! Map ||
        query['limit'] is! int ||
        (query['limit'] as int) < 1 ||
        (query['limit'] as int) > 100) {
      invalidV3();
    }
    final root = documents.endpoint.firestore(const []);
    final uri = root.replace(
      pathSegments: [
        ...root.pathSegments,
        ...parent.take(parent.length - 1),
        '${parent.last}:runQuery',
      ],
    );
    final response = await documents.http.send(
      'POST',
      uri,
      authorization: () async => 'Bearer ${await session.tokenFor(caller)}',
      contentType: 'application/json',
      bytes: FirebaseHttp.encode(body),
    );
    await documents.http.requireSuccess(response);
    final decoded = jsonDecode(
      await utf8.decoder.bind(documents.http.read(response)).join(),
    );
    if (decoded is! List) invalidV3();
    if (session.uid != caller || session.cloudUid != uid) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'account_changed',
      );
    }
    return (decoded, response);
  }
}
