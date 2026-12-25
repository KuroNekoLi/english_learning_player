import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))

import analyze
import backfill_analysis


def _make_srt(entries):
    def fmt(ms):
        h = ms // 3600000
        m = (ms % 3600000) // 60000
        s = (ms % 60000) // 1000
        r = ms % 1000
        return f"{h:02d}:{m:02d}:{s:02d},{r:03d}"

    blocks = []
    for i, (s, e, en, zh) in enumerate(entries, start=1):
        blocks.append(f"{i}\n{fmt(s)} --> {fmt(e)}\n{en}\n{zh}")
    return "\n\n".join(blocks)


class AnalyzeTests(unittest.TestCase):
    def test_cross_cue_abbreviations_and_decimals(self):
        lines = [
            "HOST: Mr. Smith said the U.S. index rose to 92.3 in December because",
            "consumer spending improved across major cities during the holiday shopping season.",
            "Dr. Lee warned that higher energy costs could slow economic growth next year across many regions.",
            "However, officials kept interest rates steady for now while watching inflation carefully.",
        ]
        times = [(0, 6000), (6000, 11500), (11500, 18500), (18500, 24000)]
        srt = _make_srt([
            (s, e, en, "這是測試中文翻譯句。") for (s, e), en in zip(times, lines)
        ])
        out = analyze.analyze_article(
            srt_text=srt,
            times=times,
            lines=lines,
            notes={"1": [["consumer spending", "消費者支出指民眾購買商品與服務的總花費。"]]},
            guide={"topics": ["物價", "消費"], "cues": [0, 2]},
            sound=True,
            kind="news",
            decoded_duration_ms=24500,
            quiz_cue=3,
            quiz_anchor="interest rates",
        )
        analyze.validate_analysis(out, len(lines), kind="news")
        self.assertEqual(out["voice"], "authentic")
        self.assertEqual(out["sentences"]["count"], 3)
        self.assertEqual(out["pace"]["coverage"], 1.0)
        self.assertGreaterEqual(out["syntax"]["multiClause"], 2)
        vocab = out["vocabulary"]
        self.assertEqual(sum(vocab["bands"].values()), vocab["total"])
        self.assertGreater(vocab["bands"]["properNames"], 0)
        # Should prefer non-spoiler guide cue window 5-12s
        self.assertEqual(out["preview"]["firstCue"], 0)
        self.assertEqual(out["context"]["topics"], ["物價", "消費"])
        self.assertEqual(out["context"]["prerequisites"][0]["cue"], 1)

    def test_overlapping_timestamps_do_not_double_count_coverage(self):
        lines = [
            "Markets opened higher today with strong demand across technology companies and financial institutions in New York.",
            "Investors expect steady profits this quarter because international orders remained very strong across all key sectors.",
            "The central bank plans to watch inflation closely during the next quarter before changing policy rates.",
        ]
        # Second cue heavily overlaps the first; real union is 0..11000 + 18000..24000 = 17000/24000 = 70.8%
        times = [(0, 10000), (1000, 11000), (18000, 24000)]
        pace, err = analyze.analyze_pace(times, lines, sound=True)
        self.assertIsNone(err)
        self.assertLessEqual(pace["coverage"], 1.0)
        self.assertAlmostEqual(pace["coverage"], 0.71, places=2)

    def test_missing_segments_low_coverage_and_soundless(self):
        lines = [
            "A short news line about prices rising this winter.",
            "Another line explaining why costs stay high.",
            "A final line summarizing the outlook.",
        ]
        sparse_times = [(0, 3000), (15000, 18000), (35000, 38000)]
        pace, err = analyze.analyze_pace(sparse_times, lines, sound=True)
        self.assertIsNone(pace)
        self.assertEqual(err, "low_coverage")

        pace_silent, err_silent = analyze.analyze_pace([(0, 8000), (8000, 16000), (16000, 24000)], lines, sound=False)
        self.assertIsNone(pace_silent)
        self.assertEqual(err_silent, "no_audio")

        pace_trunc, err_trunc = analyze.analyze_pace(
            [(0, 8000), (8000, 16000), (16000, 24000)],
            [" ".join(["word"] * 18)] * 3,
            sound=True,
            decoded_duration_ms=90000,
        )
        self.assertIsNone(pace_trunc)
        self.assertEqual(err_trunc, "truncated_transcript")

    def test_missing_lexicon_and_unreliable_punctuation(self):
        lines = [
            "no punctuation here at all just streaming words across the line",
            "more words without any period or sentence ending marker",
            "still going without clear sentence boundaries anywhere here",
        ]
        times = [(0, 8000), (8000, 16000), (16000, 24000)]
        srt = _make_srt([(s, e, en, "中文測試") for (s, e), en in zip(times, lines)])
        with tempfile.TemporaryDirectory() as tmp:
            missing_lex = Path(tmp) / "nope.json"
            out = analyze.analyze_article(
                srt_text=srt,
                times=times,
                lines=lines,
                notes={},
                guide={},
                sound=True,
                kind="podcast",
                lexicon_path=missing_lex,
            )
            self.assertEqual(out["voice"], "synthetic")
            self.assertNotIn("vocabulary", out)
            self.assertEqual(out["missing"]["vocabulary"], "lexicon_unavailable")
            self.assertNotIn("sentences", out)
            self.assertEqual(out["missing"]["sentences"], "unreliable_punctuation")
            analyze.validate_analysis(out, len(lines), kind="podcast")

    def test_deterministic_double_run_and_backfill_idempotency(self):
        lines = [
            "The central bank kept interest rates steady today because inflation remained sticky.",
            "Retailers said that they might pass on higher costs to customers next month.",
            "Economists expect consumer confidence to recover slowly during the spring season.",
        ]
        times = [(0, 8000), (8000, 16000), (16000, 24000)]
        srt = _make_srt([(s, e, en, "完整中文翻譯說明。") for (s, e), en in zip(times, lines)])
        row = {
            "id": 100001,
            "materialId": "bbc_test0000001",
            "audioSha256": "a" * 64,
            "subtitleSha256": "b" * 64,
            "kind": "news",
            "sound": True,
            "srt": srt,
            "notes": {"1": [["pass on higher costs", "轉嫁更高成本給消費者。"]]},
            "guide": {"topics": ["通膨", "利率"], "cues": [0, 1]},
        }
        r1, rep1 = backfill_analysis.backfill_rows([row])
        r2, rep2 = backfill_analysis.backfill_rows(r1)
        self.assertEqual(rep1["updated"], 1)
        self.assertEqual(rep2["alreadyValid"], 1)
        self.assertEqual(rep2["updated"], 0)
        self.assertEqual(json.dumps(r1, sort_keys=True), json.dumps(r2, sort_keys=True))

        # Removed, unauthorized, and missing-evidence rows are classified accurately
        _, rep3 = backfill_analysis.backfill_rows(
            [
                row,
                {"materialId": "del_1", "srt": srt, "audioSha256": "a" * 64, "subtitleSha256": "b" * 64},
                {"materialId": "unauth_1", "srt": srt, "audioSha256": "a" * 64, "subtitleSha256": "b" * 64},
                {"materialId": "incomplete_1", "srt": ""},
            ],
            removed_ids={"del_1"},
            authorized_ids={"bbc_test0000001", "incomplete_1"},
        )
        self.assertEqual(rep3["removed"], 1)
        self.assertEqual(rep3["unauthorized"], 1)
        self.assertEqual(rep3["missingEvidence"], 1)
        self.assertEqual(rep3["eligible"], 1)

    def test_rebuild_key_changes_when_lexicon_changes(self):
        k1 = analyze.analysis_rebuild_key(
            source_id="bbc_abc", audio_sha256="a" * 64, srt_sha256="b" * 64, kit_sha256="c" * 64, lexicon_id="elp-core-v1"
        )
        k2 = analyze.analysis_rebuild_key(
            source_id="bbc_abc", audio_sha256="a" * 64, srt_sha256="b" * 64, kit_sha256="c" * 64, lexicon_id="elp-core-v2"
        )
        self.assertNotEqual(k1, k2)


if __name__ == "__main__":
    unittest.main()
