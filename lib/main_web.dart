import 'dart:async';

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:material_ui/material_ui.dart';
import 'package:web/web.dart' as web;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app/web_library_page.dart';
import 'app/adaptive_app_shell.dart';
import 'app/legal_pages.dart';
import 'core/routing/app_deep_link.dart';
import 'features/listening_edition/edition_repository.dart';
import 'features/listening_edition/edition_view_model.dart';
import 'core/analytics/analytics_service.dart';
import 'core/analytics/firebase_analytics_service.dart';
import 'core/audio/audio_engine_provider.dart';
import 'core/design_system/editorial_theme.dart';
import 'core/design_system/editorial_font_licenses.dart';
import 'core/design_system/theme_preference.dart';
import 'core/audio/audio_media_session_port.dart';
import 'core/audio/audio_media_session_provider.dart';
import 'core/audio/just_audio_adapter.dart';
import 'core/db/account_database_providers.dart';
import 'features/auth/web/web_firebase_auth_adapter.dart';
import 'features/auth/web/web_firebase_session_controller.dart';
import 'features/player/player_view_model.dart';
import 'features/sync/sync_preference.dart';
import 'features/auth/web/web_account_page.dart';
import 'features/sync/widgets/sync_landing.dart';
import 'features/sync/widgets/local_data_reset_tile.dart';

const _appName = kReleaseMode ? 'ELP 英文日報' : 'ELP Debug';

void _applyWebBranding() {
  web.document.title = _appName;
  if (kReleaseMode) return;
  web.document
      .querySelector('link[rel="icon"]')
      ?.setAttribute('href', 'debug-favicon.png');
  web.document
      .querySelector('link[rel="apple-touch-icon"]')
      ?.setAttribute('href', 'icons/debug-Icon-192.png');
  web.document
      .querySelector('link[rel="manifest"]')
      ?.setAttribute('href', 'manifest-debug.json');
  web.document
      .querySelector('meta[name="apple-mobile-web-app-title"]')
      ?.setAttribute('content', _appName);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  _applyWebBranding();
  registerEditorialFontLicenses();
  final webAuth = await WebFirebaseAuthAdapter.initialize();
  final analytics = createFirebaseAnalyticsService();
  analytics.record(AnalyticsEvent.appReady);
  final journal = await EditionRepository.open();
  final engine = JustAudioAdapter();
  runApp(
    ProviderScope(
      overrides: [
        editionRepositoryProvider.overrideWith(
          (ref) =>
              journal.forProfile(ref.watch(accountScopeProvider).storageKey),
        ),
        analyticsServiceProvider.overrideWithValue(analytics),
        webFirebaseAuthPortProvider.overrideWithValue(webAuth),
        accountScopeProvider.overrideWith(
          (ref) => ref.watch(webAccountScopeProvider),
        ),
        afterSyncDisabledProvider.overrideWith(
          (ref) => (profileId) async {
            if (ref.read(accountScopeProvider).ownerId == profileId) {
              await ref
                  .read(playerViewModelProvider.notifier)
                  .onCloudSyncDisabled();
            }
          },
        ),
        webBeforeAccountChangeProvider.overrideWith(
          (ref) =>
              () => ref
                  .read(playerViewModelProvider.notifier)
                  .closeForAccountChange(),
        ),
        audioEngineProvider.overrideWith((ref) {
          ref.onDispose(() => unawaited(engine.dispose()));
          return engine;
        }),
        audioMediaSessionProvider.overrideWith(
          (ref) async => const NoopAudioMediaSession(),
        ),
      ],
      child: const EnglishLearningWebApp(),
    ),
  );
  WidgetsBinding.instance.addPostFrameCallback((_) {
    web.document.getElementById('elp-boot-splash')?.remove();
  });
}

final class EnglishLearningWebApp extends ConsumerWidget {
  const EnglishLearningWebApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final uid = ref.watch(
      webFirebaseSessionProvider.select((state) => state.uid),
    );
    return MaterialApp(
      key: ValueKey(uid),
      debugShowCheckedModeBanner: false,
      title: _appName,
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
              library: const WebLibraryPage(embedded: true),
              settings: const WebAccountPage(),
              signedIn: uid != null,
              initialLink: link,
              onSignOut: () =>
                  ref.read(webFirebaseSessionProvider.notifier).signOut(),
            ),
            accountPage: const WebAccountPage(),
          ),
        );
      },
    );
  }
}
