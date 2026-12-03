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

    def test_prewarm_metrics_are_not_mislabeled_as_actual_bytes(self):
        rows = [
            {"trace": "p", "event": "prewarm_begin"},
            {"trace": "p", "event": "prewarm_end", "outcome": "origin_attempt_completed", "chargedBytes": 262144, "durationMs": 90},
            {"trace": "s", "event": "startup_begin"},
            {"trace": "s", "event": "startup_prefetch_hit", "chunkBytes": 262144},
            {"trace": "s", "event": "startup_ready", "elapsedMs": 10},
        ]
        result = summarize(map(json.dumps, rows))["prewarm"]
        self.assertEqual(result["attempts"], 1)
        self.assertEqual(result["chargedBytes"], 262144)
        self.assertEqual(result["observedReadyStartupHits"], 1)
        self.assertEqual(result["successfulStartupTraces"], 1)

    def test_prefetch_observation_lifecycle_and_late_response(self):
        rows = [
            {"trace": "p", "event": "prewarm_begin"},
            {"trace": "p", "event": "prewarm_end", "outcome": "cancelled", "chargedBytes": 262144},
            {"trace": "p", "event": "prewarm_origin_received", "bytes": 262144},
            {"trace": "o1", "event": "prefetch_observation", "outcome": "stored", "bytes": 262144},
            {"trace": "o1", "event": "prefetch_observation", "outcome": "consumed", "bytes": 262144},
            {"trace": "o2", "event": "prefetch_observation", "outcome": "stored", "bytes": 100},
            {"trace": "o2", "event": "prefetch_observation", "outcome": "window_closed_unobserved", "bytes": 100},
            {"trace": "o3", "event": "prefetch_observation", "outcome": "stored", "bytes": 200},
            {"trace": "o4", "event": "prefetch_observation", "outcome": "scope_revoked", "bytes": 50},
        ]
        result = summarize(map(json.dumps, rows))["prewarm"]
        self.assertEqual(result["validatedOriginResponseBytes"], 262144)
        observed = result["observations"]
        self.assertEqual(observed["consumedBytes"], 262144)
        self.assertEqual(observed["window_closed_unobservedBytes"], 100)
        self.assertEqual(observed["still_unobservedBytes"], 200)
        self.assertEqual(observed["missingStoredEvent"], 1)
        self.assertNotIn("wastedBytes", observed)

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
