import json
from pathlib import Path
import struct
import sys
import tempfile
import unittest
import wave

sys.path.insert(0, str(Path(__file__).resolve().parent))

import daily_podcast as dp


def _make_fake_tts(text: str, speaker_index: int, out_wav: Path) -> None:
    # Produce a deterministic non-silent 16-bit mono 24kHz WAV sized to word count.
    words = max(3, len(text.split()))
    frames = words * 4800  # 200ms per word
    sample = 1200 if speaker_index == 0 else -1200
    with wave.open(str(out_wav), "wb") as w:
        w.setparams((1, 2, 24000, 0, "NONE", ""))
        w.writeframes(struct.pack("<h", sample) * frames)


def _sample_news_rows():
    srt = (
        "1\n00:00:00,000 --> 00:00:07,000\n"
        "Retailers may pass on higher costs to customers this quarter.\n"
        "零售商本季可能把更高的成本轉嫁給消費者。\n\n"
        "2\n00:00:07,000 --> 00:00:14,000\n"
        "Analysts say demand still looks steady despite rising prices.\n"
        "分析師表示儘管價格上升，需求依然穩定。\n\n"
        "3\n00:00:14,000 --> 00:00:22,000\n"
        "At the end of the day, households decide how much to spend.\n"
        "說到底，家庭決定要花多少錢。"
    )
    return [
        {
            "materialId": "bbc_news000001",
            "audioSha256": "1" * 64,
            "subtitleSha256": "2" * 64,
            "issuedAt": "2026-12-23T09:00:00+08:00",
            "kind": "news",
            "sound": True,
            "srt": srt,
            "notes": {
                "0": [["pass on higher costs", "轉嫁更高的成本"]],
                "2": [["at the end of the day", "說到底；歸根結底"]],
            },
        },
        {
            "materialId": "bbc_news000002",
            "audioSha256": "3" * 64,
            "subtitleSha256": "4" * 64,
            "issuedAt": "2026-12-23T11:00:00+08:00",
            "kind": "news",
            "sound": True,
            "srt": srt,
            "notes": {
                "2": [["at the end of the day", "說到底；歸根結底"]],
            },
        },
    ]


def _valid_script(targets):
    t1 = targets[0]
    turns = [
        {"turnId": f"u{i}", "speakerId": "a" if i % 2 == 0 else "b", "en": f"Okay let us review the coffee shop order details number {i}.", "zhHant": f"好，我們來確認咖啡店訂單細節第 {i} 點。"}
        for i in range(1, 9)
    ]
    turns[4]["en"] = f"Yes, {t1['term']} we still need reliable morning milk deliveries."
    turns[4]["zhHant"] = f"沒錯，{t1['meaningZh']}，我們還是需要穩定的早晨牛奶配送。"
    return {
        "titleEn": "Picking a Milk Supplier",
        "titleZh": "決定牛奶供應商",
        "scenarioZh": "咖啡店店長與採購決定供應商",
        "speakers": [{"speakerId": "a", "name": "Maya"}, {"speakerId": "b", "name": "Leo"}],
        "turns": turns,
        "links": [
            {
                "targetId": t1["targetId"],
                "senseId": t1["senseId"],
                "sourceCue": t1["sourceCue"],
                "turnId": "u5",
                "exactSpan": t1["term"],
                "whySameUseZh": "兩邊都用來總結考量所有條件後的最後結論，意思相同。",
            }
        ],
        "question": {
            "promptZh": "兩人最後最重視什麼？",
            "optionsZh": ["穩定的早晨牛奶配送", "立刻關閉咖啡店", "停止販售早餐"],
            "answerIndex": 0,
            "evidenceTurnIds": ["u5"],
            "whyZh": "對話中明確提到仍然需要穩定的早晨牛奶配送。",
        },
        "held": [{"targetId": t["targetId"], "reason": "本集聚焦單一用法"} for t in targets[1:]],
    }


