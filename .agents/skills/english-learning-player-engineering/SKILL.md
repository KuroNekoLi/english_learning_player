---
name: english-learning-player-engineering
description: Build, refactor, debug or review this Flutter Android/iOS/macOS/Web English listening app, including M4A/MP3 playback, bilingual SRT alignment, offline sync, Firebase, iCloud folder monitoring and cross-device progress. Load for any task inside this repo, including architecture-sensitive iteration, GitNexus discovery, impact analysis and Architecture Health ratchet review.
---

# English Learning Player — Project Engineering Skill

## Before changing code
1. Read repository `AGENTS.md` and `docs/README.md`.
2. Identify exactly one `WP-xx` from `docs/11-work-packages.md` and read only the corresponding domain spec.
3. Check actual Git working tree and the current installed Flutter/Dart SDK; do not assume dependencies or cloud credentials exist.
4. Invoke relevant official Flutter/Dart Skills under `.agents/skills/` for architecture, widgets, responsive UI, unit tests and analyzer.
5. State inputs, processing logic, outputs and failure behavior before implementation.

## Implementation rules
- Use Riverpod to wire immutable ViewModel states; Flutter widgets only render and forward events.
- Keep `AudioEngine` as the sole playback gateway, test `just_audio` behind a fake.
- Treat SRT parser, filename matcher, cue time aligner, repeat, progress resolver as isolated pure Dart units.
- Use integer milliseconds and half-open intervals `[startMs,endMs)`; preserve original SRT and manual overrides.
- Repository controls SQLite local source of truth, cloud operations flow via durable Outbox with idempotency and retry.
- Firebase Auth UID scopes every private resource; verify Security Rules in emulator; do not log private SRT bodies or tokens.
- Native iCloud folder selection must be user-authorized and security-scoped, Mac only for MVP; do not promise arbitrary iOS background sync.
- No changes to source iCloud files, no deletion of cloud study material merely because a source file disappeared.
- For native or platform claims, cite real builds/devices; fake-only tests are not platform verification.

## Architecture-aware iteration (V2)

Read `docs/agent/architecture-health/README.md` for the measured baseline and known limitations. `baseline.json` is the historical Phase 3 reference, not the current truth or an automatic allowlist. Keep the MVP policy in AGENTS.md authoritative; never create parallel architecture frameworks or rewrite unrelated code to improve a metric.

### 1. Choose the smallest verification scope
- **Lightweight:** copy, spacing, isolated visual changes, documentation or a small local fix without changed architecture contracts. Inspect the existing implementation and targeted diff/test; no mandatory graph or full architecture scan. Escalate if dependencies, ownership or behavior change.
- **Architecture-sensitive:** new/replaced service, repository, provider, shared domain model, cross-feature dependency, refactor, deletion of shared code, or a change to playback, lifecycle, sync, Firebase cost, account isolation or persistence contracts. Perform discovery, impact analysis and before/after Architecture Health review; also run the appropriate targeted behavioral tests.
- For research/prompt-only requests, use the same risk classification and read current sources; do not implement or commit. Put applicable checks in the Development Prompt rather than requiring a separate work package for every small change.

### 2. Discover and reuse before implementation
- Confirm the ELP root, Git status, HEAD and existing changes. Never overwrite another Agent's work. Search existing APIs, providers, tests and domain types; prefer extending the existing owner over adding another helper, service, database writer or player.
- Prefer CodePilot's project-scoped code intelligence route (GitNexus, source/Symbol Search, Memory) when available. Check GitNexus status and repository/branch/content freshness; a matching commit alone is insufficient, especially for dirty worktrees. Use the exact file or UID to disambiguate.
- Local CLI alternatives from ELP root (replace uppercase placeholders with actual symbols/paths):
  ```sh
  gitnexus status
  gitnexus query "FEATURE OR FLOW" -r english_learning_player
  gitnexus context SYMBOL -f lib/PATH.dart -r english_learning_player
  gitnexus impact SYMBOL -f lib/PATH.dart -r english_learning_player --include-tests
  ```
