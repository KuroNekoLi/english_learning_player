import '../../../core/sync/sync_contracts.dart';
import '../data/sqlite_sync_v3_store.dart';
import '../domain/sync_v3.dart';
import 'in_flight_sync_pass.dart';

final class SyncV3Coordinator {
  SyncV3Coordinator({
    required this.transport,
    required this.store,
    required this.checkConsent,
    required this.applyBaseline,
    required this.applyEvents,
    this.onCaughtUp,
  });
  final SyncV3Transport transport;
  final SqliteSyncV3Store store;
  final Future<void> Function() checkConsent;
  final Future<void> Function(SyncV3Domain, SyncV3Baseline) applyBaseline;
  final Future<void> Function(SyncV3Domain, List<SyncV3Event>) applyEvents;
  final Future<void> Function(SyncV3Domain)? onCaughtUp;
  final _passes = ScopedSyncPass<Map<SyncV3Domain, bool>>();
  Future<Map<SyncV3Domain, bool>> refresh({
    bool catalogOnly = false,
    Set<SyncV3Domain>? domains,
    void Function()? onCatalogChanged,
  }) {
    final selected = Set<SyncV3Domain>.unmodifiable(
      domains ??
          (catalogOnly
              ? (transport is DualScopeSyncV3Transport
                    ? [SyncV3Domain.platformCatalog, SyncV3Domain.catalog]
                    : [SyncV3Domain.catalog])
              : SyncV3Domain.values),
    );
    return _passes.runScope(
      scope: selected.fold(0, (mask, domain) => mask | (1 << domain.index)),
      action: () =>
          _refresh(domains: selected, onCatalogChanged: onCatalogChanged),
    );
  }

  Future<Map<SyncV3Domain, bool>> _refresh({
    required Set<SyncV3Domain> domains,
    required void Function()? onCatalogChanged,
  }) async {
    await checkConsent();
    final currentTransport = transport;
    final dual = currentTransport is DualScopeSyncV3Transport
        ? currentTransport as DualScopeSyncV3Transport
        : null;
    if (dual == null) {
      await currentTransport.requireActive();
    }
    final result = <SyncV3Domain, bool>{};
    Object? first;
    StackTrace? trace;
    var platformChecked = false;
    var personalChecked = false;
    SyncFailure? personalBootstrapFailure;
    var platformSucceeded = false;
    for (final d in SyncV3Domain.values.where(domains.contains)) {
      try {
        if (dual != null) {
          if (d.isPlatform) {
            if (!platformChecked) {
              platformChecked = true;
              await dual.requirePlatformActive();
            }
          } else {
            if (personalBootstrapFailure != null) {
              throw personalBootstrapFailure;
            }
            if (!personalChecked) {
              personalChecked = true;
              try {
                await dual.requirePersonalActive();
              } on SyncFailure catch (e) {
                if (e.code == 'personal_sync_not_initialized' ||
                    e.code == 'personal_sync_bootstrap_failed') {
                  personalBootstrapFailure = e;
                }
                rethrow;
              }
            }
          }
        }
        result[d] = await _domain(d);
        if (d.isPlatform) {
          platformSucceeded = true;
        }
        // Publish committed catalog updates even if a later domain fails.
        if (d.isCatalog && result[d] == true) {
          onCatalogChanged?.call();
        }
      } catch (e, s) {
        if (e is SyncFailure &&
            (e.kind == SyncFailureKind.unauthenticated ||
                e.kind == SyncFailureKind.permissionDenied)) {
          rethrow;
        }
        if (d.isPlatform &&
            e is SyncFailure &&
            e.code == 'platform_catalog_not_ready') {
          first ??= e;
          trace ??= s;
          continue;
        }
        // Uninitialized personal Sync V3 must never block browsing/playing
        // the shared platform catalog.
        if (!d.isPlatform &&
            platformSucceeded &&
            e is SyncFailure &&
            (e.code == 'personal_sync_not_initialized' ||
                e.code == 'personal_sync_bootstrap_failed')) {
          result[d] = false;
          continue;
        }
        first ??= e;
        trace ??= s;
      }
    }
    if (first != null) {
      Error.throwWithStackTrace(first, trace!);
    }
    return result;
  }

  Future<bool> _domain(SyncV3Domain d) async {
    var target = await transport.state(d);
    if (!target.ready) {
      throw const SyncFailure(
        SyncFailureKind.transient,
        'sync_v3_domain_not_ready',
      );
    }
    var local = await store.read(d), changed = false, recovered = false;
    if (local != null &&
        (local.generation > target.generation ||
            (local.generation == target.generation &&
                local.revision > target.revision))) {
      gapV3();
    }
    Future<void> bootstrap() async {
      final snapshot = await transport.baseline(target), next = snapshot.cursor;
      if (next.generation != target.generation ||
          next.revision < target.retentionFloor ||
          next.revision > target.revision) {
        gapV3();
      }
      await checkConsent();
      await store.commit(
        domain: d,
        expected: local,
        next: next,
        bootstrap: true,
        apply: () async {
          await applyBaseline(d, snapshot);
          if (next.revision == target.revision) {
            await onCaughtUp?.call(d);
          }
          await checkConsent();
        },
      );
      local = next;
      changed = true;
      recovered = true;
    }

    if (local == null ||
        local!.generation != target.generation ||
        local!.revision < target.retentionFloor) {
      await bootstrap();
    }
    for (var page = 0; page < 4 && local!.revision < target.revision; page++) {
      List<SyncV3Event> events;
      try {
        events = await transport.events(target, local!.revision);
        if (events.isEmpty || events.length > 100) {
          gapV3();
        }
        var sequence = local!.revision;
        for (final e in events) {
          if (e.domain != d ||
              e.generation != local!.generation ||
              e.sequence != ++sequence ||
              e.sequence > target.revision) {
            gapV3();
          }
        }
      } on SyncFailure catch (e) {
        if (recovered ||
            (e.code != 'sync_v3_sequence_gap' &&
                e.kind != SyncFailureKind.invalidData)) {
          rethrow;
        }
        target = await transport.state(d);
        if (!target.ready) {
          rethrow;
        }
        await bootstrap();
        continue;
      }
      final next = (
        generation: local!.generation,
        revision: events.last.sequence,
      );
      await checkConsent();
      await store.commit(
        domain: d,
        expected: local,
        next: next,
        bootstrap: false,
        apply: () async {
          await applyEvents(d, events);
          if (next.revision == target.revision) {
            await onCaughtUp?.call(d);
          }
          await checkConsent();
        },
      );
      local = next;
      changed = true;
    }
    return changed;
  }
}
