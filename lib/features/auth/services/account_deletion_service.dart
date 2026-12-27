import 'dart:convert';

import '../../../core/firebase/firebase_endpoint.dart';
import '../data/firebase_identity_session.dart';

/// Calls the server-side `deleteUserAccountData` Cloud Function to permanently
/// erase the caller's personal Firestore subtree, Storage objects, and Auth ID.
Future<void> executeAccountDeletion({
  required FirebaseEndpoint endpoint,
  required FirebaseHttp http,
  required FirebaseIdentitySession session,
  required String uid,
}) async {
  final res = await http.send(
    'POST',
    endpoint.deleteUserAccountFunction,
    authorization: () async => 'Bearer ${await session.tokenFor(uid)}',
    contentType: 'application/json',
    bytes: utf8.encode(
      jsonEncode({
        'data': {'confirmPhrase': 'DELETE_MY_ACCOUNT'},
      }),
    ),
  );
  await http.requireSuccess(res);
}