- For architecture-sensitive edits, inspect upstream/downstream callers as appropriate, relevant tests, DI bindings and side effects. Verify all material claims against current Dart source. Graph results are leads, not proof: interface dispatch, Riverpod, casts, callbacks, conditional imports, generated/cross-language code and truncated flows may be missing. Zero callers or low risk does not prove dead code or safety. Use source search and direct inspection to fill gaps.
- A clean revision and Up-to-date index are not semantic attestation. For the ELP owner-configured Phase 7 route, inspect the known-caller canary (savePosition in PlayerSessionResources); on an unconfirmed probe, use scoped source search and disclose graph limitations. If a known relationship is lost or the symbol UID/type is invalid, investigate a full `gitnexus analyze --force --no-parse-cache --index-only --workers 2 --name english_learning_player .` rebuild only when safe; do not treat a successful canary as whole-graph correctness.
- If stale and safe to refresh the local index, use `gitnexus analyze --index-only --workers 2 --name english_learning_player .` (no AI-context injection, no embeddings, no auto-commit). Do not modify global config or other repos. If a provider/index is unavailable or CodePilot declines to attest it, fall back to scoped source search and record PARTIAL/BLOCKED; do not stop an otherwise safe small task or claim a graph check passed.

### 3. Capture and compare Architecture Health
For architecture-sensitive changes, take a fresh pre-edit snapshot in a unique temporary directory (never overwrite the historical baseline):
```sh
audit_dir=$(mktemp -d "${TMPDIR:-/tmp}/elp-health.XXXXXX")
python3 -B tool/architecture_health.py --output "$audit_dir/before.json"
# After implementation, in the same shell or using the recorded absolute audit_dir:
python3 -B tool/architecture_gate.py --before "$audit_dir/before.json" \
  --json-output "$audit_dir/gate.json"
```
- Check schema/threshold compatibility, parse diagnostics, unresolved imports, HEAD/source hashes and concurrent changes. The tool checks source stability during each run; it cannot attribute unrelated edits between runs. Compare the task diff and preserve pre-existing changes. If the pre-edit snapshot was missed, use an independently verified comparable source revision or report the comparison as incomplete; do not mislabel the old historical snapshot as before.
- Compare stable identities, not just counts: SCC file membership AND internal edge tuples (source, target, kind, conditional); layer candidates (rule, file, target, conditional); module directions/fan-out and cross-feature edges; classes (file, name); methods (file, class, name, disambiguated by declaration/signature); clone pairs (two stable endpoints). Line numbers are evidence locations, not identities. Account for renames/moves and ambiguous overloads by reviewing source/diff.
- Run the executable Architecture Gate for architecture-sensitive implementation tasks; exit 0 PASS/PASS_WITH_WARNINGS (review warnings), exit 1 FAIL (fix blockers), exit 2 BLOCKED (resolve missing/stale/incompatible evidence). The default after scan validates current working-tree source and compares against both task before and history. Do not substitute history for before, overwrite existing reports, or claim a live pass from offline comparison. Reuse the recorded absolute audit_dir and a new report filename after fixes.
- Compare both the task-local before/after and the historical baseline for trend. Inspect changed/new candidates even when totals decrease. No automatic baseline replacement, blanket exceptions or score manipulation. Treat a schema/threshold change or failed scan as incomparable until revalidated.

