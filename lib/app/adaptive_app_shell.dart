import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/db/account_database_providers.dart';
import '../features/listening_edition/news/news_page.dart';
import '../features/listening_edition/news/news_view_model.dart';
import 'newsroom_header.dart';
import 'newsroom_shelf.dart';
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

class _ShellBody extends ConsumerStatefulWidget {
  const _ShellBody({super.key, required this.pages});
  final List<Widget> Function(VoidCallback openSettings) pages;

  @override
  ConsumerState<_ShellBody> createState() => _ShellBodyState();
}

class _ShellBodyState extends ConsumerState<_ShellBody> {
  int _selected = 0;
  int _section = 0;
  final _visited = <int>{0};

  void _select(int index, [int? section]) {
    FocusScope.of(context).unfocus();
    ref.stopNews();
    setState(() {
      _selected = index;
      if (section != null) _section = section;
      _visited.add(index);
    });
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      NewsPage(
        section: _section,
        select: (i) => _select(0, i),
        library: NewsroomShelf(
          onLibrary: () => _select(1),
          onCloud: () => _select(2),
        ),
      ),
      ...widget.pages(() => _select(4)),
    ];
    final compact =
        MediaQuery.sizeOf(context).width < 1050 ||
        MediaQuery.textScalerOf(context).scale(16) > 19;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            NewsroomHeader(
              compact: compact,
              selected: _selected,
              section: _section,
              select: _select,
            ),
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
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const RecentPlaybackMiniPlayer(),
          if (compact)
            NavigationBar(
              key: const ValueKey('app-navigation-bottom'),
              selectedIndex: _selected,
              height: 64,
              labelBehavior:
                  NavigationDestinationLabelBehavior.onlyShowSelected,
              onDestinationSelected: (i) => _select(i),
              destinations: [
                for (final entry in destinations)
                  NavigationDestination(
                    icon: Icon(entry.icon),
                    label: entry.label,
                  ),
              ],
            ),
        ],
      ),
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
