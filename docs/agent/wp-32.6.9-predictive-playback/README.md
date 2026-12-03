# WP-32.6.9 — Predictive Playback & Startup Acceleration

Date: 2026-12-03. Baseline main 886e2bb. No migration, corpus rewrite, production deployment or device restart.

## Work packages and actual status

| WP | State | Evidence and remaining acceptance |
|---|---|---|
| 32.6.9.1 Baseline | Partial | WP32.6.8 local/warm/cold transport baseline retained; new controlled gateway benchmark, 12 samples per mode; no real-device trace-to-ready, actual tap-to-ready or audible TTFA yet. |
| 32.6.9.2 Library connection prewarming | Implemented, gated | Wi-Fi/Ethernet heuristic permits an authorized first-chunk GET through the existing NativeRangeFetcher/HTTP pool; a hit may require no GET. No fake HEAD, dummy socket, or periodic keep-alive. No guarantee that idle connection survives a long browse. Existing ELP_NATIVE_STREAM_CACHE flag remains false by default; native prewarm only when explicitly enabled on supported real Firebase endpoint. |
| 32.6.9.3 Media Cache initialization | Implemented | Authorized cloud candidate initializes manager recovery ahead of open. Failed creation retry uses identity guard; same manager retries recovery. On unknown/mobile network only local infrastructure, no speculative audio GET or signed URL call. |
| 32.6.9.4 Firebase API/descriptor prefetch | Partial | Existing NativeFirebaseHttp already reuses account-scoped HttpClient. Candidate descriptor fetched through current server authorization with hydrate:false; used for bounded first chunk, not retained or reused as foreground authorization. Foreground requests fresh signed URL to preserve server permission/version checks. No separate URL cache. Already-started descriptor request may finish after cancellation; guards prevent its result from starting audio prefetch. |
| 32.6.9.5 Intelligent Prefetch | Implemented, gated | Library/folder list actual visible row geometry + latest incomplete playback candidate first. 500ms after settled scrolling, up to 2 candidates, 1 speculative task. No all-library download. Active source (including paused) blocks speculation; next-track prefetch while active not implemented. |
| 32.6.9.6 Initial Buffer | Deferred | Native decoder/initial-buffer requirements not measured. Keep existing 256 KiB chunks, adaptive budget and player load config. No guessed tuning. |
| 32.6.9.7 Resume-aware Startup Cache | Partial | Cache chunk 0 by immutable profile/media/version key. A previously prefetched and verified first chunk can be read without origin GET; debug marker records observed authorized disk hit before ready. No exact time-to-byte index for resume, so no linear estimate or speculative seek near resume. |
| 32.6.9.8 Loopback Gateway | Evaluated, partial | Cache initialization moves recovery off critical path. Benchmark gateway open median 2.435 -> 0.771 ms, no strong first-chunk gain without prefetch. Keep per-source ephemeral capability and server creation; no unsafe server reuse. |
| 32.6.9.9 Fast Start Pipeline | Partial | tool/audit_m4a_faststart.py is read-only top-level atom preflight, --strict for publication gate. Tests cover front/tail/truncated/extended atoms and symlink. 290 nonresident iCloud items skipped; prior 5 local samples faststart. Does not verify full MP4 semantics or automatically remux/import/upload. WP32.6.8 synthetic PCM-equivalent remux evidence retained. |
| 32.6.9.10 Web Preconnect | Implemented | Static storage.googleapis.com browser hint in index.html; no credentials or signed path, browser controls reuse. Web does not use native cache prefetch. JS Release verified. |
| 32.6.9.11 Budget/cancel/isolation | Implemented, automated QA | 256KiB/candidate, 512KiB/round, 4MiB/10min rolling byte ceiling plus max 8 attempts/10min (effective 2MiB under current chunk limit), count before origin; no refunds on failed/cancelled attempts. Budget and de-dup are in-memory per scoped coordinator, not persistent or cross-account. Wi-Fi/Ethernet interface heuristic not proof unmetered; unknown/mobile/VPN/mixed no audio prefetch. Background, scrolling, tap, account change, consent epoch and gateway open/revoke stop speculative work. Prefetch does not reactivate revoked scope; foreground separately authorizes. Foreground and speculative flights isolated, queued foreground prioritized, no shared failure; overlap may briefly duplicate a chunk before cancellation. |
| 32.6.9.12 Diagnostics/acceptance | Partial | Debug ELP_PREWARM and anonymous journal events; aggregated attempt outcome/duration, charged byte reservation and observed startup prefetch hits. No reliable actual wasted byte/consumption rate or audible TTFA claim. 606 PASS/5 SKIP, analyze clean, Python 5 PASS, benchmark PASS, Web JS Release PASS; actual iOS/Android Firebase, decoder, network/metering and native Release pending. |

