import '../../../core/sync/sync_contracts.dart';
import '../../auth/data/firebase_identity_session.dart';
import '../domain/progress_snapshot.dart';
import 'firebase_documents.dart';

final class FirebaseProgressSnapshotTransport {
  const FirebaseProgressSnapshotTransport({
    required this.documents,
    required this.session,
  });

  final FirebaseDocuments documents;
  final FirebaseIdentitySession session;

  Future<SparseProgressSnapshot> fetch(String uid) async {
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
      'progress',
    ]);
    if (document == null) {
      throw const SyncFailure(
        SyncFailureKind.transient,
        'progress_snapshot_not_ready',
      );
    }
    return SparseProgressSnapshot.fromDocument(document);
  }
}
