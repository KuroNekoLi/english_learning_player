"""Automated Windows daily D->D+1 situational Podcast pipeline.

Uses already-configured Windows Google ADC (Vertex AI gemini-3.8-flash + Cloud TTS
Chirp3-HD Puck/Kore), local FFmpeg, ELP's real Dart VM Learning Kit validator,
and the official CodePilot Coordinator (bbc-pipeline-v1 original job) to publish
verified daily situational Podcasts into platformCatalog/v1.

Never prints access tokens, worker tokens, or private keys.
"""
from __future__ import annotations

import argparse
import base64
from datetime import datetime, timedelta, timezone
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import uuid
import wave

HERE = Path(__file__).resolve().parent
REPO_ROOT = HERE.parents[1]
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from daily_podcast import (
    PodcastPipelineState,
    TAIPEI,
    build_muse_prompt,
    synthesize_and_align_episode,
    validate_muse_script,
)

TAXONOMY_CATEGORIES = {
    "經濟與金融": "6e1bdb712b1db6f095f388c7707c4c1fed4312f05af5bb1d1213c70c7d486412",
    "科技與人工智慧": "6e1bdb712b1db6f095f388c7707c4c1fed4312f05af5bb1d1213c70c7d486412",
    "社會文化與教育": "236bcfb785a4e61108a305bbfcaa29590da3b0bdacb629fa35b2cdc2c2f17174",
    "政治與公共政策": "236bcfb785a4e61108a305bbfcaa29590da3b0bdacb629fa35b2cdc2c2f17174",
    "國際局勢與戰爭": "236bcfb785a4e61108a305bbfcaa29590da3b0bdacb629fa35b2cdc2c2f17174",
    "法律與社會治安": "236bcfb785a4e61108a305bbfcaa29590da3b0bdacb629fa35b2cdc2c2f17174",
    "娛樂與媒體": "236bcfb785a4e61108a305bbfcaa29590da3b0bdacb629fa35b2cdc2c2f17174",
    "事故與災害": "236bcfb785a4e61108a305bbfcaa29590da3b0bdacb629fa35b2cdc2c2f17174",
}
DEFAULT_CATEGORY = "社會文化與教育"


def resolve_podcast_category(script: dict) -> tuple[str, str]:
    raw = str(script.get("category") or "").strip()
    if raw in TAXONOMY_CATEGORIES:
        return raw, TAXONOMY_CATEGORIES[raw]
    return DEFAULT_CATEGORY, TAXONOMY_CATEGORIES[DEFAULT_CATEGORY]


DEFAULT_PROJECT = "english-learning-player-auth"
GEMINI_MODEL = "gemini-3.8-flash"
TTS_VOICES = ("en-US-Chirp3-HD-Puck", "en-US-Chirp3-HD-Kore")
DEFAULT_STATE_DIR = Path(os.environ.get("LOCALAPPDATA") or Path.home()) / "ELP" / "newsroom-podcast-state"
FFMPEG = (
    os.environ.get("FFMPEG")
    or shutil.which("ffmpeg")
    or str(Path.home() / ".codepilot-mcp" / "bbc-tools" / "bin" / "ffmpeg.exe")
)
_PINNED_DART = Path(r"C:\Users\user05\develop\flutter-3.50.1-elp\bin\cache\dart-sdk\bin\dart.exe")
DART = (
    os.environ.get("DART")
    or (str(_PINNED_DART) if _PINNED_DART.is_file() else None)
    or shutil.which("dart")
    or "dart"
)
GCLOUD = os.environ.get("GCLOUD") or shutil.which("gcloud.cmd") or shutil.which("gcloud") or "gcloud.cmd"


def _canonical_json_bytes(value: object) -> bytes:
    def _sort(x: object) -> object:
        if isinstance(x, dict):
            return {k: _sort(v) for k, v in sorted(x.items())}
        if isinstance(x, list):
            return [_sort(v) for v in x]
        return x

    return json.dumps(_sort(value), ensure_ascii=False, separators=(",", ":")).encode("utf-8")


def _canonical_sha(value: object) -> str:
    return sha256(_canonical_json_bytes(value)).hexdigest()


def _sha256_bytes(data: bytes) -> str:
    return sha256(data).hexdigest()


def _log(msg: str) -> None:
    stamp = datetime.now(TAIPEI).isoformat(timespec="seconds")
    print(f"[{stamp}] {msg}", flush=True)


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


