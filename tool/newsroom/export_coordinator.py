"""Turn an authorized CodePilot Publisher snapshot and staged blobs into a private local batch.

The caller supplies a pinned capture from an existing authorized flow. This command does
not open a lease, call the Publisher, publish content, or attest rights.
"""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
from tempfile import TemporaryDirectory

from sources import digest, write
from worker_input import IDENTIFIER, LIMITS, SCHEMA, SHA256, SUFFIX, file_hash, load_batch, validate_native


def canonical_sha(value):
    return digest(json.dumps(value,sort_keys=True,ensure_ascii=False,
                             separators=(",",":"),allow_nan=False).encode("utf-8"))


def receipt_payload(receipt):
    payload = receipt["payload"]
    if canonical_sha(payload) != receipt["receipt_sha256"]:
        raise ValueError("Coordinator receipt digest mismatch")
    return payload


def identity(pkg, owner):
    job, target = pkg["job"], pkg["target"]
    if not owner or target.get("uid") != owner or target.get("catalog_scope","private") != "private":
        raise ValueError("Coordinator export scope mismatch")
    material = target["material_id"]
    cp = job["checkpoint"]
    if "video_id" in job:
        vid = job["video_id"]
        if not re.fullmatch(r"[A-Za-z0-9_-]{11}",vid) or material != "bbc_"+vid:
            raise ValueError("Coordinator YouTube identity mismatch")
        return (material,pkg["publication"]["manifest_hash"],vid,"youtube",
                "https://www.youtube.com/watch?v="+vid,cp.get("source_channel_name") or "YouTube")
    ident = job["content_identity"]
    ref = ident["ref"]
    if ref["scope"] != "private" or ref["ownerId"] != owner or ref["materialId"] != material:
        raise ValueError("Coordinator unified scope mismatch")
    if ident["productionType"] == "ai_generated":
        return material,ref["releaseId"],ident["sourceId"],"original","","ELP Original"
    if ident["productionType"] != "authentic":
        raise ValueError("Unknown Coordinator production type")
    candidate = cp["source_candidate"]
    # Publisher does not include the registry attribution in source_candidate.
    return material,ref["releaseId"],ident["sourceId"],"authentic",candidate["sourceUrl"],ident["sourceId"]


def bound_native(snapshot, hashes):
    pkg = snapshot["workPackage"]
    job, publication = pkg["job"], pkg["publication"]
    quality = receipt_payload(pkg["quality_receipt"])
    if "video_id" in job:
        gate = quality["quality_gate"]
        if (quality["quality_review_status"]!="PASSED" or
            not all(gate.get(key) is True for key in ("subtitle_reviewed","learning_reviewed",
                                                      "content_validation","native_validation")) or
            quality["manifest_hash"] != publication["manifest_hash"] or
            any(quality.get(k+"_sha256") != h for k,h in hashes.items())):
            raise ValueError("Coordinator quality receipt is stale or incomplete")
        native = snapshot["nativeReceipt"]
        if (native["receipt_id"] != quality["native_validation_receipt_id"] or
            native["job_id"] != job["job_id"] or native["stage"] != "NATIVE_VALIDATION" or
            native["receipt_type"] != "native_validation" or native["dependency_hash"] != canonical_sha(hashes)):
            raise ValueError("Coordinator native receipt binding mismatch")
        payload = receipt_payload(native)
    else:
        payload = quality
        if any(payload.get(k+"_sha256") != h for k,h in hashes.items()):
            raise ValueError("Coordinator unified native receipt binding mismatch")
    validate_native(payload,hashes)
    return payload


def export_package(snapshot, blobs, out, owner):
    pkg = snapshot["workPackage"]
    material, release, src_id, kind, url, publisher = identity(pkg,owner)
    pub = pkg["publication"]
    if (pub["job_id"] != pkg["job"]["job_id"] or pub.get("reconciliation_required") is not False or
        not SHA256.fullmatch(pub["manifest_hash"]) or
        not all(IDENTIFIER.fullmatch(k) for k in (material,release,src_id))):
        raise ValueError("Coordinator publication identity invalid or needs reconciliation")
    descriptors = pkg["artifacts"]
    cp = pkg["job"]["checkpoint"]["hashes"]
    if set(descriptors) != set(LIMITS):
        raise ValueError("Missing Coordinator artifact descriptor")
    hashes = {key:descriptors[key]["sha256"] for key in LIMITS}
    if any(not SHA256.fullmatch(h) or cp.get(key)!=h for key,h in hashes.items()):
        raise ValueError("Coordinator manifest hash binding mismatch")
    native = bound_native(snapshot,hashes)
    paths = {}
    for key,sha in hashes.items():
        size = descriptors[key]["size_bytes"]
        blob = blobs/sha
        if (type(size) is not int or not 0<size<=LIMITS[key] or blob.is_symlink() or
            not blob.is_file() or blob.stat().st_size!=size or file_hash(blob)!=sha):
            raise ValueError(f"{key} staged blob integrity mismatch")
        paths[key] = blob
    folder = out/material
    folder.mkdir()
    slots = {}
    for key,path in paths.items():
        copy = folder/(key+SUFFIX[key])
        shutil.copyfile(path,copy)
        if file_hash(copy) != hashes[key]:
            raise ValueError(f"{key} changed during export")
        slots[key] = dict(path=copy.relative_to(out).as_posix(),sha256=hashes[key],size=copy.stat().st_size)
    return dict(sourceKind=kind,sourceId=src_id,sourceUrl=url,materialId=material,releaseId=release,
                publisher=publisher,title=pkg["job"]["title"],artifacts=slots,nativeValidation=native)


def export_list(captures, blobs, output, owner):
    if not 1<=len(captures)<=20 or output.exists():
        raise ValueError("Provide 1 to 20 snapshots and a new export folder")
    output.parent.mkdir(parents=True,exist_ok=True)
    with TemporaryDirectory(dir=output.parent) as tmp:
        stage = Path(tmp)/"export"
        stage.mkdir()
        records=[]
        for filename, expected in captures:
            raw=Path(filename).read_bytes()
            if len(raw)>1024**2 or not SHA256.fullmatch(expected) or digest(raw)!=expected:
                raise ValueError("Coordinator snapshot pin mismatch")
            records.append(export_package(json.loads(raw),blobs,stage,owner))
        index=stage/"batch.json"
        write(index,dict(schema=SCHEMA,scope="local-preview",sources=records))
        pin=file_hash(index)
        load_batch(index,pin)
        stage.rename(output)
    return pin


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--capture",nargs=2,action="append",required=True,metavar=("FILE","SHA256"))
    parser.add_argument("--blobs",type=Path,required=True)
    parser.add_argument("--output",type=Path,required=True)
    args=parser.parse_args()
    print(export_list(args.capture,args.blobs,args.output,os.environ.get("ELP_NEWSROOM_OWNER","")))
