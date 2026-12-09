import 'package:flutter/foundation.dart';

import 'analytics_service.dart';
import 'firebase_analytics_native.dart'
    if (dart.library.js_interop) 'firebase_analytics_web.dart'
    as platform;

AnalyticsService createFirebaseAnalyticsService() {
  const project = String.fromEnvironment('ELP_FIREBASE_PROJECT');
  const emulator = String.fromEnvironment('ELP_FIREBASE_EMULATOR_HOST');
  const enabled = bool.fromEnvironment(
    'ELP_ANALYTICS_ENABLED',
    defaultValue: true,
  );
  if (!kReleaseMode ||
      !enabled ||
      project != 'english-learning-player-auth' ||
      emulator.isNotEmpty) {
    return AnalyticsService((_) async {});
  }
  return platform.createPlatformAnalyticsService();
}
