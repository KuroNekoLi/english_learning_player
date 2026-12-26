import 'dart:js_interop';

@JS('elpCanInstallPwa')
external JSBoolean? _canInstall();

@JS('elpTriggerInstallPwa')
external JSPromise<JSBoolean>? _triggerInstall();

bool canInstallPwa() {
  try {
    return _canInstall()?.toDart == true;
  } catch (_) {
    return false;
  }
}

Future<bool> triggerInstallPwa() async {
  try {
    final promise = _triggerInstall();
    if (promise == null) return false;
    return (await promise.toDart).toDart;
  } catch (_) {
    return false;
  }
}
