# Phase 3.6 — End-to-End Integration & Final Release

Decision: candidate integration ACCEPT; production NO-GO. Both client/server VNext flags default off. No production changes.

## Evidence
- Flutter targeted cumulative 113/113 (includes conflict UI, SQLite v34 fixture, V3 domain scope, 40-minute progress benchmark), 31 Dart files analyzer clean; git diff check pass.
- CodePilot full TypeScript build PASS; 18 tests (15 existing Publisher + 3 builder) PASS. Existing publishBbcArtifacts core executed the optional shadow hook using a synthetic AAC/SRT/Learning fixture and loopback HTTP stub; manifest and artifact digests match including canonical Learning JSON; platform scope rejected on legacy private publication path. No live Coordinator caller is wired.
- Real Firestore emulator 8/8 and server transaction double 5/5 from Phase 3.5. This phase real Firestore+Storage integration 1/1; then Auth+Functions+Firestore+Storage integration 1/1 (same fixture, not two independent cases). Auth tokens issued by loopback emulator, HTTP search/segment 200, other user 403, unauthenticated 401. Emulator shutdown and temporary .env.local/dependency junction removal confirmed. No real network Firebase service.
- Storage adapter validates canonical scoped path and SHA-256, checks existing object before create, uses ifGenerationMatch:0 on missing object, pins read generation and verifies bytes. Initial emulator test observed generation change on repeated save despite precondition; revised ordinary retry verified no rewrite. Concurrent create-only GCS behavior, target IAM, and retention/GC isolation require real staging verification.
- Architecture gate PASS_WITH_WARNINGS, 0 blockers / 9 additional warnings vs Phase 3.4 snapshot. Historical comparison reports 232 warnings, not task gate. New UI infrastructure imports and complexity remain.
- Earlier Phase 3.5 conflict journal and target fence preserved. Local conflict retry UI now tested; journal is device-local, not backup.

## Mandatory release checklist (not a new architecture project)
1. Wire independently trusted Coordinator lease issuer/revoker to target fence. Never expose admin fence installation to workers. Remove unfenced publish/remove path from runtime entry points; actual shadow hook must stage validated bytes and activate only through fenced path. Demonstrate lost lease, restart, stale worker, retries and readback. Existing private legacy route must remain intact until cutover.
2. Authorize scope-aware playback with exact ContentRef and transcript/media release binding, generation-aware audio delivery and stop/resume on account/permission changes. No fallback by bare material ID. Verify original segment on actual native/Web playback. New cloud sentence offline cache and revocation policy remain incomplete.
3. Private-only legacy migration rehearsal from a representative backup: map stable owner/material and release, verify source bytes, build indexes, preserve pending words/tombstones/progress/bookmarks and compare counts/digests/readback; resumable, idempotent and reversible cutover. Existing private materials must not become platform content without verified distribution rights. No production migration has been performed. Synthetic v32/v33 upgrade fixtures only.
4. Production rollout: full app/device regression, query index deployment and real cost/latency check, IAM/entitlements/rate limit review, old/stale index retention and cache purge, explicit backup and rollback. No flags enabled, no merge/deploy before these pass.

No actual audio playback or full-device verification performed. 40-minute benchmark simulated time/remote transport, not network billing.
