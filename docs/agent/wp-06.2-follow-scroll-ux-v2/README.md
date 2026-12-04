# WP-06.2 — Subtitle Follow & Scroll UX V2

Date: 2026-12-04
Status: local implementation and automated verification complete. No commit or deployment.

## Scope and baseline research

### Source evidence

- `SubtitleTranscript` already uses two lazy slivers around a center anchor, maps active cue IDs to exact timeline indices for distant re-anchoring, and retains `_scrollGeneration` to invalidate superseded requests. Near moves use `Scrollable.ensureVisible`; prior anchor alignment was 0.35. Active cue state is independent from scroll completion.
- Before V2, browsing intent was local to the transcript and “回到播放位置” appeared only when the active cue was outside the viewport. Contextual learning used one follow-suspension boolean. Dictionary popups had a shared coordinator but were not represented in a multi-reason set.
- Playback commands remain in `PlayerViewModel`; transcript rows use the exact cue playback API. Audio engine and subtitle offset contracts are unchanged.
- Subtitle preferences serialize through `SubtitleStyle` in SharedPreferences (`player.subtitle_style.v1`). New JSON keys use defaults when old records omit them.
- `WP-06.1` describes exact-index anchoring, fast seek, cue highlight and manual resume. Its test counts are not runtime telemetry.

### References and design inference

