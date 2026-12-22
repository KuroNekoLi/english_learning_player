#!/usr/bin/env python3
"""Repeatable Firebase Hosting preview-channel deploy script for ELP Debug Web.

Never deploys to the live channel, never modifies firestore.rules / storage.rules /
Firebase Auth, and never puts private edition media, APKs, or logs on public Hosting.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timedelta, timezone
from hashlib import scrypt, sha256
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import sys
import tempfile

REPO_ROOT = Path(__file__).resolve().parent.parent
TAIPEI = timezone(timedelta(hours=8))
DEFAULT_PROJECT = "english-learning-player-auth"
DEFAULT_CHANNEL = "debug"
DEFAULT_EXPIRES = "30d"
DEFAULT_REGION = "us-central1"
GATEWAY_FUNCTION = "debugNewsroomGateway"
CONFIG_OBJECT = "debug-editions/config.json"
ACTIVE_PREFIX = "debug-editions/active"
FORBIDDEN_PUBLIC_NAMES = {
    "daily.json",
    "manifest.json",
    "batch.json",
    "current",
    "debug-handoff.md",
    "handoff.md",
    "apk-verified.json",
}
FORBIDDEN_PUBLIC_SUFFIXES = {".apk", ".wav", ".log", ".patch"}


def parse_expires(spec: str) -> timedelta:
    match = re.fullmatch(r"(\d+)([hd])", spec.strip())
    if not match:
        raise ValueError(f"Unsupported --expires value: {spec!r} (use e.g. 7d, 30d, 24h)")
    amount, unit = int(match.group(1)), match.group(2)
    if amount <= 0:
        raise ValueError("--expires must be positive")
    delta = timedelta(hours=amount) if unit == "h" else timedelta(days=amount)
    if delta > timedelta(days=30):
        raise ValueError("Firebase Hosting preview channel expires cannot exceed 30d")
    return delta


def validate_channel(channel: str) -> str:
    value = channel.strip()
    if value.lower() == "live":
        raise ValueError("Refusing to deploy to the production 'live' channel.")
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,30}", value):
        raise ValueError(f"Invalid preview channel name: {channel!r}")
    return value


def find_cmd(*candidates: str) -> str:
    for candidate in candidates:
        p = Path(candidate)
        if p.is_file():
            return str(p)
        resolved = shutil.which(candidate)
        if resolved:
            return resolved
    raise FileNotFoundError(f"Could not find executable among: {candidates}")


def run_checked(cmd: list[str], *, cwd: Path | None = None, capture: bool = False) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        cmd,
        cwd=str(cwd or REPO_ROOT),
        check=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.PIPE if capture else None,
    )


def firebase_cmd() -> str:
    local = REPO_ROOT / "node_modules" / ".bin" / ("firebase.cmd" if os.name == "nt" else "firebase")
    return find_cmd(str(local), "firebase.cmd" if os.name == "nt" else "firebase", "firebase")


def gcloud_cmd() -> str:
    return find_cmd("gcloud.cmd" if os.name == "nt" else "gcloud", "gcloud")


def flutter_cmd() -> str:
    env_bin = os.environ.get("ELP_FLUTTER_BIN", "").strip()
    if env_bin:
        return find_cmd(env_bin)
    home = Path.home()
    elp_sdk = home / "develop" / "flutter-3.50.1-elp" / "bin" / ("flutter.bat" if os.name == "nt" else "flutter")
    return find_cmd(str(elp_sdk), "flutter.bat" if os.name == "nt" else "flutter", "flutter")


def get_web_sdk_config(fb: str, project: str) -> dict[str, str]:
    apps = json.loads(run_checked([fb, "apps:list", "WEB", "--project", project, "--json"], capture=True).stdout)
    web_apps = apps.get("result") or []
    if not web_apps:
        raise RuntimeError(f"No Firebase WEB app found for project {project}")
    app_id = web_apps[0]["appId"]
    raw = json.loads(
        run_checked([fb, "apps:sdkconfig", "WEB", app_id, "--project", project, "--json"], capture=True).stdout
    )
    sdk = raw["result"]["sdkConfig"]
    return {
        "ELP_FIREBASE_PROJECT": sdk["projectId"],
        "ELP_FIREBASE_API_KEY": sdk["apiKey"],
        "ELP_FIREBASE_BUCKET": sdk["storageBucket"],
        "ELP_FIREBASE_WEB_APP_ID": sdk["appId"],
        "ELP_FIREBASE_MESSAGING_SENDER_ID": sdk["messagingSenderId"],
        "ELP_FIREBASE_AUTH_DOMAIN": sdk["authDomain"],
        "ELP_FIREBASE_PROGRESS_REGION": DEFAULT_REGION,
    }


def get_live_channel_version(fb: str, project: str) -> str | None:
    res = json.loads(run_checked([fb, "hosting:channel:list", "--project", project, "--json"], capture=True).stdout)
    for ch in res.get("result", {}).get("channels", []):
        if ch.get("name", "").endswith("/channels/live"):
            return ch.get("release", {}).get("version", {}).get("name")
    return None


def file_hash(path: Path) -> str:
    return sha256(path.read_bytes()).hexdigest()[:20]


def replace_once(path: Path, original: str, replacement: str) -> None:
    content = path.read_text(encoding="utf-8")
    if content.count(original) != 1:
        raise RuntimeError(f"Expected exactly 1 occurrence of {original!r} in {path}")
    path.write_text(content.replace(original, replacement), encoding="utf-8")


def inject_debug_gate_and_version(public_dir: Path) -> None:
    # Remove the empty bundled current.json so Hosting always rewrites to debugNewsroomGateway.
    bundled_current = public_dir / "assets" / "assets" / "newsroom" / "current.json"
    if bundled_current.exists():
        bundled_current.unlink()

    entrypoint = public_dir / "main.dart.js"
    bootstrap = public_dir / "flutter_bootstrap.js"
    index = public_dir / "index.html"

    # Version main.dart.js inside flutter_bootstrap.js so browsers never mix stale JS.
    replace_once(
        bootstrap,
        '"mainJsPath":"main.dart.js"',
        f'"mainJsPath":"main.dart.js?v={file_hash(entrypoint)}"',
    )
    # Disable service-worker pre-caching of protected newsroom files in the debug shell.
    sw_text = bootstrap.read_text(encoding="utf-8")
    sw_text = re.sub(r'serviceWorkerSettings:\s*\{[^}]*\},?', "", sw_text)
    bootstrap.write_text(sw_text, encoding="utf-8")

    bootstrap_ver = file_hash(bootstrap)
    idx_text = index.read_text(encoding="utf-8")
    original_tag = '<script src="flutter_bootstrap.js" async></script>'
    if idx_text.count(original_tag) != 1:
        raise RuntimeError(f"Expected exactly 1 flutter_bootstrap.js tag in {index}")

    gate_script = f"""<script>
    (function () {{
      var robots = document.createElement('meta');
      robots.name = 'robots';
      robots.content = 'noindex, nofollow';
      document.head.appendChild(robots);

      fetch('/__debug/status', {{ cache: 'no-store', credentials: 'same-origin' }})
        .then(function (res) {{
          if (!res.ok) {{
            window.location.replace('/__debug/login');
            return;
          }}
          var s = document.createElement('script');
          s.src = 'flutter_bootstrap.js?v={bootstrap_ver}';
          s.async = true;
          document.body.appendChild(s);
        }})
        .catch(function () {{
          window.location.replace('/__debug/login');
        }});
    }})();
  </script>"""
    index.write_text(idx_text.replace(original_tag, gate_script), encoding="utf-8")


def verify_public_bundle_clean(public_dir: Path) -> None:
    violations: list[str] = []
    for path in public_dir.rglob("*"):
        if not path.is_file():
            continue
        rel = path.relative_to(public_dir)
        parts_lower = {p.lower() for p in rel.parts}
        if "edition" in parts_lower or "debug-editions" in parts_lower:
            violations.append(str(rel))
            continue
        if rel.name.lower() in FORBIDDEN_PUBLIC_NAMES or path.suffix.lower() in FORBIDDEN_PUBLIC_SUFFIXES:
            if rel.as_posix() == "manifest.json":
                continue
            violations.append(str(rel))
            continue
        if rel.as_posix() == "assets/assets/newsroom/current.json":
            violations.append(f"{rel} (must be absent so Hosting rewrite runs)")
    if violations:
        raise RuntimeError("Forbidden private files found in public Hosting dir:\n- " + "\n- ".join(violations))


def write_hosting_config(stage_dir: Path, region: str) -> Path:
    cfg = {
        "hosting": {
            "public": "public",
            "ignore": [
                "firebase.json",
                "firebase.debug.json",
                "**/.*",
                "**/node_modules/**",
            ],
            "headers": [
                {
                    "source": "**",
                    "headers": [
                        {"key": "X-Robots-Tag", "value": "noindex, nofollow"},
                    ],
                },
                *[
                    {
                        "source": path,
                        "headers": [
                            {"key": "Cache-Control", "value": "no-cache"},
                        ],
                    }
                    for path in (
                        "/",
                        "/index.html",
                        "/flutter_service_worker.js",
                        "/version.json",
                        "/flutter_bootstrap.js",
                        "/main.dart.js",
                    )
                ],
                {
                    "source": "**/*.wasm",
                    "headers": [
                        {"key": "Content-Type", "value": "application/wasm"},
                    ],
                },
            ],
            "rewrites": [
                {
                    "source": "/__debug/**",
                    "function": {"functionId": GATEWAY_FUNCTION, "region": region},
                },
                {
                    "source": "/assets/assets/newsroom/current.json",
                    "function": {"functionId": GATEWAY_FUNCTION, "region": region},
                },
                {
                    "source": "/edition/**",
                    "function": {"functionId": GATEWAY_FUNCTION, "region": region},
                },
                {
                    "source": "**",
                    "destination": "/index.html",
                },
            ],
        }
    }
    cfg_path = stage_dir / "firebase.debug.json"
    cfg_path.write_text(json.dumps(cfg, indent=2) + "\n", encoding="utf-8")
    return cfg_path


def upload_access_config(gc: str, bucket: str, expires_at_iso: str) -> str:
    env_pass = os.environ.get("ELP_DEBUG_PREVIEW_PASSCODE", "").strip()
    passcode = env_pass or secrets.token_urlsafe(12)
    salt = secrets.token_bytes(16)
    derived = scrypt(
        passcode.encode("utf-8"),
        salt=salt,
        n=16384,
        r=8,
        p=1,
        dklen=64,
    )
    payload = {
        "version": 1,
        "enabled": True,
        "passcodeSalt": salt.hex(),
        "passcodeScrypt": derived.hex(),
        "sessionSecret": secrets.token_urlsafe(32),
        "expiresAt": expires_at_iso,
        "updatedAt": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),
    }
    with tempfile.TemporaryDirectory(prefix="elp-debug-cfg-") as tmp:
        cfg_file = Path(tmp) / "config.json"
        cfg_file.write_text(json.dumps(payload, indent=2), encoding="utf-8")
        dest = f"gs://{bucket}/{CONFIG_OBJECT}"
        run_checked([gc, "storage", "cp", str(cfg_file), dest, "--cache-control=no-store"])
    return passcode


def upload_edition_bundle(gc: str, bucket: str, edition_dir: Path) -> None:
    if not edition_dir.is_dir():
        raise FileNotFoundError(f"Edition directory not found: {edition_dir}")
    with tempfile.TemporaryDirectory(prefix="elp-debug-bundle-") as tmp:
        bundle_dir = Path(tmp) / "active"
        run_checked([
            sys.executable,
            "-B",
            str(REPO_ROOT / "tool" / "newsroom" / "daily.py"),
            "--output",
            str(edition_dir),
            "--bundle",
            str(bundle_dir),
        ])
        file_count = sum(1 for p in bundle_dir.rglob("*") if p.is_file())
        if file_count == 0:
            raise RuntimeError("Bundled edition is empty.")
        dest = f"gs://{bucket}/{ACTIVE_PREFIX}"
        print(f"Uploading {file_count} private edition files to {dest} ...", flush=True)
        run_checked([
            gc,
            "storage",
            "rsync",
            "--recursive",
            "--delete-unmatched-destination-objects",
            str(bundle_dir),
            dest,
        ])
        print("Private edition bundle synced to Storage.", flush=True)


def build_web(flutter: str, sdk_config: dict[str, str], output_dir: Path) -> None:
    if output_dir.exists():
        shutil.rmtree(output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="elp-debug-defines-") as tmp:
        defines_file = Path(tmp) / "defines.json"
        defines_file.write_text(json.dumps(sdk_config, ensure_ascii=False), encoding="utf-8")
        run_checked([
            flutter,
            "build",
            "web",
            "--release",
            "--no-pub",
            "--dart-define=ELP_SYNC_V3=true",
            "--dart-define=ELP_ATOMIC_CATEGORY_WRITES=true",
            f"--dart-define-from-file={defines_file}",
            f"--output={output_dir}",
        ])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", default=DEFAULT_PROJECT)
    parser.add_argument("--channel", default=DEFAULT_CHANNEL)
    parser.add_argument("--expires", default=DEFAULT_EXPIRES)
    parser.add_argument("--region", default=DEFAULT_REGION)
    parser.add_argument("--edition", type=Path, help="Optional local newsroom edition directory to upload privately")
    parser.add_argument("--init-access", action="store_true", help="Create or rotate debug passcode & expiry in private Storage")
    parser.add_argument("--deploy-function", action="store_true", help="Deploy only functions:debugNewsroomGateway")
    parser.add_argument("--skip-build", action="store_true", help="Reuse existing build/debug-hosting/raw-web")
    parser.add_argument("--dry-run", action="store_true", help="Build and validate staging dir without deploying")
    args = parser.parse_args()

    channel = validate_channel(args.channel)
    delta = parse_expires(args.expires)
    expires_utc = datetime.now(timezone.utc) + delta
    expires_iso = expires_utc.isoformat(timespec="seconds").replace("+00:00", "Z")
    expires_tpe = expires_utc.astimezone(TAIPEI).isoformat(timespec="seconds")

    fb = firebase_cmd()
    live_before = get_live_channel_version(fb, args.project)
    print(f"Live channel version (before): {live_before}", flush=True)

    sdk_config = get_web_sdk_config(fb, args.project)
    bucket = sdk_config["ELP_FIREBASE_BUCKET"]

    if not args.dry_run:
        if args.deploy_function:
            print(f"Deploying isolated function {GATEWAY_FUNCTION} ...", flush=True)
            fn_dir = REPO_ROOT / "firebase-debug-functions"
            if not (fn_dir / "node_modules").is_dir():
                run_checked([find_cmd("npm.cmd" if os.name == "nt" else "npm", "npm"), "install", "--omit=dev"], cwd=fn_dir)
            fn_cfg = REPO_ROOT / "build" / "debug-hosting" / "firebase.debug-fn.json"
            fn_cfg.parent.mkdir(parents=True, exist_ok=True)
            fn_cfg.write_text(
                json.dumps({
                    "functions": [{
                        "source": str(fn_dir.resolve()),
                        "codebase": "debug-preview",
                        "runtime": "nodejs22",
                    }]
                }, indent=2) + "\n",
                encoding="utf-8",
            )
            run_checked([
                fb,
                "deploy",
                "--only",
                f"functions:debug-preview:{GATEWAY_FUNCTION}",
                "--project",
                args.project,
                "--config",
                str(fn_cfg),
            ])

        if args.edition:
            upload_edition_bundle(gcloud_cmd(), bucket, args.edition)

        if args.init_access:
            passcode = upload_access_config(gcloud_cmd(), bucket, expires_iso)
            print("========================================", flush=True)
            print("DEBUG PREVIEW PASSCODE (save securely):", passcode, flush=True)
            print("EXPIRES (UTC):", expires_iso, flush=True)
            print("EXPIRES (Asia/Taipei):", expires_tpe, flush=True)
            print("========================================", flush=True)

    stage_dir = REPO_ROOT / "build" / "debug-hosting"
    raw_web = stage_dir / "raw-web"
    public_dir = stage_dir / "public"
    if not args.skip_build:
        build_web(flutter_cmd(), sdk_config, raw_web)
    if not (raw_web / "index.html").is_file():
        raise RuntimeError(f"Missing built web output at {raw_web / 'index.html'}")

    if public_dir.exists():
        shutil.rmtree(public_dir)
    shutil.copytree(raw_web, public_dir)
    inject_debug_gate_and_version(public_dir)
    verify_public_bundle_clean(public_dir)
    cfg_path = write_hosting_config(stage_dir, args.region)
    print(f"Staged clean public Hosting dir: {public_dir}", flush=True)
    print(f"Generated isolated Hosting config: {cfg_path}", flush=True)

    if args.dry_run:
        print("Dry run complete; nothing deployed.", flush=True)
        return 0

    deploy_res = run_checked([
        fb,
        "hosting:channel:deploy",
        channel,
        "--expires",
        args.expires,
        "--no-authorized-domains",
        "--project",
        args.project,
        "--config",
        str(cfg_path),
        "--json",
    ], capture=True)
    info = json.loads(deploy_res.stdout)
    site_info = next(iter((info.get("result") or {}).values()), {})
    url = site_info.get("url", "")
    expire_time = site_info.get("expireTime", expires_iso)

    live_after = get_live_channel_version(fb, args.project)
    if live_before != live_after:
        raise RuntimeError(f"SAFETY CHECK FAILED: live channel changed from {live_before} to {live_after}!")

    print("========================================", flush=True)
    print(f"DEBUG CHANNEL: {channel}", flush=True)
    print(f"DEBUG URL:     {url}", flush=True)
    print(f"UNLOCK URL:    {url}/__debug/login", flush=True)
    print(f"EXPIRES (UTC): {expire_time}", flush=True)
    print(f"EXPIRES (TPE): {expires_tpe}", flush=True)
    print(f"LIVE VERSION:  {live_after} (UNCHANGED)", flush=True)
    print("========================================", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
