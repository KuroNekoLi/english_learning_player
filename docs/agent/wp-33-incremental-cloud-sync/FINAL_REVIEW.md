# WP-33 Final Review

## Readiness

**The sync implementation and production backend deployment are complete, but end-to-end production readiness remains open.** `ELP_SYNC_DELTA_ENABLED` is default-on in source; `--dart-define=ELP_SYNC_DELTA_ENABLED=false` remains an explicit rollback switch. In project `english-learning-player-auth`, Firestore Rules and eight WP-33 journal Functions were deployed. The three pre-existing Functions were not changed; Firestore composite index definitions remain empty. No material backfill, material data write/delete, or App release was performed. Device/manual and expanded delta behavior acceptance remain open.

## Architecture and data flow

```mermaid
flowchart LR
  W[App / CodePilot / other Firestore writers] --> F[Firestore source documents]
  F --> T[Cloud Functions document-write triggers]
  T --> J[Scoped syncChanges journal]
  A[Flutter sync scheduler] --> R[Firebase REST runQuery]
  J --> R
  R --> I[SQLite delta inbox and cursor]
  I --> H[Authoritative entity hydration]
  H --> C[Existing repositories and verified cache]
  H --> ACK[SQLite inbox ACK + cursor]
  ACK --> I
  Q[Low-frequency full reconciliation] --> H
```

The journal contains only invalidation metadata, not subtitle/Learning bodies or Storage URLs. On pull, the client re-reads the authoritative source. A cursor advances only after hydration succeeds and the local inbox acknowledgement/cursor transaction commits. Remote read plus domain repository write are not one SQLite transaction, so the event remains replayable until ACK; these apply paths must stay idempotent.

```mermaid
sequenceDiagram
  participant Writer as Firestore writer
  participant Source as Source document
  participant Function as Cloud Function
  participant Journal as syncChanges journal
  participant App as Flutter client
  participant SQLite as Local SQLite
  participant Repo as Existing repository
  Writer->>Source: Create/update/delete
  Source-->>Function: At-least-once, unordered event
  Function->>Journal: Transactional create-only append by deterministic ID
  App->>Journal: REST runQuery after scoped cursor
  Journal-->>App: Ordered invalidation page
  App->>SQLite: Stage event (replayable)
  App->>Source: Re-read current authoritative entity
  App->>Repo: Verify/merge local projection
  App->>SQLite: ACK event and advance cursor in one transaction
```

## Evidence summary

- Existing sync flow audited; WP-33.0 baseline and WP-33.8 no-change Fake Runtime/SQLite runs cover 100–10,000. Delta entity-change workloads and Emulator scale costs remain unmeasured.
- ADR compares full polling, updatedAt cursor, global revision, journal, listener and hybrid. Journal + REST pull was selected for cross-platform REST compatibility and independent child-collection changes. Source write and journal append are not atomic; a persistent 24-hour full reconciliation now repairs missed events.
- Local DB v26 scoped cursor/inbox/state migration and store replay/rollback/order tests pass. Cloud Functions journal writer and Owner/Reader rules passed Emulator tests.
- Full current Flutter suite after v27 reconciliation: 636 passed, 5 skipped, 0 failed. `flutter analyze --no-pub`: 0 issues. Web, Android Debug, macOS Debug and unsigned iOS Release builds succeeded before this follow-up. Web Wasm dry-run reported existing `flutter_tts` JS interop lint findings; Android/Apple builds reported existing plugin migration warnings. Rules/Functions Emulator suite passed 25 Node + 5 Flutter tests. None of these establishes device playback or cross-client delta behavior.
- Persistent SQLite-backed 24-hour reconciliation and v26→v27 migration are implemented; Runtime/Fake tests cover expiry and return to delta polling. The Emulator suite also verifies authenticated scoped REST `runQuery` against the journal trigger.
- Repeated hydration coalescing and adaptive polling are implemented; exact runtime coalescing, network recovery and playback contention need dedicated regression coverage.

## Remaining release blockers

1. Expand the `FirebaseSyncRuntime` delta Fake/Emulator harness beyond empty feed/material create/expired reconciliation/hydration failure: update/delete, child-only updates, pagination, crash/replay, account switch and delayed trigger cases. The Functions Emulator test now also verifies authenticated scoped REST `runQuery` returns the journal entry.
2. No-change 100–10,000 Fake Runtime counts/durations are measured. Separately benchmark add/update/delete and child-only events; use Emulator usage metrics for read/write proxies. Keep billable reads distinct from HTTP request count.
3. Finish diagnostics counters for total HTTP/Firestore reads/writes, Storage/cache, retry, SQLite/catalog and playback; assert identifiers/payloads are redacted.
4. Perform actual playback continuity and cross-client tests on available devices/browser; all four build targets have compiled, but behavioral acceptance remains open.
5. Before broad App rollout, review the known production gaps and validate rollback on an isolated test account. Backend deployment is complete; no App release or production data backfill was performed.

## Git delivery

WP-33 changes are delivered using Traditional Chinese Conventional Commits. Production backend deployment is recorded in `TEST_REPORT.md` and `PROGRESS_HANDOFF.md`; user data was not backfilled or modified. See `PLAN.md` and `BENCHMARK_RESULTS.md` for stage-by-stage evidence and remaining gaps.
