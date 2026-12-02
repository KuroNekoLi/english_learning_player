import 'dart:js_interop';

import 'engine.dart';

@JS('kitInput')
external JSString get kitInput;
@JS('kitOutput')
external set kitOutput(JSString value);

void main() {
  kitOutput = runKitJson(kitInput.toDart).toJS;
}
