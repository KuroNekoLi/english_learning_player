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
    for rows in traces.values():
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
            "unfinishedStages": dict(unfinished), "malformedRows": malformed}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--file", required=True, type=Path)
    args = parser.parse_args()
    with args.file.open(encoding="utf-8") as stream:
        print(json.dumps(summarize(stream), ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
