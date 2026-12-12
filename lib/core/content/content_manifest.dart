import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'content_ref.dart';

bool validContentDigest(String value) =>
    RegExp(r'^[a-f0-9]{64}$').hasMatch(value);
bool _validKey(String value) =>
    RegExp(r'^[a-z][a-z0-9_-]{0,63}$').hasMatch(value);

/// Descriptor only. The authoritative bytes remain in the artifact store.
/// A new kind (e.g. summary, quiz) requires no database column.
final class ContentArtifact {
  ContentArtifact({
    required this.slot,
    required this.kind,
    required this.sha256,
    required this.byteLength,
    required this.mediaType,
    required this.schemaVersion,
  }) {
    if (!_validKey(slot) ||
        !_validKey(kind) ||
        !validContentDigest(sha256) ||
        byteLength <= 0 ||
        schemaVersion <= 0 ||
        !RegExp(r'^[a-z0-9][a-z0-9.+-]*/[a-z0-9][a-z0-9.+-]*$')
            .hasMatch(mediaType)) {
      throw const FormatException('Invalid artifact descriptor');
    }
  }
  final String slot, kind, sha256, mediaType;
  final int byteLength, schemaVersion;
  Map<String, Object> toJson() => {
    'slot': slot,
    'kind': kind,
    'sha256': sha256,
    'byteLength': byteLength,
    'mediaType': mediaType,
    'schemaVersion': schemaVersion,
  };
  factory ContentArtifact.fromJson(Map<String, dynamic> v) => ContentArtifact(
    slot: v['slot'] as String,
    kind: v['kind'] as String,
    sha256: v['sha256'] as String,
    byteLength: v['byteLength'] as int,
    mediaType: v['mediaType'] as String,
    schemaVersion: v['schemaVersion'] as int,
  );
}

/// Immutable release descriptor; identity and artifact set are hash bound.
/// This is not a proof that the referenced bytes have been downloaded/verified.
final class ContentManifest {
  ContentManifest({
    required this.content,
    required this.title,
    required Iterable<ContentArtifact> artifacts,
  }) : artifacts = List.unmodifiable(
         artifacts.toList()..sort((a, b) => a.slot.compareTo(b.slot)),
       ) {
    if (title.trim().isEmpty ||
        title.length > 1024 ||
        this.artifacts.isEmpty ||
        this.artifacts.length > 128 ||
        this.artifacts.map((a) => a.slot).toSet().length !=
            this.artifacts.length) {
      throw const FormatException('Invalid release manifest');
    }
  }
  final ContentRef content;
  final String title;
  final List<ContentArtifact> artifacts;
  String get canonicalJson => jsonEncode({
    'schemaVersion': 1,
    'scope': content.scope.name,
    'ownerId': content.ownerId,
    'materialId': content.materialId,
    'releaseId': content.releaseId,
    'title': title,
    'artifacts': artifacts.map((a) => a.toJson()).toList(),
  });
  String get digest => sha256.convert(utf8.encode(canonicalJson)).toString();
  factory ContentManifest.fromJson(String json) {
    final v = jsonDecode(json) as Map<String, dynamic>;
    if (v['schemaVersion'] != 1) {
      throw const FormatException('Unsupported manifest');
    }
    final material = v['materialId'] as String,
        release = v['releaseId'] as String;
    final ref = switch (v['scope']) {
      'platform' when v['ownerId'] == null => ContentRef.platform(
        materialId: material,
        releaseId: release,
      ),
      'private' => ContentRef.private(
        ownerId: v['ownerId'] as String,
        materialId: material,
        releaseId: release,
      ),
      _ => throw const FormatException('Invalid content scope'),
    };
    return ContentManifest(
      content: ref,
      title: v['title'] as String,
      artifacts: (v['artifacts'] as List).map(
        (a) => ContentArtifact.fromJson(a as Map<String, dynamic>),
      ),
    );
  }
}
