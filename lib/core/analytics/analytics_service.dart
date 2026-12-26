import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

enum AnalyticsEvent {
  appReady('elp_app_ready'),
  materialOpen('material_open'),
  playbackStart('playback_start'),
  cueLoopStart('cue_loop_start'),
  intensiveModeStart('intensive_mode_start'),
  subtitleToggle('subtitle_toggle'),
  vocabularySave('vocabulary_save'),
  syncComplete('sync_complete'),
  syncFailed('sync_failed'),
  guestShowcaseView('guest_showcase_view'),
  guestPlayStart('guest_play_start'),
  guestSignupPrompt('guest_signup_prompt'),
  signupComplete('signup_complete'),
  onboardingComplete('onboarding_complete'),
  dailyGoalComplete('daily_goal_complete'),
  fsrsReviewDone('fsrs_review_done'),
  shareLinkCopied('share_link_copied'),
  d1RevisitAnswered('d1_revisit_answered');

  const AnalyticsEvent(this.eventName);
  final String eventName;
}

typedef AnalyticsSink = Future<void> Function(AnalyticsEvent event);

/// Optional telemetry. Never block playback or offline work.
final class AnalyticsService {
  const AnalyticsService(this._sink);

  final AnalyticsSink _sink;

  void record(AnalyticsEvent event) => unawaited(_record(event));

  Future<void> _record(AnalyticsEvent event) async {
    try {
      await _sink(event);
    } catch (_) {
      // Analytics must never affect application behavior.
    }
  }
}

final analyticsServiceProvider = Provider<AnalyticsService>(
  (ref) => AnalyticsService((_) async {}),
);
