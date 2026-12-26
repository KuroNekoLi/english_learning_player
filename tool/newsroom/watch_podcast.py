"""VPS host supervisor. No prompts, publisher keys or tokens are passed in argv."""
import argparse
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import re
import subprocess
import time

ZONE = timezone(timedelta(hours=8))
HERE = Path(__file__).resolve().parent
IMAGE = "sha256:b2eac4225660cb7d9443b3df7d6df9c8df9f5a8d14ec0dcee833ff0296bdc83a"
NATIVE = "/opt/codepilot-native-releases/3e789ed-158a7467"
WORKER = Path("/etc/elp-podcast/worker.json")
PUBLISHER = Path("/opt/migration/secrets/publisher-v6/firebase-service-account.json")
PROMPTS = Path("/var/lib/elp-newsroom-podcast")
ROOT = Path("/var/lib/elp-podcast")
DOCKER = ["/usr/bin/docker", "run", "--rm", "--cap-drop=ALL", "--security-opt=no-new-privileges",
          "--read-only", "--cpus=1", "--pids-limit=128", "--log-driver=none"]


def packet_for(root, day):
    date = datetime.strptime(day, "%Y-%m-%d").date()
    folder = root / day
    meta = json.loads((folder / "latest-status.json").read_text(encoding="utf-8"))
    if meta.get("sourceDay") != day:
        raise ValueError("Stale source day")
    if meta.get("status") == "SKIPPED":
        return None
    job = meta.get("jobId", "")
    if (meta.get("status") != "PROMPT_READY" or not re.fullmatch(r"muse_[0-9a-f]{20}", job)
            or meta.get("targetDate") != (date + timedelta(days=1)).isoformat()):
        raise ValueError("Invalid D+1 packet")
    packet = folder / "packet"
    doc = json.loads((packet / (job + ".targets.json")).read_text(encoding="utf-8"))
    prompt = (packet / (job + ".prompt.txt")).read_text(encoding="utf-8")
    if (not doc.get("targets") or not prompt.strip() or
            any(doc.get(key) != meta.get(key) for key in ("jobId", "targetDate", "targets"))):
        raise ValueError("Packet does not match the selected job")
    return {"day": day, "targets": doc, "prompt": prompt}


def index_confirms(receipt, rows):
    return all(receipt.get(k) for k in ("materialId", "mediaSha256", "subtitleSha256")) and any(
        row.get("kind") == "podcast" and row.get("sound") is True
        and row.get("materialId") == receipt["materialId"]
        and row.get("audioSha256") == receipt["mediaSha256"]
        and row.get("subtitleSha256") == receipt["subtitleSha256"] for row in rows)


def broker(action):
    st = PUBLISHER.stat()
    proc = subprocess.run([*DOCKER, "--user", f"{st.st_uid}:{st.st_gid}", "--memory=256m",
                           "-v", f"{PUBLISHER}:/run/secrets/publisher:ro",
                           "-v", f"{HERE}/vps_podcast/broker.mjs:/broker.mjs:ro",
                           "--entrypoint=/usr/local/bin/node", IMAGE, "/broker.mjs", action],
                          stdout=subprocess.PIPE, timeout=75, check=True)
    return json.loads(proc.stdout)


def generate(packet, live):
    data = dict(packet=packet, **broker("mint"))
    if live:
        data["worker"] = json.loads(WORKER.read_text())
    # Do not mount the publisher key, Docker socket, or the host filesystem.
    # Dry runs share the approved cache so promotion does not regenerate audio.
    proc = subprocess.run([
        *DOCKER, "-i", "--network=workflow-coordinator-production_default", "--user=65532:65532",
        "--memory=1024m", "--tmpfs=/tmp:rw,size=256m", "-e", "HOME=/tmp", "-e", "LANG=C.UTF-8",
        "-e", "DART=/opt/codepilot-native/dart/bin/dart", "-e", "ELP_KIT_ROOT=/opt/codepilot-native/bundle",
        "-e", "DART_SUPPRESS_ANALYTICS=true", "-e", "SSL_CERT_FILE=/run/ca-bundle.crt",
        "-v", "/etc/ssl/certs/ca-certificates.crt:/run/ca-bundle.crt:ro",
        "-v", f"{NATIVE}/bundle:/opt/codepilot-native/bundle:ro",
        "-v", f"{NATIVE}/dart-sdk:/opt/codepilot-native/dart:ro",
        "-v", f"{HERE}:/elp/tool/newsroom:ro", "-v", f"{ROOT}/cache:/state",
        "--entrypoint=/usr/bin/python3", IMAGE, "-B", "-u", "/elp/tool/newsroom/run_vps_podcast.py",
        "--day", packet["day"], "--state-dir", "/state", "--live-once" if live else "--dry-run"],
        input=json.dumps(data).encode(), stdout=subprocess.PIPE, timeout=1050, check=True)
    # Only the last structured receipt can promote the job to the next state.
    output = proc.stdout.decode("utf-8")
    records = [m.start() for m in re.finditer(r"(?m)^\{", output)]
    receipt = json.loads(output[records[-1]:]) if records else {}
    if receipt.get("status") not in (("PUBLISHED",) if live else ("DRY_RUN_OK", "PUBLISHED")):
        raise ValueError("Missing pipeline receipt")
    return receipt


def status(day, state, **fields):
    result = dict(checkedAt=datetime.now(ZONE).isoformat(timespec="seconds"), sourceDay=day,
                  status=state, **fields)
    tmp = ROOT / "last-run.tmp"
    tmp.write_text(json.dumps(result, ensure_ascii=False), encoding="utf-8")
    os.replace(tmp, ROOT / "last-run.json")
    print(json.dumps(result, ensure_ascii=False), flush=True)


def run(day, live):
    packet = packet_for(PROMPTS, day)
    if packet is None:
        status(day, "NO_TARGETS")
        return 0
    job = packet["targets"]["jobId"]
    saved = ROOT / (day + ".receipt.json")
    if saved.exists():
        result = json.loads(saved.read_text())
        if result.get("packetJob") != job:
            raise ValueError("Different job already published for this date")
    else:
        status(day, "STARTED", jobId=job, live=live)
        result = generate(packet, live)
        if not live:
            status(day, "PREVIEW", receipt=result)
            return 0
        result["packetJob"] = job
        tmp = saved.with_suffix(".tmp")
        tmp.write_text(json.dumps(result))
        os.replace(tmp, saved)
    status(day, "WAITING_FOR_INDEX", material=result["materialId"])
    seen = False
    for attempt in range(14):
        if attempt:
            time.sleep(90)
        try:
            rows = broker("index")
            seen = True
            if index_confirms(result, rows):
                status(day, "INDEX_CONFIRMED", material=result["materialId"], jobId=job)
                return 0
        except (subprocess.SubprocessError, ValueError) as exc:
            print("Index read failed:", type(exc).__name__, flush=True)
    status(day, "INDEX_PENDING" if seen else "INDEX_UNAVAILABLE", material=result["materialId"])
    return 3


def main():
    import fcntl
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group(required=True)
    modes.add_argument("--live-once", action="store_true")
    modes.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    day = (datetime.now(ZONE).date() - timedelta(days=1)).isoformat()
    with (ROOT / "supervisor.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            return run(day, args.live_once)
        except Exception as exc:
            status(day, "FAILED", reason=type(exc).__name__)
            raise


if __name__ == "__main__":
    raise SystemExit(main())
