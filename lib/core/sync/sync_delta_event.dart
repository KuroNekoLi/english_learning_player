import 'dart:convert';

final class SyncDeltaScope {
  const SyncDeltaScope({
    required this.projectId,
    required this.localUid,
    required this.cloudOwnerUid,
    required this.entityScope,
    this.protocolVersion = 1,
  });

  final String projectId;
  final String localUid;
  final String cloudOwnerUid;
  final String entityScope;
  final int protocolVersion;

  void validate() {
    if ([
          projectId,
          localUid,
          cloudOwnerUid,
          entityScope,
        ].any((value) => value.trim().isEmpty) ||
        protocolVersion < 1) {
      throw ArgumentError('Invalid incremental sync scope.');
    }
  }
}

/// Opaque position in the ordered Firestore journal. Keep the server timestamp
/// string intact (including fractional seconds) for REST cursor construction.
final class SyncDeltaPosition {
  const SyncDeltaPosition({
    required this.createdAt,
    required this.documentName,
  });

  final String createdAt;
  final String documentName;

  @override
  bool operator ==(Object other) =>
      other is SyncDeltaPosition &&
      other.createdAt == createdAt &&
      other.documentName == documentName;

  @override
  int get hashCode => Object.hash(createdAt, documentName);
}

/// Privacy-minimized invalidation event. It deliberately contains no document
/// body, subtitle text, credentials, or Storage URL.
final class SyncDeltaEvent {
  const SyncDeltaEvent({
    required this.eventId,
    required this.entityScope,
    required this.entityId,
    required this.operation,
    required this.position,
    required this.documentName,
    this.materialId,
    this.sourceUpdateTime,
  });

  final String eventId;
  final String entityScope;
  final String entityId;
  final String operation;
  final SyncDeltaPosition position;
  final String documentName;
  final String? materialId;
  final String? sourceUpdateTime;

  Map<String, Object?> toJson() => {
    'eventId': eventId,
    'entityScope': entityScope,
    'entityId': entityId,
    'operation': operation,
    'createdAt': position.createdAt,
    'documentName': documentName,
    if (materialId != null) 'materialId': materialId,
    if (sourceUpdateTime != null) 'sourceUpdateTime': sourceUpdateTime,
  };

  String encode() => jsonEncode(toJson());

  @override
  bool operator ==(Object other) =>
      other is SyncDeltaEvent &&
      other.eventId == eventId &&
      other.entityScope == entityScope &&
      other.entityId == entityId &&
      other.operation == operation &&
      other.position == position &&
      other.documentName == documentName &&
      other.materialId == materialId &&
      other.sourceUpdateTime == sourceUpdateTime;

  @override
  int get hashCode => Object.hash(
    eventId,
    entityScope,
    entityId,
    operation,
    position,
    documentName,
    materialId,
    sourceUpdateTime,
  );

  static SyncDeltaEvent decode(String value) {
    final json = jsonDecode(value);
    if (json is! Map<String, dynamic>) {
      throw const FormatException('Invalid sync delta event.');
    }
    String requiredString(String key) {
      final item = json[key];
      if (item is! String || item.isEmpty) {
        throw FormatException('Invalid sync delta event field: $key.');
      }
      return item;
    }

    final operation = requiredString('operation');
    if (!const {'create', 'update', 'delete'}.contains(operation)) {
      throw const FormatException('Invalid sync delta operation.');
    }
    return SyncDeltaEvent(
      eventId: requiredString('eventId'),
      entityScope: requiredString('entityScope'),
      entityId: requiredString('entityId'),
      operation: operation,
      position: SyncDeltaPosition(
        createdAt: requiredString('createdAt'),
        documentName: requiredString('documentName'),
      ),
      documentName: requiredString('documentName'),
      materialId: json['materialId'] as String?,
      sourceUpdateTime: json['sourceUpdateTime'] as String?,
    );
  }
}
