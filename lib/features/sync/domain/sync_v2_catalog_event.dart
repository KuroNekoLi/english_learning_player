final class SyncV2CatalogEvent {
  const SyncV2CatalogEvent({
    required this.eventId,
    required this.epoch,
    required this.sequence,
    required this.scope,
    required this.entityId,
    required this.operation,
    required this.payload,
  });

  final String eventId;
  final int epoch;
  final int sequence;
  final String scope;
  final String entityId;
  final String operation;
  final Map<String, Object?> payload;
}
