import 'dart:typed_data';

final class StandaloneSubtitleFile {
  StandaloneSubtitleFile({
    required this.ownerId,
    required this.id,
    required this.bindingId,
    required this.relativePath,
    required this.sha256,
    required this.revision,
    required this.createdAtMs,
    required this.updatedAtMs,
    required List<int> originalBytes,
    this.isSource = false,
  }) : originalBytes = Uint8List.fromList(originalBytes);

  final String ownerId;
  final String id;
  final String bindingId;
  final String relativePath;
  final String sha256;
  final int revision;
  final int createdAtMs;
  final int updatedAtMs;
  final Uint8List originalBytes;
  final bool isSource;

  int get byteLength => originalBytes.length;
}
