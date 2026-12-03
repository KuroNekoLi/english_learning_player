#!/usr/bin/env python3
"""Read local ELP Debug JSONL; no network or application state changes."""
import argparse
import json
from datetime import datetime, timedelta, timezone
from pathlib import Path

TAIPEI = timezone(timedelta(hours=8))
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--at", required=True, help="Asia/Taipei: YYYY-MM-DD HH:MM or HH:MM (today)")
parser.add_argument("--title", default="", help="Case-insensitive article substring")
parser.add_argument("--word", default="", help="Case-insensitive learning item substring")
parser.add_argument("--kind", choices=["all", "startup", "clip"], default="all", help="Trace type")
parser.add_argument("--minutes", type=int, default=5, help="Window in minutes, before and after")
parser.add_argument("--file", type=Path, help="Explicit JSONL file (including pasted Web export)")
args = parser.parse_args()
if args.minutes < 0:
    parser.error("--minutes must be non-negative")
value = args.at.strip()
if len(value) == 5:
    value = datetime.now(TAIPEI).date().isoformat() + " " + value
try:
    at = datetime.fromisoformat(value)
except ValueError:
    parser.error("Invalid --at; use YYYY-MM-DD HH:MM")
at = at.replace(tzinfo=TAIPEI) if at.tzinfo is None else at.astimezone(TAIPEI)
if args.file:
    paths = [args.file]
else:
    roots = [
        Path.home() / "Library/Containers/com.linli.englishlearningplayer/Data/Library/Application Support",
        Path.home() / "Library/Application Support/com.linli.englishlearningplayer",
    ]
    paths = sorted({p for root in roots if root.exists()
                    for p in root.rglob("playback-diagnostics/events.jsonl")})
if not paths:
    parser.exit(2, "No Debug playback journal found. Run the Debug app or pass --file.\n")
matches = 0
for path in paths:
    traces = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        try:
            row = json.loads(line)
            trace = row["trace"]
            dt = datetime.fromisoformat(row["utc"].replace("Z", "+00:00")).astimezone(TAIPEI)
            traces.setdefault(trace, []).append((dt, row))
        except (ValueError, KeyError, TypeError):
            continue
    for trace, events in traces.items():
        tap = next(((dt, r) for dt, r in events if r.get("event") in ("tap", "startup_begin")), None)
        if not tap:
            continue
        dt, row = tap
        kind = "startup" if row.get("event") == "startup_begin" else "clip"
        if args.kind != "all" and args.kind != kind:
            continue
        if (abs((dt-at).total_seconds()) > args.minutes*60
                or args.title.casefold() not in row.get("title", "").casefold()
                or args.word.casefold() not in row.get("word", "").casefold()):
            continue
        matches += 1
        print(f"TRACE {trace} | {kind} | {dt.isoformat()} | {row.get('title')} | {row.get('word', '')}")
        for dt, event in events:
            print(json.dumps({"taipei": dt.isoformat(), **event}, ensure_ascii=False))
if not matches:
    parser.exit(1, "No matching trace. Check date/time, word, retention or device.\n")