- IIIF Timed Transcript separates Following and Browsing, with a jump-to-current action: [IIIF Timed Transcript](https://github.com/umd-mith/iiif-timed-transcript). This supports a visible restore control without coupling it to audio seek.
- Hyperaudio Lite documents follow/pause controls and direct positioning for reduced motion: [Hyperaudio Lite](https://github.com/hyperaudio/hyperaudio-lite/blob/main/README.md).
- lyric-dom exposes delayed reset, with a five-second default: [lyric-dom](https://github.com/SPlayer-Dev/lyric-dom). V2 offers 3/5/10 seconds rather than treating that default as universal.
- Apple Podcasts documents time-synced transcripts, browsing and tapping text to play: [Apple Podcasts transcripts](https://support.apple.com/en-asia/118668).
- Flutter documents controller ownership, `Scrollable.ensureVisible`, notifications and the `disableAnimations` preference: [ScrollController](https://api.flutter.dev/flutter/widgets/ScrollController-class.html), [ensureVisible](https://api.flutter.dev/flutter/widgets/Scrollable/ensureVisible.html), [ScrollNotification](https://api.flutter.dev/flutter/widgets/ScrollNotification-class.html), [disableAnimations](https://api.flutter.dev/flutter/widgets/MediaQueryData/disableAnimations.html). `animateTo` cancels an active scroll when user scrolling starts; lazy content still needs exact cue anchoring, not estimated offsets.
- Product inference: a compact Following/Browsing control makes intent recoverable while the active cue remains visible; a contextual return action is useful when it is offscreen. The control stays in the existing tab row to preserve vertical reading space.

## UX and operation contract

| Action | Audio seek | Follow behavior |
|---|---:|---|
| Touch drag, mouse wheel, trackpad scroll | No | Enter Browsing immediately; delayed policy waits for scroll end |
| Follow control / “回到播放位置” | No | Following, request current cue location |
| Play another cue, previous/next/replay, completed slider seek | Yes, existing command | Following intent and current cue location |
| Pause/resume | No additional seek | Preserve mode; pause cancels delayed timer |
| Dictionary, text selection, contextual sheet, learning tabs/Level 3 | No additional seek | Add independent suspension; remove only its reason |
| Return to transcript | No | Resume prior intent after suspensions clear |
| Learning “定位原文” vs “播放原音” | Existing distinct semantics | Location does not itself play or seek; audio action keeps exact cue command |

The control shares the current three-tab row. Its 44 logical-pixel target has a green Following glyph, muted Browsing glyph, or disabled-policy glyph. Tooltip and Semantics announce state. The existing floating return action remains when the active cue is outside the viewport. Neither restore action calls audio seek.

## Follow state model

```mermaid
stateDiagram-v2
    [*] --> Following
    Following --> Browsing: user scroll begins
    Browsing --> Following: manual resume / explicit playback jump
    Browsing --> Following: delayed policy + settled scroll + timeout
    Following --> Following: add/remove suspension
    Browsing --> Browsing: add/remove suspension
    state Following {
      [*] --> Ready
      Ready --> Suspended: one or more reasons added
      Suspended --> Ready: last reason removed
    }
    state Browsing {
      [*] --> BrowseReady
      BrowseReady --> BrowseSuspended: one or more reasons added
      BrowseSuspended --> BrowseReady: last reason removed
    }
```

`SubtitleFollowController` separates `FollowPolicy` (manual/delayed/disabled), `FollowMode` (following/browsing), simultaneous suspension reasons, and location request generation. The transcript owns active requests and `_scrollGeneration`. Restore never invokes audio. Explicit playback requests one cue location while `disabled` remains the saved policy.

## Fixed Anchor vs Safe Reading Zone

Fixture: paired bilingual variable-height timeline; 0→8 cue changes; 390×780 logical-pixel widget viewport. Strategies use identical rows and sequence.

| Strategy | Auto scroll requests | Measured short-move offset delta sum |
|---|---:|---:|
| Fixed Anchor (0.35) | 9 | 1813.3 logical px |
| Safe Reading Zone (20%–60%) | 7 | 1767.2 logical px |

In this fixture Safe reduced requested moves by 22.2% and measured offset delta by 2.5%. A short cue remains where it is while fully inside the zone; once outside, it aligns at 20%. Oversized rows keep their start readable. This narrow result favors Safe as default, but does not measure gaze, comfort, long/short alternation or general runtime behavior. The widget comparison asserts fewer moves and less measured distance; it is not a randomized benchmark.

Far jumps remain exact-index lazy re-anchors. The distance counter does not invent an offset estimate for that operation. Distance readings cover actual short animations only.

## Animation policy experiment

- No animation when already correctly placed (within one logical pixel).
- Short move: 150 ms; larger in-viewport move: 210 ms, ease-out.
- More than 1.2 viewport heights and `MediaQuery.disableAnimations`: direct positioning.
- New cue generations cancel the prior driven activity before deciding if a move is needed. Manual scroll changes mode immediately and invalidates old requests.

These values fall inside the requested experimental bands. Widget tests cover adjacent highlight changes, rapid distant/backward cue changes, interrupted motion, exact 1000-index jumps and long bilingual rows. No frame recording or user comfort study is available; no claim is made about perceived smoothness.

## UI review and evidence

- Iteration 1 reviewed Chromium renders and five updated Golden baselines. Iteration 2 added the missing Web viewport meta tag after desktop-mode captures appeared clipped, then rebuilt and reran with mobile device emulation. Iteration 3 fixed a CDP touch-point parameter and waited for a fresh Following sample before saving. No further visual correction was indicated.
- Chrome 158 device-emulation matrix passed: 393×661 light, 390×650 dark, 320×600 narrow light, 900×640 desktop light, and 393×661 at 200% text scale. Follow and subtitle settings controls measured 44×44 logical px and stayed inside each viewport. At 200%, header controls wrap to a second line but remain reachable without clipping.
- A repeatable CDP touch scroll of 220 CSS px changed Following to Browsing; tapping the control restored Following. Audio position stayed at 62,000 ms. Saved Following/Browsing/Restored screenshots and operation record are in `evidence/`. The restored cue top measured exactly at the viewport 20% boundary after correcting `ensureVisible` alignment; transcript bounds remained within the viewport. Fixture rows include varied bilingual lengths.
- This is Chromium Mobile Viewport observation, not physical iPhone acceptance. Configured Playwright was unavailable, so the dependency-free CDP harness was used. No browser package was installed. No continuous video, gaze tracking, or user reading-comfort study was performed.

## Changed artifacts

Implementation/tests are in `subtitle_follow_controller.dart`, `subtitle_transcript.dart`, `subtitle_style.dart`, `subtitle_style_sheet.dart`, `player_page.dart`, `playback_controls.dart`, and `dictionary_word_text.dart`. Controller and interaction tests cover multi-reason suspension, delayed timer restart/cancel, disabled-policy one-shot location, restore without seek, seek-on-release and synthetic strategy comparison. Existing Player Goldens were visually reviewed then refreshed for the compact control.

## Verification record

Format, analyze, full tests, Web Release build, viewport screenshots and touch interaction record were executed locally. Real-device checks, continuous video and gaze/comfort testing remain unverified. No Firebase, database, Learning Content JSON schema, audio engine, or deployed service was changed.

### Executed verification

- `dart format --output=none --set-exit-if-changed .` — PASS; 380 Dart files, 0 changes required.
- `flutter analyze --no-pub` — PASS; no issues found.
- `flutter test --no-pub --reporter json` — PASS; 732 successful tests, 0 failed, 0 skipped. Raw JSONL: `/tmp/elp-follow-v2-flutter-test.jsonl`.
- `flutter build web --release --no-pub` — PASS; `build/web` generated in 44.8 s. Three `flutter_tts 4.2.5` JS interop warnings appear only in the Wasm dry run; no Wasm build was requested.
- QA fixture build — PASS: `flutter build web --no-pub --target tool/web_player_visual_qa.dart --output /tmp/elp-follow-v2-web`.
- CDP QA — PASS: Chrome 158, five viewports, 8 screenshots, touch Browsing/Following interaction, unchanged audio position, and no runtime errors. Evidence: `evidence/browser-measurements.json`, `evidence/operation-record.json`, and state screenshots.
- `node --check tool/web_player_visual_qa.cjs` and `git diff --check` — PASS.
