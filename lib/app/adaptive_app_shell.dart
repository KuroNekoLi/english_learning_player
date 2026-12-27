import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/account/account_scope_providers.dart';
import '../core/routing/app_deep_link.dart';
import '../features/listening_edition/presentation/today/news_page.dart';
import '../features/listening_edition/providers/news_view_model.dart';
import 'newsroom_header.dart';
import 'my_workspace.dart';
import 'shell_routes.dart';
import '../features/listening_edition/presentation/widgets/edition_widgets.dart';
import '../features/library/widgets/cloud_material_feed_page.dart';
import '../features/player/widgets/recent_playback_mini_player.dart';
import '../features/review/widgets/daily_habit_card.dart';
import '../features/review/review_providers.dart';
import '../features/library/presentation/pages/cloud_material_retrieval_route.dart';

/// Presentation-only 4-tab shell. The existing root Navigator owns all detail and
/// player routes, and SyncLanding remains the sole automatic sync scheduler.
final class AdaptiveAppShell extends ConsumerWidget {
  const AdaptiveAppShell({
    super.key,
    required this.library,
    required this.settings,
    required this.signedIn,
    this.initialLink,
    this.onSignOut,
  });

  final Widget library;
  final Widget settings;
  final bool signedIn;
  final AppDeepLink? initialLink;
  final Future<void> Function()? onSignOut;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scope = ref.watch(accountScopeProvider);
    if (ref.watch(localResetGateProvider)) {
      return const Scaffold(body: SizedBox.shrink());
    }
    return _ShellBody(
      key: ValueKey((scope.ownerId, scope.cloudUid)),
      signedIn: signedIn,
      initialLink: initialLink,
      onSignOut: onSignOut,
      pages: (openSettings) => [
        library,
        CloudMaterialFeedPage(
          scope: scope,
          onSignIn: kIsWeb && !signedIn ? openSettings : null,
          openPlayer: openCloudMaterialPlayer,
        ),
        settings,
      ],
    );
  }
}

class _ShellBody extends ConsumerStatefulWidget {
  const _ShellBody({
    super.key,
    required this.pages,
    required this.signedIn,
    this.initialLink,
    this.onSignOut,
  });
  final bool signedIn;
  final AppDeepLink? initialLink;
  final Future<void> Function()? onSignOut;
  final List<Widget> Function(VoidCallback openSettings) pages;

  @override
  ConsumerState<_ShellBody> createState() => _ShellBodyState();
}

class _ShellBodyState extends ConsumerState<_ShellBody> {
  int _selected = ShellTab.today;
  int _section = ShellTab.today;
  final _visited = <int>{0};

  @override
  void initState() {
    super.initState();
    if (widget.initialLink?.kind == AppDeepLinkKind.review) {
      _selected = ShellTab.review;
      _section = ShellTab.review;
    }
  }

  int get _page => switch (_selected) {
    ShellTab.today ||
    ShellTab.review ||
    ShellTab.programs ||
    ShellTab.importSrt ||
    ShellTab.concordance => 0,
    ShellTab.me => 1,
    ShellTab.library => 2,
    ShellTab.cloudCatalog => 3,
    _ => 4,
  };

  void _select(int index) {
    FocusScope.of(context).unfocus();
    ref.stopNews();
    setState(() {
      _selected = index;
      if (_page == 0) _section = index;
      _visited.add(_page);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.signedIn) ref.watch(listeningProgressProvider);
    final pages = [
      NewsPage(
        section: _section,
        select: _select,
        signedIn: widget.signedIn,
        initialLink: widget.initialLink,
        habitBanner: DailyHabitCard(
          onOpenReview: () => _select(ShellTab.review),
        ),
        reviewHeader: const ReviewCenterHeader(),
      ),
      MyWorkspace(
        select: _select,
        signedIn: widget.signedIn,
        onSignOut: widget.onSignOut,
      ),
      ...widget.pages(() => _select(ShellTab.account)),
    ];
    final compact =
        MediaQuery.sizeOf(context).width < 1050 ||
        MediaQuery.textScalerOf(context).scale(16) > 19;
    final inside = _selected >= ShellTab.library;
    return PopScope(
      canPop: !inside,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && inside) _select(ShellTab.parentFor(_selected));
      },
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              if (inside)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: TextButton.icon(
                      onPressed: () => _select(ShellTab.parentFor(_selected)),
                      icon: const Icon(Icons.arrow_back_rounded),
                      label: Text(
                        ShellTab.parentLabel(_selected),
                        style: context.meta,
                      ),
                    ),
                  ),
                )
              else
                NewsroomHeader(
                  compact: compact,
                  selected: _selected,
                  select: _select,
                ),
              Expanded(
                child: IndexedStack(
                  index: _page,
                  children: [
                    for (var i = 0; i < pages.length; i++)
                      TickerMode(
                        enabled: i == _page,
                        child: ExcludeFocus(
                          excluding: i != _page,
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
                selectedIndex: inside
                    ? ShellTab.parentFor(_selected)
                    : _selected.clamp(0, ShellTab.me),
                height: 64,
                labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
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