class DailyPodcastTests(unittest.TestCase):
    def test_bind_uses_trusted_ids_and_rejects_conflicts(self):
        from podcast_pipeline import bind_targets
        target = {"targetId":"t2", "sourceCue":14, "senseId":"verified"}
        link = {"targetId":"t2", "turnId":"a", "exactSpan":"file a declaration"}
        response = {"links":[link], "turns":[{"turnId":"a","en":"Please file a declaration."}]}
        bind_targets(response, [target])
        self.assertEqual(link["senseId"], "verified")
        self.assertEqual(link["sourceCue"], 14)
        for wrong in ({"senseId":"wrong"}, {"sourceCue":1}, {"targetId":"t5"}, {"exactSpan":"file a decl"}):
            with self.assertRaises(ValueError):
                bind_targets({**response, "links":[{**link,**wrong}]}, [target])
        with self.assertRaises(ValueError):
            bind_targets({**response, "links":[link, link]}, [target])

    def test_windows_cannot_publish(self):
        import run_windows_daily_podcast as dev
        with self.assertRaises(SystemExit):
            dev.main(["--live-once"])

    def test_cached_publication_is_machine_readable_without_credentials(self):
        import io
        from contextlib import redirect_stdout
        from datetime import datetime, timedelta
        import podcast_pipeline as pipeline
        from unittest.mock import Mock
        runtime = Mock()
        today = datetime.now(dp.TAIPEI).date()
        day = (today - timedelta(days=1)).isoformat()
        targets, _ = dp.select_daily_targets(_sample_news_rows(), day_taipei="2026-12-23")
        job = dp.compute_job_id(targets, target_date_d_plus_1=today.isoformat())
        runtime.fetch_vps_prompt_packet.return_value = (day, {
            "targets":targets,"jobId":job,"targetDate":today.isoformat()}, "prompt")
        with tempfile.TemporaryDirectory() as temp, redirect_stdout(io.StringIO()) as output:
            dp.PodcastPipelineState(Path(temp)).checkpoint(job,today.isoformat(),"PUBLISHED",
                extra={"materialId":"orig_1","mediaSha256":"audio","subtitleSha256":"text"})
            self.assertEqual(pipeline.main(["--dry-run","--state-dir",temp],runtime=runtime),0)
            self.assertEqual(json.loads(output.getvalue().strip().splitlines()[-1])["materialId"],"orig_1")
            runtime.get_adc_access_token.assert_not_called()
            runtime.hydrate_coordinator_env.assert_not_called()

    def test_source_day_requires_explicit_skip_or_exact_packet(self):
        from watch_podcast import packet_for
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            day = "2026-12-25"
            d = root/day
            (d/"packet").mkdir(parents=True)
            with self.assertRaises(FileNotFoundError):
                packet_for(root, day)
            status = d/"latest-status.json"
            status.write_text(json.dumps({"sourceDay":day,"status":"SKIPPED"}))
            self.assertIsNone(packet_for(root,day))
            status.write_text(json.dumps({"sourceDay":day,"status":"PROMPT_READY",
                "targetDate":"2026-12-26","jobId":"muse_1234567890abcdefabcd","targets":[{"term":"test"}]}))
            job = json.loads(status.read_text())
            packet = d/"packet"/(job["jobId"]+".targets.json")
            packet.write_text(json.dumps(job))
            (d/"packet"/(job["jobId"]+".prompt.txt")).write_text("ok")
            self.assertEqual(packet_for(root,day)["targets"]["jobId"],job["jobId"])
            packet.write_text(json.dumps({**job,"targets":[]}))
            with self.assertRaises(ValueError):
                packet_for(root,day)

    def test_index_retry_never_repeats_publication(self):
        import watch_podcast as w
        from unittest.mock import patch
        receipt = dict(status="PUBLISHED", materialId="m", mediaSha256="a", subtitleSha256="s")
        row = dict(kind="podcast", materialId="m", audioSha256="a", subtitleSha256="s", sound=True)
        packet = {"targets":{"jobId":"one"}}
        with (
            tempfile.TemporaryDirectory() as temp,
            patch.object(w,"ROOT",Path(temp)),
            patch.object(w,"packet_for",return_value=packet),
            patch.object(w.time,"sleep"),
            patch.object(w,"generate",return_value=receipt) as generate,
            patch.object(w,"broker") as broker,
        ):
            broker.return_value=[]
            self.assertEqual(w.run("2026-12-25",True),3)
            broker.return_value=[row]
            self.assertEqual(w.run("2026-12-25",True),0)
            packet["targets"]["jobId"]="two"
            with self.assertRaisesRegex(ValueError,"already published"):
                w.run("2026-12-25",True)
            generate.assert_called_once()

    def test_index_requires_both_hashes_and_audio(self):
        import watch_podcast as w
        receipt = dict(status="PUBLISHED", materialId="x", mediaSha256="a", subtitleSha256="s")
        row = dict(kind="podcast",materialId="x",audioSha256="a",subtitleSha256="s",sound=True)
        for changes, expected in [({},True), (dict(audioSha256="other"),False), (dict(sound=False),False), (dict(subtitleSha256="other"),False)]:
            self.assertEqual(w.index_confirms(receipt,[{**row,**changes}]), expected)

    def test_select_targets_prefers_multi_article_and_skips_recent(self):
        rows = _sample_news_rows()
        targets, err = dp.select_daily_targets(rows, day_taipei="2026-12-23")
        self.assertIsNone(err)
        self.assertEqual(targets[0]["term"].lower(), "at the end of the day")

        recent = {t["senseId"] for t in targets}
        none_left, reason = dp.select_daily_targets(rows, day_taipei="2026-12-23", recent_sense_ids=recent)
        self.assertEqual(none_left, [])
        self.assertEqual(reason, "no_eligible_shared_phrases")

    def test_job_id_deterministic_and_state_caps(self):
        targets, _ = dp.select_daily_targets(_sample_news_rows(), day_taipei="2026-12-23")
        j1 = dp.compute_job_id(targets, target_date_d_plus_1="2026-12-24")
        j2 = dp.compute_job_id(list(reversed(targets)), target_date_d_plus_1="2026-12-24")
        self.assertEqual(j1, j2)

        with tempfile.TemporaryDirectory() as tmp:
            st = dp.PodcastPipelineState(Path(tmp), daily_cap=1, max_retries=2, cost_cap_usd=0.20)
            st.acquire_lock()
            with self.assertRaises(FileExistsError):
                st.acquire_lock()
            st.release_lock()
            st.checkpoint(j1, "2026-12-24", "PROMPT_READY", cost_usd=0.15)
            with self.assertRaisesRegex(RuntimeError, "daily_cap_reached"):
                st.check_budget("2026-12-24", "other_job")
            with self.assertRaisesRegex(RuntimeError, "cost_cap_exceeded"):
                st.check_budget("2026-12-24", j1, estimated_cost_usd=0.10)

    def test_rejects_homonym_mismatch_and_self_approval(self):
        rows = _sample_news_rows()
        targets = [
            {
                "targetId": "t1",
                "term": "pass on higher costs",
                "pos": "phrase",
                "meaningZh": "轉嫁更高成本",
                "senseId": dp.make_sense_id("pass on higher costs", "轉嫁更高成本"),
                "sourceMaterialId": "bbc_news000001",
                "sourceAudioSha256": "1" * 64,
                "sourceSubtitleSha256": "2" * 64,
                "sourceCue": 0,
                "sourceSentence": "Retailers may pass on higher costs to customers.",
            }
        ]
        script = _valid_script(targets)
        # Self-approval rejected
        with self.assertRaisesRegex(ValueError, "self-approve"):
            dp.validate_muse_script(script, targets, generator_id="muse", reviewer_id="muse")
        # Homonym mismatch ("pass on a message" != "pass on higher costs")
        bad = json.loads(json.dumps(script))
        bad["turns"][4]["en"] = "Can you pass on a message to the driver?"
        bad["links"][0]["exactSpan"] = "pass on a message"
        with self.assertRaisesRegex(ValueError, "homonym_mismatch"):
            dp.validate_muse_script(bad, targets, generator_id="muse")

    def test_synthesize_and_align_uses_actual_wav_durations(self):
        targets, _ = dp.select_daily_targets(_sample_news_rows(), day_taipei="2026-12-23")
        script = _valid_script(targets)
        val = dp.validate_muse_script(script, targets, generator_id="muse")
        self.assertEqual(val["status"], "MACHINE_CHECKED")
        self.assertEqual(val["reviewStatus"], "PENDING_INDEPENDENT_REVIEW")
        with tempfile.TemporaryDirectory() as tmp:
            row, receipt = dp.synthesize_and_align_episode(
                script=script,
                targets=targets,
                output_dir=Path(tmp),
                issued_at_iso="2026-12-23T12:00:00+08:00",
                available_from_iso="2026-12-24T00:00:00+08:00",
                tts_fn=_make_fake_tts,
            )
            self.assertEqual(row["analysis"]["voice"], "synthetic")
            self.assertEqual(row["clipCount"], 8)
            self.assertEqual(len(row["reviewLinks"]), 1)
            self.assertEqual(row["reviewLinks"][0]["targetCue"], 4)
            self.assertEqual(row["reviewLinks"][0]["sourceMaterialId"], "bbc_news000001")
            self.assertGreater(receipt["totalDurationMs"], 10000)
            self.assertTrue((Path(tmp) / "edition" / row["editionId"] / row["recording"]).is_file())

    def test_cloud_tts_wav_parser_and_original_script_envelope(self):
        import base64
        import podcast_pipeline as rwdp

        with tempfile.TemporaryDirectory() as tmp:
            wav_path = Path(tmp) / "sample.wav"
            _make_fake_tts("Hello there.", 0, wav_path)
            raw_wav = wav_path.read_bytes()
            parsed = rwdp.parse_cloud_tts_wav({"audioContent": base64.b64encode(raw_wav).decode("ascii")})
            self.assertEqual(parsed, raw_wav)
            with self.assertRaisesRegex(RuntimeError, "missing audioContent"):
                rwdp.parse_cloud_tts_wav({})
            with self.assertRaisesRegex(RuntimeError, "not a valid RIFF/WAVE"):
                rwdp.parse_cloud_tts_wav({"audioContent": base64.b64encode(b"not-a-wav" * 10).decode("ascii")})
        extracted = rwdp._extract_gemini_json({
            "candidates": [{"content": {"parts": [{"text": "```json\n{\"ok\": true}\n```"}]}}]
        })
        self.assertEqual(extracted, {"ok": True})

    def test_collect_recent_sense_ids_and_dynamic_taxonomy(self):
        import podcast_pipeline as rwdp

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # Inside 7-day window (2026-12-20 vs 2026-12-25)
            recent_dir = root / "2026-12-20" / "packet"
            recent_dir.mkdir(parents=True)
            (recent_dir / "j1.targets.json").write_text(
                json.dumps({"targets": [{"senseId": "recent.111"}]}),
                encoding="utf-8",
            )
            # Outside 7-day window (2026-12-10 vs 2026-12-25)
            old_dir = root / "2026-12-10" / "packet"
            old_dir.mkdir(parents=True)
            (old_dir / "j0.targets.json").write_text(
                json.dumps({"targets": [{"senseId": "old.222"}]}),
                encoding="utf-8",
            )
            # Same day should not exclude itself
            same_dir = root / "2026-12-25" / "packet"
            same_dir.mkdir(parents=True)
            (same_dir / "j2.targets.json").write_text(
                json.dumps({"targets": [{"senseId": "same.333"}]}),
                encoding="utf-8",
            )
            found = dp.collect_recent_sense_ids(root, current_day="2026-12-25", days=7)
            self.assertEqual(found, {"recent.111"})

        cat, th = rwdp.resolve_podcast_category({"category": "科技與人工智慧"})
        self.assertEqual(cat, "科技與人工智慧")
        self.assertEqual(th, rwdp.TAXONOMY_CATEGORIES["科技與人工智慧"])
        fb_cat, fb_th = rwdp.resolve_podcast_category({"category": "不存在的分類"})
        self.assertEqual(fb_cat, "社會文化與教育")
        self.assertEqual(fb_th, rwdp.TAXONOMY_CATEGORIES["社會文化與教育"])


if __name__ == "__main__":
    unittest.main()
