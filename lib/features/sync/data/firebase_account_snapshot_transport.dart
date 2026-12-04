import '../../../core/sync/sync_contracts.dart';
import '../../auth/data/firebase_identity_session.dart';
import '../domain/account_snapshot.dart';
import 'firebase_documents.dart';

final class FirestoreAccountSnapshotTransport
    implements AccountSnapshotTransport {
  const FirestoreAccountSnapshotTransport({
    required this.documents,
    required this.session,
  });

  final FirebaseDocuments documents;
  final FirebaseIdentitySession session;

  @override
  Future<AccountSnapshot> fetch(String uid) async {
    if (uid.isEmpty || session.cloudUid != uid) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'account_changed',
      );
    }
    final document = await documents.readStructuredDocument(uid, [
      'users',
      uid,
      'snapshots',
      'catalog',
    ]);
    if (document == null) {
      throw const SyncFailure(
        SyncFailureKind.transient,
        'account_snapshot_not_ready',
      );
    }
    return AccountSnapshot.fromDocument(document);
  }
}
