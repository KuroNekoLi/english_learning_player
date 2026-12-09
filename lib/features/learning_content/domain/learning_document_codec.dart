import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'learning_document.dart';
import 'learning_source.dart';

Object? canonicalLearningValue(Object? value) {
  if (value is Map<String, Object?>) {
    final keys = value.keys.toList()..sort();
    return {for (final key in keys) key: canonicalLearningValue(value[key])};
  }
  if (value is List<Object?>) return value.map(canonicalLearningValue).toList();
  return value;
}

String canonicalLearningDocumentId(LearningJson payload) =>
    learningHash(['learning-document-v1', canonicalLearningValue(payload)]);

/// Legacy publishers stored pretty-printed JSON but used the canonical ID.
/// Verify the original immutable bytes first; never repair semantic content.
List<int> normalizeVerifiedLearningBytes(
  List<int> bytes, {
  required String documentId,
  required String sha256Digest,
  required int byteLength,
}) {
  if (byteLength <= 0 ||
      byteLength > maxLearningBytes ||
      bytes.length != byteLength ||
      sha256.convert(bytes).toString() != sha256Digest) {
    throw const LearningValidationException('remoteBlobMismatch', 'document');
  }
  final payload = const LearningContentValidator().decode(bytes);
  if (canonicalLearningDocumentId(payload) != documentId) {
    throw const LearningValidationException('documentIdMismatch', 'document');
  }
  return utf8.encode(jsonEncode(canonicalLearningValue(payload)));
}
