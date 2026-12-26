"""Developer preview only. Production publishing is owned by the VPS timer."""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime

import podcast_pipeline

GCLOUD = os.environ.get("GCLOUD") or shutil.which("gcloud.cmd") or shutil.which("gcloud") or "gcloud.cmd"


def get_adc_access_token() -> str:
    proc = subprocess.run(
        [GCLOUD, "auth", "application-default", "print-access-token"],
        check=True,
        capture_output=True,
        text=True,
        timeout=30,
    )
    tok = proc.stdout.strip()
    if len(tok) < 20:
        raise RuntimeError("ADC access token is empty or invalid")
    return tok


def _approved_codepilot_release_dir() -> Path:
    appdata = Path(os.environ["APPDATA"]) / "CodePilotMCP"
    pin = json.loads((appdata / "approved-windows-release.json").read_text(encoding="utf-8"))
    rev = str(pin.get("revision") or pin.get("sha") or "")[:7]
    if not re.fullmatch(r"[a-f0-9]{7,40}", rev):
        # Fallback: locate the newest directory under Documents\CodePilot-Releases
        releases_root = Path.home() / "Documents" / "CodePilot-Releases"
        candidates = sorted(
            [p for p in releases_root.iterdir() if p.is_dir() and (p / "0.1.0" / "CodePilot_MCP_Mac_Setup" / "dist").is_dir()],
            key=lambda p: p.stat().st_mtime,
            reverse=True,
        )
        if not candidates:
            raise RuntimeError("No approved CodePilot-MCP Windows release found")
        return candidates[0] / "0.1.0" / "CodePilot_MCP_Mac_Setup"
    exact = Path.home() / "Documents" / "CodePilot-Releases" / rev / "0.1.0" / "CodePilot_MCP_Mac_Setup"
    if not exact.is_dir():
        raise RuntimeError(f"Approved CodePilot-MCP release directory missing: {rev}")
    return exact


def fetch_vps_prompt_packet(day: str | None) -> tuple[str, dict, str]:
    cp_dir = _approved_codepilot_release_dir()
    owner_mod = (cp_dir / "dist" / "trust" / "owner-authority.js").as_uri()
    requested_day = day or ""
    if day:
        datetime.strptime(day, "%Y-%m-%d")
    js = f"""
import {{ spawnSync }} from 'node:child_process';
import {{ readPersistedOwnerSshProfile, buildOwnerSshArgs, ownerConfigDir }} from {json.dumps(owner_mod)};
const profile = readPersistedOwnerSshProfile(ownerConfigDir());
if (!profile) throw new Error('NO_OWNER_SSH_PROFILE');
const sshArgs = buildOwnerSshArgs(profile);
const reqDay = {json.dumps(requested_day)};
const remote = `set -euo pipefail
sudo python3 - {json.dumps(requested_day)} <<'PY'
import json, sys
from pathlib import Path
root = Path("/var/lib/elp-newsroom-podcast")
req_day = sys.argv[1]
if req_day:
    day = req_day
else:
    day = (root / "LATEST").read_text(encoding="ascii").strip()
packet = root / day / "packet"
files = list(packet.glob("*.targets.json"))
if len(files) != 1:
    raise SystemExit("missing or ambiguous daily packet")
tf = files[0]
pf = tf.with_name(tf.name.replace(".targets.json", ".prompt.txt"))
print(json.dumps({{
    "day": day,
    "targets": json.loads(tf.read_text(encoding="utf-8")),
    "prompt": pf.read_text(encoding="utf-8"),
}}, ensure_ascii=False))
PY
`;
const res = spawnSync('ssh', [...sshArgs, remote], {{ encoding: 'utf8', maxBuffer: 1024*1024*4, timeout: 60000 }});
if (res.status !== 0) {{
  console.error(res.stderr || 'SSH_FETCH_FAILED');
  process.exit(res.status || 1);
}}
console.log(res.stdout);
"""
    with tempfile.NamedTemporaryFile("w", suffix=".mjs", delete=False, encoding="utf-8") as f:
        f.write(js)
        script_path = Path(f.name)
    try:
        proc = subprocess.run(["node", str(script_path)], capture_output=True, text=True, encoding="utf-8", timeout=90)
        if proc.returncode != 0:
            raise RuntimeError(f"SSH fetch failed ({proc.returncode}): {proc.stderr[:300]}")
        payload = json.loads(proc.stdout.strip().splitlines()[-1])
        return payload["day"], payload["targets"], payload["prompt"]
    finally:
        script_path.unlink(missing_ok=True)


def main(argv=None):
    return podcast_pipeline.main(argv, runtime=sys.modules[__name__])


if __name__ == "__main__":
    raise SystemExit(main())
