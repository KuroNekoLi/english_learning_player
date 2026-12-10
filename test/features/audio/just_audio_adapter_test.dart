import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:english_learning_player/core/audio/just_audio_player_port.dart';
import 'package:english_learning_player/core/audio/audio_engine.dart';
import 'package:english_learning_player/core/audio/audio_player_port.dart';
import 'package:english_learning_player/core/audio/just_audio_adapter.dart';

import '../../fakes/fake_audio_player_port.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the real just_audio port can clear a clip before its first source',
    () async {
      final backingPlayer = ja.AudioPlayer(handleInterruptions: false);
      final port = JustAudioPlayerPort(player: backingPlayer);
      addTearDown(port.dispose);
      expect(backingPlayer.audioSource, isNull);
      await port.setClip(null);
      expect(backingPlayer.audioSource, isNull);
    },
  );

  test('Android retains 30 seconds without changing forward defaults', () {
    final control =
        JustAudioPlayerPort.playbackLoadConfiguration.androidLoadControl!;
    expect(control.backBufferDuration, const Duration(seconds: 30));
    expect(control.minBufferDuration, const Duration(seconds: 50));
    expect(control.maxBufferDuration, const Duration(seconds: 50));
    expect(
      control.bufferForPlaybackDuration,
      const Duration(milliseconds: 2500),
    );
    expect(
      control.bufferForPlaybackAfterRebufferDuration,
      const Duration(seconds: 5),
    );
    expect(
      JustAudioPlayerPort.playbackLoadConfiguration.darwinLoadControl,
      isNull,
    );
  });

  group('JustAudioAdapter', () {
    late FakeAudioPlayerPort player;
    late JustAudioAdapter engine;

    setUp(() {
      player = FakeAudioPlayerPort();
      engine = JustAudioAdapter(player: player);
    });

    tearDown(() async {
      await engine.dispose();
    });

    test(
      'source replacement detaches cached backend before new load',
      () async {
        player.retainSourceUntilCleared = true;
        player.loadHandler = (uri) async =>
            Duration(seconds: uri.toString().contains('lesson-a') ? 10 : 2);
        await engine.load(_source('lesson-a'));
        await engine.play();
        await engine.seekTo(const Duration(seconds: 8));
        await engine.load(_source('lesson-b'));
        expect(engine.snapshot.materialId, 'lesson-b');
        expect(engine.snapshot.durationMs, 2000);
        expect(engine.snapshot.positionMs, 0);
        expect(player.loadedUri, _source('lesson-b').uri);
        await engine.play();
        expect(player.loadedUri, _source('lesson-b').uri);
        await engine.load(_source('lesson-a'));
        expect(engine.snapshot.durationMs, 10000);
        expect(player.loadedUri, _source('lesson-a').uri);
      },
    );

    test('failed replacement cannot resume previous media', () async {
      await engine.load(_source('lesson-a'));
      await engine.play();
      player.nextError = StateError('new source unavailable');
      await expectLater(
        engine.load(_source('lesson-b')),
        throwsA(isA<AudioEngineException>()),
      );
      expect(player.loadedUri, isNull);
      expect(engine.snapshot.playing, isFalse);
      expect(engine.snapshot.processingState, AudioProcessingState.error);
      await expectLater(engine.play(), throwsA(isA<AudioEngineException>()));
      expect(player.playing, isFalse);
    });

    test('range source stays leased until unload or replacement', () async {
      final range = _TestByteSource();
      var releases = 0;
      await engine.load(
        MediaSource(
          materialId: 'cached',
          uri: Uri.parse('https://example.test/authorized'),
          rangeSource: range,
          release: () {
            releases++;
            expect(
              player.loadedUri,
              isNot(Uri.parse('http://127.0.0.1/range-fixture')),
            );
          },
        ),
      );
      expect(player.loadedRange, same(range));
      expect(player.rangeLoads, 1);
      expect(releases, 0);
      await engine.play();
      await engine.seekTo(const Duration(seconds: 3));
      await engine.setSentenceLoop(TimeRange(2000, 4000));
      expect(player.clip?.startMs, 2000);
      expect(releases, 0);
      await engine.unload();
      expect(releases, 1);
    });

    test('failed cached load detaches before releasing the lease', () async {
      var releases = 0;
      player.nextError = StateError('fixture failure');
      await expectLater(
        engine.load(
          MediaSource(
            materialId: 'cached',
            uri: Uri.parse('https://example.test/authorized'),
            rangeSource: _TestByteSource(),
            release: () {
              expect(player.loadedRange, isNull);
              releases++;
            },
          ),
        ),
        throwsA(isA<AudioEngineException>()),
      );
      expect(releases, 1);
    });

    test(
      'unload clears the source and prevents playback until another load',
      () async {
        await engine.load(_source('old-lesson'));
        await engine.play();
        await engine.unload();
        expect(player.loadedUri, isNull);
        expect(engine.snapshot.materialId, isNull);
        expect(engine.snapshot.playing, isFalse);
        expect(engine.snapshot.processingState, AudioProcessingState.idle);
        await expectLater(engine.play(), throwsA(isA<AudioEngineException>()));
      },
    );

    test(
      'releases browser media references only after unload or replacement',
      () async {
        var released = 0;
        await engine.load(
          MediaSource(
            materialId: 'blob-one',
            uri: Uri.parse('blob:https://localhost/one'),
            release: () => released++,
          ),
        );
        expect(released, 0);
        await engine.load(
          MediaSource(
            materialId: 'blob-two',
            uri: Uri.parse('blob:https://localhost/two'),
            release: () => released++,
          ),
        );
        expect(released, 1);
        await engine.unload();
        expect(released, 2);
      },
    );

    test('T-AUDIO-01 loads media and reports source failures', () async {
      await engine.load(_source('lesson-a'));
      expect(engine.snapshot.materialId, 'lesson-a');
      expect(engine.snapshot.durationMs, 10000);
      expect(engine.snapshot.processingState, AudioProcessingState.ready);

      player.nextError = StateError('missing media');
      await expectLater(
        engine.load(_source('missing')),
        throwsA(
          isA<AudioEngineException>().having(
            (error) => error.failure,
            'failure',
            AudioFailure.sourceUnavailable,
          ),
        ),
      );
      expect(engine.snapshot.processingState, AudioProcessingState.error);
      expect(engine.snapshot.materialId, 'missing');
    });

    test('T-AUDIO-02 clamps seeks and the last queued seek wins', () async {
      await engine.load(_source('lesson-a'));
      await engine.seekTo(const Duration(milliseconds: -5));
      expect(engine.snapshot.positionMs, 0);
      await engine.seekTo(const Duration(seconds: 20));
      expect(engine.snapshot.positionMs, 10000);

      final first = engine.seekTo(const Duration(seconds: 2));
      final last = engine.seekTo(const Duration(seconds: 7));
      await Future.wait([first, last]);
      expect(engine.snapshot.positionMs, 7000);
      expect(player.position.inMilliseconds, 7000);
    });

    test(
      'T-AUDIO-03 accepts supported speed and rejects other values',
      () async {
        await engine.load(_source('lesson-a'));
        await engine.setSpeed(0.5);
        expect(engine.snapshot.speed, 0.5);
        await engine.setSpeed(2);
        expect(engine.snapshot.speed, 2);
        expect(() => engine.setSpeed(2.01), throwsArgumentError);
        expect(() => engine.setSpeed(double.nan), throwsArgumentError);
      },
    );

    test(
      'T-AUDIO-04 pause and stop are repeatable and reset position',
      () async {
        await engine.load(_source('lesson-a'));
        await engine.play();
        await engine.pause();
        await engine.pause();
        expect(engine.snapshot.playing, isFalse);
        await engine.seekTo(const Duration(seconds: 4));
        await engine.stop();
        await engine.stop();
        expect(engine.snapshot.playing, isFalse);
        expect(engine.snapshot.positionMs, 0);
      },
    );

    test(
      'T-AUDIO-05 configures a clipped loop and clears it on outside seek',
      () async {
        await engine.load(_source('lesson-a'));
        await engine.seekTo(const Duration(seconds: 3));
        await engine.play();
        final loop = TimeRange(1000, 2500);
        await engine.setSentenceLoop(loop);
        expect(engine.snapshot.currentLoop, same(loop));
        expect(player.clip, same(loop));
        expect(player.loopEnabled, isTrue);
        expect(engine.snapshot.positionMs, 1000);
        expect(engine.snapshot.playing, isTrue);

        await engine.seekTo(const Duration(seconds: 5));
        expect(engine.snapshot.currentLoop, isNull);
        expect(player.clip, isNull);
        expect(player.loopEnabled, isFalse);
        expect(engine.snapshot.positionMs, 5000);
        expect(engine.snapshot.playing, isTrue);

        await engine.setSentenceLoop(TimeRange(6000, 8000));
        await engine.setSentenceLoop(null);
        expect(engine.snapshot.currentLoop, isNull);
        expect(player.clip, isNull);
        expect(player.loopEnabled, isFalse);

        await engine.setSentenceLoop(TimeRange(1000, 2000));
        await engine.load(_source('lesson-b'));
        expect(engine.snapshot.materialId, 'lesson-b');
        expect(engine.snapshot.currentLoop, isNull);
        expect(player.clip, isNull);
        expect(player.loopEnabled, isFalse);
      },
    );

    test(
      'T-AUDIO-06 latest source wins when an earlier load is pending',
      () async {
        final firstLoad = Completer<Duration?>();
        player.loadHandler = (uri) => uri.path.endsWith('first')
            ? firstLoad.future
            : Future.value(const Duration(seconds: 4));

        final first = engine.load(_source('first'));
        final second = engine.load(_source('second'));
        firstLoad.complete(const Duration(seconds: 8));
        await expectLater(
          first,
          throwsA(
            isA<AudioEngineException>().having(
              (error) => error.failure,
              'failure',
              AudioFailure.superseded,
            ),
          ),
        );
        await second;
        expect(engine.snapshot.materialId, 'second');
        expect(engine.snapshot.durationMs, 4000);
        expect(player.loadedUri, _source('second').uri);
      },
    );

    test(
      'T-AUDIO-07 snapshots stream current and changed playback state',
      () async {
        final snapshots = <PlaybackSnapshot>[];
        final subscription = engine.snapshots.listen(snapshots.add);
        await engine.load(_source('lesson-a'));
        player.bufferTo(2500);
        player.advanceTo(1200);

        expect(snapshots.first.processingState, AudioProcessingState.idle);
        expect(engine.snapshot.positionMs, 1200);
        expect(engine.snapshot.bufferedMs, 2500);
        expect(
          snapshots.any(
            (value) => value.processingState == AudioProcessingState.loading,
          ),
          isTrue,
        );
        await subscription.cancel();
      },
    );

    test('T-AUDIO-08 interruptions pause without automatic resume', () async {
      await engine.load(_source('lesson-a'));
      await engine.play();
      player.emitInterruption(AudioPortInterruption.began);
      await Future<void>.delayed(Duration.zero);
      expect(engine.snapshot.playing, isFalse);
      expect(engine.snapshot.error?.failure, AudioFailure.interrupted);

      player.emitInterruption(AudioPortInterruption.ended);
      await Future<void>.delayed(Duration.zero);
      expect(engine.snapshot.playing, isFalse);
      expect(player.playCalls, 1);
    });

    test('disposal releases the backend and rejects later commands', () async {
      await engine.dispose();
      expect(player.disposeCalls, 1);
      expect(() => engine.play(), throwsStateError);
    });
  });
}

MediaSource _source(String id) =>
    MediaSource(materialId: id, uri: Uri.parse('file:///tmp/$id.m4a'));

final class _TestByteSource implements MediaByteSource {
  @override
  int get byteLength => 4;
  @override
  String get contentType => 'audio/mp4';
  @override
  Future<void> validate() async {}
  @override
  Stream<List<int>> read(int start, int endExclusive) async* {
    yield [1, 2, 3, 4].sublist(start, endExclusive);
  }

  @override
  Future<Uri?> fallbackUri() async => null;
}
