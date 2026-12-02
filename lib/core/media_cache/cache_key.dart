import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Identity is independent of a short-lived playback URL.
final class CacheKey {
  CacheKey({
    required String profileId,
    required String cloudUid,
    required String materialId,
    required String mediaSha256,
  }) : scope = scopeFor(profileId),
       material = _hash([profileId, cloudUid, materialId]),
       version = mediaSha256,
       value = _hash([1, profileId, cloudUid, materialId, mediaSha256]) {
    if ([profileId, cloudUid, materialId].any((v) => v.trim().isEmpty) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(mediaSha256)) {
      throw ArgumentError('Invalid media cache identity');
    }
  }

  CacheKey.restore({
    required this.scope,
    required this.material,
    required this.version,
    required this.value,
  }) {
    if ([
      scope,
      material,
      version,
      value,
    ].any((v) => !RegExp(r'^[a-f0-9]{64}$').hasMatch(v))) {
      throw const FormatException('Invalid persisted cache identity');
    }
  }

  final String scope;
  final String material;
  final String version;
  final String value;

  static String scopeFor(String profileId) => _hash([profileId]);
  static String _hash(List<Object> values) =>
      sha256.convert(utf8.encode(jsonEncode(values))).toString();

  @override
  bool operator ==(Object other) =>
      other is CacheKey &&
      value == other.value &&
      scope == other.scope &&
      material == other.material &&
      version == other.version;
  @override
  int get hashCode => Object.hash(value, scope, material, version);
}
