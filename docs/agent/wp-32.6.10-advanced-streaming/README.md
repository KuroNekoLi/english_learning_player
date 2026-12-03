# WP-32.6.10 — Advanced Streaming & Buffer Optimization

2026-12-03. Baseline a783f93. Physical iPhone acceptance explicitly deferred. No device operation, cache clearing, original media modification, Firebase writes, deployment or push. Native cache flag stays false by default.

## 1. Initial buffer / chunk tradeoff (measured, default retained)

Run `flutter test --no-pub --reporter expanded tool/startup_buffer_benchmark_test.dart`. Real localhost HTTP, actual disk NativeCacheBackend, synthetic immutable 2 MiB payload, same pooled client, rotating order, 12 samples per chunk size. Controlled service time: 1 MiB/s, 25ms per request, 35ms per new socket. First client read 64KiB, then read remaining bytes through 1MiB. This is not the native decoder's required buffer or audible TTFA. p95 nearest rank (n=12 => max).

| Chunk | First 64KiB median/p95 ms | Origin bytes for first read | 1MiB median/p95 ms | Origin requests / 1MiB |
|---|---:|---:|---:|---:|
| 128KiB | 199.2705 / 237.417 | 131072 | 1353.4645 / 1405.974 | 8 |
| 256KiB | 327.493 / 334.390 | 262144 | 1223.8215 / 1259.729 | 4 |
| 512KiB | 583.151 / 592.214 | 524288 | 1157.473 / 1175.870 | 2 |

Smaller chunks reduce short-read service time, increase repeated requests and cache metadata/write work. Keep 256KiB, existing AdaptivePrefetchBudget, persistent cache format, just_audio/native buffer settings. Further actual decoder/weak-network measurement required. Raw aggregate: startup-buffer-benchmark.json.

## 2. Resume-aware prefetch (implemented, gated)

New m4a_resume_index.dart bounded parser of already integrity-checked, version-keyed cache prefix. Requires complete front moov and first mdat header, one self-contained mp4a audio track, stts/stsc/stsz/stco or co64, consistent sample/chunk counts, bounded offsets within mdat, no fragmented or unsupported timing/size/encryption structures. Supports no edit or one version-0 normal-rate, nonnegative media-time edit. Rejects complex edits, missing/truncated index, external references and invalid data; fallback to chunk zero. Bound prefix <=1MiB (currently first cache chunk only), max 262144 samples, max 1024 boxes per traversed container. Apple format reference: https://developer.apple.com/documentation/quicktime-file-format/using_sample_atoms ; https://developer.apple.com/documentation/quicktime-file-format/time-to-sample_atom ; https://developer.apple.com/documentation/quicktime-file-format/chunk_offset_atom .
Local resume hint only when catalog audioSha256 matches newly authorized descriptor; parser uses the actual media version's cached prefix. No extra origin index fetch, no linear byte/time estimate, no decoder seek override, no extra speculative chunk. Existing 256KiB/candidate, scope, consent, epoch, active-source and rolling budget guards remain. If prefix already cached and supported, choose chunk containing sample at saved time. A cold first attempt may still only warm chunk zero. Saved position can be stale; this is a hint, not guaranteed to match decoder access or remote resume.
QA: `flutter test --no-pub --reporter expanded tool/m4a_resume_index_qa_test.dart` generated 120s VBR AAC with priming edit, 5169 packets, 41 distinct sizes, 7/7 sample offsets match ffprobe; tail moov, truncated and out-of-duration return null. Unit fixture checks co64, variable sizes/durations, edit, invalid offset/count, complex edit, fragmentation, external reference, zero sample size, truncated data; gateway verifies fallback, exact one origin chunk, same-version cache reuse, different-version isolation and denied guard.

## 3. Resume transport benchmark

Run `flutter test --no-pub --reporter expanded tool/startup_resume_benchmark_test.dart`. Real generated VBR AAC, actual native cache/gateway and localhost Range HTTP. Both variants start with identical cached prefix, no other cached chunk. Position 89000ms, exact sample offset 2339359, target chunk starts 2097152 (256KiB). 12 alternating samples per variant, simulated 25ms request + 35ms new socket. Foreground reads same target chunk and asserts byte equality.

| Metric | Prefix-only median/p95 | Resume-aware median/p95 |
|---|---:|---:|
| Prewarm ms | 9.6425 / 18.142 | 107.813 / 139.451 |
| Gateway open to target chunk received ms | 95.6765 / 133.488 | 26.5095 / 45.981 |
| Foreground origin requests | 1 | 0 |
| Total origin requests | 1 | 1 |
| Total origin bytes | 262144 | 262144 |

72.3% lower median foreground target chunk time; cost moved before click, not eliminated. Not a decoder or real Firebase benchmark; missed predictions may add traffic. Raw aggregate: startup-resume-benchmark.json.

## 4. Prefetch effectiveness (implemented, Debug-only observation)

Each attempt retains original anonymous ID for late validated origin response, not attributed to the next candidate. Report charged reservations separately from validated full response payload bytes (excludes partial/failing bodies and wire overhead). Observe stored chunk, authorized cache read, origin refetch, scope revocation, superseded, tracking-limit and window-closed-unobserved. In-memory map by media version/chunk, max 32 records, ten-minute observation window lazily pruned on activity, anonymous observation IDs in bounded journal. A cache hit indicates authorized disk read, not audio heard; unobserved/expired tracking is not proven wasted bytes. No persistent cross-restart consumption or eviction accounting; some concurrent cache hits may be missed. Use `python3 tool/summarize_startup_diagnostics.py --file /path/to/export.jsonl`. No account ID, cache key, media title/path or signed URL in new events. Web JS markers absent; native Release not built/verified.

## 5. Remaining work and design decisions

- Firebase Descriptor: audited existing NativeFirebaseHttp persistent client and FirebaseSyncRuntime guards. No cross-request descriptor reuse or server authorization optimization implemented; preserve fresh signing/consent/deletion/version checks. Real API stage latency not yet measured.
- Next Material Prefetch: no explicit next-material playback queue in current player; do not guess from folder sort or speculate while active. Deferred until queue contract and foreground buffer/seek/clip priority have safe evidence.
- Fast Start: keep existing read-only `python3 tool/audit_m4a_faststart.py /path/to/new/media --strict` opt-in preflight. No integrated automatic remux/import/publish gate this round; no existing corpus modified. Previous 290 nonresident skipped; 5 local samples previously faststart. Container reordering changes hashes even if PCM identical.
- Native decoder cancellation and buffer configuration, actual Firebase/mobile networking, true tap-to-ready and audible TTFA, real device and native Release gates deferred by request. No emulator added.

## Acceptance

Full Flutter suite 612 PASS / 5 pre-existing SKIP / 0 FAIL; analyze 0 issues; targeted cache/index suite 43 PASS; explicit FFmpeg/FFprobe QA and both controlled benchmarks PASS; Python summary 4 PASS + audit 2 PASS; Web JS Release build PASS (existing flutter_tts Wasm dry-run warnings, no Wasm build claim). ELP_PREWARM, ELP_STARTUP, prefetch_observation, prewarm_origin_received, startup_prefetch_hit absent in built main.dart.js. Git diff --check PASS. No dependencies/schema/chunk-policy changes. Preserve feature opt-in and previous reliability guards.
