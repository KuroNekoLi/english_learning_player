# Word Bank VNext — content contract (approved direction, candidate implementation)

## Authority
- Platform content: publisher-owned, entitlement checked at the server for every lookup and playback. Distribution requires content rights.
- Private content: authenticated owner namespace; never infer ownership from media hash, title, or client-provided owner ID.
- User vocabulary: UID + normalized word key; retains existing revision/opId/tombstone semantics until a separately tested conflict preservation migration.
- Transcript/translation: authoritative immutable material release artifacts. Occurrence posting refers to scope, owner, materialId, releaseId, transcript SHA-256, segment ID, audio-time range and normalized lemma. No per-user duplication of discovered platform examples.
- Derived index: rebuildable, scope-aware, replace a material only when its authoritative current-release pointer matches the candidate generation. Removal/takedown invalidates search and cache authorization. Rebuild and publish atomically; reject stale writers.

## Pull and push
- Production V3 candidate: automatic catalog/progress passes omit wordBank; explicit manual sync may still include it. Visible word bank requests only wordBank. Queue uploads remain independent of visibility.
- List provider performs local reads only. Page entry handles existing local context discovery; historical context uploads remain until index cutover to preserve cross-device legacy examples.
- Detail queries require bounded pages, release-aware cache keys, server-derived scope, entitlement checks, owner deletion/takedown policy. Never fan out one remote query per saved word.
- Migration is additive: preserve existing snapshots and pending operations; prove mappings and compare old/new results before cutover. No production deletion or reclassification before acceptance.

## Current implementation boundary
ContentRef and WordOccurrence are typed foundations; WordOccurrenceIndex is an in-memory reference implementation, not a deployed index, authorization service, lemmatizer, or a production release-pointer CAS. It accepts already normalized lemmas. Persisted index, source extraction, actual server access rules, pagination, and UI source filters are follow-up work. Existing material ownership model remains unchanged. Shared content scope is not enabled in production. Group scope is reserved for a future contract, not implemented.

## Acceptance
- Two owners with colliding IDs see only their own private entries and entitled platform entries.
- New material adds occurrences without modifying saved vocabulary; revision replacement and deletion remove only derived postings for the intended material.
- No periodic wordBank pull during ordinary catalog/progress refresh; pending writes still drain. Re-entry catches up through V3.
- Multi-account emulator: deny unauthorized private access and platform write; verify deletion, stale release protection and pagination.
- Real devices: local-first list, offline recovery, source filtering, playback seek, background/foreground and request trace. No migration until these pass.
