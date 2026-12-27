import 'package:english_learning_player/core/audio/audio_engine.dart';
import 'package:english_learning_player/core/sync/progress_policy.dart';
import 'package:english_learning_player/features/library/domain/material_repository.dart';
import 'package:english_learning_player/features/player/services/player_session_resources.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../fakes/fake_audio_engine.dart';
import '../../fakes/fake_progress_repository.dart';

void main() {
  test(
    'playback progress pulses follow local checkpoints and priority flushes',
    () async {
      final sourceUri = Uri.parse('file:///progress-scheduler.mp3');
      final audio = FakeAudioEngine({sourceUri: 600000});
      await audio.load(MediaSource(materialId: 'lesson', uri: sourceUri));
      final repository = FakeProgressRepository();
      final resources = PlayerSessionResources();
      var clock = DateTime.utc(2026, 12, 4);
      var periodicUploads = 0;
      var priorityUploads = 0;
      await resources.startProgress(
        audio: audio,
        repository: repository,
        material: LearningMaterial(
          id: 'lesson',
          ownerId: 'owner',
          title: 'Lesson',
          audioAssetId: 'asset',
          status: MaterialStatus.localReady,
          createdAt: clock,
        ),
        isCurrent: () => true,
        onPlayback: (_) {},
        onPriorityCheckpoint: () async {
          priorityUploads++;
        },
        onPeriodicProgressSync: () async {
          periodicUploads++;
        },
        clock: () => clock,
      );

      await audio.play();
      await pumpEventQueue();
      expect(periodicUploads, 1);
      clock = clock.add(const Duration(seconds: 119));
      audio.advanceTo(119000);
      await pumpEventQueue();
      expect(repository.checkpoints, isNotEmpty);
      expect(periodicUploads, 2);

      clock = clock.add(const Duration(seconds: 1));
      audio.advanceTo(120000);
      await pumpEventQueue();
      expect(periodicUploads, 2);

      // Frequent seek while playing persists immediately but must not bypass
      // the cloud cadence with a forced commit.
      for (var i = 0; i < 10; i++) {
        await audio.seekTo(Duration(milliseconds: 121000 + i * 1000));
        await resources.savePosition(audio.snapshot);
        await pumpEventQueue();
      }
      expect(priorityUploads, 0);
      expect(periodicUploads, 12);
      await audio.pause();
      await resources.savePosition(audio.snapshot, reason: 'pause');
      await pumpEventQueue();
      expect(priorityUploads, 1);

      resources.previewSuspended = true;
      final localBeforePreview = repository.checkpoints.length;
      await audio.play();
      audio.advanceTo(150000);
      await pumpEventQueue();
      expect(repository.checkpoints, hasLength(localBeforePreview));
      expect(periodicUploads, 12);

      await resources.close(CheckpointState.paused);
      await audio.dispose();
    },
  );
}
