import 'dart:async';

import 'package:flutter/foundation.dart';

enum FollowMode { following, browsing }

enum FollowPolicy { manualResume, delayedResume, disabled }

enum FollowScrollStrategy { fixedAnchor, safeReadingZone }

enum FollowSuspensionReason {
  dictionary,
  contextualLearning,
  learningTab,
  textSelection,
}

/// Owns follow intent independently from temporary reading suspensions.
///
/// The controller never seeks audio. Callers decide whether an explicit
/// playback command also requests a one-shot subtitle location.
final class SubtitleFollowController extends ChangeNotifier {
  SubtitleFollowController({
    FollowPolicy policy = FollowPolicy.manualResume,
    Duration resumeDelay = const Duration(seconds: 5),
    FollowScrollStrategy scrollStrategy = FollowScrollStrategy.safeReadingZone,
  }) : this._(policy, resumeDelay, scrollStrategy);

  SubtitleFollowController._(
    this._policy,
    this._resumeDelay,
    this.scrollStrategy,
  );

  FollowPolicy _policy;
  Duration _resumeDelay;
  final FollowScrollStrategy scrollStrategy;
  FollowMode _mode = FollowMode.following;
  final Set<FollowSuspensionReason> _suspensions = {};
  Timer? _resumeTimer;
  bool _playing = false;
  bool _disposed = false;
  int _locationRequestGeneration = 0;
  int _automaticScrollCount = 0;
  double _estimatedScrollDistance = 0;

  FollowPolicy get policy => _policy;
  Duration get resumeDelay => _resumeDelay;
  int get locationRequestGeneration => _locationRequestGeneration;
  int get automaticScrollCount => _automaticScrollCount;
  double get estimatedScrollDistance => _estimatedScrollDistance;
  FollowMode get mode => _mode;
  bool get isFollowing => _mode == FollowMode.following;
  bool get isSuspended => _suspensions.isNotEmpty;
  Set<FollowSuspensionReason> get suspensionReasons =>
      Set.unmodifiable(_suspensions);
  bool get shouldAutoFollow =>
      !_disposed &&
      _policy != FollowPolicy.disabled &&
      _mode == FollowMode.following &&
      _suspensions.isEmpty;

  void configure({
    required FollowPolicy policy,
    required Duration resumeDelay,
  }) {
    if (_policy == policy && _resumeDelay == resumeDelay) return;
    _policy = policy;
    _resumeDelay = resumeDelay;
    _cancelTimer();
    notifyListeners();
  }

  void setPlaying(bool playing) {
    if (_playing == playing) return;
    _playing = playing;
    if (!playing) _cancelTimer();
  }

  void setSuspended(FollowSuspensionReason reason, bool suspended) {
    final changed = suspended
        ? _suspensions.add(reason)
        : _suspensions.remove(reason);
    if (!changed) return;
    if (suspended) _cancelTimer();
    notifyListeners();
  }

  void userStartedBrowsing() {
    _cancelTimer();
    _setMode(FollowMode.browsing);
  }

  /// Called only after both drag and ballistic scrolling have settled.
  void userScrollSettled() {
    _cancelTimer();
    if (_policy != FollowPolicy.delayedResume ||
        !_playing ||
        _suspensions.isNotEmpty ||
        _mode != FollowMode.browsing) {
      return;
    }
    _resumeTimer = Timer(_resumeDelay, () {
      _resumeTimer = null;
      if (_disposed ||
          !_playing ||
          _suspensions.isNotEmpty ||
          _mode != FollowMode.browsing ||
          _policy != FollowPolicy.delayedResume) {
        return;
      }
      _setMode(FollowMode.following);
    });
  }

  /// Explicitly restores follow intent; this does not seek or play audio.
  void resumeFollowing() {
    _cancelTimer();
    _setMode(FollowMode.following);
  }

  /// Explicit playback jumps follow the selected cue once without changing
  /// the saved policy. `disabled` therefore stays disabled for later ticks.
  void onExplicitPlaybackJump() {
    _cancelTimer();
    _setMode(FollowMode.following);
    _locationRequestGeneration++;
    notifyListeners();
  }

  /// Requests one subtitle location without changing the saved auto policy.
  void locateCurrentCue() {
    _locationRequestGeneration++;
    notifyListeners();
  }

  /// Records logical-pixel movement requested by the transcript coordinator.
  /// Long lazy-sliver re-anchors are reported as one operation; their distance
  /// is not inferred from estimated item heights.
  void recordAutomaticScroll(double estimatedDistance) {
    _automaticScrollCount++;
    _estimatedScrollDistance += estimatedDistance.abs();
  }

  /// A target/material/account change invalidates delayed work.
  void resetForNewTarget() {
    _cancelTimer();
    _suspensions.clear();
    _playing = false;
    _automaticScrollCount = 0;
    _estimatedScrollDistance = 0;
    _setMode(FollowMode.following);
  }

  void _setMode(FollowMode mode) {
    if (_mode == mode) return;
    _mode = mode;
    notifyListeners();
  }

  void _cancelTimer() {
    _resumeTimer?.cancel();
    _resumeTimer = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelTimer();
    super.dispose();
  }
}
