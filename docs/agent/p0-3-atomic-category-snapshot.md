# P0.3 Atomic Category Snapshot V1 — staged release contract

- Path: `users/{uid}/syncV3/categoryTaxonomy`. Absent = compatibility mode. Present = server-owned active contract. Never delete/replace in live traffic.
- Shape: schemaVersion 1, ownerId, status ACTIVE, positive safe integer revision, recordsJson (sorted canonical folderName/folderParent/folderDeleted records, including tombstones). Limit 3,000 records / 700 KiB UTF-8. Unindexed recordsJson.
- All category writes must maintain this document in the same Firestore transaction as canonical source rows. Unchanged and material-only operations do not write it.
- App: deploy syncCategoryChange callable before a build with ELP_ATOMIC_CATEGORY_WRITES=true. The SQLite outbox must retain old-client writes rejected after activation. Callable returns the authoritative field version.
- Sites: both Explorer V2 and V3 transactions update taxonomy; direct client folder writes are rejected once the document exists.
- Publisher: when present, read taxonomy for planning; a short read-write transaction re-reads it, verifies the original document version, and commits canonical material pointers. Auto-provisioning writes category rows and taxonomy atomically. Readback validates current taxonomy. No canonical category query in active mode; invalid present document fails closed. Existing V3 Catalog projection receipt and content checks remain mandatory.
- Compatibility: absent taxonomy uses old authority path and the P0.2 advisory V3 partition reader. This does not authorize live activation alongside old Admin writers.

## Production activation gate (initial P0.3 design; implementation updated in P0.4.3 below)

1. Verify deployed new callable and both Explorer paths, updated Coordinator/Publisher and any other Admin scripts/credentials that can write libraryChanges, including legacy Mac and maintenance/migration tools. Inventory and retire or fence old Admin writers (Security Rules do not cover Admin).
2. Verify new App builds and Sites end-to-end; ensure all pending folder changes have synced. Deploy rules before activation. Old direct folder writes must fail after activation; material sync still succeeds.
3. Acquire maintenance, freeze and drain every writer including already-running invocations. Take an off-site backup; prove exact frozen canonical set and no pending recovery conflicts. Do not activate on incomplete/malformed rows.
4. Under reviewed production gate, bootstrap in one transaction from the complete canonical folder-field query. The current initializer is explicitly emulator-only. Add separate reviewed production activation implementation; do not bypass the guard.
5. Read back all records and compare taxonomy hashes; verify source/rules/callable/Publisher end-to-end on a disposable test category. Confirm 1 document advisory, 3 category reads per publication, zero category RunQuery on active paths, and no snapshot write for ordinary publication.
6. Release maintenance only after evidence passes. Rollback requires a fresh freeze/drain, restore a compatible writer set and reconcile canonical records; never roll back by simply deleting an active snapshot during live traffic.

No Production data, credentials, deployment, or migration are changed by these local source edits.


## P0.4.2 acceptance — 2026-12-11

- Windows Firestore Emulator v1.22.0: GET with a transaction query parameter triggered Java BYTE_STRING decoding failure. Publisher now POSTs documents:batchGet with one document name and the transaction in the JSON body. No extra category document read.
- TypeScript build and 39 Publisher/Coordinator tests passed. The cross-repository emulator test ran with ELP_PUBLISHER_TEST_MODULE set to the compiled Publisher: 1/1 passed, including the real REST transaction, old-client rules fence, stale-plan rejection, and atomic category creation.
- Production activation remains prohibited. Extend the production freeze gate to cover syncCategoryChange and all active writer revisions; independently confirm every Admin writer. Propagate ELP_ATOMIC_CATEGORY_WRITES to the native and web release build paths and validate the built versions before creating the snapshot. The bootstrap helper remains emulator-only.
- No production mutation, deployment, commit or push in this acceptance step.


## P0.4.3 release ordering and implementation

The production initializer is implemented separately from the emulator helper. The earlier P0.3 restriction on production initialization has been replaced by this reviewed, fail-closed CLI; the fixture helper remains emulator-only. Run `node tool/category-taxonomy-cutover.cjs check|preview|activate` with the explicit existing SSH target/identity and reviewed evidence file. Activation requires the exact preview plan hash and live gate hash, and revalidates the frozen provider state before the create-only transaction. The new callable is included in the category-specific freeze gate and the operator must independently attest compatible deployed writers. No attestation is synthesized by the CLI.

Release builds default to the callable (native Dart product mode; Web build script explicitly defines ELP_ATOMIC_CATEGORY_WRITES=true). Deploy the compatible callable before distributing these builds. Debug tests retain the old route unless opted in. Do not activate the snapshot until every deployed writer is compatible, pending folder changes are reconciled, and the final frozen backup and restore evidence are verified. A release branch or successful emulator test is not a production attestation.
