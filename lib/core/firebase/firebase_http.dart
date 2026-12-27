import 'firebase_http_contract.dart';
import 'firebase_http_native.dart'
    if (dart.library.js_interop) 'firebase_http_web.dart'
    as platform;

export 'firebase_http_contract.dart';

FirebaseHttp createFirebaseHttp() => platform.createFirebaseHttp();
