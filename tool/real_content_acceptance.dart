// Opt-in, isolated native acceptance entry point. Never launch the normal
// auth/library entry point, connect Firebase, or read the real profile DB.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:english_learning_player/core/audio/audio_engine_provider.dart';
import 'package:english_learning_player/features/player/player_view_model.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:english_learning_player/core/audio/just_audio_adapter.dart';
import 'package:english_learning_player/core/audio/audio_media_session_port.dart';
import 'package:english_learning_player/core/audio/audio_media_session_provider.dart';
import 'package:english_learning_player/core/db/account_database_service.dart';
import 'package:english_learning_player/core/account/account_scope_providers.dart';
import 'package:english_learning_player/core/account/account_scope.dart';
import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:english_learning_player/core/files/app_media_store.dart';
import 'package:english_learning_player/core/platform/folder_access_gateway.dart';
import 'package:english_learning_player/features/dictionary/data/dictionary_repository.dart';
import 'package:english_learning_player/features/dictionary/domain/word.dart';
import 'package:english_learning_player/features/dictionary/dictionary_dependencies.dart';
import 'package:english_learning_player/features/learning_content/data/sqlite_learning_content_repository.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_notes.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_playback_index.dart';
import 'package:english_learning_player/features/learning_content/services/learning_sidecar_importer.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
import 'package:english_learning_player/features/library/services/audio_import_service.dart';
import 'package:english_learning_player/features/library/services/folder_import_reconciler.dart';
import 'package:english_learning_player/features/player/player_page.dart';
import 'package:english_learning_player/features/player/services/material_playback_loader.dart';
import 'package:english_learning_player/features/subtitles/services/subtitle_import_service.dart';
import 'package:english_learning_player/features/player/subtitle_style.dart';

void require(bool condition, String code) {
  if (!condition) throw StateError(code);
}

final class PilotGateway implements FolderAccessGateway {
  PilotGateway(this.inventory, this.staging);
  final Directory inventory, staging;
  @override
  Future<FolderHandle?> pickFolder(String bindingId) async =>
      (bindingId: bindingId, displayLabel: 'Isolated pilot');
  @override
  Future<GrantStatus> restoreGrant(String bindingId) async => GrantStatus.valid;
  @override
  Future<List<FolderEntry>> scan(String bindingId) async => [
    for (final f
        in inventory
            .listSync(recursive: true, followLinks: false)
            .whereType<File>())
      (
        relativePath: p.relative(f.path, from: inventory.path),
        status: FolderEntryStatus.available,
        byteLength: f.lengthSync(),
        modifiedAt: f.lastModifiedSync(),
      ),
  ];
  @override
  Stream<void> watch(String bindingId) => const Stream.empty();
  @override
  Future<Uri> stageFile(String bindingId, String relativePath) async {
    final source = p.normalize(p.join(inventory.path, relativePath));
    require(p.isWithin(inventory.path, source), 'unsafePath');
    final staged = File(
      p.join(
        staging.path,
        '${DateTime.now().microsecondsSinceEpoch}-${p.basename(source)}',
      ),
    );
    await File(source).copy(staged.path);
    return staged.uri;
  }

  @override
  Future<void> disconnect(String bindingId) async {}
}

class PilotDictionary implements DictionaryRepository {
  PilotDictionary(this.words);
  final Map<String, Word> words;
  @override
  Future<Word> lookupWord(String word) async =>
      words[normalizeDictionaryWord(word)] ??
      (throw StateError('No offline acceptance fixture'));
}

/// Captures only the isolated Flutter surface, never the macOS desktop.
class PilotMonitor extends ConsumerStatefulWidget {
  const PilotMonitor({super.key, required this.root, required this.child});
  final Directory root;
  final Widget child;
  @override
  ConsumerState<PilotMonitor> createState() => _PilotMonitorState();
}

