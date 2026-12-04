import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../core/sync/sync_contracts.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../../sync/data/firebase_documents.dart';
import '../../sync/data/firebase_subtitle_sync.dart';
import '../domain/dictionary_word_normalizer.dart';
import '../domain/original_context_matcher.dart';
import '../domain/original_word_context.dart';
import 'dictionary_repository.dart';
import 'word_bank_repository.dart';

typedef FirebaseWordBankMetricsSink = void Function(
  FirebaseWordBankSyncMetrics metrics,
);

final class FirebaseWordBankSyncMetrics {
  const FirebaseWordBankSyncMetrics({
    required this.mode,
    required this.wordBankDocumentsReturned,
    required this.wordContextDocumentsReturned,
    required this.targetedDocumentReads,
  });

  final String mode;
  final int wordBankDocumentsReturned;
  final int wordContextDocumentsReturned;
  final int targetedDocumentReads;
}

final class FirebaseWordBankSync {
  FirebaseWordBankSync({
    required this.uid,
    required this.documents,
    required this.local,
    required this.consent,
    required this.readOnly,
    this.subtitles,
    this.onMetrics,
  });

  final String uid;
  final FirebaseDocuments documents;
  final WordBankRepository local;
  final SyncConsentProvider consent;
  final bool readOnly;
  final FirebaseSubtitleSync? subtitles;
  final FirebaseWordBankMetricsSink? onMetrics;
  Future<bool>? _pass;
  DateTime? _retryAfter;

  List<String> get _collection => ['users', uid, 'wordBank'];
  List<String> get _contextCollection => ['users', uid, 'wordContexts'];

  Future<bool> run({required bool refresh}) => _pass ??= _run(refresh: refresh);

