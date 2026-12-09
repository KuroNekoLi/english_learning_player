import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/db/account_database_providers.dart';
import '../firebase_sync_dependencies.dart';
import '../firebase_sync_view_model.dart';
import '../sync_preference.dart';
import '../data/background_download_port.dart';
import '../services/adaptive_sync_schedule.dart';

/// Keeps the first sync choice on the account screen after the sign-in route is
/// replaced. The media runner lives with the app, independently of this screen.
final class SyncLanding extends ConsumerStatefulWidget {
  const SyncLanding({
    super.key,
    required this.uid,
    required this.library,
    required this.accountPage,
  });

  final String? uid;
  final Widget library;
  final Widget accountPage;

  @override
  ConsumerState<SyncLanding> createState() => _SyncLandingState();
}

final class _SyncLandingState extends ConsumerState<SyncLanding>
    with WidgetsBindingObserver {
  static const _initialQueueInterval = Duration(seconds: 5);
  Timer? _timer;
  StreamSubscription<List<ConnectivityResult>>? _connectivity;
  DateTime? _nextCatalog;
  int _idlePolls = 0;
  SyncPreferenceKey? _key;
  bool _asking = false;
  bool _running = false;
  bool _networkWasOffline = false;
  String _triggerSource = 'startup';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _schedule(_initialQueueInterval);
    _connectivity = Connectivity().onConnectivityChanged.listen(
      _networkChanged,
      onError: (Object _) {},
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _nextCatalog = null;
      _triggerSource = 'resume';
      unawaited(_tick());
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_connectivity?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _tick() async {
    final key = _key;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (!mounted ||
        _running ||
        key == null ||
        (lifecycle == AppLifecycleState.paused ||
            lifecycle == AppLifecycleState.detached ||
            (!kIsWeb && lifecycle == AppLifecycleState.hidden)) ||
        ref.read(syncPreferenceProvider(key)).asData?.value !=
            SyncPreference.enabled) {
      return;
    }
    _timer?.cancel();
    _timer = null;
    _running = true;
    try {
      final now = DateTime.now();
      final refresh = _nextCatalog == null || !now.isBefore(_nextCatalog!);
      final triggerSource = _triggerSource;
      _triggerSource = 'automatic';
      await ref
          .read(firebaseSyncViewModelProvider.notifier)
          .syncAutomatically(
            refreshCatalog: refresh,
            triggerSource: triggerSource,
          );
      final state = ref.read(firebaseSyncViewModelProvider);
      final pending = state.queue?.pending ?? 0;
      _idlePolls = pending == 0 ? _idlePolls + 1 : 0;
      if (refresh) {
        _nextCatalog = DateTime.now().add(
          AdaptiveSyncSchedule.catalogInterval(idlePolls: _idlePolls),
        );
      }
    } finally {
      _running = false;
      if (mounted) {
        final state = ref.read(firebaseSyncViewModelProvider);
        _schedule(
          AdaptiveSyncSchedule.queueDelay(
            idlePolls: _idlePolls,
            hasPendingWork: (state.queue?.pending ?? 0) > 0,
          ),
        );
      }
    }
  }

  void _networkChanged(List<ConnectivityResult> results) {
    if (results.isEmpty ||
        results.every((result) => result == ConnectivityResult.none)) {
      _networkWasOffline = true;
      return;
    }
    // Connectivity may report several online interfaces during a single
    // transition. Only a real offline-to-online transition resets backoff.
    if (!_networkWasOffline) return;
    _networkWasOffline = false;
    _idlePolls = 0;
    _nextCatalog = null;
    _triggerSource = 'network_restored';
    ref.read(firebaseSyncViewModelProvider.notifier).notifyNetworkAvailable();
    unawaited(_tick());
  }

  void _schedule(Duration delay) {
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(_tick()));
  }

  @override
  Widget build(BuildContext context) {
    final uid = widget.uid;
    final endpoint = ref.watch(firebaseMediaEndpointProvider);
    if (uid == null || endpoint == null || !endpoint.isMediaSyncConfigured) {
      _key = null;
      return widget.library;
    }
    final key = _key = (uid: uid, project: endpoint.project);
    final provider = syncPreferenceProvider(key);
    final preference = ref.watch(provider);
    ref.watch(firebaseSyncViewModelProvider.select((_) => null));
    ref.listen(provider, (before, after) {
      if (after.asData?.value == SyncPreference.enabled &&
          before?.asData?.value != SyncPreference.enabled) {
        _nextCatalog = null;
        _triggerSource = 'startup';
        WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_tick()));
      } else if (after.asData?.value == SyncPreference.disabled &&
          before?.asData?.value == SyncPreference.enabled) {
        unawaited(
          cancelBackgroundDownloads(ref.read(accountScopeProvider).cloudUid)
              .catchError((_) {}),
        );
        ref
            .read(firebaseSyncViewModelProvider.notifier)
            .clearDownloadProgress();
      }
    });
    final choice = preference.asData?.value;
    if (choice == SyncPreference.undecided) _asking = true;
    if (choice == SyncPreference.enabled || choice == SyncPreference.disabled) {
      _asking = false;
    }
    return _asking ? widget.accountPage : widget.library;
  }
}
