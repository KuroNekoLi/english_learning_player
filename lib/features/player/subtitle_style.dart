import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'subtitle_follow_controller.dart';

/// Device-local reading preferences, independent of the selected material.
final class SubtitleStyle {
  const SubtitleStyle({
    this.englishSize = 19,
    this.useSerif = true,
    this.compactPlayer = true,
    this.chineseSize = 15,
    this.lineHeight = 1.35,
    this.spacing = 8,
    this.translationOpacity = 1,
    this.readingWidth = 900,
    this.highlightSavedWords = true,
    this.highlightLearningContent = true,
    this.followPolicy = FollowPolicy.manualResume,
    this.followResumeDelaySeconds = 5,
  });

  final double englishSize,
      chineseSize,
      lineHeight,
      spacing,
      translationOpacity,
      readingWidth;
  final bool highlightSavedWords,
      highlightLearningContent,
      useSerif,
      compactPlayer;
  final FollowPolicy followPolicy;
  final int followResumeDelaySeconds;

  SubtitleStyle copyWith({
    double? englishSize,
    bool? useSerif,
    bool? compactPlayer,
    double? chineseSize,
    double? lineHeight,
    double? spacing,
    double? translationOpacity,
    double? readingWidth,
    bool? highlightSavedWords,
    bool? highlightLearningContent,
    FollowPolicy? followPolicy,
    int? followResumeDelaySeconds,
  }) => SubtitleStyle(
    englishSize: englishSize ?? this.englishSize,
    useSerif: useSerif ?? this.useSerif,
    compactPlayer: compactPlayer ?? this.compactPlayer,
    chineseSize: chineseSize ?? this.chineseSize,
    lineHeight: lineHeight ?? this.lineHeight,
    spacing: spacing ?? this.spacing,
    translationOpacity: translationOpacity ?? this.translationOpacity,
    readingWidth: readingWidth ?? this.readingWidth,
    highlightSavedWords: highlightSavedWords ?? this.highlightSavedWords,
    highlightLearningContent:
        highlightLearningContent ?? this.highlightLearningContent,
    followPolicy: followPolicy ?? this.followPolicy,
    followResumeDelaySeconds:
        followResumeDelaySeconds ?? this.followResumeDelaySeconds,
  );

  Map<String, Object> toJson() => {
    'englishSize': englishSize,
    'useSerif': useSerif,
    'compactPlayer': compactPlayer,
    'playerLayoutVersion': 2,
    'chineseSize': chineseSize,
    'lineHeight': lineHeight,
    'spacing': spacing,
    'translationOpacity': translationOpacity,
    'readingWidth': readingWidth,
    'highlightSavedWords': highlightSavedWords,
    'highlightLearningContent': highlightLearningContent,
    'followPolicy': followPolicy.name,
    'followResumeDelaySeconds': followResumeDelaySeconds,
  };

  factory SubtitleStyle.fromJson(Map<String, dynamic> json) {
    double read(String key, double fallback, double min, double max) {
      final value = json[key];
      return value is num && value.isFinite
          ? value.toDouble().clamp(min, max)
          : fallback;
    }

    return SubtitleStyle(
      englishSize: read('englishSize', 19, 14, 32),
      useSerif: json['useSerif'] != false,
      compactPlayer:
          json['playerLayoutVersion'] != 2 || json['compactPlayer'] != false,
      chineseSize: read('chineseSize', 15, 12, 26),
      lineHeight: read('lineHeight', 1.35, 1.2, 2),
      spacing: read('spacing', 8, 4, 32),
      translationOpacity: read('translationOpacity', 1, 0.5, 1),
      readingWidth: read('readingWidth', 900, 480, 1200),
      highlightSavedWords: json['highlightSavedWords'] != false,
      highlightLearningContent: json['highlightLearningContent'] != false,
      followPolicy: FollowPolicy.values.firstWhere(
        (policy) => policy.name == json['followPolicy'],
        orElse: () => FollowPolicy.manualResume,
      ),
      followResumeDelaySeconds: switch (json['followResumeDelaySeconds']) {
        3 => 3,
        10 => 10,
        _ => 5,
      },
    );
  }
}

const _styleKey = 'player.subtitle_style.v1';

final subtitleStyleProvider = FutureProvider<SubtitleStyle>((ref) async {
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getString(_styleKey);
  if (raw == null) return const SubtitleStyle();
  try {
    return SubtitleStyle.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  } catch (_) {
    return const SubtitleStyle();
  }
});

Future<void> saveSubtitleStyle(SubtitleStyle value) async {
  final prefs = await SharedPreferences.getInstance();
  if (!await prefs.setString(_styleKey, jsonEncode(value.toJson()))) {
    throw StateError('Unable to save subtitle style');
  }
}
