# WP-33.9 — Migration / Rollout Plan (草案)

狀態：需依最終 ADR 補完。尚未變更 Rules、Indexes 或正式 Firebase。

1. Protocol version 由客戶端能力及 cursor scope 明示；舊客戶端繼續使用目前 full catalog path。
2. 新資料欄位/collection 必須向下相容；Firestore Rules 先在 Emulator 驗證 owner write、reader read-only，再規劃部署。正式部署需另外授權。
3. Indexes 依 Emulator query 錯誤產生最小項，先檢查部署 diff；不得擅自部署。
4. 既有 manifest 的變更 metadata 若不能由既存欄位可靠取得，採分批可重跑 backfill；先在合成資料測量，不對正式教材跑大量寫入。
5. CodePilot publisher 若不支援同一 transaction protocol，保留 poll/full-reconciliation fallback；只有每一 writer 都可被觀察後才啟用 delta-only。
6. Feature flag 以 project/account scope 控制。首發可 shadow-run delta 與 full reconcile，記錄一致性差異但不重複發布使用者內容；其後逐步擴大。
7. Cursor invalid/gap、unsupported protocol、差異、索引缺失、通知丟失或連續失敗可切回 full sync；先修復本機資料，再 checkpoint。
8. Rollback 保留新增 cursor/journal，不直接刪除資料；舊版仍能讀既有資料。正式資料刪除/backfill/rules/index/deploy/release 均需另行授權。
