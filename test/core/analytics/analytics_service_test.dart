import 'package:english_learning_player/core/analytics/analytics_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('records only the declared event names', () async {
    final recorded = <AnalyticsEvent>[];
    final service = AnalyticsService((event) async {
      recorded.add(event);
    });
    for (final event in AnalyticsEvent.values) {
      service.record(event);
    }
    await Future<void>.delayed(Duration.zero);
    expect(recorded, AnalyticsEvent.values);
    expect(recorded.map((event) => event.eventName), [
      'elp_app_ready',
      'material_open',
      'playback_start',
      'cue_loop_start',
      'intensive_mode_start',
      'subtitle_toggle',
      'vocabulary_save',
      'sync_complete',
      'sync_failed',
      'guest_showcase_view',
      'guest_play_start',
      'guest_signup_prompt',
      'signup_complete',
      'onboarding_complete',
      'daily_goal_complete',
      'fsrs_review_done',
      'share_link_copied',
      'd1_revisit_answered',
    ]);
  });

  test('telemetry failure never escapes to the caller', () async {
    final service = AnalyticsService((_) async {
      throw StateError('offline');
    });
    service.record(AnalyticsEvent.appReady);
    await Future<void>.delayed(Duration.zero);
  });
}
