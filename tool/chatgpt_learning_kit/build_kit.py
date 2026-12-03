#!/usr/bin/env python3
"""Build the portable kit from checked-out App sources, without dependencies."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

HERE=Path(__file__).resolve().parent
ROOT=HERE.parents[1]
def sha(path):return hashlib.sha256(path.read_bytes()).hexdigest()
def main():
    ap=argparse.ArgumentParser()
    ap.add_argument("--out",required=True)
    args=ap.parse_args()
    out=Path(args.out).absolute()
    if out.exists() or out.is_symlink():raise SystemExit("Output already exists")
    out.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="elp-kit-build-") as tmp:
        dest=Path(tmp)/"chatgpt-learning-kit"
        dest.mkdir()
        subprocess.run(["dart","compile","js","-O2","-o",str(dest/"engine.compiled.js"),
                        str(HERE/"engine_js.dart")],cwd=ROOT,check=True)
        for ext in [".deps",".map"]:
            (dest/("engine.compiled.js"+ext)).unlink(missing_ok=True)
        for name in ["engine.cjs","learning_kit.py","README.md","SKILL.md","PROMPT.md"]:
            shutil.copy2(HERE/name,dest/name)
        result=json.loads(subprocess.check_output(["node",str(dest/"engine.cjs")],
                            input=b'{"action":"contract"}'))
        assert result["ok"],result
        for field,name in [("schema","learning-v1.schema.json"),
                           ("candidateContract","candidate-contract.json")]:
            (dest/name).write_text(json.dumps(result["result"][field],indent=2,
                                               ensure_ascii=False)+"\n",encoding="utf-8")
        assert json.loads((ROOT/"docs/learning-content/learning-v1.schema.json").read_text())==result["result"]["schema"]
        (dest/"examples").mkdir()
        shutil.copy2(ROOT/"test/fixtures/learning_content/batch_samples.json",dest/"examples/batch_samples.json")
        sources=[*HERE.glob("*.dart"),HERE/"engine.cjs",HERE/"learning_kit.py",HERE/"README.md",
                 HERE/"SKILL.md",HERE/"PROMPT.md",ROOT/"tool/learning_batch/batch_contract.dart",
                 *[ROOT/"lib/features/learning_content/domain"/x for x in ["learning_source.dart","learning_document.dart","learning_schema.dart"]],
                 *[ROOT/"lib/features/subtitles/domain"/x for x in ["srt_parser.dart","bilingual_subtitle_splitter.dart","subtitle_models.dart","subtitle_time.dart"]]]
        manifest={"kitVersion":result["result"]["kitVersion"],
                  "distributionVersion":result["result"]["distributionVersion"],
                  "dartVersion":subprocess.check_output(["dart","--version"],stderr=subprocess.STDOUT,text=True).strip(),
                  "sourceSha256":{str(f.relative_to(ROOT)):sha(f) for f in sources},
                  "distributionSha256":{str(f.relative_to(dest)):sha(f) for f in sorted(dest.rglob("*")) if f.is_file()}}
        (dest/"BUILD-MANIFEST.json").write_text(json.dumps(manifest,indent=2)+"\n")
        subprocess.run(["python3",str(dest/"learning_kit.py"),"check"],check=True,cwd=tmp)
        # Exclusive open protects existing ZIPs. No real media or project paths included.
        with zipfile.ZipFile(out,"x",compression=zipfile.ZIP_DEFLATED,compresslevel=9) as z:
            for f in sorted(dest.rglob("*")):
                if f.is_file():z.write(f,f.relative_to(dest.parent))
        with zipfile.ZipFile(out) as z:assert z.testzip() is None
    print("KIT",out, "SHA256",sha(out))
if __name__=="__main__":main()
