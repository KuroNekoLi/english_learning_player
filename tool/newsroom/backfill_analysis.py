"""Deterministic backfill & dry-run audit for V1 6-item Newsroom analysis.

Does not mutate production pointers, Firestore, or archived release manifests.
Operates on a verified index JSON (or produces a new enriched index copy).
"""
from __future__ import annotations

import argparse
from hashlib import sha256
import json
from pathlib import Path
import sys

from analyze import (
    ANALYZER_ID,
    ANALYSIS_VERSION,
    DEFAULT_LEXICON_PATH,
    analyze_article,
    load_lexicon,
    validate_analysis,
)
from sources import parse_srt


def _valid_current_analysis(row: dict, cue_count: int, lexicon_id: str | None) -> bool:
    existing = row.get("analysis")
    if not isinstance(existing, dict):
        return False
    if existing.get("version") != ANALYSIS_VERSION or existing.get("analyzer") != ANALYZER_ID:
        return False
    vocab = existing.get("vocabulary")
    if lexicon_id and isinstance(vocab, dict) and vocab.get("lexicon") != lexicon_id:
        return False
    try:
        validate_analysis(existing, cue_count, kind=row.get("kind", "news"))
    except ValueError:
        return False
    return True


def backfill_rows(
    rows: list[dict],
    *,
    removed_ids: set[str] | None = None,
    authorized_ids: set[str] | None = None,
    lexicon_path: Path | None = DEFAULT_LEXICON_PATH,
) -> tuple[list[dict], dict]:
    """Return enriched row copies plus an audit report without mutating inputs."""
    removed_ids = removed_ids or set()
    lex = load_lexicon(lexicon_path)
    lex_id = lex["lexicon"] if lex else None
    report = {
        "eligible": 0,
        "alreadyValid": 0,
        "updated": 0,
        "removed": 0,
        "missingEvidence": 0,
        "unauthorized": 0,
        "failed": 0,
        "missingFieldCounts": {},
        "items": [],
    }
    output: list[dict] = []
    for row in rows:
        mid = str(row.get("materialId") or row.get("id") or "")
        if mid in removed_ids:
            report["removed"] += 1
            report["items"].append({"materialId": mid, "status": "removed"})
            continue
        if authorized_ids is not None and mid not in authorized_ids:
            report["unauthorized"] += 1
            report["items"].append({"materialId": mid, "status": "unauthorized"})
            continue
        srt = row.get("srt")
        audio_sha = row.get("audioSha256")
        sub_sha = row.get("subtitleSha256")
        if not isinstance(srt, str) or not srt.strip() or not audio_sha or not sub_sha:
            report["missingEvidence"] += 1
            report["items"].append({"materialId": mid, "status": "missingEvidence"})
            output.append(dict(row))
            continue
        try:
            times, lines = parse_srt(srt)
        except Exception as exc:
            report["failed"] += 1
            report["items"].append({"materialId": mid, "status": "failed", "reason": str(exc)[:120]})
            output.append(dict(row))
            continue
        report["eligible"] += 1
        if _valid_current_analysis(row, len(times), lex_id):
            report["alreadyValid"] += 1
            output.append(dict(row))
            report["items"].append({"materialId": mid, "status": "alreadyValid"})
            continue
        feature = row.get("feature") or {}
        analysis = analyze_article(
            srt_text=srt,
            times=times,
            lines=lines,
            notes=row.get("notes") or {},
            guide=row.get("guide") or {},
            sound=bool(row.get("sound", False)),
            kind=row.get("kind", "news"),
            quiz_cue=feature.get("cue") if isinstance(feature, dict) else None,
            quiz_anchor=feature.get("anchor", "") if isinstance(feature, dict) else "",
            lexicon_path=lexicon_path,
        )
        validate_analysis(analysis, len(times), kind=row.get("kind", "news"))
        for key, reason in analysis["missing"].items():
            label = f"{key}:{reason}"
            report["missingFieldCounts"][label] = report["missingFieldCounts"].get(label, 0) + 1
        updated = dict(row)
        updated["analysis"] = analysis
        output.append(updated)
        report["updated"] += 1
        report["items"].append({
            "materialId": mid,
            "status": "updated",
            "voice": analysis["voice"],
            "wpm": analysis.get("pace", {}).get("wpm"),
            "meanWords": analysis.get("sentences", {}).get("meanWords"),
            "missing": analysis["missing"],
        })
    return output, report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", type=Path, required=True)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--report", type=Path)
    parser.add_argument("--lexicon", type=Path, default=DEFAULT_LEXICON_PATH)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args(argv)

    rows = json.loads(args.input.read_text(encoding="utf-8"))
    if not isinstance(rows, list):
        raise ValueError("Expected JSON list of article rows")
    enriched, report = backfill_rows(rows, lexicon_path=args.lexicon)
    serialized = json.dumps(enriched, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    report["outputBytes"] = len(serialized)
    report["outputSha256"] = sha256(serialized).hexdigest()
    report["dryRun"] = bool(args.dry_run)

    if args.report:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    if not args.dry_run and args.output:
        if len(serialized) > 4 * 1024 * 1024:
            raise ValueError("Enriched index exceeds 4 MiB Newsroom limit")
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_bytes(serialized)

    summary = {k: v for k, v in report.items() if k != "items"}
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
