import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Reads a bounded byte stream and validates exact byte length and SHA-256
/// digest before returning the buffer.
Future<Uint8List> readVerifiedStream(
  Stream<List<int>> stream, {
  required String expectedSha256,
  required int expectedByteLength,
  required Never Function() onInvalid,
}) async {
  final buffer = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    if (buffer.length + chunk.length > expectedByteLength) onInvalid();
    buffer.add(chunk);
  }
  final bytes = buffer.takeBytes();
  if (bytes.length != expectedByteLength ||
      sha256.convert(bytes).toString() != expectedSha256) {
    onInvalid();
  }
  return bytes;
}

/// Verifies an already-buffered byte payload against exact byte length and
/// SHA-256 digest.
Uint8List verifyBytesDigest(
  Uint8List bytes, {
  required String expectedSha256,
  required int expectedByteLength,
  required Never Function() onInvalid,
}) {
  if (bytes.length != expectedByteLength ||
      sha256.convert(bytes).toString() != expectedSha256) {
    onInvalid();
  }
  return bytes;
}
