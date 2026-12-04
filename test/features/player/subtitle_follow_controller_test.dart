import 'package:english_learning_player/features/player/subtitle_follow_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('multiple suspensions preserve browsing intent', (tester) async {
    final controller = SubtitleFollowController();
    addTearDown(controller.dispose);

    controller.userStartedBrowsing();
    controller.setSuspended(FollowSuspensionReason.dictionary, true);
    controller.setSuspended(FollowSuspensionReason.contextualLearning, true);
    controller.setSuspended(FollowSuspensionReason.dictionary, false);

    expect(controller.mode, FollowMode.browsing);
    expect(controller.isSuspended, isTrue);
    expect(controller.shouldAutoFollow, isFalse);

    controller.setSuspended(FollowSuspensionReason.contextualLearning, false);
    expect(controller.mode, FollowMode.browsing);
    expect(controller.shouldAutoFollow, isFalse);
  });

  testWidgets('delayed resume starts after settled scrolling and resets', (
    tester,
  ) async {
    final controller = SubtitleFollowController(
      policy: FollowPolicy.delayedResume,
      resumeDelay: const Duration(seconds: 3),
    );
    addTearDown(controller.dispose);
    controller.setPlaying(true);
    controller.userStartedBrowsing();

    // Time spent in the gesture does not consume the post-scroll delay.
    await tester.pump(const Duration(seconds: 2));
    expect(controller.mode, FollowMode.browsing);
    controller.userScrollSettled();
    await tester.pump(const Duration(seconds: 2));
    controller.userStartedBrowsing();
    controller.userScrollSettled();
    await tester.pump(const Duration(seconds: 2));
    expect(controller.mode, FollowMode.browsing);
    await tester.pump(const Duration(seconds: 1));
    expect(controller.mode, FollowMode.following);
  });

  testWidgets('pause and suspensions cancel delayed restoration', (
    tester,
  ) async {
    final controller = SubtitleFollowController(
      policy: FollowPolicy.delayedResume,
      resumeDelay: const Duration(seconds: 3),
    );
    addTearDown(controller.dispose);
    controller.setPlaying(true);
    controller.userStartedBrowsing();
    controller.userScrollSettled();
    controller.setSuspended(FollowSuspensionReason.learningTab, true);
    await tester.pump(const Duration(seconds: 4));
    expect(controller.mode, FollowMode.browsing);
    controller.setSuspended(FollowSuspensionReason.learningTab, false);
    controller.userScrollSettled();
    controller.setPlaying(false);
    await tester.pump(const Duration(seconds: 4));
    expect(controller.mode, FollowMode.browsing);
  });

  testWidgets('new target invalidates pending delayed restoration', (
    tester,
  ) async {
    final controller = SubtitleFollowController(
      policy: FollowPolicy.delayedResume,
      resumeDelay: const Duration(seconds: 3),
    );
    addTearDown(controller.dispose);
    controller.setPlaying(true);
    controller.userStartedBrowsing();
    controller.userScrollSettled();
    await tester.pump(const Duration(seconds: 1));

    controller.resetForNewTarget();
    expect(controller.mode, FollowMode.following);
    controller.setPlaying(true);
    controller.userStartedBrowsing();
    // A timer started on the previous material must not follow this browsing.
    await tester.pump(const Duration(seconds: 3));
    expect(controller.mode, FollowMode.browsing);
    expect(controller.policy, FollowPolicy.delayedResume);
  });

  testWidgets(
    'disabled policy allows a one-shot location without re-enabling',
    (tester) async {
      final controller = SubtitleFollowController(
        policy: FollowPolicy.disabled,
      );
      addTearDown(controller.dispose);
      controller.userStartedBrowsing();
      controller.onExplicitPlaybackJump();
      expect(controller.mode, FollowMode.following);
      expect(controller.shouldAutoFollow, isFalse);

      final before = controller.locationRequestGeneration;
      controller.locateCurrentCue();
      expect(controller.locationRequestGeneration, before + 1);
      expect(controller.policy, FollowPolicy.disabled);
      expect(controller.shouldAutoFollow, isFalse);
    },
  );
}
