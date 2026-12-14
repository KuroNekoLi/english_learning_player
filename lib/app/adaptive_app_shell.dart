import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/db/account_database_providers.dart';
import '../core/design_system/editorial_tokens.dart';
import '../core/design_system/editorial_typography.dart';
import '../features/dictionary/widgets/word_bank_page.dart';
import '../features/library/widgets/cloud_material_feed_page.dart';
import '../features/player/widgets/recent_playback_mini_player.dart';
import 'cloud_material_retrieval_route.dart';

/// Presentation-only shell. The existing root Navigator owns all detail and
/// player routes, and SyncLanding remains the sole automatic sync scheduler.
final class AdaptiveAppShell extends ConsumerWidget {
  const AdaptiveAppShell({
    super.key,
    required this.library,
    required this.settings,
    required this.signedIn,
  });

  final Widget library;
  final Widget settings;
  final bool signedIn;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scope = ref.watch(accountScopeProvider);
    if (ref.watch(localResetGateProvider)) {
      return const Scaffold(body: SizedBox.shrink());
    }
    return _ShellBody(
      key: ValueKey((scope.ownerId, scope.cloudUid)),
      initialIndex: signedIn ? 1 : 0,
      pages: (openSettings) => [
        library,
        CloudMaterialFeedPage(
          scope: scope,
          onSignIn: kIsWeb && !signedIn ? openSettings : null,
          openPlayer: openCloudMaterialPlayer,
        ),
        const WordBankPage(),
        settings,
      ],
    );
  }
}

class _ShellBody extends StatefulWidget {
  const _ShellBody({
    super.key,
    required this.initialIndex,
    required this.pages,
  });
  final int initialIndex;
  final List<Widget> Function(VoidCallback openSettings) pages;

  @override
  State<_ShellBody> createState() => _ShellBodyState();
}

class _ShellBodyState extends State<_ShellBody> {
  static const _labels = ['教材庫', '雲端教材', '單字庫', '設定'];
  static const _icons = [
    Icons.library_books_outlined,
    Icons.cloud_outlined,
    Icons.book_outlined,
    Icons.settings_outlined,
  ];
  late int _selected = widget.initialIndex;
  late final _visited = <int>{_selected};

  void _select(int index) {
    if (index == _selected) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _selected = index;
      _visited.add(index);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = EditorialColors.of(context);
    final pages = widget.pages(() => _select(3));
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < EditorialSize.compact;
        final expanded = constraints.maxWidth >= EditorialSize.expanded;
        // Keep the same content element across breakpoints; only the navigation
        // slot changes. Lazy mount each destination once per account.
        return Scaffold(
          body: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              compact
                  ? const SizedBox.shrink()
                  : SafeArea(
                      bottom: false,
                      child: NavigationRail(
                        key: const ValueKey('app-navigation-rail'),
                        backgroundColor: colors.surface,
                        extended: expanded,
                        scrollable: true,
                        minExtendedWidth: 192,
                        labelType: expanded
                            ? NavigationRailLabelType.none
                            : NavigationRailLabelType.all,
                        leading: Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: EditorialSpacing.lg,
                          ),
                          child: Text(
                            'ELP.',
                            style: EditorialTypography.english(
                              context,
                              size: 24,
                            ),
                          ),
                        ),
                        selectedIndex: _selected,
                        onDestinationSelected: _select,
                        destinations: [
                          for (var i = 0; i < _labels.length; i++)
                            NavigationRailDestination(
                              icon: Icon(_icons[i]),
                              label: Text(_labels[i]),
                            ),
                        ],
                      ),
                    ),
              if (compact)
                const SizedBox.shrink()
              else
                const VerticalDivider(width: 1),
              Expanded(
                child: IndexedStack(
                  index: _selected,
                  children: [
                    for (var i = 0; i < pages.length; i++)
                      TickerMode(
                        enabled: i == _selected,
                        child: ExcludeFocus(
                          excluding: i != _selected,
                          child: _visited.contains(i)
                              ? _DestinationScrollScope(child: pages[i])
                              : const SizedBox.shrink(),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          bottomNavigationBar: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const RecentPlaybackMiniPlayer(),
              if (compact)
                NavigationBar(
                  key: const ValueKey('app-navigation-bottom'),
                  selectedIndex: _selected,
                  onDestinationSelected: _select,
                  backgroundColor: colors.surface,
                  destinations: [
                    for (var i = 0; i < _labels.length; i++)
                      NavigationDestination(
                        icon: Icon(_icons[i]),
                        label: _labels[i],
                      ),
                  ],
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Prevent hidden destinations from sharing the root route's scroll controller.
class _DestinationScrollScope extends StatefulWidget {
  const _DestinationScrollScope({required this.child});
  final Widget child;

  @override
  State<_DestinationScrollScope> createState() =>
      _DestinationScrollScopeState();
}

class _DestinationScrollScopeState extends State<_DestinationScrollScope> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      PrimaryScrollController(controller: _controller, child: widget.child);
}
