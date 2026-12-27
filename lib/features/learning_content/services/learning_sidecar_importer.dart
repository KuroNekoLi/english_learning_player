import 'dart:typed_data';

import '../domain/learning_document.dart';
import '../domain/learning_content_repository.dart';

typedef LearningSidecarTarget = ({String materialId, String mediaPath});

bool isLearningSidecar(String name) =>
    name.toLowerCase().endsWith('.learning.json');

String _sidecarStem(String path) =>
    path.substring(0, path.length - '.learning.json'.length).toLowerCase();

String _mediaStem(String path) {
  final dot = path.lastIndexOf('.');
  return (dot < 0 ? path : path.substring(0, dot)).toLowerCase();
}

/// Exact relative path (or picker basename) pairing; never use substring
/// matches. Filename only selects a candidate: Repository verifies its source.
String? matchLearningSidecar(
  String path,
  Iterable<LearningSidecarTarget> targets,
) {
  if (!isLearningSidecar(path)) return null;
  final matching = targets
      .where((t) => _mediaStem(t.mediaPath) == _sidecarStem(path))
      .toList();
  return matching.length == 1 ? matching.single.materialId : null;
}

final class LearningSidecarImporter {
  const LearningSidecarImporter(this.repository);
  final LearningContentRepository repository;

  Future<LearningRevision> importForMaterial({
    required String materialId,
    required String sourceName,
    required Stream<List<int>> bytes,
    int? byteLength,
  }) async {
    if (!isLearningSidecar(sourceName)) {
      throw const FormatException('Expected .learning.json');
    }
    if (byteLength != null &&
        (byteLength <= 0 || byteLength > maxLearningBytes)) {
      throw const LearningValidationException('payloadLimit', 'document');
    }
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in bytes) {
      if (buffer.length + chunk.length > maxLearningBytes) {
        throw const LearningValidationException('payloadLimit', 'document');
      }
      buffer.add(chunk);
    }
    if (byteLength != null && buffer.length != byteLength) {
      throw const LearningValidationException(
        'sourceLengthMismatch',
        'document',
      );
    }
    return repository.publish(materialId, buffer.takeBytes());
  }
}