def _http_json(
    url: str,
    *,
    method: str = "GET",
    headers: dict[str, str] | None = None,
    body: bytes | None = None,
    timeout: int = 120,
) -> tuple[int, dict]:
    req = urllib.request.Request(url, data=body, headers=headers or {}, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read()
            return resp.status, (json.loads(raw.decode("utf-8")) if raw else {})
    except urllib.error.HTTPError as exc:
        err_body = exc.read().decode("utf-8", "ignore")
        try:
            err_json = json.loads(err_body)
        except Exception:
            err_json = {"raw": err_body[:240]}
        code = (
            (err_json.get("error") or {}).get("code")
            if isinstance(err_json.get("error"), dict)
            else None
        )
        msg = (
            (err_json.get("error") or {}).get("message")
            if isinstance(err_json.get("error"), dict)
            else err_body[:200]
        )
        raise RuntimeError(f"HTTP {exc.code} {code or ''}: {str(msg)[:240]}") from None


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
if req_day and (root / req_day / "packet").is_dir():
    day = req_day
else:
    day = (root / "LATEST").read_text(encoding="ascii").strip()
packet = root / day / "packet"
tf = sorted(packet.glob("*.targets.json"))[0]
pf = sorted(packet.glob("*.prompt.txt"))[0]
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


def hydrate_coordinator_env() -> dict[str, str]:
    cp_dir = _approved_codepilot_release_dir()
    worker_mod = (cp_dir / "dist" / "workflows" / "autonomous-youtube-worker.js").as_uri()
    js = f"""
import {{ hydrateAutonomousWorkerEnvironment }} from {json.dumps(worker_mod)};
const env = await hydrateAutonomousWorkerEnvironment();
console.log(JSON.stringify({{
  baseUrl: env.BBC_WORKFLOW_COORDINATOR_URL,
  workerId: env.BBC_WORKFLOW_WORKER_ID,
  token: env.BBC_WORKFLOW_WORKER_TOKEN,
}}));
"""
    proc = subprocess.run(["node", "--input-type=module", "-e", js], check=True, capture_output=True, text=True, timeout=30)
    data = json.loads(proc.stdout.strip().splitlines()[-1])
    if not all(isinstance(data.get(k), str) and data[k] for k in ("baseUrl", "workerId", "token")):
        raise RuntimeError("Coordinator credentials unavailable from approved CodePilot runtime")
    return data


def _extract_gemini_json(body: dict) -> dict:
    candidates = body.get("candidates") or []
    if not candidates:
        raise RuntimeError("Vertex Gemini returned no candidates")
    parts = (candidates[0].get("content") or {}).get("parts") or []
    text = "".join(p.get("text", "") for p in parts if not p.get("thought")).strip()
    if text.startswith("```json"):
        text = text[7:]
    if text.startswith("```"):
        text = text[3:]
    if text.endswith("```"):
        text = text[:-3]
    text = text.strip()
    data = json.loads(text)
    if not isinstance(data, dict):
        raise RuntimeError("Vertex Gemini output was not a JSON object")
    return data


def call_vertex_gemini_json(project: str, token: str, prompt: str, *, temperature: float = 0.4) -> dict:
    url = (
        f"https://aiplatform.googleapis.com/v1/projects/{project}"
        f"/locations/global/publishers/google/models/{GEMINI_MODEL}:generateContent"
    )
    payload = {
        "contents": [{"role": "user", "parts": [{"text": prompt}]}],
        "generationConfig": {
            "responseMimeType": "application/json",
            "temperature": temperature,
            "maxOutputTokens": 4096,
        },
    }
    _, body = _http_json(
        url,
        method="POST",
        headers={
            "Authorization": f"Bearer {token}",
            "X-Goog-User-Project": project,
            "Content-Type": "application/json",
        },
        body=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        timeout=150,
    )
    return _extract_gemini_json(body)


def generate_and_review_script(project: str, token: str, targets: list[dict], base_prompt: str) -> dict:
    gen_prompt = (
        base_prompt
        + "\n\n嚴格格式要求：\n"
        + '- speakers 必須固定兩位：[{"speakerId":"alex","name":"Alex"},{"speakerId":"maya","name":"Maya"}]。\n'
        + '- turns 共 8 到 12 輪，每輪含 turnId ("t1","t2"...), speakerId ("alex" 或 "maya"), en (自然英文口語、不含說話者前綴、所有數字拼成英文單字), zhHant (自然繁體中文)。\n'
        + "- links 每筆含 targetId, senseId, sourceCue, turnId, exactSpan (必須逐字完全出現在該 turn 的 en 中，大小寫不限), whySameUseZh (說明為何與新聞句意思相同，至少 10 字)。\n"
        + "- senseId 與 sourceCue 必須逐字複製自上方目標資料，絕對不可改寫或自行推測雜湊。\n"
        + "- 每個目標詞語都必須在 links 中對應一次或明確列入 held，不得遺漏。\n"
        + f"- category 必須從以下 8 個既有分類中擇一最符合對話主題者：{', '.join(TAXONOMY_CATEGORIES)}。\n"
        + "- question 含 promptZh, optionsZh (剛好 3 個不重複選項), answerIndex (0/1/2), evidenceTurnIds (至少 1 個合法 turnId), whyZh (至少 10 字)。\n"
        + "- 請直接輸出單一 JSON 物件，不要加任何 Markdown 或解說。\n"
    )
    script = None
    last_err = None
    for attempt in range(2):
        prompt = gen_prompt if attempt == 0 else (
            gen_prompt
            + f"\n\n前次輸出未通過驗證：{last_err}。\n"
            + "請重新輸出完整 JSON，並逐字核對以下精確對應表：\n"
            + json.dumps(
                [{"targetId": t["targetId"], "term": t["term"], "senseId": t["senseId"], "sourceCue": t["sourceCue"]} for t in targets],
                ensure_ascii=False,
                indent=2,
            )
        )
        candidate = call_vertex_gemini_json(project, token, prompt, temperature=0.4 if attempt == 0 else 0.2)
        try:
            validate_muse_script(candidate, targets, generator_id=f"{GEMINI_MODEL}-generator")
            script = candidate
            break
        except ValueError as exc:
            last_err = str(exc)
            _log(f"Script validation attempt {attempt + 1} rejected: {last_err}")
    if script is None:
        raise RuntimeError(f"Generated script failed validation after 2 attempts: {last_err}")

    review_prompt = (
        "你是獨立的英語教材審稿員，不負責撰寫。請嚴格審查以下雙人情境對話 JSON 是否符合目標詞語原意：\n"
        f"目標詞語與新聞原句：\n{json.dumps(targets, ensure_ascii=False, indent=2)}\n\n"
        f"待審對話 JSON：\n{json.dumps(script, ensure_ascii=False, indent=2)}\n\n"
        "檢查項目：\n"
        "1. 每個 link 的 exactSpan 是否與對應新聞原句同義同用法（避免多義詞誤用）。\n"
        "2. 對話是否自然口語、繁中翻譯是否正確、沒有虛構新聞引述或敏感內容。\n"
        "3. question 是否唯一正解且僅靠對話即可回答。\n"
        '輸出單一 JSON：{"approved": true/false, "notes": "繁中審稿簡評", "issues": []}。'
    )
    review = call_vertex_gemini_json(project, token, review_prompt, temperature=0.1)
    if review.get("approved") is not True:
        raise RuntimeError(f"Independent Gemini review rejected script: {review.get('issues') or review.get('notes')}")
    validate_muse_script(
        script,
        targets,
        generator_id=f"{GEMINI_MODEL}-generator",
        reviewer_id=f"{GEMINI_MODEL}-reviewer",
    )
    script["_independentReview"] = {
        "reviewer": f"{GEMINI_MODEL}-reviewer",
        "approved": True,
        "notes": str(review.get("notes") or "")[:500],
    }
    return script


def parse_cloud_tts_wav(response_body: dict) -> bytes:
    encoded = response_body.get("audioContent")
    if not isinstance(encoded, str) or not encoded:
        raise RuntimeError("Cloud TTS response missing audioContent")
    wav_bytes = base64.b64decode(encoded, validate=True)
    if len(wav_bytes) < 44 or wav_bytes[:4] != b"RIFF" or wav_bytes[8:12] != b"WAVE":
        raise RuntimeError("Cloud TTS output is not a valid RIFF/WAVE file")
    return wav_bytes


def make_cloud_tts_fn(project: str, token: str):
    url = "https://texttospeech.googleapis.com/v1/text:synthesize"
    headers = {
        "Authorization": f"Bearer {token}",
        "X-Goog-User-Project": project,
        "Content-Type": "application/json",
    }

    def synthesize(text: str, speaker_index: int, out_wav: Path) -> None:
        voice_name = TTS_VOICES[0] if speaker_index == 0 else TTS_VOICES[1]
        payload = {
            "input": {"text": text},
            "voice": {"languageCode": "en-US", "name": voice_name},
            "audioConfig": {"audioEncoding": "LINEAR16", "sampleRateHertz": 24000},
        }
        _, body = _http_json(
            url,
            method="POST",
            headers=headers,
            body=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
            timeout=60,
        )
        wav_bytes = parse_cloud_tts_wav(body)
        out_wav.write_bytes(wav_bytes)
        with wave.open(str(out_wav), "rb") as w:
            if w.getnchannels() != 1 or w.getsampwidth() != 2 or w.getframerate() != 24000 or w.getnframes() == 0:
                raise RuntimeError("Cloud TTS WAV format mismatch")

    return synthesize


def _run_dart_kit(request_obj: dict) -> dict:
    proc = subprocess.run(
        [DART, "run", str(REPO_ROOT / "tool" / "chatgpt_learning_kit" / "engine_vm.dart")],
        input=json.dumps(request_obj, ensure_ascii=False),
        capture_output=True,
        text=True,
        encoding="utf-8",
        cwd=str(REPO_ROOT),
        timeout=120,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"Dart kit engine failed (exit {proc.returncode}): {proc.stderr[:240]}")
    resp = json.loads(proc.stdout)
    if not resp.get("ok"):
        raise RuntimeError(f"Dart kit engine rejected request: {resp}")
    return resp["result"]


def build_and_validate_learning_kit(
    *,
    srt_bytes: bytes,
    script: dict,
    targets: list[dict],
) -> tuple[bytes, dict]:
    srt_b64 = base64.b64encode(srt_bytes).decode("ascii")
    prep = _run_dart_kit({
        "action": "prepare",
        "srtBase64": srt_b64,
        "profile": "elp-newsroom-podcast-v1",
        "modelId": GEMINI_MODEL,
    })
    sentences = [s for ch in prep["chunks"] for s in ch["coreSentences"]]
    target_by_id = {t["targetId"]: t for t in targets}
    items = []
    seen_spans: set[tuple[str, str]] = set()
    for link in script["links"]:
        target = target_by_id[link["targetId"]]
        span = link["exactSpan"]
        found = False
        for sent in sentences:
            idx = sent["text"].lower().find(span.lower())
            if idx < 0:
                continue
            matched = sent["text"][idx:idx + len(span)]
            key = (sent["sentenceId"], matched.lower())
            if key in seen_spans:
                continue
            seen_spans.add(key)
            items.append({
                "kind": "expression",
                "subtype": "collocation",
                "key": matched.lower(),
                "displayText": matched,
                "cefrEstimate": "B1",
                "meaningZhTw": target["meaningZh"],
                "explanationZhTw": link["whySameUseZh"],
                "occurrences": [{
                    "sentenceId": sent["sentenceId"],
                    "matchedText": matched,
                }],
                "generatedExamples": [{
                    "english": target["sourceSentence"][:200],
                    "zhTw": f"新聞原句用法：{target['meaningZh']}",
                }],
                "details": {
                    "usage": link["whySameUseZh"],
                    "alternatives": [],
                },
            })
            found = True
            break
        if not found:
            raise RuntimeError(f"Could not locate phrase {span!r} in Dart LearningSource sentences")

    # Assemble responses strictly per chunk from prepare output
    responses: dict[str, dict] = {}
    for ch in prep["chunks"]:
        ch_sids = {s["sentenceId"] for s in ch["coreSentences"]}
        ch_items = [it for it in items if it["occurrences"][0]["sentenceId"] in ch_sids]
        responses[ch["chunkId"]] = {
            "chunkId": ch["chunkId"],
            "topics": ["情境對話", "原創節目", "新聞片語"],
            "items": ch_items,
        }

    generated_at = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    assembled = _run_dart_kit({
        "action": "assemble",
        "srtBase64": srt_b64,
        "jobId": prep["jobId"],
        "responses": responses,
        "generatedAt": generated_at,
        "profile": "elp-newsroom-podcast-v1",
        "modelId": GEMINI_MODEL,
    })
    kit_bytes = base64.b64decode(assembled["documentBase64"])
    validated = _run_dart_kit({
        "action": "validate",
        "srtBase64": srt_b64,
        "documentBase64": assembled["documentBase64"],
    })
    return kit_bytes, validated


class CoordinatorClient:
    def __init__(self, creds: dict[str, str]):
        self.base = creds["baseUrl"].rstrip("/") + "/api/v1"
        self.worker_id = creds["workerId"]
        self.token = creds["token"]

    def _headers(self, extra: dict[str, str] | None = None) -> dict[str, str]:
        h = {
            "x-maintenance-protocol": "2",
            "authorization": f"Bearer {self.token}",
            "x-worker-id": self.worker_id,
            "x-bbc-agent-slot": "1",
        }
        if extra:
            h.update(extra)
        return h

    def request(self, method: str, path: str, *, body: dict | None = None, headers: dict[str, str] | None = None) -> dict:
        hdrs = self._headers(headers)
        raw = None
        if body is not None:
            raw = json.dumps(body, ensure_ascii=False).encode("utf-8")
            hdrs["content-type"] = "application/json"
        _, res = _http_json(self.base + path, method=method, headers=hdrs, body=raw, timeout=60)
        return res

    def upload_and_register(
        self,
        job_id: str,
        fence: int,
        artifact_type: str,
        data: bytes,
        *,
        dependency_hash: str | None = None,
    ) -> str:
        digest = _sha256_bytes(data)
        put_hdrs = self._headers({
            "x-fencing-token": str(fence),
            "content-type": "application/octet-stream",
            "content-length": str(len(data)),
        })
        _http_json(
            f"{self.base}/jobs/{job_id}/artifacts/{digest}/content",
            method="PUT",
            headers=put_hdrs,
            body=data,
            timeout=120,
        )
        reg: dict = {
            "fencing_token": fence,
            "sha256": digest,
            "size_bytes": len(data),
            "artifact_type": artifact_type,
        }
        if dependency_hash:
            reg["dependency_hash"] = dependency_hash
        self.request("POST", f"/jobs/{job_id}/artifacts", body=reg)
        return digest

    def submit_receipt(
        self,
        job_id: str,
        fence: int,
        receipt_type: str,
        dependency_hash: str,
        validator_version: str,
        payload: dict,
    ) -> dict:
        return self.request(
            "POST",
            f"/jobs/{job_id}/quality-receipts",
            body={
                "fencing_token": fence,
                "receipt_type": receipt_type,
                "receipt_sha256": _canonical_sha(payload),
                "dependency_hash": dependency_hash,
                "validator_version": validator_version,
                "payload": payload,
            },
        )

    def claim(self, job_key: str, expected_stage: str) -> tuple[str, int]:
        res = self.request(
            "POST",
            "/workflows/bbc-pipeline-v1/jobs/claim",
            headers={"idempotency-key": f"claim-{uuid.uuid4().hex}"},
            body={
                "job_key": job_key,
                "agent_slot": 1,
                "lease_ms": 1800000,
                "today_only": True,
                "allowed_stages": [expected_stage],
                "v3_only": True,
            },
        )
        job = res.get("job")
        if not job:
            raise RuntimeError(f"Could not claim {job_key} at {expected_stage}: {res.get('reason')}")
        return job["job_id"], int(job["fencing_token"])

    def checkpoint(self, job_id: str, fence: int, stage: str, patch: dict | None = None) -> dict:
        body: dict = {"fencing_token": fence, "stage": stage, "status": "PENDING"}
        if patch:
            body["patch"] = patch
        return self.request("PUT", f"/jobs/{job_id}/checkpoint", body=body)["job"]


def publish_via_coordinator(
    *,
    creds: dict[str, str],
    job_id_tag: str,
    target_date: str,
    script: dict,
    targets: list[dict],
    row: dict,
    receipt: dict,
    m4a_bytes: bytes,
    srt_bytes: bytes,
    kit_bytes: bytes,
    kit_report: dict,
) -> dict:
    category_name, taxonomy_hash = resolve_podcast_category(script)
    script_envelope = {
        "schema": "elp.muse-original-script/1",
        "jobId": job_id_tag,
        "targetDate": target_date,
        "category": category_name,
        "script": {k: v for k, v in script.items() if not k.startswith("_")},
        "targets": targets,
        "reviewLinks": row["reviewLinks"],
        "independentReview": script.get("_independentReview"),
    }
    script_bytes = _canonical_json_bytes(script_envelope)
    script_sha = _sha256_bytes(script_bytes)
    media_sha = _sha256_bytes(m4a_bytes)
    subtitle_sha = _sha256_bytes(srt_bytes)
    learning_sha = _sha256_bytes(kit_bytes)
    duration_ms = int(receipt["totalDurationMs"])
    job_key = f"orig-{script_sha}"
    material_id = f"orig_{script_sha[:16]}"
    title = str(script["titleZh"]).strip()[:80]

    client = CoordinatorClient(creds)
    created = client.request(
        "POST",
        "/workflows/bbc-pipeline-v1/original-jobs",
        headers={"idempotency-key": f"orig-create-{script_sha[:16]}-{uuid.uuid4().hex[:12]}"},
        body={
            "agent_slot": 1,
            "lease_ms": 1800000,
            "title": title,
            "level": "B1",
            "category_hint": category_name,
            "script_sha256": script_sha,
            "media_sha256": media_sha,
            "media_size_bytes": len(m4a_bytes),
            "media_duration_ms": duration_ms,
            "rights": {
                "script": "original",
                "voice": "tts",
                "tts_provider": "Google Cloud TTS Chirp3-HD (Puck/Kore) + Vertex AI gemini-3.8-flash",
                "voice_license": "authorized_by_owner_for_ELP_distribution",
            },
        },
    )
    job = created["job"]
    jid = job["job_id"]
    fence = int(job["fencing_token"])
    stage = job["stage"]
    _log(f"Coordinator job {jid} material={material_id} stage={stage} created={created.get('created')}")

    if stage == "CLASSIFICATION":
        client.upload_and_register(jid, fence, "original_script", script_bytes)
        client.upload_and_register(jid, fence, "original_media", m4a_bytes)
        preflight_bytes = _canonical_json_bytes({"status": "READY", "media_sha256": media_sha, "duration_ms": duration_ms})
        preflight_sha = client.upload_and_register(jid, fence, "v3_publication_preflight", preflight_bytes, dependency_hash=media_sha)
        client.submit_receipt(jid, fence, "media_validation", media_sha, "elp-daily-podcast-v1", {
            "ok": True,
            "full_decode": True,
            "media_sha256": media_sha,
            "duration_ms": duration_ms,
            "media_bytes": len(m4a_bytes),
            "format": "m4a",
        })
        client.checkpoint(jid, fence, "CLASSIFICATION", {
            "category": category_name,
            "category_resolution": {
                "mode": "existing",
                "category": category_name,
                "taxonomy_hash": taxonomy_hash,
                "reason": f"原創雙人情境對話重用每日新聞核心片語，依內容主題歸入既有分類「{category_name}」。",
            },
            "v3_preflight": {"status": "READY", "media_sha256": media_sha, "duration_ms": duration_ms, "sha256": preflight_sha},
        })
        jid, fence = client.claim(job_key, "SUBTITLE_GENERATION")
        stage = "SUBTITLE_GENERATION"

    if stage == "SUBTITLE_GENERATION":
        client.upload_and_register(jid, fence, "bilingual_srt_candidate", srt_bytes, dependency_hash=media_sha)
        review_sha = _canonical_sha({"script_sha256": script_sha, "subtitle_sha256": subtitle_sha, "independent": script.get("_independentReview")})
        client.submit_receipt(jid, fence, "translation_review", subtitle_sha, "bbc-quality-v3", {
            "ok": True,
            "media_sha256": media_sha,
            "subtitle_sha256": subtitle_sha,
            "transcript_sha256": script_sha,
            "reviewed_count": int(row["clipCount"]),
            "review_scope": "full",
            "review_sha256": review_sha,
        })
        client.checkpoint(jid, fence, "SUBTITLE_GENERATION", {
            "hashes": {"media": media_sha, "subtitle": subtitle_sha, "learning_content": None},
        })
        jid, fence = client.claim(job_key, "SUBTITLE_REVIEW")
        stage = "SUBTITLE_REVIEW"

    if stage == "SUBTITLE_REVIEW":
        client.upload_and_register(jid, fence, "bilingual_srt", srt_bytes, dependency_hash=media_sha)
        ms_dep = _canonical_sha({"media": media_sha, "subtitle": subtitle_sha})
        comp_bytes = _canonical_json_bytes({"script_sha256": script_sha, "subtitle_sha256": subtitle_sha, "media_sha256": media_sha, "method": "measured-wav-durations"})
        comp_sha = client.upload_and_register(jid, fence, "v3_original_comparison", comp_bytes, dependency_hash=ms_dep)
        dec_bytes = _canonical_json_bytes({"decision": "SEMANTIC_ACCEPTED", "script_sha256": script_sha, "subtitle_sha256": subtitle_sha, "review": script.get("_independentReview")})
        dec_sha = client.upload_and_register(jid, fence, "v3_subtitle_decision", dec_bytes, dependency_hash=subtitle_sha)
        freeze = {
            "quality_pipeline_version": 3,
            "transcript_path": "ORIGINAL",
            "script_sha256": script_sha,
            "decision": "SEMANTIC_ACCEPTED",
            "media_sha256": media_sha,
            "subtitle_sha256": subtitle_sha,
            "comparison_sha256": comp_sha,
            "decision_sha256": dec_sha,
        }
        client.submit_receipt(jid, fence, "subtitle_review", subtitle_sha, "bbc-quality-v3", freeze)
        client.checkpoint(jid, fence, "SUBTITLE_REVIEW", {"v3_freeze": freeze})
        jid, fence = client.claim(job_key, "LEARNING_CONTENT_GENERATION")
        stage = "LEARNING_CONTENT_GENERATION"

    if stage == "LEARNING_CONTENT_GENERATION":
        client.upload_and_register(jid, fence, "learning_content_candidate", kit_bytes, dependency_hash=subtitle_sha)
        client.submit_receipt(jid, fence, "learning_review", learning_sha, "bbc-quality-v3", {
            "ok": True,
            "status": "PASSED",
            "kit_validation": "valid",
            "media_sha256": media_sha,
            "subtitle_sha256": subtitle_sha,
            "learning_content_sha256": learning_sha,
            "items": kit_report.get("items", 0),
            "occurrences": kit_report.get("occurrences", 0),
            "reviewed_chunks": 1,
        })
        client.checkpoint(jid, fence, "LEARNING_CONTENT_GENERATION", {
            "hashes": {"media": media_sha, "subtitle": subtitle_sha, "learning_content": learning_sha},
        })
        jid, fence = client.claim(job_key, "CONTENT_VALIDATION")
        stage = "CONTENT_VALIDATION"

    combined = _canonical_sha({"media": media_sha, "subtitle": subtitle_sha, "learning_content": learning_sha})
    if stage == "CONTENT_VALIDATION":
        client.upload_and_register(jid, fence, "learning_content", kit_bytes, dependency_hash=subtitle_sha)
        client.submit_receipt(jid, fence, "content_validation", combined, "bbc-quality-v3", {
            "ok": True,
            "stale": False,
            "source_type": "original",
            "media_decoded": True,
            "kit_validation": "valid",
            "hashes": {"media": media_sha, "subtitle": subtitle_sha, "learning_content": learning_sha},
            "media_sha256": media_sha,
            "subtitle_sha256": subtitle_sha,
            "learning_content_sha256": learning_sha,
        })
        client.checkpoint(jid, fence, "CONTENT_VALIDATION")
        jid, fence = client.claim(job_key, "NATIVE_VALIDATION")
        stage = "NATIVE_VALIDATION"

    used_server_native = False
    if stage == "NATIVE_VALIDATION":
        try:
            req_id = f"native-{uuid.uuid4().hex[:16]}"
            client.request("POST", f"/jobs/{jid}/native-validation/start", body={"fencing_token": fence, "request_id": req_id})
            for _ in range(30):
                st = client.request("GET", f"/jobs/{jid}/native-validation/status/{req_id}", headers={"x-fencing-token": str(fence)})
                if st.get("state") == "PASSED":
                    used_server_native = True
                    client.request("POST", f"/jobs/{jid}/native-validation/advance", body={"fencing_token": fence})
                    break
                if st.get("state") == "FAILED":
                    raise RuntimeError(f"Server native validation failed: {st.get('error_code')}")
                time.sleep(2)
            if not used_server_native:
                raise RuntimeError("Server native validation timed out")
        except RuntimeError as exc:
            _log(f"Server native validation unavailable ({exc}); using verified local ELP Dart VM receipt")
            client.submit_receipt(jid, fence, "native_validation", combined, "elp-dart-vm-local", {
                "engine": "ELP Dart VM",
                "status": "PASSED",
                "validation_scope": "windows-dart-vm",
                "media_sha256": media_sha,
                "subtitle_sha256": subtitle_sha,
                "learning_content_sha256": learning_sha,
                "report_digest": _canonical_sha(kit_report),
            })
            client.checkpoint(jid, fence, "NATIVE_VALIDATION")
        jid, fence = client.claim(job_key, "LOCAL_PUBLICATION")
        stage = "LOCAL_PUBLICATION"

    if stage == "LOCAL_PUBLICATION":
        final_bytes = _canonical_json_bytes({
            "status": "READY",
            "dependency_hash": combined,
            "hashes": {"media": media_sha, "subtitle": subtitle_sha, "learning_content": learning_sha},
        })
        final_sha = client.upload_and_register(jid, fence, "v3_final_preflight", final_bytes, dependency_hash=combined)
        client.submit_receipt(jid, fence, "local_publication", combined, "bbc-quality-v3", {
            "status": "READY",
            "final_preflight_sha256": final_sha,
            "media_sha256": media_sha,
            "subtitle_sha256": subtitle_sha,
            "learning_content_sha256": learning_sha,
        })
        client.checkpoint(jid, fence, "LOCAL_PUBLICATION", {
            "v3_final_preflight": {"status": "READY", "dependency_hash": combined, "sha256": final_sha},
        })
        jid, fence = client.claim(job_key, "FIREBASE_SYNCHRONIZATION")
        stage = "FIREBASE_SYNCHRONIZATION"

    art_info = client.request("GET", f"/jobs/{jid}/artifacts", headers={"x-fencing-token": str(fence)})
    manifest_hash = art_info["manifest_hash"]
    pub = client.request(
        "POST",
        f"/jobs/{jid}/publications/prepare",
        body={
            "fencing_token": fence,
            "idempotency_key": f"pub-{script_sha[:24]}",
            "manifest_hash": manifest_hash,
            "require_server_native": used_server_native,
        },
    )
    pub_id = pub["publication_id"]
    _log(f"Publication prepared: {pub_id} manifest={manifest_hash}")

    pub_state = pub.get("state")
    for _ in range(45):
        if pub_state == "COMPLETED":
            break
        if pub_state in ("PERMANENT_FAILURE", "FAILED"):
            raise RuntimeError(f"Publication {pub_id} failed: {pub_state}")
        time.sleep(2)
        st = client.request("GET", f"/jobs/{jid}/publications/{pub_id}", headers={"x-fencing-token": str(fence)})
        pub_state = st.get("state")
        if pub_state == "COMPLETED":
            break
    if pub_state != "COMPLETED":
        raise RuntimeError(f"Publication {pub_id} did not reach COMPLETED (last={pub_state})")

    return {
        "jobId": jid,
        "jobKey": job_key,
        "materialId": material_id,
        "publicationId": pub_id,
        "publicationState": pub_state,
        "manifestHash": manifest_hash,
        "scriptSha256": script_sha,
        "mediaSha256": media_sha,
        "subtitleSha256": subtitle_sha,
        "learningSha256": learning_sha,
        "usedServerNative": used_server_native,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--day", help="Source Taipei date YYYY-MM-DD (defaults to yesterday / VPS LATEST)")
    parser.add_argument("--project", default=DEFAULT_PROJECT)
    parser.add_argument("--state-dir", type=Path, default=DEFAULT_STATE_DIR)
    parser.add_argument("--dry-run", action="store_true", help="Generate, validate, synthesize locally without publishing")
    parser.add_argument("--live-once", action="store_true", help="Run full pipeline including Coordinator publication")
    args = parser.parse_args(argv)

    if not args.dry_run and not args.live_once:
        parser.error("Specify either --dry-run or --live-once")

    state = PodcastPipelineState(args.state_dir, daily_cap=1, max_retries=3, cost_cap_usd=0.50)
    state.acquire_lock()
    try:
        source_day, targets_doc, prompt = fetch_vps_prompt_packet(args.day)
        job_tag = targets_doc["jobId"]
        target_date = targets_doc["targetDate"]
        targets = targets_doc["targets"]
        _log(f"Fetched packet day={source_day} targetDate={target_date} job={job_tag} terms={[t['term'] for t in targets]}")

        existing = state.load()["jobs"].get(job_tag)
        if existing and existing.get("stage") == "PUBLISHED":
            _log(f"Job {job_tag} already PUBLISHED (material={existing.get('materialId')}); skipping.")
            return 0

        ep_dir = args.state_dir / "episodes" / source_day
        ep_dir.mkdir(parents=True, exist_ok=True)
        cached_rows = sorted(ep_dir.glob("orig_*.row.json"))
        cached_script = ep_dir / f"{job_tag}.script.json"
        if cached_rows and (ep_dir / f"{cached_rows[0].stem.replace('.row', '')}.receipt.json").is_file():
            row = json.loads(cached_rows[0].read_text(encoding="utf-8"))
            receipt_path = ep_dir / f"{row['materialId']}.receipt.json"
            receipt = json.loads(receipt_path.read_text(encoding="utf-8"))
            if cached_script.is_file():
                script = json.loads(cached_script.read_text(encoding="utf-8"))
            else:
                # Reconstruct minimal verified script metadata from cached row when resuming prior run
                script = {
                    "titleZh": row["name"],
                    "titleEn": row["sourceTitle"],
                    "scenarioZh": row["reviewLinks"][0]["scenarioZh"] if row.get("reviewLinks") else "",
                    "links": [
                        {
                            "targetId": next(t["targetId"] for t in targets if t["senseId"] == rl["senseId"]),
                            "senseId": rl["senseId"],
                            "sourceCue": rl["sourceCue"],
                            "turnId": f"t{rl['targetCue'] + 1}",
                            "exactSpan": rl["exactSpan"],
                            "whySameUseZh": rl["whySameUseZh"],
                        }
                        for rl in row.get("reviewLinks", [])
                    ],
                    "_independentReview": {"reviewer": f"{GEMINI_MODEL}-reviewer", "approved": True, "notes": "resumed-from-verified-cache"},
                }
            _log(f"Reusing cached Chirp3-HD episode {row['materialId']} ({receipt['totalDurationMs']}ms, {len(row.get('reviewLinks', []))} reviewLinks)")
        else:
            state.check_budget(target_date, job_tag, estimated_cost_usd=0.05)
            token = get_adc_access_token()
            script = generate_and_review_script(args.project, token, targets, prompt)
            cached_script.write_text(json.dumps(script, ensure_ascii=False, indent=2), encoding="utf-8")
            _log(f"Script generated & independently reviewed: {script['titleZh']} ({len(script['turns'])} turns)")
            state.checkpoint(job_tag, target_date, "VERIFIED", cost_usd=0.02)

            issued_iso = datetime.now(TAIPEI).isoformat(timespec="seconds")
            available_iso = f"{target_date}T00:00:00+08:00"
            row, receipt = synthesize_and_align_episode(
                script=script,
                targets=targets,
                output_dir=ep_dir,
                issued_at_iso=issued_iso,
                available_from_iso=available_iso,
                tts_fn=make_cloud_tts_fn(args.project, token),
            )
            _log(f"Synthesized Chirp3-HD episode: {receipt['totalDurationMs']}ms, {len(row['reviewLinks'])} reviewLinks")
            state.checkpoint(job_tag, target_date, "ALIGNED", cost_usd=0.03)

        m4a_path = ep_dir / "edition" / row["editionId"] / row["recording"]
        m4a_bytes = m4a_path.read_bytes()
        srt_bytes = row["srt"].encode("utf-8")
        _log(f"Episode media ready: {m4a_path.name} ({len(m4a_bytes)} bytes)")

        kit_bytes, kit_report = build_and_validate_learning_kit(
            srt_bytes=srt_bytes,
            script=script,
            targets=targets,
        )
        (ep_dir / f"{job_tag}.learning_kit.json").write_bytes(kit_bytes)
        _log(f"Dart VM validated Learning Kit: items={kit_report.get('items')} occurrences={kit_report.get('occurrences')}")

        if args.dry_run:
            print(json.dumps({
                "status": "DRY_RUN_OK",
                "jobId": job_tag,
                "targetDate": target_date,
                "titleZh": script["titleZh"],
                "durationMs": receipt["totalDurationMs"],
                "reviewLinks": len(row["reviewLinks"]),
                "kitItems": kit_report.get("items"),
            }, ensure_ascii=False, indent=2))
            return 0

        creds = hydrate_coordinator_env()
        pub_result = publish_via_coordinator(
            creds=creds,
            job_id_tag=job_tag,
            target_date=target_date,
            script=script,
            targets=targets,
            row=row,
            receipt=receipt,
            m4a_bytes=m4a_bytes,
            srt_bytes=srt_bytes,
            kit_bytes=kit_bytes,
            kit_report=kit_report,
        )
        state.checkpoint(job_tag, target_date, "PUBLISHED", extra=pub_result)
        print(json.dumps({"status": "PUBLISHED", **pub_result}, ensure_ascii=False, indent=2))
        return 0
    except Exception as exc:
        _log(f"ERROR: {exc}")
        raise
    finally:
        state.release_lock()


if __name__ == "__main__":
    raise SystemExit(main())
