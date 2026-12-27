#!/usr/bin/env python3
"""Additive Clean Architecture V2 strict audit (Flutter client + Cloud Functions).

Does NOT modify or replace Phase 7 pinned scripts or baseline.json.
"""
import argparse
import collections
import json
import pathlib
import posixpath
import re
import subprocess
import sys

RETIRED_CLIENT_FILES = [
    "sqlite_sync_delta_store.dart",
    "firebase_account_snapshot_transport.dart",
    "firebase_sync_state_transport.dart",
    "sqlite_sync_v2_store.dart",
    "firebase_sync_v2_catalog_transport.dart",
    "firebase_progress_snapshot_transport.dart",
    "firebase_sync_delta_transport.dart",
    "sync_delta_event.dart",
    "sync_state.dart",
    "sync_v2_catalog_event.dart",
]

RETIRED_FUNCTIONS_FILES = [
    "sync-delta.cjs",
    "catalog-projector.cjs",
    "account-snapshot-backfill.cjs",
    "progress-reconciliation.cjs",
    "sync-retention.cjs",
    "sync-retention-schedule.cjs",
    "word-bank-retention.cjs",
]

JUST_AUDIO_OWNER = "lib/core/audio/just_audio_player_port.dart"
MAX_INDEX_CJS_LINES = 150

REQUIRE_RE = re.compile(r"""require\(\s*['"]([^'"]+)['"]\s*\)""")
AUDIO_PLAYER_RE = re.compile(r"\bAudioPlayer\s*\(")
JUST_AUDIO_IMPORT_RE = re.compile(r"""^\s*(?:import|export)\s+['"]package:just_audio/""")


def load_snapshot(repo_root: pathlib.Path, snapshot_path: str | None) -> dict:
    if snapshot_path:
        return json.loads(pathlib.Path(snapshot_path).read_text(encoding="utf-8"))
    raw = subprocess.check_output(
        [sys.executable, "-B", str(repo_root / "tool" / "architecture_health.py")],
        cwd=str(repo_root),
        text=True,
        encoding="utf-8",
    )
    return json.loads(raw)


def audit_repo(repo_root: pathlib.Path, snapshot: dict | None = None) -> dict:
    violations: list[dict] = []

    def fail(rule: str, detail: str) -> None:
        violations.append({"rule": rule, "detail": detail})

    # 1. Flutter AST snapshot invariants
    if snapshot is not None:
        counts = snapshot.get("counts", {})
        if counts.get("scc", 0) != 0:
            fail("client_scc_nonzero", f"Expected scc == 0, got {counts.get('scc')}")

        by_rule = collections.Counter(
            c.get("rule") for c in snapshot.get("layer_candidates", [])
        )
        for rule in (
            "core_to_feature",
            "domain_platform_ui_sdk",
            "domain_outward_layer",
            "repository_dependency_cross_feature",
            "repository_dependency_same_feature",
        ):
            if by_rule[rule] != 0:
                fail(f"client_{rule}", f"Expected 0, got {by_rule[rule]}")

        for c in snapshot.get("layer_candidates", []):
            if c.get("rule") == "view_infrastructure_import" and str(
                c.get("target", "")
            ).startswith("lib/core/db/"):
                fail(
                    "client_view_imports_core_db",
                    f"{c.get('file')}:{c.get('line')} -> {c.get('target')}",
                )

    # 2. Retired Sync V1/V2 client files
    lib_dir = repo_root / "lib"
    if lib_dir.exists():
        retired_set = set(RETIRED_CLIENT_FILES)
        for f in sorted(lib_dir.rglob("*.dart")):
            rel = f.relative_to(repo_root).as_posix()
            if f.name in retired_set:
                fail("retired_client_sync_file", rel)
            txt = f.read_text(encoding="utf-8")
            if rel != JUST_AUDIO_OWNER:
                for i, line in enumerate(txt.splitlines(), 1):
                    if JUST_AUDIO_IMPORT_RE.match(line):
                        fail("just_audio_outside_port", f"{rel}:{i}")
                    if not line.lstrip().startswith("//") and AUDIO_PLAYER_RE.search(line):
                        fail("audio_player_outside_port", f"{rel}:{i}")

    # 3. Cloud Functions invariants
    fn_dir = repo_root / "firebase-functions"
    if fn_dir.exists():
        retired_fn = set(RETIRED_FUNCTIONS_FILES)
        fn_root_resolved = fn_dir.resolve()
        for f in sorted(fn_dir.rglob("*")):
            if not f.is_file():
                continue
            parts = f.relative_to(fn_dir).parts
            if "node_modules" in parts:
                continue
            rel = f.relative_to(repo_root).as_posix()
            if f.name.endswith(".test.cjs"):
                fail("functions_misplaced_test", rel)
            if f.name in retired_fn:
                fail("retired_functions_sync_file", rel)
            if f.suffix in (".cjs", ".js"):
                txt = f.read_text(encoding="utf-8")
                for m in REQUIRE_RE.finditer(txt):
                    spec = m.group(1)
                    if spec.startswith("."):
                        target = (f.parent / spec).resolve()
                        try:
                            target.relative_to(fn_root_resolved)
                        except ValueError:
                            fail(
                                "functions_escaping_require",
                                f"{rel} -> {spec} (escapes firebase-functions/)",
                            )
        index_cjs = fn_dir / "index.cjs"
        if index_cjs.exists():
            line_count = len(index_cjs.read_text(encoding="utf-8").splitlines())
            if line_count > MAX_INDEX_CJS_LINES:
                fail(
                    "functions_index_too_large",
                    f"firebase-functions/index.cjs has {line_count} lines (limit {MAX_INDEX_CJS_LINES})",
                )
        else:
            fail("functions_index_missing", "firebase-functions/index.cjs missing")

    return {
        "schema": 1,
        "status": "PASS" if not violations else "FAIL",
        "violation_count": len(violations),
        "violations": violations,
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--repo-root", default=".", help="Repository root path")
    ap.add_argument(
        "--snapshot",
        help="Optional pre-generated architecture_health.py JSON snapshot",
    )
    ap.add_argument("--json", action="store_true", help="Emit JSON report")
    args = ap.parse_args(argv)

    repo_root = pathlib.Path(args.repo_root).resolve()
    snapshot = load_snapshot(repo_root, args.snapshot)
    report = audit_repo(repo_root, snapshot)

    if args.json:
        print(json.dumps(report, ensure_ascii=False, indent=2))
    else:
        print(f"Architecture Strict Audit V2: {report['status']}")
        if report["violations"]:
            for v in report["violations"]:
                print(f"  FAIL [{v['rule']}] {v['detail']}")
        else:
            print("  All client and Cloud Functions strict invariants passed.")
    return 0 if report["status"] == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main())