class _PilotMonitorState extends ConsumerState<PilotMonitor> {
  final _boundary = GlobalKey();
  Timer? _timer;
  bool _busy = false;
  String? _lastEvent;
  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(
      const Duration(milliseconds: 700),
      (_) => unawaited(_capture()),
    );
  }

  Future<void> _capture() async {
    if (!mounted || _busy) return;
    _busy = true;
    try {
      final object = _boundary.currentContext?.findRenderObject();
      if (object is RenderRepaintBoundary && !object.debugNeedsPaint) {
        final image = await object.toImage(pixelRatio: 1);
        try {
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          if (data != null) {
            final tmp = File(p.join(widget.root.path, 'app-surface.tmp'));
            await tmp.writeAsBytes(data.buffer.asUint8List(), flush: true);
            await tmp.rename(p.join(widget.root.path, 'app-surface.png'));
          }
        } finally {
          image.dispose();
        }
      }
      if (!mounted) return;
      final v = ref.read(playerViewModelProvider);
      final audio = ref.read(audioEngineProvider).snapshot;
      final state = {
        'at': DateTime.now().toIso8601String(),
        'status': v.status.name,
        'materialId': v.material?.id,
        'clipKey': v.learningClipKey,
        'positionMs': audio.positionMs,
        'durationMs': audio.durationMs,
        'playing': audio.playing,
        'processingState': audio.processingState.name,
        'loopStart': audio.currentLoop?.startMs,
        'loopEnd': audio.currentLoop?.endMs,
        'error': v.errorMessage,
      };
      await File(p.join(widget.root.path, 'player-state.json'))
          .writeAsString(jsonEncode(state), flush: true);
      final event = jsonEncode([
        v.status.name,
        v.material?.id,
        v.learningClipKey,
        audio.playing,
        audio.currentLoop?.startMs,
        audio.currentLoop?.endMs,
        audio.processingState.name,
      ]);
      if (event != _lastEvent) {
        _lastEvent = event;
        await File(p.join(widget.root.path, 'player-events.jsonl'))
            .writeAsString(
              '${jsonEncode(state)}\n',
              mode: FileMode.append,
              flush: true,
            );
      }
    } catch (_) {
      // Diagnostics do not affect playback.
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(playerViewModelProvider.select((s) => s.status));
    return RepaintBoundary(key: _boundary, child: widget.child);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Keep Flutter semantics available for the scoped AX acceptance driver.
  RendererBinding.instance.ensureSemantics();
  SharedPreferences.setPrefix('wp3271_acceptance.');
  const path = String.fromEnvironment('ELP_PILOT_ROOT');
  require(path.isNotEmpty, 'ELP_PILOT_ROOT missing');
  final root = Directory(path);
  require(
    p.basename(root.path).startsWith('wp3271-isolated-'),
    'invalid isolated root',
  );
  final output = File(p.join(root.path, 'acceptance-report.json'));
  try {
    final run = await root.createTemp('run-');
    final original = Directory(p.join(root.path, 'inventory'));
    final input = Directory(p.join(run.path, 'inventory'))..createSync();
    for (final f
        in original
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()) {
      final dest = File(
        p.join(input.path, p.relative(f.path, from: original.path)),
      );
      dest.parent.createSync(recursive: true);
      await f.copy(dest.path);
    }
    final staging = Directory(p.join(run.path, 'staging'))..createSync();
    final storage = AccountDatabaseService(supportDirectory: run);
    final scope = AccountScope('isolated-real-content-pilot');
    final db = await storage.open(scope);
    final materials = SqliteMaterialRepository(scope: scope, database: db);
    final learning = SqliteLearningContentRepository(
      scope: scope,
      database: db,
    );
    final media = AppMediaStore(storage: storage, scope: scope);
    final reconciler = FolderImportReconciler(
      gateway: PilotGateway(input, staging),
      repository: materials,
      materials: materials,
      audioImporter: AudioImportService(
        repository: materials,
        mediaStore: media,
      ),
      subtitleImporter: SubtitleImportService(repository: materials),
      standaloneSubtitles: materials,
      ownerId: scope.ownerId,
      learningImporter: LearningSidecarImporter(learning),
      bindingId: 'pilot-only',
      playlistTitle: 'Pilot',
    );
    final first = await reconciler.reconcile();
    final initial = await materials.listMaterials();
    require(
      first.importedAudio == 10 &&
          first.importedLearning == 10 &&
          first.learningFailures == 0 &&
          first.failures == 0 &&
          initial.length == 10,
      'firstImport audio=${first.importedAudio}, subtitles=${first.importedSubtitles}, learning=${first.importedLearning}, failures=${first.failures}/${first.learningFailures}, unmatched=${first.unmatchedLearning}',
    );
    final oldIds = <String, String>{};
    for (final m in initial) {
      final snap = await learning.current(m.id);
      require(
        snap?.canLocate == true && snap!.validated!.items.length == 10,
        'initialSnapshot',
      );
      oldIds[m.id] = snap!.revision.documentId;
    }
    // Replace isolated source copies only. Production source files untouched.
    for (final f in Directory(
      p.join(root.path, 'revised'),
    ).listSync(recursive: true).whereType<File>()) {
      final relative = p.relative(f.path, from: p.join(root.path, 'revised'));
      await f.copy(p.join(input.path, relative));
    }
    final update = await reconciler.reconcile();
    final current = await materials.listMaterials();
    require(
      update.learningFailures == 0 &&
          update.importedLearning == 10 &&
          current.length == 10,
      'revisionImport',
    );
    final check = await reconciler.reconcile();
    require(
      check.learningFailures == 0 && check.importedLearning == 10,
      'idempotentScan',
    );
    final report = <Map<String, Object?>>[];
    final dictionary = <String, Word>{};
    final loader = MaterialPlaybackService(
      repository: materials,
      storage: media,
      scope: scope,
    );
    final native = JustAudioAdapter();
    for (final m in current) {
      final snap = (await learning.current(m.id))!;
      final history = await learning.history(m.id);
      require(
        snap.canLocate &&
            history.length == 2 &&
            history.any((r) => r.documentId == oldIds[m.id]) &&
            snap.revision.documentId != oldIds[m.id],
        'history',
      );
      final notes = projectLearningNotes(
        snapshot: snap,
        materialTitle: m.title,
        history: history,
        pendingCount: await learning.pendingCount(m.id),
      );
      require(
        notes.isCurrent &&
            notes.notes.length == 11 &&
            LearningNotesCategory.values.every(
              (c) => notes.filter(c).isNotEmpty,
            ),
        'notesProjection',
      );
      final bundle = await loader.load(m);
      final index = LearningPlaybackIndex.build(
        snap,
        bundle.englishTrack!,
        bundle.chineseTrack,
      );
      require(index != null, 'index');
      var highlights = 0;
      for (final cue in bundle.englishTrack!.cues) {
        final display = CueDisplayText(cue.text).text;
        highlights += index!.highlights(cue.id, display).length;
      }
      require(highlights > 0, 'highlights');
      await native.load(bundle.source);
      final duration = native.snapshot.durationMs;
      require(
        duration != null && duration > 0 && native.snapshot.materialId == m.id,
        'nativeDuration',
      );
      var contexts = 0, clamped = 0, crossCue = 0;
      for (final note in notes.notes) {
        for (final ctx in note.contexts) {
          require(
            ctx.originalContext != null &&
                ctx.cueIds.isNotEmpty &&
                ctx.translations.isNotEmpty,
            'context',
          );
          final c = ctx.originalContext!;
          require(
            c.startMs >= 0 && c.startMs < c.endMs && c.startMs < duration!,
            'clipBounds',
          );
          if (c.endMs > duration!) clamped++;
          if (ctx.cueIds.length > 1) crossCue++;
          contexts++;
        }
        if (note.lemma case final lemma?) {
          final word = normalizeDictionaryWord(lemma);
          if (word.isNotEmpty) {
            dictionary[word] = Word(
              word: word,
              pronunciations: const WordPronunciations(),
              entries: [
                WordEntry(
                  partOfSpeech: note.partOfSpeech ?? '',
                  definitions: [
                    WordDefinition(
                      enDefinition: note.sense ?? '',
                      zhDefinition: note.meaning,
                      examples: [
                        for (final e in note.examples)
                          WordExample(text: e.english),
                      ],
                    ),
                  ],
                ),
              ],
            );
          }
        }
      }
      report.add({
        'materialId': m.id,
        'title': m.title,
        'notes': notes.notes.length,
        'contexts': contexts,
        'highlights': highlights,
        'crossCueOccurrences': crossCue,
        'durationMs': duration,
        'clipClampNeeded': clamped,
        'revisions': history.length,
      });
      await native.unload();
    }
    await native.dispose();

    final result = {
      'status': 'ready',
      'initialAudio': first.importedAudio,
      'initialSubtitles': first.importedSubtitles,
      'initialLearning': first.importedLearning,
      'revisedLearning': update.importedLearning,
      'revisionScan': check.importedLearning,
      'materialCount': current.length,
      'items': report.fold<int>(0, (a, b) => a + (b['notes'] as int)),
      'contexts': report.fold<int>(0, (a, b) => a + (b['contexts'] as int)),
      'materials': report,
      'dictionary':
          'local test definitions; real lookup UI and word bank; no network',
    };
    await output.writeAsString(
      const JsonEncoder.withIndent('  ').convert(result),
      flush: true,
    );
    runApp(
      ProviderScope(
        overrides: [
          accountScopeProvider.overrideWithValue(scope),
          accountDatabaseServiceProvider.overrideWith((ref) async => storage),
          localDatabaseProvider.overrideWith((ref) async => db),
          audioMediaSessionProvider.overrideWith(
            (ref) async => const NoopAudioMediaSession(),
          ),
          dictionaryRepositoryProvider.overrideWith(
            (ref) async => PilotDictionary(dictionary),
          ),
          subtitleStyleProvider.overrideWith(
            (ref) async => const SubtitleStyle(),
          ),
        ],
        child: PilotMonitor(
          root: root,
          child: MaterialApp(
            title: 'WP-32.7.1 Isolated Pilot',
            theme: EditorialTheme.light,
            darkTheme: EditorialTheme.dark,
            home: Scaffold(
              appBar: AppBar(title: const Text('WP-32.7.1 · 隔離驗收')),
              body: ListView(
                children: [
                  const ListTile(
                    title: Text('10 份真實教材 · 110 項學習重點'),
                    subtitle: Text('本機測試資料庫，無 Firebase；字典使用離線驗收資料'),
                  ),
                  for (final m in current)
                    Builder(
                      builder: (context) => ListTile(
                        title: Text(m.title),
                        subtitle: const Text('11 學習重點 · 2 版本'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => PlayerPage(material: m),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  } catch (e, st) {
    await output.writeAsString(
      jsonEncode({
        'status': 'failed',
        'error': e.toString(),
        'stack': st.toString(),
      }),
      flush: true,
    );
    runApp(
      MaterialApp(
        home: Scaffold(body: Center(child: Text('Pilot failed: $e'))),
      ),
    );
  }
}
