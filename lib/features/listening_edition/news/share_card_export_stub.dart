import 'dart:typed_data';

/// Non-web fallback: image bytes are prepared in memory and confirmed to the user.
Future<bool> saveStudyCardPng(Uint8List bytes, String filename) async => false;
