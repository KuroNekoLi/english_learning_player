import 'dart:convert';

import 'package:english_learning_player/core/diagnostics/playback_diagnostics.dart';
import 'package:english_learning_player/core/diagnostics/playback_log_store.dart';
import 'package:english_learning_player/core/audio/audio_engine.dart';
import 'package:english_learning_player/features/player/services/learning_clip_playback.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../fakes/fake_audio_engine.dart';

final class MemoryPlaybackLogStore implements PlaybackLogStore {
  String content = '';
  bool fail = false;
  @override
  Future<String> read() async => content;
  @override
  Future<void> write(String value) async {
    if (fail) throw StateError('storage failure');
    content = value;
  }
}

List<Map<String, dynamic>> rows(String text) => const LineSplitter()
    .convert(text)
    .map((s) => jsonDecode(s) as Map<String, dynamic>)
    .toList();

void main() {
  late MemoryPlaybackLogStore store;
  late PlaybackJournal journal;
  late DateTime clock;
  setUp(() {
    store = MemoryPlaybackLogStore();
    clock = DateTime.utc(2026, 12, 3, 5, 30);
    journal = PlaybackJournal(store, now: () => clock);
    PlaybackDiagnostics.installTestJournal(journal);
  });
  tearDown(() => PlaybackDiagnostics.installTestJournal(null));

  test(
    'startup stages have independent identity and redact raw error details',
    () async {
      final trace = PlaybackDiagnostics.beginStartup(
        materialId: 'fixture',
        title: 'BBC fixture',
        generation: 1,
      )!;
      expect(await trace.stage('source', () async => 7), 7);
      await expectLater(
        trace.stage<void>('load', () async {
          throw StateError('https://example.invalid/private?token=secret');
        }),
        throwsStateError,
      );
      final next = PlaybackDiagnostics.beginStartup(
        materialId: 'fixture',
        title: 'BBC fixture',
        generation: 2,
      )!;
      trace.event('late_unwanted');
      next.event('startup_ready', {'outcome': 'ready'});
      next.close();
      final data = rows(await journal.export());
      expect(
        data
            .where((r) => r['event'] == 'startup_stage_end')
            .map((r) => r['outcome']),
        ['ok', 'error'],
      );
      expect(
        data.where((r) => r['event'] == 'startup_cancelled').single['trace'],
        trace.id,
      );
      expect(
        data.where((r) => r['event'] == 'startup_ready').single['trace'],
        next.id,
      );
      expect(store.content, isNot(contains('token=secret')));
      expect(store.content, isNot(contains('late_unwanted')));
    },
  );

  test('late prewarm response retains original anonymous trace', () async {
    final first = PlaybackDiagnostics.beginPrewarm()!;
    first.event('prewarm_begin');
    first.event('prewarm_end', {'outcome': 'cancelled'});
    first.close();
    final next = PlaybackDiagnostics.beginPrewarm()!;
    next.event('prewarm_begin');
    PlaybackDiagnostics.prewarmOriginReceived(first.id, 262144);
    PlaybackDiagnostics.prefetchObservation(
      'observation-fixture',
      'stored',
      262144,
    );
    PlaybackDiagnostics.prefetchObservation(
      'observation-fixture',
      'consumed',
      262144,
    );
    next.close();
    final data = rows(await journal.export());
    final received = data.singleWhere(
      (r) => r['event'] == 'prewarm_origin_received',
    );
    expect(received['trace'], first.id);
    expect(received['bytes'], 262144);
    expect(
      data
          .where((r) => r['event'] == 'prefetch_observation')
          .map((r) => r['outcome']),
      ['stored', 'consumed'],
    );
    expect(received.containsKey('materialId'), isFalse);
  });

  test('journal survives restart, trims seven-day retention and row limit', () async {
    store.content =
        '${jsonEncode({'utc': '2026-11-20T00:00:00Z', 'event': 'expired'})}\ninvalid';
    journal = PlaybackJournal(store, maxEvents: 2, now: () => clock);
    journal.add({'event': 'first'});
    journal.add({'event': 'second'});
    journal.add({'event': 'third'});
    await journal.flush();
    expect(rows(store.content).map((r) => r['event']), ['second', 'third']);
    final restored = PlaybackJournal(store, now: () => clock);
    expect(rows(await restored.export()).length, 2);
    expect(rows(store.content).first['utc'], '2026-12-03T05:30:00.000Z');
  });
  test(
    'storage failure does not fail playback and next flush recovers',
    () async {
      store.fail = true;
      journal.add({'event': 'tap'});
      await journal.flush();
      expect(journal.persistenceFailed, isTrue);
      store.fail = false;
      await journal.flush();
      expect(journal.persistenceFailed, isFalse);
      expect(rows(store.content).single['event'], 'tap');
    },
  );
  test(
    'trace records source, sampled state, terminal reason and restore',
    () async {
      final uri = Uri.parse('file:///private/fixture.m4a');
      final audio = FakeAudioEngine({uri: 10000});
      await audio.load(MediaSource(materialId: 'material', uri: uri));
      await audio.seekTo(const Duration(milliseconds: 500));
      final clip = LearningClipPlayback(audio);
      PlaybackDiagnostics.source('material', 'native_range_cache');
      final trace = PlaybackDiagnostics.begin(
        materialId: 'material',
        title: 'BBC fixture',
        word: 'admission',
        category: 'vocabulary',
        occurrence: 0,
        surface: 'learning_notes',
      )!;
      trace.attach();
      final task = clip.play(
        TimeRange(2000, 6000),
        isCurrent: () => true,
        suspend: (_) {},
        diagnostics: trace,
      );
      await Future<void>.delayed(Duration.zero);
      PlaybackDiagnostics.eventFor('material', 'origin_response', {
        'status': 206,
      });
      audio.advanceTo(3500);
      await Future<void>.delayed(Duration.zero);
      audio.advanceTo(6000);
      expect(await task, isTrue);
      trace.close();
      final data = rows(await journal.export());
      expect(data.map((r) => r['trace']).toSet(), {trace.id});
      expect(data.first['title'], 'BBC fixture');
      expect(data.first['word'], 'admission');
      expect(data.first['source'], 'native_range_cache');
      expect(
        data.singleWhere((r) => r['event'] == 'clip_result')['reason'],
        'range_end',
      );
      expect(
        data.singleWhere((r) => r['event'] == 'after_restore')['positionMs'],
        500,
      );
      expect(data.any((r) => r['event'] == 'origin_response'), isTrue);
      expect(store.content, isNot(contains('/private/')));
      expect(store.content, isNot(contains('materialId')));
      await audio.dispose();
    },
  );
  test(
    'cancellation correlated and trace closure rejects late gateway events',
    () async {
      final uri = Uri.parse('file:///fixture.m4a');
      final audio = FakeAudioEngine({uri: 10000});
      await audio.load(MediaSource(materialId: 'm', uri: uri));
      final clip = LearningClipPlayback(audio);
      final trace = PlaybackDiagnostics.begin(
        materialId: 'm',
        title: 'BBC',
        word: 'word',
        category: 'vocabulary',
        occurrence: 0,
        surface: 'learning_notes',
      )!;
      trace.attach();
      final task = clip.play(
        TimeRange(2000, 6000),
        isCurrent: () => true,
        suspend: (_) {},
        diagnostics: trace,
      );
      await Future<void>.delayed(Duration.zero);
      PlaybackDiagnostics.eventFor('m', 'cancel_requested', {
        'reason': 'notes_refresh_or_changed',
      });
      await clip.stop(resumePlaying: false);
      expect(await task, isFalse);
      trace.close();
      PlaybackDiagnostics.eventFor('m', 'late_gateway', {});
      final data = rows(await journal.export());
      expect(
        data.singleWhere((r) => r['event'] == 'clip_result')['reason'],
        'cancelled',
      );
      expect(
        data.singleWhere((r) => r['event'] == 'cancel_requested')['reason'],
        'notes_refresh_or_changed',
      );
      expect(data.any((r) => r['event'] == 'late_gateway'), isFalse);
      await audio.dispose();
    },
  );
}
