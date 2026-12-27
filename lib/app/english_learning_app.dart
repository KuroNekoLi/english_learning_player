import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/design_system/editorial_theme.dart';
import '../core/design_system/theme_preference.dart';
import '../core/routing/app_deep_link.dart';
import '../features/sync/widgets/local_data_reset_tile.dart';
import '../features/sync/widgets/sync_landing.dart';
import 'adaptive_app_shell.dart';
import 'legal_pages.dart';

/// Shared root MaterialApp used by both native and web composition roots.
final class EnglishLearningApp extends ConsumerWidget {
  const EnglishLearningApp({
    super.key,
    required this.title,
    required this.uid,
    required this.signedIn,
    required this.library,
    required this.settings,
    required this.accountPage,
    required this.onSignOut,
  });

  final String title;
  final String? uid;
  final bool signedIn;
  final Widget library;
  final Widget settings;
  final Widget accountPage;
  final Future<void> Function() onSignOut;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp(
      key: ValueKey(uid),
      debugShowCheckedModeBanner: false,
      title: title,
      builder: (context, child) => LocalDataResetOverlay(child: child!),
      theme: EditorialTheme.light,
      darkTheme: EditorialTheme.dark,
      themeMode:
          ref.watch(themePreferenceProvider).asData?.value ?? ThemeMode.system,
      onGenerateRoute: (settingsRoute) {
        final link = AppDeepLink.parseRouteName(settingsRoute.name);
        if (link.kind == AppDeepLinkKind.privacy) {
          return MaterialPageRoute<void>(
            settings: settingsRoute,
            builder: (_) => const PrivacyPolicyPage(),
          );
        }
        if (link.kind == AppDeepLinkKind.terms) {
          return MaterialPageRoute<void>(
            settings: settingsRoute,
            builder: (_) => const TermsOfServicePage(),
          );
        }
        return MaterialPageRoute<void>(
          settings: settingsRoute,
          builder: (_) => SyncLanding(
            uid: uid,
            library: AdaptiveAppShell(
              library: library,
              settings: settings,
              signedIn: signedIn,
              initialLink: link,
              onSignOut: onSignOut,
            ),
            accountPage: accountPage,
          ),
        );
      },
    );
  }
}
