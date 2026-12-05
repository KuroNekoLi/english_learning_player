# Account Catalog Snapshot Schema v1

狀態：Schema v1 已由 production Backfill 寫入並由 Flutter client reader 驗證；Catalog／Progress projector 尚未啟用。

Firestore path: `users/{uid}/snapshots/catalog`

```json
{
  "schemaVersion": 1,
  "epoch": 1,
  "revision": 1826,
  "highWater": 1826,
  "folders": [
    {
      "id": "folder_1",
      "name": "Listening",
      "parentId": null,
      "libraryFields": {
        "folderName": { "revision": 18, "opId": "op-id" },
        "folderParent": { "revision": 21, "opId": "op-id-2" }
      }
    }
  ],
  "materials": [
    {
      "id": "material_1",
      "displayName": "Episode 1",
      "sourceFileName": null,
      "assetId": "asset_1",
      "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "byteLength": 123456,
      "mediaType": "audio/mp4",
      "revision": 22,
      "folderIds": ["folder_1"],
      "libraryFields": {
        "materialTitle": { "revision": 15, "opId": "rename-op" },
        "materialFolders": { "revision": 22, "opId": "move-op" }
      },
      "subtitleTracks": [
        {
          "languageTag": "en",
          "sha256": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
          "byteLength": 4096,
          "revision": 2,
          "offsetMs": 0,
          "cueProjection": "original"
        }
      ],
      "learningManifest": {
        "documentId": "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc",
        "sha256": "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc",
        "byteLength": 24000
      }
    }
  ],
  "standaloneSubtitles": [
    {
      "id": "subtitle_1",
      "bindingId": "binding_1",
      "relativePath": "Unit 1/episode.srt",
      "sha256": "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd",
      "byteLength": 8192,
      "revision": 3,
      "createdAtMs": 1770000000000,
      "updatedAtMs": 1770000000000
    }
  ],
  "tombstones": [
    { "scope": "materials", "id": "material_old", "revision": 1802 }
  ]
}
```

`cueProjection` 可為 `original` 或 `bilingual`；省略時沿用既有字幕 manifest 相容規則。

## Field rules

- `schemaVersion` is the document contract version; `epoch` invalidates prior cursors after reset/compaction; `revision == highWater` is the last sequence completely projected into this snapshot.
- `folders` and `materials` are sorted by stable ID for deterministic encoding. `libraryFields` retains field-level revision and `opId` so old LibraryChange conflict semantics remain available.
- `sourceFileName` is nullable and omitted/null for legacy metadata. Never infer it from `displayName`.
- Audio Storage path is derivable from UID, `assetId`, and SHA-256; subtitle manifest path is derivable from UID, material ID, and SHA-256. Do not duplicate these paths unless a future path version makes derivation impossible.
- Subtitle track payload contains manifest metadata only. Learning payload contains current manifest metadata only. Standalone subtitle payload contains its account-level manifest metadata only.
- `tombstones` retain the deletion revision until the minimum supported client cursor has advanced beyond it; epoch reset safely replaces an expired cursor with a new snapshot.
- Progress, word bank, word contexts, dictionary entries, subtitle SRT bytes, Learning JSON, audio/video, local paths, signed URLs, tokens, and device cache state are excluded.
- Storage pointer schema is a separate document contract and will be versioned when WP-33.13 implements the fallback.

## Validation and compatibility

The server validator rejects malformed hashes, duplicate IDs, invalid references and inconsistent revision/high-water. Legacy material documents without `sourceFileName` remain readable; new material publishers may add the optional field without requiring older clients to consume it. Unknown future schema versions are rejected before local write, leaving cursor unchanged.
