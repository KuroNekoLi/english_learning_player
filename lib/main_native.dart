import 'dart:async';

import 'package:audio_service/audio_service.dart' as service;
import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/analytics/analytics_service.dart';
import 'core/analytics/firebase_analytics_service.dart';
import 'core/audio/audio_engine_provider.dart';
import 'core/design_system/editorial_theme.dart';
import 'core/design_system/editorial_font_licenses.dart';
import 'core/design_system/theme_preference.dart';
import 'core/audio/audio_media_session_port.dart';
import 'core/audio/audio_media_session_provider.dart';
import 'core/audio/english_audio_handler.dart';
import 'core/audio/just_audio_adapter.dart';
import 'core/firebase/firebase_endpoint.dart';
import 'core/media_cache/cache_factory_native.dart';
import 'core/media_cache/media_cache_playback_gateway.dart';
import 'core/media_cache/native_cache_playback_gateway.dart';
import 'features/sync/sync_preference.dart';
import 'app/library_page.dart';
import 'app/adaptive_app_shell.dart';
import 'app/legal_pages.dart';
import 'core/routing/app_deep_link.dart';
import 'features/listening_edition/edition_repository.dart';
import 'features/listening_edition/edition_view_model.dart';
import 'features/library/widgets/source_management_page.dart';
import 'core/db/account_scope.dart';
import 'core/db/account_database_providers.dart';
import 'features/auth/firebase_session_controller.dart';
import 'features/auth/data/secure_firebase_credential_store.dart';
import 'features/auth/social_sign_in.dart';
import 'features/player/player_view_model.dart';
import 'features/sync/firebase_sync_panel.dart';
import 'features/sync/data/background_download_port.dart';
import 'features/sync/widgets/sync_landing.dart';
import 'features/sync/widgets/local_data_reset_tile.dart';

const audioServiceConfig = service.AudioServiceConfig(
  androidNotificationChannelId: 'com.linli.englishlearningplayer.audio',
  androidNotificationChannelName: 'English Learning Player',
  androidNotificationOngoing: false,
  androidStopForegroundOnPause: false,
);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await initializeBackgroundDownloads();
  } catch (_) {
    // Keep offline playback available if native background tracking fails.
    // The durable cloud catalog is checked again on the next foreground run.
  }
  registerEditorialFontLicenses();
  final journal = await EditionRepository.open();
  final engine = JustAudioAdapter();
  EnglishAudioHandler? handler;
  final candidateHandler = EnglishAudioHandler(engine);
  try {
    handler = await service.AudioService.init<EnglishAudioHandler>(
      builder: () => candidateHandler,
      config: audioServiceConfig,
    );
  } catch (_) {
    await candidateHandler.close();
  }
  final endpoint = FirebaseEndpoint.fromEnvironment();
  final analytics = createFirebaseAnalyticsService();
  analytics.record(AnalyticsEvent.appReady);
  final bucket = endpoint?.bucket;
  final gateway = bucket == null || endpoint!.isEmulator
      ? null
      : NativeCachePlaybackGateway(
          () => NativeMediaCache.create(bucket: bucket),
        );
  final container = ProviderContainer(
    overrides: [
      editionRepositoryProvider.overrideWith(
        (ref) => journal.forProfile(ref.watch(accountScopeProvider).storageKey),
      ),
      analyticsServiceProvider.overrideWithValue(analytics),
      firebaseCredentialStoreProvider.overrideWithValue(
        SecureFirebaseCredentialStore(),
      ),
      mediaCachePlaybackGatewayProvider.overrideWithValue(
        nativeStreamingCacheEnabled ? gateway : null,
      ),
      afterSyncDisabledProvider.overrideWith(
        (ref) => (profileId) async {
          try {
            if (ref.read(accountScopeProvider).ownerId == profileId) {
              await ref
                  .read(playerViewModelProvider.notifier)
                  .onCloudSyncDisabled();
            }
          } finally {
            try {
              await gateway?.revokeProfile(profileId);
            } catch (_) {
              // Consent is already revoked; the epoch blocks old sources.
            }
          }
        },
      ),
      beforeAccountChangeProvider.overrideWith(
        (ref) => () async {
          final session = ref.read(firebaseSessionProvider);
          final cloudUid = session.cloudUid ?? session.uid;
          if (cloudUid != null) {
            try {
              await cancelBackgroundDownloads(cloudUid);
            } catch (_) {
              // Account change remains available if native cancellation fails.
            }
          }
          try {
            await ref
                .read(playerViewModelProvider.notifier)
                .closeForAccountChange();
          } finally {
            final profile = session.uid;
            if (profile != null && gateway != null) {
              try {
                await gateway.revokeProfile(profile);
              } catch (_) {
                // Logout must remain possible; cleanup journal retries on startup.
              }
            }
          }
        },
      ),
      accountScopeProvider.overrideWith((ref) {
        final session = ref.watch(firebaseSessionProvider);
        final uid = session.uid;
        if (uid == null) return AccountScope('local-default');
        return AccountScope(uid, cloudUid: session.cloudUid ?? uid);
      }),
      audioEngineProvider.overrideWith((ref) {
        ref.onDispose(() => unawaited(engine.dispose()));
        return engine;
      }),
      audioMediaSessionProvider.overrideWith((ref) {
        final mediaSession = handler ?? const NoopAudioMediaSession();
        if (handler case final currentHandler?) {
          ref.onDispose(() => unawaited(currentHandler.close()));
        }
        return Future.value(mediaSession);
      }),
    ],
  );
  final session = container.read(firebaseAuthSessionProvider);
  try {
    final socialSignIn = container.read(socialSignInProvider);
    final nativeUser = await socialSignIn?.restore(SocialProvider.apple);
    await session?.restore(
      nativeUser: nativeUser is NativeFirebaseUser ? nativeUser : null,
    );
  } catch (_) {
    // Keep the offline library available if secure storage is temporarily
    // unavailable. The account can still be restored on a later launch.
  }
  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const EnglishLearningPlayer(),
    ),
  );
}

class EnglishLearningPlayer extends ConsumerWidget {
  const EnglishLearningPlayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final uid = ref.watch(firebaseSessionProvider.select((state) => state.uid));
    return MaterialApp(
      key: ValueKey(uid),
      debugShowCheckedModeBanner: false,
      title: kReleaseMode ? 'ELP 英文日報' : 'ELP Debug',
      builder: (context, child) => LocalDataResetOverlay(child: child!),
      theme: EditorialTheme.light,
      darkTheme: EditorialTheme.dark,
      themeMode:
          ref.watch(themePreferenceProvider).asData?.value ?? ThemeMode.system,
      onGenerateRoute: (settings) {
        final link = AppDeepLink.parseRouteName(settings.name);
        if (link.kind == AppDeepLinkKind.privacy) {
          return MaterialPageRoute<void>(
            settings: settings,
            builder: (_) => const PrivacyPolicyPage(),
          );
        }
        if (link.kind == AppDeepLinkKind.terms) {
          return MaterialPageRoute<void>(
            settings: settings,
            builder: (_) => const TermsOfServicePage(),
          );
        }
        return MaterialPageRoute<void>(
          settings: settings,
          builder: (_) => SyncLanding(
            uid: uid,
            library: AdaptiveAppShell(
              library: const LibraryPage(embedded: true),
              settings: const SourceManagementPage(),
              signedIn: uid != null,
              initialLink: link,
              onSignOut: () =>
                  ref.read(firebaseSessionProvider.notifier).signOut(),
            ),
            accountPage: const FirebaseSyncPanel(),
          ),
        );
      },
    );
  }
}