## Controlled performance evidence

Run flutter test --no-pub --reporter expanded tool/startup_prewarm_benchmark_test.dart. Actual local HTTP origin, production native range/cache and loopback gateway with synthetic 2 MiB bytes, isolated temp directory, same pooled transport across variants, 256KiB chunks, 1MiB read. 25ms simulated origin delay each request + 35ms once/new TCP connection; 12 samples per mode, rotating order; p95 nearest-rank (n=12 => max). No Firebase authentication network, real TLS or native audio decoder measured.

| Metric (ms) | Cold median / p95 | Initialized median / p95 | Prefetched median / p95 |
|---|---:|---:|---:|
| Preparation before open | 0.004 / 0.315 | 1.524 / 2.985 | 98.7705 / 122.321 |
| Gateway open | 2.435 / 13.244 | 0.771 / 2.172 | 0.7455 / 1.392 |
| Open to first 256KiB received | 79.054 / 123.805 | 79.514 / 95.709 | 9.2065 / 26.813 |
| Open to first 1MiB received | 195.622 / 242.727 | 197.503 / 361.755 | 126.5885 / 154.734 |

Prefetch moves one origin GET and 262144 bytes before formal open. First chunk median 88.4% lower, first 1MiB median 35.3% lower. Foreground GETs 4 -> 3, bytes 1048576 -> 786432. Total GETs=4 and total bytes=1048576 for all clicked fixtures. Missed candidates add speculative traffic; benchmark does not measure real candidate hit rate. Cache-init-only did not improve first-chunk median, so no gateway server reuse or buffer adjustment. Raw aggregate: startup-prewarm-benchmark.json.

## How to validate
- Keep original Firebase defines. Re-run native Debug using existing configuration and --dart-define=ELP_NATIVE_STREAM_CACHE=true (not Hot Reload). Example: append to existing Android Studio Additional run args; do not replace existing defines. No production default change.
- Wi-Fi/Ethernet, no active source, open library or folder with cloud-only materials. Stop scrolling >500ms; inspect ELP_PREWARM. Select recent or visible candidate and compare ELP_STARTUP stages/observed hit. Compare separately with native prewarm disabled fixture/previous version; don't claim audible TTFA from ready.
- Export Debug playback journal and run python3 tool/summarize_startup_diagnostics.py --file /path/to/export.jsonl. Reserved chargedBytes is not actual bytes or wasted bytes. startup_prefetch_hit is an observed authorized read before ready; marker bounded and memory-only. No URLs, account/material IDs or title in prewarm rows.
- python3 tool/audit_m4a_faststart.py /path/to/new/media --strict is optional read-only preflight. No hydration, remux or upload. It checks atom ordering, not full file decoding.
- Web hint remains in built HTML; ELP_PREWARM, ELP_STARTUP, startup_prefetch_hit, prewarm_begin absent in release JS. Existing flutter_tts Wasm dry-run warnings remain, JS build successful.
- No device restarts, new emulators, source media writes, push/deploy. Existing native cache flag remains false pending device gate. No real device availability or audible output acceptance this round.

## Follow-up gates
Actual native devices: 12+ repeat cold/warm/prewarm opens (record network, materials, config); real authorization/consent switch and OS metering; startup hit/waste measurement and play-button-to-audible (or clearly labelled first-position-advance proxy); native decoder buffer profile; precise resume index; optional integration of preflight in new publication pipeline. Preserve WP32.6.7 native cancellation constraints.
