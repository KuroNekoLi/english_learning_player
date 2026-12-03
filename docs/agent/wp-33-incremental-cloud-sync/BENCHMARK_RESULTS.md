# WP-33.8 — Benchmark Results

狀態：尚未開始最佳化後比較。基線見 [BENCHMARK_BASELINE.md](BENCHMARK_BASELINE.md)。

必須按環境拆表：Firebase Emulator/Firestore read/write log、Fake REST/Storage transport、SQLite NativeDatabase；不得把三者合併成單一「測量」。每個 100/500/1,000/5,000/10,000 數量及首次、無變更、少量增刪改、子集合獨立更新、離線復原等情境，記錄 request/read/write/bytes/duration/SQLite statements/cache/hydration。正式環境計費量不在此推論。

| 環境/情境 | 尺寸 | Reads/Writes | HTTP/Storage | Bytes | SQLite | Duration/Memory | 狀態 |
|---|---:|---|---|---|---|---|---|
| Fake | — | — | — | — | — | — | 待做 |
| Emulator | — | — | — | — | — | — | 待做 |
