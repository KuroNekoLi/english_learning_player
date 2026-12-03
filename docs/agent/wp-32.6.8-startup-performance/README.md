# WP-32.6.8 — Playback Startup Performance Optimization

Date: 2026-12-03. Baseline main e19b153. Scope: native HTTP Range transport, measurement and read-only media audit. No schema change, media rewrite, cache clearing, account-policy bypass or production deployment.

## Observed bottleneck and implementation
- Existing NativeRangeFetcher created and force-closed an HttpClient for each 256 KiB request. No persistent transport reuse; repeated TCP/TLS setup is possible on a real HTTPS origin.
- Reuse only exclusively checked-out idle HttpClients, max four idle globally, profile-scoped, one active request per client, 15s idle socket timeout. No request headers/signed URLs are stored in the pool; endpoint and response validation still apply per request. Recycle only a fully consumed, verified 206 response; errors, timeout, cancellation, scope revocation and reader close discard/close the relevant clients. Completed cancellation tokens cannot close a reused client. NativeRangeReader still bounds global/per-media flights, deduplicates chunks and validates leases.
- No changes to chunk size, adaptive prefetch, native decoder/load/seek ownership, consent/version policy, local resume budget, or data contracts. Cache index enumeration and metadata I/O remain candidates, not optimized without a representative baseline.

## Reproducible transport benchmark
Run: flutter test --no-pub --reporter expanded tool/startup_range_benchmark_test.dart
Real localhost HTTP, synthetic 2 MiB fixture, actual temp-disk NativeCacheBackend, 256 KiB chunk, four sequential chunks, 12 samples per variant and delay, alternating fresh/pooled order. Fresh variant disables reuse to reproduce prior per-request client lifecycle. Artificial 35ms delay applied once per new remote TCP port is a controlled connection-cost model, NOT a real TLS/Firebase measurement. Zero-delay control also run. p95 nearest rank (n=12, thus max). See startup-range-benchmark.json for raw aggregate metrics.

| Connection cost model | Metric | Fresh p50 / p95 (ms) | Pooled p50 / p95 (ms) |
|---|---|---:|---:|
| 0ms | cold first 256KiB | 9.168 / 30.201 | 8.5565 / 10.813 |
| 0ms | cold first 1MiB | 32.1095 / 70.693 | 30.471 / 48.821 |
| 0ms | warm first 256KiB | 12.7445 / 21.396 | 11.9955 / 17.388 |
| 0ms | warm first 1MiB | 44.108 / 60.757 | 43.4155 / 91.156 |
| 35ms | local first 256KiB (common baseline) | 0.244 / 0.403 | same |
| 35ms | cold first 256KiB | 47.9225 / 50.321 | 49.8395 / 52.171 |
| 35ms | cold first 1MiB | 190.919 / 211.865 | 77.3 / 84.401 |
| 35ms | warm first 256KiB | 15.794 / 24.38 | 15.513 / 23.778 |
| 35ms | warm first 1MiB | 64.299 / 73.871 | 57.7965 / 68.772 |

35ms model: cold 1MiB median improves 59.5%; 4 TCP connections -> 1, 4 HTTP requests and 1,048,576 origin bytes unchanged. Cold first-chunk median slightly worsened (47.9 -> 49.8ms); first connection still necessary. Zero-delay warm-window p95 increased; not evidence of warm-start improvement. Warm reads issue zero extra origin requests. No audible TTFA or end-to-end click-to-ready claim from these numbers.

## Read-only M4A audit
iCloud English-learning folder: 290 M4A/MP4 entries, all marked nonresident (dataless flag or zero allocated blocks); deliberately skipped without hydration. Separate Downloads folder: 5 resident M4A; all have moov before mdat. Not representative of the entire Firebase collection. Synthetic 120s AAC fixture remux with ffmpeg -c:a copy -movflags +faststart: moov marker moved from byte 1444220 to 32; 1465670 bytes unchanged, ffprobe codec/sample rate/channels/duration equal and decoded PCM SHA256 equal. Temp copies cleaned. Do not remux original corpus: container SHA may change and requires coordinated manifest/version publication. Audit future media before publishing, not an unconditional rewrite.

## Device measurement and next gate
Existing ELP_STARTUP traces have source kind, stage durations and readiness. New aggregate tool:
python3 tool/summarize_startup_diagnostics.py --file /path/to/export.jsonl
Reports per platform/source trace-to-ready median/p95, stage durations, errors/cancellations/incomplete stages; no titles. Origin-observed/no-origin-observed groups are NOT proof of actual cold/warm state (lower-level events are material-correlated). Trace start is inside open(), not physical tap timestamp; ready is not audible output. Obtain fresh Debug runs on actual iPhone/Android using known local, confirmed warm, and first-use cloud materials, separate actual play-button-to-first-audible or first-position-advance instrumentation. Existing targets 300/800/2000ms remain unverified. No device journal available in inspected Mac journal locations; existing running iPhone app left untouched. No changes to auth checks or native cancellation; remaining WP-32.6.7 native acceptance applies.

## Acceptance
24 native range tests including new sequential socket reuse, late-token cancel, active parallel cancel isolation, error discard, cross-profile isolation and revoke. Full Flutter suite 597 PASS / 5 existing SKIP / 0 FAIL; analyze 0 issues. Benchmark explicit test PASS; Python summary 2 PASS. No new emulator, no original media edits, no push/deploy. Web release build not repeated for native-only transport change; physical-device Firebase HTTPS/TLS keep-alive and performance are pending.
