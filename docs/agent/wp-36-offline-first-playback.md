# WP-36 — Offline-first Playback & Firebase Read Optimization

## P0 Hotfix（2026-12-09）

使用者回報完整下載後關閉同步，無法播放或閱讀字幕與教材。根因：開啟播放器時仍背景刷新遠端進度，consent_required 被當作整個 session 的授權失效，清掉已載入的本機資源；Native 撤回同意清理也需區分離線檔與遠端串流。

- MediaSource 新增明確 isLocal provenance，只有 app-owned 本機 MediaStore.open 成功的 file/blob 才為 true，不以 URI scheme 或 UI 的 hasOfflineAudio 推測來源。
- 同步關閉時遠端入口先檢查 consent；取得遠端 source 後再檢查 consent/account/cache generation，失效時釋放資源。不改本機 SQLite、音檔、字幕或 Learning Content。
- 早到或晚到的 consent_required 不再撤銷已下載本機音訊；未決定來源時暫存授權錯誤，仍禁止遠端播放。Native/Web 撤回同意 callback 只卸載遠端 source，consent epoch 攔截尚未完成的遠端開啟；真正帳號切換維持原清理。Native streaming cache 仍撤銷，不把串流分片當完整離線檔案。
- 核心回歸 26/26、擴大回歸 132/132；8 個修改 Dart 檔 Analyze 0 issues；Architecture Gate 0 blockers / 8 warnings。GitNexus index 及 runner stale，使用現行源碼 caller/DI 查核與本次 fresh architecture baseline；未宣稱圖譜驗收。既有 PlayerViewModel 複雜度增加，未新增獨立引擎或同步服務。
- 尚未做真實 Chrome / 原生實機離線或 Production Firebase 讀取計數。完整下載且同步仍啟用時的零額外雲端讀取留後續 WP-36，不改同步契約、不清除資料。
