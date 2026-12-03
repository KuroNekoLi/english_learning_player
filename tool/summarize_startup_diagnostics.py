#!/usr/bin/env python3
"""Aggregate Debug startup JSONL without printing article, account or URL data."""
import argparse
import collections
import json
import math
import statistics
from pathlib import Path


def stats(values):
    ordered = sorted(values)
    return {
        "n": len(ordered),
        "medianMs": round(statistics.median(ordered), 2),
        "p95Ms": round(ordered[math.ceil(len(ordered) * .95) - 1], 2),
    }


def summarize(lines):
    traces = collections.defaultdict(list)
    malformed = 0
    for line in lines:
        try:
            row = json.loads(line)
            if not isinstance(row, dict) or not isinstance(row.get("trace"), str):
                raise ValueError("invalid row")
            traces[row["trace"]].append(row)
        except (ValueError, TypeError):
            malformed += 1
    groups = collections.defaultdict(list)
    unfinished = collections.Counter()
    excluded = collections.Counter()
    prewarm = collections.Counter()
    prewarm_durations = []
    observation = collections.Counter()
    startup_hits = 0
    successful_startups = 0
    for rows in traces.values():
        records = [r for r in rows if r.get("event") == "prefetch_observation"]
        if records:
            stored = next((r for r in records if r.get("outcome") == "stored"), None)
            if stored is None:
                observation["missingStoredEvent"] += 1
                continue
            size = stored.get("bytes")
            if type(size) is not int or not 0 < size <= 256 * 1024:
                observation["invalidStoredEvent"] += 1
                continue
            observation["storedChunks"] += 1
            observation["storedBytes"] += size
            terminal = next((r for r in records if r.get("outcome") in (
                "consumed", "window_closed_unobserved", "scope_revoked",
                "tracking_limit", "superseded", "origin_refetched")), None)
            outcome = terminal["outcome"] if terminal else "still_unobserved"
            observation[outcome + "Chunks"] += 1
            observation[outcome + "Bytes"] += size
            continue
        prewarm_begin = any(r.get("event") == "prewarm_begin" for r in rows)
        if prewarm_begin:
            prewarm["attempts"] += 1
            for row in rows:
                size = row.get("bytes")
                if (row.get("event") == "prewarm_origin_received" and
                        type(size) is int and 0 < size <= 256 * 1024):
                    prewarm["validatedOriginResponseBytes"] += size
                    prewarm["validatedOriginResponses"] += 1
            end = next((r for r in rows if r.get("event") == "prewarm_end"), None)
            if end is None:
                prewarm["incomplete"] += 1
            else:
                outcome = end.get("outcome")
                if outcome not in ("cancelled", "failed", "origin_attempt_completed", "no_origin_charged"):
                    outcome = "unknown"
                prewarm[outcome] += 1
                charged = end.get("chargedBytes")
                duration = end.get("durationMs")
                if isinstance(charged, int) and 0 <= charged <= 256 * 1024:
                    prewarm["chargedBytes"] += charged
                if isinstance(duration, (int, float)) and math.isfinite(duration) and duration >= 0:
                    prewarm_durations.append(duration)
            continue
        begin = next((r for r in rows if r.get("event") == "startup_begin"), None)
        if begin is None:
            excluded["no_startup_begin"] += 1
            continue
        ready = next((r for r in rows if r.get("event") == "startup_ready"), None)
        terminal = next((r for r in rows if r.get("event") in
                         ("startup_ready", "startup_error", "startup_cancelled")), None)
        if terminal is None or terminal is not ready:
            outcome = terminal["event"] if terminal else "incomplete"
            excluded[outcome] += 1
            pending = collections.Counter()
            for r in rows:
                stage = r.get("stage")
                if not isinstance(stage, str):
                    continue
                if r.get("event") == "startup_stage_begin":
                    pending[stage] += 1
                elif r.get("event") == "startup_stage_end":
                    pending[stage] -= 1
            for stage, count in pending.items():
                if count > 0:
                    unfinished[stage] += 1
            continue
        elapsed = ready.get("elapsedMs")
        if not isinstance(elapsed, (int, float)) or not math.isfinite(elapsed) or elapsed < 0:
            excluded["invalid_ready_elapsed"] += 1
            continue
        # Restrict to events before readiness. Cache classification is observed
        # activity, NOT proof of a cold/warm decoder or cache state.
        window = rows[:rows.index(ready) + 1]
        source = next((r.get("kind") for r in reversed(window)
                       if r.get("event") == "source"), "unknown")
        if source == "native_range_cache":
            source += ("_origin_observed" if any(r.get("event") == "origin_request"
                        for r in window) else "_no_origin_observed")
        allowed = {"local_file", "web_blob", "remote_http", "range_source", "other",
                   "native_range_cache_origin_observed", "native_range_cache_no_origin_observed"}
        if not isinstance(source, str) or source not in allowed:
            source = "unknown"
        platform = begin.get("platform")
        if not isinstance(platform, str) or platform not in {"android", "iOS", "macOS", "web", "windows", "linux", "fuchsia"}:
            platform = "unknown"
        successful_startups += 1
        if any(r.get("event") == "startup_prefetch_hit" for r in window):
            startup_hits += 1
        groups[(platform, source)].append((elapsed, window))
    result = []
    for (platform, source), attempts in sorted(groups.items()):
        stages = collections.defaultdict(list)
        for _, window in attempts:
            for r in window:
                d = r.get("durationMs")
                if (r.get("event") == "startup_stage_end" and r.get("outcome") == "ok"
                        and isinstance(r.get("stage"), str) and isinstance(d, (int, float))
                        and math.isfinite(d) and d >= 0):
                    stages[r["stage"]].append(d)
        result.append({"platform": platform, "source": source,
                       "traceToReady": stats([elapsed for elapsed, _ in attempts]),
                       "stages": {k: stats(v) for k, v in sorted(stages.items())}})
    return {"metric": "startup trace begin to ready; NOT audible TTFA",
            "note": "Origin events are material-correlated observations, not verified cold/warm classification. Stage durations may overlap.",
            "groups": result, "excluded": dict(excluded),
            "prewarm": {**dict(prewarm), "observedReadyStartupHits": startup_hits,
                        "successfulStartupTraces": successful_startups,
                        "attemptDuration": stats(prewarm_durations) if prewarm_durations else None,
                        "observations": dict(observation),
                        "note": "Charged bytes are reservations; validated origin response bytes exclude partial/failed bodies and wire overhead. Observed consumption means authorized cache read, not audible output. Unobserved chunks (including closed windows) are not proven wasted bytes."},
            "unfinishedStages": dict(unfinished), "malformedRows": malformed}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--file", required=True, type=Path)
    args = parser.parse_args()
    with args.file.open(encoding="utf-8") as stream:
        print(json.dumps(summarize(stream), ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