### 4. Ratchet principle (do not make architecture worse)
**Must resolve new confirmed regressions before declaring the architecture-sensitive task complete, unless the user explicitly approves a narrow exception.**
- No new unapproved import cycles or added internal cycle edges; preserve the existing conditional Native/Web factory-adapter patterns only where justified. Existing cycles are known debt, not permission to expand them.
- No new confirmed layer violation: View must not directly persist DB/cloud data or own infrastructure clients; Domain must remain independent of UI/platform SDK and concrete data implementations; Core must not gain feature-specific reverse dependencies; a Repository must not directly instantiate another concrete Repository. Distinguish composition roots, interface/DTO imports and valid platform adapters from violations.
- Preserve AudioEngine as the sole playback gateway, account/UID isolation, transaction atomicity, Outbox idempotency, offline behavior and Firebase cost constraints. Do not duplicate authoritative writers or introduce new uncontrolled remote polling.
- **Review warnings (not numeric hard failures):** new/increased coupling, classes >=300 lines or >=25 implemented declarations, methods >=80 lines or decision score >=15, exact duplicate candidates >=60 tokens, normalized whole-body/fragment candidates per baseline thresholds. Inspect increased complexity of touched symbols even below thresholds; justify necessary growth, reuse where safe, remove redundant old paths. Do not split a cohesive class merely to reduce line counts.
- Existing unrelated debt need not be fixed. Improve touched code when it is safe and within the authorized scope; avoid broad refactoring, artificial abstractions or speculative requirements. Document any approved exception with exact edge/symbol, reason, risk and follow-up in the existing WP/decision record.
- AST candidate counts are not verified violations; complexity score is not McCabe; frontend-only audit excludes native/JS backend and runtime behavior. Do not claim full-stack certification.

### 5. Verify the change and report
- Review scoped Git diff and use `gitnexus detect-changes --scope all -r english_learning_player` where graph evidence is usable; distinguish unrelated/staged changes from this task, then verify relevant callers and run targeted Flutter analyzer/tests and applicable platform checks under AGENTS.md.
- Recheck architecture after fixes. Report added/removed confirmed issues, warnings, approved exceptions, missing evidence and relevant before/after metrics; do not claim PASS for unrun checks. Keep output short for low-risk tasks. For architecture-sensitive tasks, record the comparison in the existing WP or task report; do not commit generated temporary snapshots.
- Respect explicit commit authorization; review staged scope before committing. Refresh the local graph after authorized commit when appropriate and verify its freshness; never push or deploy without permission.
- Keep the Phase 5 working-tree Gate for architecture-sensitive tasks. Phase 7 adds an independent parent-to-staged-tree check to the owner-installed local pre-commit hook and, once the new Gateway is deployed with the ELP policy, CodePilot commit-tree. Do not bypass either path. A documentation-only or unchanged non-generated lib Dart tree skips scanning; any changed in-scope Dart blob is checked at commit, including small edits. A changed runner/package pin, incomplete scan or new confirmed import regression blocks the configured path. Review warnings before committing; never use a clean worktree or agent-authored receipt as a substitute for staged-tree evidence. See Architecture Health README Phase 7. Review source/runtime contracts beyond its import and metric coverage; do not equate PASS with runtime correctness. Explicitly approved exceptions require recorded review; there is no automatic bypass.

## Editorial Reader UI tasks
- Load `docs/15-editorial-design-system.md`, `docs/design-system/editorial-tokens.json` and `docs/agent/wp-22-editorial-handoff.md` in addition to the relevant domain spec.
- Reuse EditorialTheme, EditorialColors, EditorialTypography, spacing/radius/size tokens and EditorialLanguageControl / EditorialListRow / EditorialPageHeading. Keep brand literals inside the design system; use the existing official sign-in assets unchanged.
- Keep playback state, intensive reveal rules, exact-word highlighting, per-cue translation, persisted subtitle appearance, authentication/read-only and sync contracts intact. Theme preference is device-local; do not sync it implicitly.
- Test both themes, constrained widths, system text scaling, keyboard/semantics and color contrast. Review rendered Golden diffs before accepting changes; do not regenerate unrelated baselines.
- User-confirmed visual baseline v1.0 is not a release gate PASS. Check WP-22 handoff for outstanding platform builds, accessibility and pre-existing T-FOLDER-08.

## Completion report
Include `WP ID`, files touched, tests run with observed outputs, FR/T-ID mapping, ADR changes, PASS/FAIL/BLOCKED and one recommended next WP. Do not claim unexecuted work succeeded or commit/push without permission.
