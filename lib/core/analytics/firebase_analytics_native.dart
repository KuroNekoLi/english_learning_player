import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import 'analytics_service.dart';

AnalyticsService createPlatformAnalyticsService() {
  final expectedId = switch (defaultTargetPlatform) {
    TargetPlatform.android => '1:577523898008:android:5bfd5a24b19eecada2a2ed',
    TargetPlatform.iOS => '1:577523898008:ios:4cba1a4c3fcd636aa2a2ed',
    _ => null,
  };
  if (expectedId == null) return AnalyticsService((_) async {});
  final ready = _initialize(expectedId);
  return AnalyticsService((event) async {
    final analytics = await ready;
    await analytics?.logEvent(name: event.eventName);
  });
}

Future<FirebaseAnalytics?> _initialize(String expectedId) async {
  try {
    final app = await Firebase.initializeApp();
    if (app.options.appId != expectedId) return null;
    final analytics = FirebaseAnalytics.instanceFor(app: app);
    await analytics.setAnalyticsCollectionEnabled(true);
    return analytics;
  } catch (_) {
    // Native configuration may be absent. Keep the existing REST app usable.
    return null;
  }
}
