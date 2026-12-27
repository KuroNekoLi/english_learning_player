import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'data/firebase_account_session.dart';
import 'data/firebase_credential_store.dart';
import '../../core/firebase/firebase_endpoint.dart';
import 'platform_social_sign_in.dart';
import 'social_sign_in.dart';

final firebaseEndpointProvider = Provider<FirebaseEndpoint?>(
  (ref) => FirebaseEndpoint.fromEnvironment(),
);

final firebaseHttpProvider = Provider<FirebaseHttp>((ref) {
  final client = createFirebaseHttp();
  ref.onDispose(client.close);
  return client;
});

final firebaseCredentialStoreProvider = Provider<FirebaseCredentialStore>(
  (ref) => MemoryFirebaseCredentialStore(),
);

final firebaseAuthSessionProvider = Provider<FirebaseAccountSession?>((ref) {
  final endpoint = ref.watch(firebaseEndpointProvider);
  return endpoint == null
      ? null
      : FirebaseAccountSession(
          endpoint,
          ref.watch(firebaseHttpProvider),
          credentialStore: ref.watch(firebaseCredentialStoreProvider),
        );
});

final socialSignInProvider = Provider<SocialSignIn?>((ref) {
  final endpoint = ref.watch(firebaseEndpointProvider);
  if (endpoint == null || endpoint.isEmulator) return null;
  return PlatformSocialSignIn(
    project: endpoint.project,
    apiKey: endpoint.apiKey,
  );
});

/// Called before a new account becomes visible to repositories and views.
final beforeAccountChangeProvider = Provider<Future<void> Function()>(
  (ref) => () async {},
);

typedef FirebaseSessionState = ({
  String? uid,
  String? cloudUid,
  bool readOnly,
  bool canProvisionReadOnlyLogin,
});

final firebaseSessionProvider =
    NotifierProvider<FirebaseSessionController, FirebaseSessionState>(
      FirebaseSessionController.new,
    );

final class FirebaseSessionController extends Notifier<FirebaseSessionState> {
  SocialProvider? _signedInProvider;
  bool _changingAccount = false;

  @override
  FirebaseSessionState build() {
    final session = ref.watch(firebaseAuthSessionProvider);
    _signedInProvider = session?.signedInProvider;
    return (
      uid: session?.uid,
      cloudUid: session?.cloudUid,
      readOnly: session?.isReadOnly ?? false,
      canProvisionReadOnlyLogin: session?.canProvisionReadOnlyLogin ?? false,
    );
  }

  Future<void> signIn(String email, String password) async {
    await _signIn((session) => session.signIn(email, password));
  }

  Future<void> signInWithUsername(String username, String password) async {
    await _signIn((session) => session.signInWithUsername(username, password));
  }

  Future<String> provisionReadOnlyLogin({
    required String username,
    required String password,
  }) async {
    final session = ref.read(firebaseAuthSessionProvider);
    if (session == null ||
        state.uid == null ||
        !state.canProvisionReadOnlyLogin) {
      throw StateError('請先使用 Google 登入原有教材帳號。');
    }
    return session.provisionReadOnlyLogin(
      username: username,
      password: password,
    );
  }

  Future<void> signInWithProvider(SocialProvider provider) async {
    final platform = ref.read(socialSignInProvider);
    if (platform == null || !platform.isConfigured(provider)) {
      throw StateError('The sign-in provider is not configured.');
    }
    await _signIn((session) async {
      try {
        return await session.signInWithProvider(
          provider,
          () => platform.signIn(provider),
        );
      } catch (_) {
        try {
          await platform.signOut(provider);
        } catch (_) {
          // Keep the original sign-in error.
        }
        rethrow;
      }
    }, provider: provider);
  }

  Future<void> _signIn(
    Future<String?> Function(FirebaseAccountSession) authenticate, {
    SocialProvider? provider,
  }) async {
    if (_changingAccount || state.uid != null) return;
    final session = ref.read(firebaseAuthSessionProvider);
    if (session == null) throw StateError('Firebase is not configured.');
    _changingAccount = true;
    try {
      final uid = await authenticate(session);
      if (!ref.mounted || uid == null) return;
      try {
        await ref.read(beforeAccountChangeProvider)();
      } catch (_) {
        await session.signOut();
        if (provider != null && ref.mounted) {
          try {
            await ref.read(socialSignInProvider)?.signOut(provider);
          } catch (_) {
            // Keep the account switch failure.
          }
        }
        rethrow;
      }
      if (!ref.mounted) return;
      _signedInProvider = provider;
      state = (
        uid: uid,
        cloudUid: session.cloudUid,
        readOnly: session.isReadOnly,
        canProvisionReadOnlyLogin: session.canProvisionReadOnlyLogin,
      );
    } finally {
      _changingAccount = false;
    }
  }

  Future<void> signOut() async {
    if (_changingAccount) return;
    final provider = _signedInProvider;
    final platform = ref.read(socialSignInProvider);
    _changingAccount = true;
    try {
      await ref.read(beforeAccountChangeProvider)();
      if (!ref.mounted) return;
      await ref.read(firebaseAuthSessionProvider)?.signOut();
      _signedInProvider = null;
      state = (
        uid: null,
        cloudUid: null,
        readOnly: false,
        canProvisionReadOnlyLogin: false,
      );
      if (provider != null && platform != null) {
        await platform.signOut(provider);
      }
    } finally {
      _changingAccount = false;
    }
  }
}
