import 'package:english_learning_player/core/audio/audio_engine.dart';
import 'package:english_learning_player/features/review/domain/listening_meter.dart';
import 'package:english_learning_player/features/review/domain/review_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late ListeningMeter meter;
  setUp(() => meter = ListeningMeter());
  ListeningDelta? at(
    int clock,
    int pos, {
    bool done = false,
    bool play = true,
    double speed = 1,
    String id = 'news',
  }) => meter.sample(
    PlaybackSnapshot(
      materialId: id,
      positionMs: pos,
      durationMs: 10000,
      speed: speed,
      playing: play && !done,
      processingState: done
          ? AudioProcessingState.completed
          : AudioProcessingState.ready,
    ),
    clock,
  );

  test('manual next, seek, pause and duplicate completion never fabricate progress', () {
    at(0, 0);
    at(1000, 1000);
    expect(at(1040, 0, id: 'second'), (seconds: 1, finished: false));
    at(1100, 9950, id: 'second');
    expect(at(1150, 10000, id: 'second', done: true), isNull);
    expect(at(1200, 10000, id: 'second', done: true), isNull);
    at(2000, 3000, play: false);
    expect(at(9000, 3000, play: false), isNull);
  });
  test('counts elapsed seconds at 2x and credits a whole recording once', () {
    at(0, 0, speed: 2);
    expect(at(5000, 10000, speed: 2, done: true), (seconds: 5, finished: true));
    expect(at(5010, 10000, done: true), isNull);
  });
  test('looped seconds and practice clips never count as whole articles', () {
    at(0, 0);
    at(5000, 5000);
    at(5010, 0);
    at(10010, 5000);
    at(10020, 9999);
    expect(at(10021, 10000, done: true), (seconds: 10, finished: false));
    at(12000, 0, id: 'story-15-0.2');
    expect(at(22000, 10000, id: 'story-15-0.2', done: true), (
      seconds: 10,
      finished: false,
    ));
  });
  test('all goals agree with the progress indicator', () {
    for (final minutes in [0, 1, 4, 5, 12]) {
      for (var r = 0; r <= 6; r++) {
        for (final done in [0, 1]) {
          final d = DailyHabitActivity(
            localDay: 'day',
            listeningSeconds: minutes * 60,
            reviewsDone: r,
            articlesDone: done,
          );
          expect(d.completionFraction == 1, d.goalCompleted);
        }
      }
    }
  });
}
