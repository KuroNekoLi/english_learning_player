"""Build a local-only worker export from existing, explicitly selected CodePilot evidence."""
import argparse
from pathlib import Path
import re
import shutil
from tempfile import TemporaryDirectory

from sources import read, write
from worker_input import SCHEMA, file_hash, validate_native


def export_source(folder, out, metadata=None):
    native = read(folder/"native_validation.json")
    local = read(folder/"local_publication.json")
    if local["status"] != "READY" or not local.get("native_receipt_id"):
        raise ValueError("Local publication evidence is incomplete")
    names = {"media":".m4a","subtitle":".srt","learning_content":".learning.json"}
    hashes = {k:local[k+"_sha256"] for k in names}
    validate_native(native,hashes)
    picked = {}
    for key, suffix in names.items():
        hits = [p for p in folder.glob("*"+suffix) if p.is_file() and file_hash(p)==hashes[key]]
        if len(hits)!=1:
            raise ValueError(f"{folder.name}: expected exactly one pinned {key} artifact")
        picked[key]=hits[0]
    matched = re.fullmatch(r"(.+) \[([A-Za-z0-9_-]{11})\]",picked["media"].stem)
    stem = picked["media"].stem
    if matched:
        title, vid = matched.groups()
    elif re.fullmatch(r'[A-Za-z0-9_-]{11}', stem) and folder.name.endswith('-'+stem):
        vid, title = stem, None
    else:
        raise ValueError("No verified local YouTube ID in the selected media name")
    publisher = "YouTube"
    if metadata and (metadata/(vid+'.json')).is_file():
        meta = read(metadata/(vid+'.json'))
        if meta["sourceUrl"] != "https://www.youtube.com/watch?v="+vid:
            raise ValueError("Metadata belongs to another video")
        publisher,title = meta["publisher"],meta["sourceTitle"]
    if not title:
        raise ValueError("The ID-only recording requires matching --metadata")
    # These are local export identifiers. They are not an upstream Material ID or release ID.
    material = "local-"+vid
    target = out/material
    target.mkdir()
    slots = {}
    for key, path in picked.items():
        copy = target/(key+names[key])
        shutil.copyfile(path,copy)
        if file_hash(copy)!=hashes[key]:
            raise ValueError("The artifact changed during export")
        slots[key] = dict(path=copy.relative_to(out).as_posix(),sha256=hashes[key],size=copy.stat().st_size)
    return dict(sourceKind="youtube",sourceId=vid,title=title,publisher=publisher,
        sourceUrl="https://www.youtube.com/watch?v="+vid,materialId=material,
        releaseId="local-"+local["preflight_sha256"][:24],artifacts=slots,nativeValidation=native)


def export(ordered_folders, output, metadata=None):
    output = output.resolve()
    if output.exists():
        raise ValueError("Choose a new export directory")
    if not 1 <= len(ordered_folders) <= 20:
        raise ValueError("Select 1 to 20 evidence folders")
    output.parent.mkdir(exist_ok=True,parents=True)
    with TemporaryDirectory(dir=output.parent) as tmp:
        staging = Path(tmp)/"export"
        staging.mkdir()
        records = [export_source(folder,staging,metadata) for folder in ordered_folders]
        write(staging/"batch.json",dict(schema=SCHEMA,scope="local-preview",sources=records))
        staging.rename(output)
    return file_hash(output/"batch.json")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--source",type=Path,required=True,action="append")
    p.add_argument("--output",type=Path,required=True)
    p.add_argument("--metadata",type=Path,help="Exact-video metadata cache from sources.media_info")
    args = p.parse_args()
    print(export(args.source,args.output,args.metadata))
