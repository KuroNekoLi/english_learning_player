import json
import unittest
from summarize_startup_diagnostics import summarize


class SummaryTest(unittest.TestCase):
    def test_groups_only_successes_and_reports_pending(self):
        rows = [
            {"trace": "a", "event": "startup_begin", "platform": "iOS", "title": "PRIVATE"},
            {"trace": "a", "event": "source", "kind": "native_range_cache"},
            {"trace": "a", "event": "origin_request"},
            {"trace": "a", "event": "startup_stage_end", "stage": "audio_engine_load", "outcome": "ok", "durationMs": 90},
            {"trace": "a", "event": "startup_ready", "elapsedMs": 120},
            {"trace": "b", "event": "startup_begin", "platform": "iOS"},
            {"trace": "b", "event": "startup_stage_begin", "stage": "audio_engine_load"},
            {"trace": "c", "event": "startup_begin"},
            {"trace": "c", "event": "startup_cancelled"},
            {"trace": "d", "event": "tap", "title": "PRIVATE"},
        ]
        result = summarize([json.dumps(r) for r in rows] + ["not json"])
        self.assertEqual(result["groups"][0]["traceToReady"]["medianMs"], 120)
        self.assertEqual(result["groups"][0]["source"], "native_range_cache_origin_observed")
        self.assertEqual(result["unfinishedStages"], {"audio_engine_load": 1})
        self.assertEqual(result["excluded"], {"incomplete": 1, "startup_cancelled": 1, "no_startup_begin": 1})
        self.assertEqual(result["malformedRows"], 1)
        self.assertNotIn("PRIVATE", json.dumps(result))

    def test_no_origin_is_not_claimed_as_warm(self):
        rows = [
            {"trace": "a", "event": "startup_begin", "platform": "iOS"},
            {"trace": "a", "event": "source", "kind": "native_range_cache"},
            {"trace": "a", "event": "startup_ready", "elapsedMs": 20},
        ]
        self.assertEqual(summarize(map(json.dumps, rows))["groups"][0]["source"],
                         "native_range_cache_no_origin_observed")


if __name__ == "__main__":
    unittest.main()