  /// Hydrates only the authoritative document named by a delta event.
  Future<void> syncDeltaEvent({
    required String entityScope,
    required String entityId,
  }) async {
    if (entityId.isEmpty || entityId.contains('/')) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_word_bank_event_id',
      );
    }
    await _checkConsent();
    var wordBankReads = 0;
    var contextReads = 0;
    switch (entityScope) {
      case 'wordBank':
        final record = await documents.readDocument(uid, [
          ..._collection,
          entityId,
        ]);
        wordBankReads = record == null ? 0 : 1;
        await _checkConsent();
        if (record == null) {
          await local.removeRemoteWord(entityId);
        } else {
          final change = _decode(record);
          await local.merge([change]);
          await local.retainLegacyContexts([change], pending: !readOnly);
          final source = subtitles;
          if (source != null && change.payload.isNotEmpty) {
            await _refreshOriginalContexts(
              source,
              onlyWords: {normalizeOriginalContextWord(change.word)},
            );
          }
        }
        break;
      case 'wordContexts':
        final record = await documents.readDocument(uid, [
          ..._contextCollection,
          entityId,
        ]);
        contextReads = record == null ? 0 : 1;
        await _checkConsent();
        if (record == null) {
          await local.removeRemoteContext(entityId);
        } else {
          await local.mergeContexts([_decodeContext(record)]);
        }
        break;
      default:
        throw const SyncFailure(
          SyncFailureKind.invalidData,
          'invalid_word_bank_event_scope',
        );
    }
    await local.backfillContextsFromSubtitles(queueForUpload: !readOnly);
    await _publishPending();
    await _checkConsent();
    onMetrics?.call(
      FirebaseWordBankSyncMetrics(
        mode: 'delta_event',
        wordBankDocumentsReturned: wordBankReads,
        wordContextDocumentsReturned: contextReads,
        targetedDocumentReads: 1,
      ),
    );
  }

  Future<bool> _run({required bool refresh}) async {
    var wordBankDocumentsReturned = 0;
    var wordContextDocumentsReturned = 0;
    try {
      if (!refresh && (_retryAfter?.isAfter(DateTime.now()) ?? false)) {
        return false;
      }
      final pending = readOnly ? [] : await local.pending();
      final pendingContexts = readOnly
          ? <WordBankContextChange>[]
          : await local.pendingContexts();
      final contextScanRequired = await local.hasDirtyContextScan();
      if (pending.isEmpty &&
          pendingContexts.isEmpty &&
          !contextScanRequired &&
          !refresh) {
        return false;
      }
      await _checkConsent();
      var changed = false;
      if (refresh) {
        final records = await documents.listDocuments(uid, _collection);
        wordBankDocumentsReturned = records.length;
        final changes = <WordBankChange>[];
        for (final record in records) {
          try {
            changes.add(_decode(record));
          } on FormatException {
            continue;
          } on TypeError {
            continue;
          }
        }
        await _checkConsent();
        changed = await local.merge(changes);
        await local.retainLegacyContexts(changes, pending: !readOnly);

        final contextRecords = await documents.listDocuments(
          uid,
          _contextCollection,
        );
        wordContextDocumentsReturned = contextRecords.length;
        final contexts = <WordBankContextChange>[];
        for (final record in contextRecords) {
          try {
            contexts.add(_decodeContext(record));
          } on FormatException {
            continue;
          } on TypeError {
            continue;
          }
        }
        await _checkConsent();
        changed = await local.mergeContexts(contexts) || changed;
      }

      changed =
          await local.backfillContextsFromSubtitles(
            queueForUpload: !readOnly,
          ) ||
          changed;
      final source = subtitles;
      if (refresh && source != null) {
        changed = await _refreshOriginalContexts(source) || changed;
      }

      // Re-read the queue because a pull can resolve a migrated favorite.
      changed = await _publishPending() || changed;
      _retryAfter = null;
      return changed;
    } catch (_) {
      _retryAfter = DateTime.now().add(const Duration(seconds: 30));
      rethrow;
    } finally {
      onMetrics?.call(
        FirebaseWordBankSyncMetrics(
          mode: refresh ? 'full_refresh' : 'local_queue',
          wordBankDocumentsReturned: wordBankDocumentsReturned,
          wordContextDocumentsReturned: wordContextDocumentsReturned,
          targetedDocumentReads: 0,
        ),
      );
      _pass = null;
    }
  }

  Future<bool> _publishPending() async {
    if (readOnly) return false;
    var changed = false;
    for (final item in await local.pending()) {
      final reconciled = await _publish(item.change, migrated: item.migrated);
      changed = changed || reconciled;
    }
    for (final context in await local.pendingContexts()) {
      final published = await _publishContext(context);
      changed = changed || published;
    }
    return changed;
  }

  Future<bool> _refreshOriginalContexts(
    FirebaseSubtitleSync source, {
    Set<String>? onlyWords,
  }) async {
    final input = await local.remoteContextInputs();
    final snapshots = onlyWords == null
        ? input.snapshots
        : input.snapshots
              .where(
                (entry) =>
                    onlyWords.contains(normalizeOriginalContextWord(entry.key)),
              )
              .toList(growable: false);
    final words =
        snapshots
            .map((entry) => normalizeOriginalContextWord(entry.key))
            .toSet()
            .toList()
          ..sort();
    if (words.isEmpty) return false;
    final fallbackByMaterial = <String, Map<String, OriginalWordContext>>{};
    for (final entry in snapshots) {
      for (final context in entry.originalContexts) {
        fallbackByMaterial
            .putIfAbsent(context.materialId, () => {})
            .putIfAbsent(context.dedupeKey, () => context);
      }
    }

    Future<bool> refreshMaterial(
      MapEntry<String, Map<String, OriginalWordContext>> entry,
    ) async {
      final materialId = entry.key;
      final fallback = entry.value;
      final title = fallback.values.first.materialTitle;
      final inputKey = sha256
          .convert(
            utf8.encode(
              jsonEncode([words, title, fallback.keys.toList()..sort()]),
            ),
          )
          .toString();
      final previous = input.projections[materialId];
      final current = await source.readVerifiedSnapshot(
        materialId,
        knownVersion: previous?.inputKey == inputKey
            ? previous?.subtitleVersion
            : null,
        previouslyVerified: previous != null,
      );
      if (current == null) return false;
      final tracks = current.tracks;
      final hasEnglish = tracks.any(
        (track) => track.languageTag.split('-').first == 'en',
      );
      final contexts = const OriginalContextMatcher().match(
        words: words,
        tracks: [
          ...tracks,
          // Chinese-only cloud slots can still refresh translations of saved
          // English lines. Their stored ranges already use audio time.
          if (tracks.isNotEmpty && !hasEnglish)
            SubtitleTrack(
              id: materialId,
              ownerId: local.ownerId,
              materialId: materialId,
              languageTag: 'en',
              sourceName: '',
              originalBytes: const [],
              revision: 1,
              offsetMs: 0,
              selectionMode: SubtitleSelectionMode.automatic,
              isSelected: false,
              cues: [
                for (final (index, old) in fallback.values.indexed)
                  SubtitleCue(
                    id: '$index',
                    sequence: index + 1,
                    startMs: old.startMs,
                    endMs: old.endMs,
                    text: old.english,
                  ),
              ],
            ),
        ],
        materialTitles: {materialId: title},
      );
      await _checkConsent();
      await local.replaceRemoteContexts(
        materialId,
        current.version,
        inputKey,
        contexts,
      );
      return true;
    }

    var changed = false;
    final candidates = fallbackByMaterial.entries.toList(growable: false);
    const parallelReads = 6;
    for (var start = 0; start < candidates.length; start += parallelReads) {
      final results = await Future.wait(
        candidates.skip(start).take(parallelReads).map(refreshMaterial),
      );
      changed = changed || results.contains(true);
    }
    return changed;
  }

  Future<bool> _publishContext(WordBankContextChange change) async {
    final path = [..._contextCollection, change.contextId];
    final record = {
      'schemaVersion': 1,
      'ownerId': uid,
      'word': change.word,
      'contextId': change.contextId,
      'payload': change.payload,
    };
    var current = await documents.readDocument(uid, path);
    if (current != null) {
      if (!await _canKeepExistingContext(current, change)) {
        throw const SyncFailure(
          SyncFailureKind.invalidData,
          'word_context_id_collision',
        );
      }
      await _checkConsent();
      await local.acknowledgeContext(change);
      return false;
    }
    try {
      await documents.writeDocument(uid, path, record, createOnly: true);
    } on SyncFailure catch (error) {
      if (!const {
        'firebase_http_409',
        'firebase_http_412',
      }.contains(error.code)) {
        rethrow;
      }
      current = await documents.readDocument(uid, path);
      if (current == null || !await _canKeepExistingContext(current, change)) {
        throw const SyncFailure(
          SyncFailureKind.invalidData,
          'word_context_id_collision',
        );
      }
    }
    await _checkConsent();
    await local.acknowledgeContext(change);
    return true;
  }

  Future<bool> _canKeepExistingContext(
    Map<String, Object> remote,
    WordBankContextChange change,
  ) async {
    try {
      final existing = _decodeContext(remote);
      if (existing.word != change.word ||
          existing.contextId != change.contextId) {
        return false;
      }
      // A verified projection uses the immutable context as a discovery hint.
      // A corrected translation can share its ID.
      return existing.payload == change.payload ||
          await local.hasRemoteContextProjection(change.payload);
    } on FormatException {
      return false;
    } on TypeError {
      return false;
    }
  }

  Future<bool> _publish(WordBankChange change, {required bool migrated}) async {
    final path = [..._collection, change.word];
    for (var attempt = 0; attempt < 3; attempt++) {
      final current = await documents.readVersionedDocument(uid, path);
      final remote = current == null ? null : _decode(current.fields);
      if (remote != null) {
        if (remote.word != change.word || current!.updateTime == null) {
          throw const FormatException('Invalid versioned word bank record');
        }
        if (remote.opId == change.opId) {
          await _checkConsent();
          await local.acknowledge(change, remote.revision);
          return false;
        }
        if (migrated || remote.revision > change.revision) {
          await _checkConsent();
          await local.acceptConflict(change, remote);
          return true;
        }
      }
      final revision = (remote?.revision ?? 0) + 1;
      try {
        await documents.writeVersionedDocument(uid, path, {
          'schemaVersion': 1,
          'ownerId': uid,
          'word': change.word,
          'payload': change.payload,
          'savedAtMs': change.savedAtMs,
          'opId': change.opId,
          'revision': revision,
        }, updateTime: current?.updateTime);
      } on SyncFailure catch (error) {
        if (const {
          'firebase_http_409',
          'firebase_http_412',
          'library_write_conflict',
        }.contains(error.code)) {
          continue;
        }
        rethrow;
      }
      await _checkConsent();
      await local.acknowledge(change, revision);
      return false;
    }
    throw const SyncFailure(
      SyncFailureKind.transient,
      'word_bank_write_conflict',
    );
  }

  WordBankChange _decode(Map<String, Object> record) {
    if (record
        case {
          'schemaVersion': 1,
          'ownerId': final String owner,
          'word': final String word,
          'payload': final String payload,
          'savedAtMs': final int savedAtMs,
          'opId': final String opId,
          'revision': final int revision,
        }
        when owner == uid &&
            word.isNotEmpty &&
            normalizeDictionaryWord(word) == word &&
            revision > 0 &&
            savedAtMs > 0) {
      if (payload.isEmpty ||
          normalizeDictionaryWord(decodeSavedWord(payload).word) == word) {
        return (
          word: word,
          payload: payload,
          savedAtMs: savedAtMs,
          revision: revision,
          opId: opId,
        );
      }
    }
    throw const FormatException('Invalid word bank record');
  }

  WordBankContextChange _decodeContext(Map<String, Object> record) {
    if (record
        case {
          'schemaVersion': 1,
          'ownerId': final String owner,
          'word': final String word,
          'contextId': final String contextId,
          'payload': final String payload,
        }
        when owner == uid &&
            normalizeDictionaryWord(word) == word &&
            WordBankRepository.contextIdForPayload(payload) == contextId) {
      return (word: word, contextId: contextId, payload: payload);
    }
    throw const FormatException('Invalid word bank context record');
  }

  Future<void> _checkConsent() async {
    if (!await consent.isCloudSyncEnabled(uid)) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'consent_required',
      );
    }
  }
}
