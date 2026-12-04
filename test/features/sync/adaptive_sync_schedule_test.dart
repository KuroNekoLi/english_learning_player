import 'package:english_learning_player/features/sync/services/adaptive_sync_schedule.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('pending local work stays prompt while idle polling backs off', () {
    expect(
      AdaptiveSyncSchedule.queueDelay(idlePolls: 20, hasPendingWork: true),
      const Duration(seconds: 5),
    );
    expect(
      AdaptiveSyncSchedule.queueDelay(idlePolls: 0, hasPendingWork: false),
      const Duration(seconds: 15),
    );
    expect(
      AdaptiveSyncSchedule.queueDelay(idlePolls: 20, hasPendingWork: false),
      const Duration(seconds: 300),
    );
  });

  test('catalog reconciliation backs off and jitter is bounded', () {
    expect(
      AdaptiveSyncSchedule.catalogInterval(idlePolls: 0),
      const Duration(minutes: 2),
    );
    expect(
      AdaptiveSyncSchedule.catalogInterval(idlePolls: 9),
      const Duration(minutes: 15),
    );
    expect(
      AdaptiveSyncSchedule.queueDelay(
        idlePolls: 0,
        hasPendingWork: false,
        jitter: 5,
      ),
      const Duration(milliseconds: 18750),
    );
  });
}
