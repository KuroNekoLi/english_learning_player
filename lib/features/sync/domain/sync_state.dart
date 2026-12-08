import '../../../core/sync/sync_contracts.dart';

final class SyncState {
  const SyncState({
    required this.epoch,
    required this.catalogRevision,
    required this.progressRevision,
    required this.wordBankRevision,
    required this.catalogReady,
    required this.progressReady,
    this.wordBankReady = false,
  });

  final int epoch;
  final int catalogRevision;
  final int progressRevision;
  final int wordBankRevision;
  final bool catalogReady;
  final bool progressReady;
  final bool wordBankReady;

  factory SyncState.fromDocument(Map<String, Object> document) {
    final epoch = document['epoch'];
    final catalog = document['catalogRevision'];
    final progress = document['progressRevision'];
    // Legacy clients read wordBankRevision (kept unchanged). V2 clients
    // prefer the additive revision; absence is compatible with older servers.
    final wordBank =
        document['wordBankV2Revision'] ?? document['wordBankRevision'];
    final catalogReady = document['catalogReady'];
    final progressReady = document['progressReady'];
    final wordBankReady = document['wordBankReady'] ?? false;
    if (epoch is! int ||
        epoch < 1 ||
        catalog is! int ||
        catalog < 0 ||
        progress is! int ||
        progress < 0 ||
        wordBank is! int ||
        wordBank < 0 ||
        catalogReady is! bool ||
        progressReady is! bool ||
        wordBankReady is! bool) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_sync_state',
      );
    }
    return SyncState(
      epoch: epoch,
      catalogRevision: catalog,
      progressRevision: progress,
      wordBankRevision: wordBank,
      catalogReady: catalogReady,
      progressReady: progressReady,
      wordBankReady: wordBankReady,
    );
  }
}

abstract interface class SyncStateTransport {
  Future<SyncState> fetch(String uid);
}
