import '../../../core/sync/sync_contracts.dart';
import '../domain/sync_state.dart';
import 'firebase_documents.dart';

final class FirebaseSyncStateTransport implements SyncStateTransport {
  const FirebaseSyncStateTransport(this.documents);

  final FirebaseDocuments documents;

  @override
  Future<SyncState> fetch(String uid) async {
    if (documents.session.cloudUid != uid) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'account_changed',
      );
    }
    final fields = await documents.readDocument(uid, [
      'users',
      uid,
      'syncV2',
      'state',
    ]);
    if (fields == null) {
      throw const SyncFailure(
        SyncFailureKind.transient,
        'sync_state_not_ready',
      );
    }
    return SyncState.fromDocument(fields);
  }
}
