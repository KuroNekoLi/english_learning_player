# Account Snapshot Size Benchmark

日期：2026-12-04（Asia/Taipei）。狀態：synthetic fixture benchmark 完成；SQLite import 和 Firebase Emulator actual document-size 對照尚未量測。

執行命令：

```sh
node --test test/firebase/account_snapshot_size.test.cjs
```

Fixture 依 WP-33 v1 source fields 建構：每筆材料混合中英文名稱、兩個字幕 tracks 和一個 Learning manifest；包含巢狀 folders、library field revision/opId、約 10% tombstones、約 12.5% standalone SRT manifests。每 40 筆插入長中英檔名；每 5 筆一筆 `sourceFileName=null`，模擬舊資料不可由顯示名推回原檔名。沒有放入正文或真實帳號資料。

| 教材數 | JSON UTF-8 bytes | Estimated Firestore document bytes | GZIP bytes | Serialize ms | Deserialize ms | Fixture estimate status |
|---:|---:|---:|---:|---:|---:|---|
| 291 | 302,490 | 270,388 | 12,751 | 2.805 | 1.565 | under 700 KiB |
| 500 | 520,547 | 465,118 | 22,215 | 0.826 | 1.750 | under 700 KiB |
| 1,000 | 1,042,686 | 931,265 | 43,481 | 2.732 | 3.787 | under 1 MiB; over 700 KiB |
| 2,000 | 2,095,879 | 1,869,531 | 86,281 | 3.180 | 4.208 | over Firestore limit |
| 5,000 | 5,259,142 | 4,687,870 | 215,851 | 19.954 | 32.620 | over Firestore limit |

Firestore document estimate follows official storage-size rules for UTF-8 field names/strings, typed values, document resource name and fixed overhead: [Firestore storage size calculations](https://firebase.google.com/docs/firestore/storage-size). The Standard edition document hard limit is 1 MiB; this benchmark uses a 700 KiB engineering threshold and moves larger snapshots to the planned Storage-pointer path: [Firestore quotas](https://firebase.google.com/docs/firestore/quotas). GZIP bytes do not affect Firestore document-size eligibility.

`Estimated Firestore document bytes` includes the snapshot path `users/synthetic-owner/snapshots/catalog`; it is a formula estimate over the synthetic map, not a live Firestore write/read result or billing measurement. JSON bytes include JSON encoding syntax and quotes, which Firestore's typed-value size formula does not count as document storage. GZIP timings (2.095, 4.145, 7.296, 8.731, and 47.546 ms in the same row order) and serialization times are one local Node run, not an SLA. Benchmark rerun 2026-12-04. Index storage and server projector read/write cost are outside this document-size number.

SQLite import time is **not measured** because the Account Snapshot SQLite importer and schema migration are not implemented yet. A later WP must time the real Drift transaction and verify cursor atomicity. The 1,000-material fixture is still below the 1 MiB hard limit but crosses the conservative threshold; a fallback is needed well before the hard limit. At 2,000 and 5,000, one-document Firestore snapshot is not viable.
