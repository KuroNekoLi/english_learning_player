import 'dart:async';
import 'dart:convert';

import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/features/sync/sync_preference.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/auth/social_sign_in.dart';
import 'package:english_learning_player/features/auth/data/firebase_credential_store.dart';
import 'package:english_learning_player/core/firebase/firebase_endpoint.dart';
import 'package:english_learning_player/features/auth/firebase_session_controller.dart';
import 'package:english_learning_player/features/sync/firebase_sync_dependencies.dart';
import 'package:english_learning_player/features/sync/firebase_sync_panel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../fakes/fake_sync_preference.dart';

void main() {
  test(
    'session controller exposes an account restored before app launch',
    () async {
      final store = MemoryFirebaseCredentialStore()
        ..value = jsonEncode({
          'uid': 'reader-uid',
          'token': 'test-id-token',
          'refresh': 'test-refresh-token',
          'expiresAtMs': DateTime.now()
              .add(const Duration(hours: 1))
              .millisecondsSinceEpoch,
          'readOnlyOwnerUid': 'google-owner-uid',
          'signInProvider': 'password',
        });
      final container = ProviderContainer(
        overrides: [
          firebaseEndpointProvider.overrideWithValue(
            FirebaseEndpoint(
              project: 'example-project',
              bucket: 'example-project.appspot.com',
              apiKey: 'test-only',
            ),
          ),
          firebaseCredentialStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);

      final session = container.read(firebaseAuthSessionProvider)!;
      await session.restore();
      final state = container.read(firebaseSessionProvider);

      expect(state.uid, 'reader-uid');
      expect(state.cloudUid, 'google-owner-uid');
      expect(state.readOnly, isTrue);
    },
  );

  testWidgets('shows disabled social buttons in an unconfigured build', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: FirebaseSyncPanel())),
    );
    expect(find.textContaining('尚未設定的登入方式'), findsOneWidget);
    expect(find.text('使用測試帳號'), findsNothing);
    expect(
      tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
      isNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('can return from account page while an action is still running', (
    tester,
  ) async {
    final social = _FakeSocialSignIn();
    final container = ProviderContainer(
      overrides: [
        firebaseEndpointProvider.overrideWithValue(
          FirebaseEndpoint(
            project: 'example-project',
            bucket: 'example-project.appspot.com',
            apiKey: 'test-only',
          ),
        ),
        socialSignInProvider.overrideWithValue(social),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: const Center(child: Text('教材庫')),
              floatingActionButton: FloatingActionButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => const FirebaseSyncPanel(),
                  ),
                ),
                child: const Icon(Icons.person),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    final pendingAction = Completer<SocialSignInResult?>();
    social.result = pendingAction.future;
    await tester.tap(find.byType(OutlinedButton).first);
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('教材庫'), findsOneWidget);

    pendingAction.complete(null);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'routes both social buttons and retains device consent after logout',
    (tester) async {
      final social = _FakeSocialSignIn();
      final preferences = FakeSyncPreferencePersistence();
      final closingPlayback = Completer<void>();
      var switches = 0;
      final container = ProviderContainer(
        overrides: [
          firebaseEndpointProvider.overrideWithValue(
            FirebaseEndpoint(
              project: 'example-project',
              bucket: 'example-project.appspot.com',
              apiKey: 'test-only',
            ),
          ),
          accountScopeProvider.overrideWith(
            (ref) => AccountScope(
              ref.watch(firebaseSessionProvider).uid ?? 'local-default',
            ),
          ),
          syncPreferenceStoreProvider.overrideWith((ref) async => preferences),
          socialSignInProvider.overrideWithValue(social),
          beforeAccountChangeProvider.overrideWithValue(() async {
            switches++;
            if (switches == 2) await closingPlayback.future;
          }),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: FirebaseSyncPanel()),
        ),
      );

      final signedIn = Completer<SocialSignInResult?>();
      social.result = signedIn.future;
      await tester.tap(find.byType(OutlinedButton));
      await tester.pump();
      expect(social.attempts, [SocialProvider.google]);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      signedIn.complete(null);
      await tester.pumpAndSettle();
      expect(container.read(firebaseSessionProvider).uid, isNull);

      social.result = Future.value(
        NativeFirebaseUser('apple-uid', () async => 'test-firebase-token'),
      );
      await tester.tap(find.byKey(const ValueKey('appleSignIn')));
      await tester.pumpAndSettle();
      expect(social.attempts, [SocialProvider.google, SocialProvider.apple]);
      expect(container.read(firebaseSessionProvider).uid, 'apple-uid');

      final session = container.read(firebaseAuthSessionProvider)!;
      expect(await session.tokenFor('apple-uid'), 'test-firebase-token');
      await expectLater(
        session.tokenFor('other-uid'),
        throwsA(isA<SyncFailure>()),
      );
      await tester.tap(find.text('開啟同步'));
      await tester.pumpAndSettle();
      expect(
        preferences.choices[(uid: 'apple-uid', project: 'example-project')],
        SyncPreference.enabled,
      );

      await tester.tap(find.text('登出'));
      await tester.pump();
      expect(switches, 2);
      expect(container.read(firebaseSessionProvider).uid, 'apple-uid');
      closingPlayback.complete();
      await tester.pumpAndSettle();
      expect(container.read(firebaseSessionProvider).uid, isNull);
      expect(preferences.choices.values, [SyncPreference.enabled]);
      expect(await session.currentIdentity(), isNull);
      expect(social.signOuts, [SocialProvider.apple]);
      await expectLater(
        session.tokenFor('apple-uid'),
        throwsA(isA<SyncFailure>()),
      );
    },
  );

  testWidgets('shows login errors and lets the user try again', (tester) async {
    final social = _FakeSocialSignIn();
    final container = ProviderContainer(
      overrides: [
        firebaseEndpointProvider.overrideWithValue(
          FirebaseEndpoint(
            project: 'example-project',
            bucket: 'example-project.appspot.com',
            apiKey: 'test-only',
          ),
        ),
        socialSignInProvider.overrideWithValue(social),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: FirebaseSyncPanel()),
      ),
    );
    final failed = Completer<SocialSignInResult?>();
    social.result = failed.future;
    await tester.tap(find.byKey(const ValueKey('appleSignIn')));
    failed.completeError(
      const SyncFailure(
        SyncFailureKind.unauthenticated,
        'sign_in_account_link_required',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('請使用原本的登入方式'), findsOneWidget);
    expect(container.read(firebaseSessionProvider).uid, isNull);

    social.result = Future.value(null);
    await tester.tap(find.byKey(const ValueKey('appleSignIn')));
    await tester.pumpAndSettle();
    expect(social.attempts, [SocialProvider.apple, SocialProvider.apple]);
    expect(find.textContaining('請使用原本的登入方式'), findsNothing);
  });

  testWidgets('supports a Firebase account with no media sync configuration', (
    tester,
  ) async {
    final endpoint = FirebaseEndpoint(
      project: 'example-project',
      apiKey: 'test-only',
    );
    final social = _FakeSocialSignIn()
      ..result = Future.value(
        NativeFirebaseUser('auth-only-uid', () async => 'test-firebase-token'),
      );
    final container = ProviderContainer(
      overrides: [
        firebaseEndpointProvider.overrideWithValue(endpoint),
        socialSignInProvider.overrideWithValue(social),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: FirebaseSyncPanel()),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('appleSignIn')));
    await tester.pumpAndSettle();

    expect(container.read(firebaseSessionProvider).uid, 'auth-only-uid');
    expect(find.text('教材同步尚未設定。'), findsOneWidget);
    expect(find.text('立即同步'), findsNothing);
    expect(find.text('開啟同步'), findsNothing);
    expect(await container.read(firebaseSyncRuntimeProvider.future), isNull);
    expect(endpoint.storage, throwsStateError);

    await tester.tap(find.text('登出'));
    await tester.pumpAndSettle();
    expect(container.read(firebaseSessionProvider).uid, isNull);
  });
}

final class _FakeSocialSignIn implements SocialSignIn {
  Future<SocialSignInResult?>? result;
  final attempts = <SocialProvider>[];
  final signOuts = <SocialProvider>[];

  @override
  bool isConfigured(SocialProvider provider) => true;

  @override
  Future<SocialSignInResult?> signIn(SocialProvider provider) async {
    attempts.add(provider);
    return result;
  }

  @override
  Future<SocialSignInResult?> restore(SocialProvider provider) async => null;

  @override
  Future<void> signOut(SocialProvider provider) async => signOuts.add(provider);
}
