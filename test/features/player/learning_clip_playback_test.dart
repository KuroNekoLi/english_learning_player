import 'package:english_learning_player/core/audio/audio_engine.dart';
import 'package:english_learning_player/core/audio/just_audio_adapter.dart';

import '../../fakes/fake_audio_player_port.dart';

import 'package:english_learning_player/features/player/services/learning_clip_playback.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../fakes/fake_audio_engine.dart';

void main() {
  late FakeAudioEngine audio;
  late LearningClipPlayback clip;
  late Uri uri;
  late bool current;
  late List<bool> suspension;
  setUp(() async {
    uri = Uri.parse('file:///synthetic.m4a');
    audio = FakeAudioEngine({uri: 10000});
    clip = LearningClipPlayback(audio);
    current = true;
    suspension = [];
    await audio.load(MediaSource(materialId: 'm', uri: uri));
  });
  tearDown(() async {
    await clip.stop(resumePlaying: false);
    await audio.dispose();
  });
  Future<void> flush() => Future<void>.delayed(Duration.zero);
  Future<bool> play(TimeRange range) =>
      clip.play(range, isCurrent: () => current, suspend: suspension.add);
  test('original sentence playback after media completion keeps 12.68 second range', () async {
    final port = FakeAudioPlayerPort()
      ..loadHandler = (_) async => const Duration(milliseconds: 330327);
    final engine = JustAudioAdapter(player: port);
    final preview = LearningClipPlayback(engine);
    addTearDown(engine.dispose);
    await engine.load(MediaSource(materialId: 'm', uri: uri));
    await engine.play();
    port.completePlayback();
    await flush();
    expect(engine.snapshot.processingState, AudioProcessingState.completed);
    final task = preview.play(
      TimeRange(12440, 25120),
      isCurrent: () => true,
      suspend: (_) {},
    );
    await flush();
    expect(preview.active, isTrue);
    expect(engine.snapshot.positionMs, 12440);
    expect(engine.snapshot.playing, isTrue);
    port.advanceTo(13440);
    await flush();
    expect(preview.active, isTrue);
    port.advanceTo(25119);
    await flush();
    expect(preview.active, isTrue);
    port.advanceTo(25120);
    expect(await task, isTrue);
    expect(engine.snapshot.positionMs, 330327);
    expect(engine.snapshot.playing, isFalse);
  });

  test('T-LC-05 real adapter restores loop before original position', () async {
    final port = FakeAudioPlayerPort();
    final engine = JustAudioAdapter(player: port);
    final preview = LearningClipPlayback(engine);
    addTearDown(engine.dispose);
    await engine.load(MediaSource(materialId: 'm', uri: uri));
    await engine.setSentenceLoop(TimeRange(1000, 2000));
    await engine.seekTo(const Duration(milliseconds: 1500));
    await engine.setSpeed(1.25);
    await engine.play();
    final task = preview.play(
      TimeRange(3000, 6000),
      isCurrent: () => true,
      suspend: (_) {},
    );
    await flush();
    expect(engine.snapshot.positionMs, 3000);
    expect(port.clip, isNull);
    port.advanceTo(6000);
    expect(await task, isTrue);
    expect(engine.snapshot.positionMs, 1500);
    expect(engine.snapshot.playing, isTrue);
    expect(engine.snapshot.speed, 1.25);
    expect(port.clip!.startMs, 1000);
    expect(port.clip!.endMs, 2000);
    expect(port.loopEnabled, isTrue);
  });

  test(
    'T-LC-05 preview completes and restores playing position and AB loop',
    () async {
      await audio.setSentenceLoop(TimeRange(1000, 2000));
      await audio.seekTo(const Duration(milliseconds: 1500));
      await audio.play();
      final task = play(TimeRange(3000, 6000));
      await flush();
      expect(clip.active, isTrue);
      expect(audio.snapshot.currentLoop, isNull);
      expect(audio.snapshot.positionMs, 3000);
      audio.advanceTo(6000);
      expect(await task, isTrue);
      expect(audio.snapshot.positionMs, 1500);
      expect(audio.snapshot.playing, isTrue);
      expect(audio.snapshot.currentLoop!.startMs, 1000);
      expect(audio.snapshot.currentLoop!.endMs, 2000);
      expect(suspension, [true, false]);
    },
  );
  test(
    'T-LC-05 preview completion restores paused original and clamps end',
    () async {
      await audio.seekTo(const Duration(milliseconds: 1200));
      final task = play(TimeRange(9000, 12000));
      await flush();
      audio.advanceTo(10000);
      expect(await task, isTrue);
      expect(audio.snapshot.positionMs, 1200);
      expect(audio.snapshot.playing, isFalse);
      expect(await play(TimeRange(12000, 13000)), isFalse);
    },
  );
  test(
    'T-LC-05 cancel restores position but never resumes when lifecycle exits',
    () async {
      await audio.seekTo(const Duration(milliseconds: 1900));
      await audio.play();
      final task = play(TimeRange(3000, 6000));
      await flush();
      await clip.stop(resumePlaying: false);
      expect(await task, isFalse);
      expect(audio.snapshot.positionMs, 1900);
      expect(audio.snapshot.playing, isFalse);
      expect(clip.active, isFalse);
    },
  );
  test(
    'T-LC-05 cancel during preparation and concurrent play are safe',
    () async {
      final task = play(TimeRange(3000, 6000));
      expect(await play(TimeRange(4000, 5000)), isFalse);
      await clip.stop();
      expect(await task, isFalse);
      expect(clip.active, isFalse);
      expect(audio.snapshot.positionMs, 0);
      expect(audio.snapshot.playing, isFalse);
      expect(suspension, [true, false]);
    },
  );
  test('T-LC-05 interrupted or externally paused preview does not resume original playing', () async {
    await audio.seekTo(const Duration(milliseconds: 1500));
    await audio.play();
    final task = play(TimeRange(3000, 6000));
    await flush();
    audio.interruption(began: true);
    expect(await task, isFalse);
    expect(audio.snapshot.positionMs, 1500);
    expect(audio.snapshot.playing, isFalse);
  });
  test('T-LC-05 account/material switch cannot restore stale audio', () async {
    final task = play(TimeRange(3000, 6000));
    await flush();
    current = false;
    await audio.load(MediaSource(materialId: 'next', uri: uri));
    await audio.seekTo(const Duration(milliseconds: 800));
    await clip.stop(resumePlaying: false);
    expect(await task, isFalse);
    expect(audio.snapshot.materialId, 'next');
    expect(audio.snapshot.positionMs, 800);
    expect(suspension, [true, false]);
  });
}
