# Phase 3.2 — Shared & Private Content Architecture Foundation

## Implemented local candidate
- Additive SQLite v33: content_cache_releases (immutable manifest), content_cache_heads (monotonic generation and nullable current release), content_cache_occurrences (derived postings with indexed lemma lookup).
- Namespace includes Firebase project, local account and cloud owner; content identity includes scope, owner, material and release. Platform cache and private cache are distinct. Local platform lookup requires exact release grants. These grants are NOT server authorization.
- Artifact descriptor: extensible slot/kind, SHA-256, byte length, media type and schema version. Manifest ordering is deterministic in Dart; cross-language canonical serialization and actual byte verification require acceptance.
- Apply and remove operations compare expected generation. Manifest identity cannot mutate. Same generation and same manifest replay is idempotent. Current pointer and postings update in a SQLite transaction. A tombstone rejects old events. Rebuild requires matching current generation and digest.
- Local lookup uses bounded keyset pages, max 100 rows and 100 platform release grants. This is a cache API, not the eventual scalable remote search service. It does not provide snapshot isolation across pages when content changes.
- No live integration or replacement of existing catalog/vocabulary repositories. Legacy rows and pending operations remain untouched. v32 migration test uses a synthetic prior schema fixture, not a production backup.

## Candidate remote boundary (not deployed)
- Platform content namespace: platformMaterials/{materialId}; immutable release descriptors and scoped artifact references; publisher-only writes.
- Private content namespace: users/{uid}/privateMaterials/{materialId}; authenticated ownership enforced by server and rules. Read-only delegated accounts require explicit authorization.
- User vocabulary remains separate. Saved word identity never includes copied shared occurrences.
- Shared search index created once per authorized platform release; private index built only in owner scope. Remote queries derive viewer identity server-side and apply authorization before pagination. No broad index download or per-saved-word fan-out.
- Storage bytes content-addressed within authorization scope; SHA-256 is integrity, not entitlement. Release visibility must depend on validated artifact bytes and index publication. Remote fencing, atomic projection/visibility and deletion/retention require separate failure-injection acceptance. No public reclassification of historical content without rights verification.
- Existing local cache can retain old immutable manifests; retention, private deletion and revoked platform cache purging need a policy before production. Do not allow a local grant to override a server denial.

## Next
Implement the transcript-to-occurrence builder and remote publication/read contract, with shared/private index authorization, cross-language manifest fixtures, stale publisher tests and bounded query benchmark. Integrate into UI only after parity tests, and perform migration only after multi-account emulator and device acceptance. No production changes in this phase.
