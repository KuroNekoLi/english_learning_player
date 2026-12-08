# Phase 7 - Outbox Identity Reconciliation

- An authoritative identity lookup precedes Storage upload. Validate owner, SHA, canonical material, tombstone, asset record and immutable object metadata. A missing identity allows normal publication; atomic identity creation remains the race boundary.
- An existing matching material ID can complete the operation without uploading the blob again. This checks Storage metadata, not a new full download/hash of remote bytes.
- Only an unpublished audio-only alias with an already projected canonical material and matching local asset can be retired transactionally. Preserve source bindings, offline bytes and operation history. No cloud delete or fabricated authoring receipt for the canonical ID.
- Fail closed for authored subtitles, learning content, progress, bookmarks, library changes, folder membership, dictionary context, unresolved operations or other known references. Manual sync requeues identity conflicts for one guarded retry.
- Serialize local import batches against reconciliation to avoid retiring an ID between audio and sidecar import. This is an in-runtime guard, not a multi-tab lock.
- Manual sync with pending media work or an identity conflict pulls the catalog before processing the bounded queue. Missing bootstrap state proceeds to direct identity check. Idle sync adds no extra catalog pull.
- Outstanding Phase 7.3: rich sidecar merge requires remote language-slot/version comparison, create-only/CAS writes, anchor validation and durable migration of progress, learning revisions and outbox references. Do not reuse the mutable learning Storage path for automatic conflict overwrite.
- Cross-device upload races can still leave an unused asset before final atomic material commit. No new global lease/heartbeat or automatic resource deletion. No production rules/data changes in this phase.
