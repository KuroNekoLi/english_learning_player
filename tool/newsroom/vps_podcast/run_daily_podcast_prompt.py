"""Daily D->D+1 Muse/Gemini situational Podcast target & prompt extractor.

Reads only the live verified platformCatalog/v1/newsroom/current index (never private data),
excludes senseIds used within the prior 7 days via daily_podcast.py --history-dir, and
writes an idempotent PROMPT_READY packet. No paid LLM/TTS calls occur here.
"""
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

TAIPEI = timezone(timedelta(hours=8))
RELEASE_DIR = Path(sys.argv[1])
IMAGE = sys.argv[2]
CRED = Path("/opt/migration/secrets/publisher-v6/firebase-service-account.json")
OUT_ROOT = Path("/var/lib/elp-newsroom-podcast")
DAY = sys.argv[3] if len(sys.argv) > 3 else (datetime.now(TAIPEI).date() - timedelta(days=1)).isoformat()

FETCH_JS = r"""
import { createFirebaseServiceAccountTokenProvider } from "/app/dist/coordinator/firebase-service-account.js";
import { createHash } from "node:crypto";
import { writeFileSync } from "node:fs";
const project = "english-learning-player-auth";
const bucket = "english-learning-player-auth.firebasestorage.app";
const tokenFor = createFirebaseServiceAccountTokenProvider({
  credentialFile: "/run/secrets/firebase_service_account",
  expectedProject: project,
  fetcher: (u, o) => fetch(u, { ...o, redirect: "error", signal: AbortSignal.timeout(15000) }),
});
const token = await tokenFor();
const doc = await (await fetch("https://firestore.googleapis.com/v1/projects/" + project + "/databases/(default)/documents/platformCatalog/v1/newsroom/current", {
  headers: { authorization: "Bearer " + token },
})).json();
const digest = doc.fields.indexSha256.stringValue;
const url = "https://storage.googleapis.com/storage/v1/b/" + bucket + "/o/" + encodeURIComponent("platform-newsroom/indexes/" + digest + ".json") + "?alt=media";
const bytes = Buffer.from(await (await fetch(url, { headers: { authorization: "Bearer " + token } })).arrayBuffer());
if (createHash("sha256").update(bytes).digest("hex") !== digest) throw new Error("Index digest mismatch");
writeFileSync("/out/active-index.json", bytes);
console.log(digest);
"""

def fetch_active_index(out_file: Path) -> str:
    uid = CRED.stat().st_uid
    gid = CRED.stat().st_gid
    proc = subprocess.run([
        "/usr/bin/docker", "run", "--rm", "--cap-drop", "ALL",
        "--security-opt", "no-new-privileges", "--read-only",
        "--cpus", "1", "--memory", "256m", "--user", f"{uid}:{gid}",
        "-v", f"{CRED}:/run/secrets/firebase_service_account:ro",
        "-v", f"{out_file.parent}:/out",
        "--entrypoint", "/usr/local/bin/node", IMAGE,
        "--input-type=module", "-e", FETCH_JS,
    ], check=True, capture_output=True, text=True, timeout=60)
    return proc.stdout.strip()

def stage_history(history_dir: Path, cur_day: str, uid: int, gid: int) -> None:
    if history_dir.exists():
        shutil.rmtree(history_dir)
    history_dir.mkdir(mode=0o700, parents=True)
    os.chown(history_dir, uid, gid)
    cur_dt = datetime.strptime(cur_day, "%Y-%m-%d").date()
    start_dt = cur_dt - timedelta(days=7)
    for child in sorted(OUT_ROOT.iterdir()):
        if not child.is_dir():
            continue
        try:
            d = datetime.strptime(child.name, "%Y-%m-%d").date()
        except ValueError:
            continue
        if not (start_dt <= d < cur_dt):
            continue
        pkt = child / "packet"
        if not pkt.is_dir():
            continue
        dest_pkt = history_dir / child.name / "packet"
        dest_pkt.mkdir(mode=0o700, parents=True)
        os.chown(dest_pkt.parent, uid, gid)
        os.chown(dest_pkt, uid, gid)
        for tf in pkt.glob("*.targets.json"):
            dst = dest_pkt / tf.name
            shutil.copyfile(tf, dst)
            os.chown(dst, uid, gid)
            os.chmod(dst, 0o444)

def main() -> int:
    os.umask(0o077)
    OUT_ROOT.mkdir(mode=0o700, exist_ok=True)
    day_dir = OUT_ROOT / DAY
    day_dir.mkdir(mode=0o700, exist_ok=True)
    uid, gid = CRED.stat().st_uid, CRED.stat().st_gid
    os.chown(day_dir, uid, gid)
    index_file = day_dir / "active-index.json"
    history_dir = day_dir / "history"
    try:
        digest = fetch_active_index(index_file)
        os.chmod(index_file, 0o444)
        stage_history(history_dir, DAY, uid, gid)
        proc = subprocess.run([
            "/usr/bin/docker", "run", "--rm", "--network", "none",
            "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
            "--read-only", "--tmpfs", "/tmp:rw,size=32m",
            "--cpus", "1", "--memory", "256m", "--user", f"{uid}:{gid}",
            "-v", f"{RELEASE_DIR}:/app/tool/newsroom:ro",
            "-v", f"{day_dir}:/out",
            "-e", "PYTHONPATH=/app/tool/newsroom",
            "--entrypoint", "/usr/bin/python3", IMAGE,
            "-B", "/app/tool/newsroom/daily_podcast.py",
            "--index", "/out/active-index.json",
            "--day", DAY,
            "--history-dir", "/out/history",
            "--output", "/out/packet",
            "--allow-any-day",
        ], check=True, capture_output=True, text=True, timeout=60)
    finally:
        index_file.unlink(missing_ok=True)
        shutil.rmtree(history_dir, ignore_errors=True)
    result = json.loads(proc.stdout.strip())
    result["indexSha256"] = digest
    result["sourceDay"] = DAY
    result["generatedAt"] = datetime.now(TAIPEI).isoformat(timespec="seconds")
    if result.get("status") not in ("PROMPT_READY", "SKIPPED"):
        raise RuntimeError("Unexpected packet status")
    tmp = day_dir / "latest-status.tmp"
    tmp.write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
    os.replace(tmp, day_dir / "latest-status.json")
    if result["status"] == "PROMPT_READY":
        (OUT_ROOT / "LATEST").write_text(DAY + "\n", encoding="ascii")
    print(json.dumps({
        "status": result.get("status"),
        "jobId": result.get("jobId"),
        "targetDate": result.get("targetDate"),
        "indexSha256": digest,
        "targetCount": len(result.get("targets") or []),
        "terms": [t.get("term") for t in (result.get("targets") or [])],
    }, ensure_ascii=False))
    return 0

if __name__ == "__main__":
    raise SystemExit(main())