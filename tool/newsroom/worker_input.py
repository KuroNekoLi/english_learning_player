"""Read a pinned, already authorized export. No coordinator or publishing credentials."""
from hashlib import file_digest
import json
from pathlib import Path, PurePosixPath
import re
from urllib.parse import urlsplit

from sources import digest, video_id

SCHEMA = "elp.newsroom-worker-batch/1"
IDENTIFIER = re.compile(r"[A-Za-z0-9_-]{1,128}")
SHA256 = re.compile(r"[a-f0-9]{64}")
LIMITS = {"media":200*1024**2, "subtitle":2*1024**2, "learning_content":2*1024**2}
SUFFIX = {"media":".m4a", "subtitle":".srt", "learning_content":".json"}


def file_hash(path):
    with path.open("rb") as stream:
        return file_digest(stream, "sha256").hexdigest()


def artifact(root, slot, spec):
    name = spec["path"]
    parts = PurePosixPath(name)
    if parts.is_absolute() or not parts.parts or any(
        part in (".", "..") or ":" in part or "\\" in part for part in name.split("/")
    ):
        raise ValueError(f"{slot} invalid artifact path")
    path = (root / parts).resolve()
    if not path.is_relative_to(root) or path.suffix.lower() != SUFFIX[slot]:
        raise ValueError(f"{slot} invalid artifact path or extension")
    size, sha = spec["size"], spec["sha256"]
    if (type(size) is not int or not 0 < size <= LIMITS[slot] or
        not SHA256.fullmatch(sha) or not path.is_file() or
        path.stat().st_size != size or file_hash(path) != sha):
        raise ValueError(f"{slot} artifact integrity mismatch")
    return path, sha


def validate_native(receipt, hashes):
    scope = receipt.get("validation_scope", "")
    if (receipt.get("status") != "PASSED" or receipt.get("engine") != "ELP Dart VM" or
        scope not in ("", "native document validation only", "windows-dart-vm")):
        raise ValueError("native validation evidence required")
    if ("media_sha256" not in receipt and
        not SHA256.fullmatch(receipt.get("native_manifest_sha256", "")) and
        not SHA256.fullmatch(receipt.get("report_digest", ""))):
        raise ValueError("native validation needs media binding or validator identity")
    for key, sha in hashes.items():
        if key == "media" and "media_sha256" not in receipt:
            continue  # Some deployed Dart validators validate the two documents only.
        if receipt.get(key+"_sha256") != sha:
            raise ValueError(f"native validation {key} mismatch")


def load_source(root, src, batch_hash):
    material, release, source_id = (src[k] for k in ("materialId","releaseId","sourceId"))
    if not all(IDENTIFIER.fullmatch(s) for s in (material,release,source_id)):
        raise ValueError("Invalid source or release identifier")
    kind, url = src["sourceKind"], src["sourceUrl"]
    if kind == "youtube":
        if video_id(url) != source_id:
            raise ValueError("YouTube source identity mismatch")
        url = "https://www.youtube.com/watch?v="+source_id
    elif kind == "authentic":
        link = urlsplit(url)
        if link.scheme != "https" or not link.hostname or link.username or link.password or link.query or link.fragment:
            raise ValueError("An HTTPS public citation is required for authentic media")
    elif kind != "original" or url:
        raise ValueError("Invalid source kind or original source URL")
    meta = {"sourceTitle":src["title"],"publisher":src["publisher"],"sourceUrl":url}
    if any(not isinstance(v,str) or not v.strip() or len(v)>512 for k,v in meta.items() if k!="sourceUrl"):
        raise ValueError("Source provenance is incomplete")
    slots = src["artifacts"]
    if set(slots) != set(LIMITS):
        raise ValueError("Media, subtitle, and Learning Kit are required")
    files = {key:artifact(root,key,slots[key]) for key in LIMITS}
    hashes = {key:v[1] for key,v in files.items()}
    validate_native(src["nativeValidation"],hashes)
    native_hash = digest(json.dumps(src["nativeValidation"],sort_keys=True,ensure_ascii=False).encode("utf-8"))
    evidence = dict(batchSha256=batch_hash,materialId=material,releaseId=release,
                    sourceId=source_id,sourceKind=kind,nativeEvidenceSha256=native_hash)
    result = dict(video=source_id if kind=="youtube" else "",kind=kind,meta=meta,release=release,
                  media=files["media"][0],subtitle=files["subtitle"][0],kit=files["learning_content"][0],
                  hashes=hashes,evidence=evidence)
    if kind == "original" and isinstance(src.get("reviewLinks"), list):
        result["reviewLinks"] = src["reviewLinks"]
    return result


def load_batch(path, expected_sha):
    raw = path.read_bytes()
    if len(raw) > 256*1024 or not SHA256.fullmatch(expected_sha) or digest(raw) != expected_sha:
        raise ValueError("Worker batch SHA mismatch or oversized index")
    batch = json.loads(raw)
    if batch.get("schema") != SCHEMA or batch.get("scope") != "local-preview":
        raise ValueError("Expected a local-preview batch")
    if not 1 <= len(batch["sources"]) <= 20:
        raise ValueError("Use 1 to 20 sources per worker batch")
    result = {}
    provenance = set()
    for src in batch["sources"]:
        material = src["materialId"]
        kind = src["sourceKind"]
        origin = (kind,src["sourceId"] if kind=="youtube" else src["sourceUrl"] if kind=="authentic" else material)
        if material in result:
            raise ValueError("Duplicate material")
        if origin in provenance:
            raise ValueError("Duplicate source")
        result[material] = load_source(path.parent.resolve(),src,expected_sha)
        provenance.add(origin)
    return result
