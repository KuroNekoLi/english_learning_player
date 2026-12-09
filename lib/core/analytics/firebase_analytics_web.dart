import 'dart:js_interop';

import 'analytics_service.dart';

@JS('elpAnalyticsLog')
external JSPromise<JSBoolean> _log(JSString event);

AnalyticsService createPlatformAnalyticsService() =>
    AnalyticsService((event) async {
      await _log(event.eventName.toJS).toDart;
    });
