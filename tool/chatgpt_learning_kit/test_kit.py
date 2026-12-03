#!/usr/bin/env python3
"""T-LC-10: detached ZIP smoke, compiled JS / Dart VM parity, error gates."""
import argparse
import base64
import copy
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import zipfile

HERE=Path(__file__).resolve().parent
ROOT=HERE.parents[1]
FIX=ROOT/"test/fixtures/learning_content"
STAMP="2026-12-02T00:00:00Z"

def b64(data):return base64.b64encode(data).decode()
def encode(obj):return json.dumps(obj,ensure_ascii=False).encode("utf-8")
def decode(raw):return json.loads(raw)
def sha(data):return hashlib.sha256(data).hexdigest()
def assert_status(result,status):
    assert result["ok"] is False and result["code"]==status,result

def main():
    p=argparse.ArgumentParser()
    p.add_argument("--zip",required=True)
    p.add_argument("--fixture-out")
    args=p.parse_args()
    with tempfile.TemporaryDirectory(prefix="elp-kit-acceptance-") as temp:
        root=Path(temp)
        with zipfile.ZipFile(args.zip) as z:
            assert z.testzip() is None
            for f in z.infolist():
                assert not Path(f.filename).is_absolute() and ".." not in Path(f.filename).parts
            z.extractall(root)
        kit=root/"chatgpt-learning-kit"
        manifest=decode((kit/"BUILD-MANIFEST.json").read_bytes())
        for name,expected in manifest["distributionSha256"].items():
            assert sha((kit/name).read_bytes())==expected
        vm=root/"native-engine"
        subprocess.run(["dart","compile","exe","-o",str(vm),str(HERE/"engine_vm.dart")],cwd=ROOT,check=True)
        js=["node",str(kit/"engine.cjs")]
        checked=0
        def pair(req):
            nonlocal checked
            def call(cmd):
                return decode(subprocess.check_output(cmd,input=encode(req),cwd=root))
            left,right=call([str(vm)]),call(js)
            assert left==right,(req["action"],left.get("code"),right.get("code"),right.get("path"))
            checked+=1
            return right
        contract=pair({"action":"contract"})["result"]
        assert contract["schema"]==decode((kit/"learning-v1.schema.json").read_bytes())
        samples=decode((kit/"examples/batch_samples.json").read_bytes())
        original=decode((FIX/"synthetic.learning.json").read_bytes())
        candidates=copy.deepcopy(original["items"])
        for i in candidates:
            i.pop("itemId")
            i["occurrences"]=[{"sentenceId":o["sentenceId"],"matchedText":o["matchedText"]} for o in i["occurrences"]]
        fixture=(FIX/"synthetic.srt").read_bytes()
        def roundtrip(source,items,topics,zh=None):
            req={"srtBase64":b64(source)}
            if zh: req["chineseBase64"]=b64(zh)
            plan=pair({"action":"prepare",**req})["result"]
            assert len(plan["chunks"])==1
            chunk=plan["chunks"][0]["chunkId"]
            response={"chunkId":chunk,"topics":topics,"items":items}
            request={"action":"assemble",**req,"jobId":plan["jobId"],"responses":{chunk:response},"generatedAt":STAMP}
            result=pair(request)
            assert result["ok"],result
            r=result["result"]
            doc=base64.b64decode(r["documentBase64"])
            assert sha(doc)==r["sha256"]
            v=pair({"action":"validate",**req,"documentBase64":b64(doc)})
            assert v["ok"] and v["result"]["items"]==len(items)
            return request,doc
        req,doc=roundtrip(fixture,candidates,["synthetic"])
        portable=decode(doc)
        assert portable["source"]==original["source"]
        assert portable["sentences"]==original["sentences"]
        assert {i["itemId"] for i in portable["items"]}=={i["itemId"] for i in original["items"]}
        if args.fixture_out:
            f=Path(args.fixture_out)
            if f.exists():assert f.read_bytes()==doc
            else:f.write_bytes(doc)
        for sample in samples:
            roundtrip(sample["srt"].encode(),sample["items"],sample["topics"])
        # BOM, CRLF, supplementary Unicode + repeated exact substring, cross-cue.
        unicode_source=("\ufeff1\r\n00:00:00,000 --> 00:00:02,000\r\nDr. Lee 😀 will come\r\n李博士會\r\n\r\n2\r\n00:00:02,000 --> 00:00:04,000\r\nunder fire and come under fire.\r\n受到批評。\r\n").encode()
        expression=copy.deepcopy(next(i for i in candidates if i["kind"]=="expression"))
        expression["occurrences"]=[{"sentenceId":"s0","matchedText":"come under fire","matchIndex":1}]
        unicode_req,unicode_doc=roundtrip(unicode_source,[expression],["unicode"])
        assert decode(unicode_doc)["items"][0]["occurrences"][0]["start"]>30
        bad=copy.deepcopy(unicode_req)
        next(iter(bad["responses"].values()))["items"][0]["occurrences"][0].pop("matchIndex")
        assert_status(pair(bad),"ambiguousMatchedText")
        # English-only, explicitly supplied Chinese track.
        eng=b"1\n00:00:00,000 --> 00:00:02,000\nWe agree.\n"
        zh="1\n00:00:00,000 --> 00:00:02,000\n我們同意。\n".encode()
        roundtrip(eng,[],[],zh)
        assert_status(pair({"action":"prepare","srtBase64":b64(unicode_source),"chineseBase64":b64(zh)}),"invalidSourceOrJson")
        assert_status(pair({"action":"prepare","srtBase64":b64(b"bad")} ),"invalidSourceOrJson")
        bad=copy.deepcopy(req);bad["responses"]={}
        assert_status(pair(bad),"missingOrUnexpectedChunk")
        bad=copy.deepcopy(req);next(iter(bad["responses"].values()))["items"][0]["occurrences"][0]["matchedText"]="not in the source"
        assert_status(pair(bad),"unmatchedText")
        bad=copy.deepcopy(req);bad["jobId"]="0"*64
        assert_status(pair(bad),"sourceOrPlanChanged")
        bad=copy.deepcopy(req);bad["generatedAt"]="wrong"
        assert not pair(bad)["ok"]
        corrupted=decode(doc);corrupted["items"][0]["itemId"]="0"*64
        assert_status(pair({"action":"validate","srtBase64":b64(fixture),"documentBase64":b64(encode(corrupted))}),"invalidItemId")
        assert_status(pair({"action":"validate","srtBase64":b64(b"\xef\xbb\xbf"+fixture),"documentBase64":b64(doc)}),"sourceProvenanceMismatch")
        # Force multiple bounded chunks; same semantic item across all chunks.
        long_text="We agree because the evidence supports this particular conclusion and further discussion."
        long_source="\n\n".join(f"{i+1}\n00:{i//60:02d}:{i%60:02d},000 --> 00:{(i+1)//60:02d}:{(i+1)%60:02d},000\n{long_text}" for i in range(120)).encode()
        common={"srtBase64":b64(long_source)}
        plan=pair({"action":"prepare",**common})["result"]
        assert len(plan["chunks"])>=2
        assert sum(len(c["coreSentences"]) for c in plan["chunks"])==120
        word=copy.deepcopy(next(i for i in candidates if i["kind"]=="vocabulary"))
        word.update(key="agree-verb-concur",displayText="agree",meaningZhTw="同意",explanationZhTw="agree 表達相同看法",details={"lemma":"agree","partOfSpeech":"verb","sense":"to have the same opinion","collocations":["agree with"],"wordFamily":["agreement"]},generatedExamples=[])
        responses={}
        for c in plan["chunks"]:
            i=copy.deepcopy(word);i["occurrences"]=[{"sentenceId":s["sentenceId"],"matchedText":"agree"} for s in c["coreSentences"]]
            responses[c["chunkId"]]={"chunkId":c["chunkId"],"topics":[],"items":[i]}
        request={"action":"assemble",**common,"jobId":plan["jobId"],"responses":responses,"generatedAt":STAMP}
        result=pair(request)["result"]
        assert result["items"]==1 and result["occurrences"]==120
        bad=copy.deepcopy(request)
        list(bad["responses"].values())[-1]["items"][0]["meaningZhTw"]="衝突"
        assert_status(pair(bad),"conflictingItemMetadata")
        # Oversized but schema-valid reconstructed sentence: never split or truncate.
        big_text="We agree because "+"word "*1500+"the evidence is strong."
        big_source=("1\n00:00:00,000 --> 00:00:02,000\n"+big_text+"\n").encode()
        big_word=copy.deepcopy(word)
        big_word["occurrences"]=[{"sentenceId":"s0","matchedText":"agree"}]
        _,big_doc=roundtrip(big_source,[big_word],["oversized sentence"])
        assert decode(big_doc)["sentences"][0]["text"]==big_text
        excessive=("1\n00:00:00,000 --> 00:00:02,000\nWe agree "+"word "*5000+".").encode()
        assert_status(pair({"action":"prepare","srtBase64":b64(excessive)}),"sentenceExceedsSchemaLimit")
        # v1.2 source quality parity and exact no-rewrite number handling.
        numeric=("1\n00:00:00,000 --> 00:00:02,000\nWe counted them.\n我們數過了。\n\n"
                 "2\n00:00:02,000 --> 00:00:04,000\n93.\n九十三。\n\n"
                 "3\n00:00:04,000 --> 00:00:06,000\nThe answer was correct.\n答案正確。\n").encode()
        report=pair({"action":"preflight","srtBase64":b64(numeric)})["result"]
        assert report["status"]=="reviewRequired" and report["excludedSentences"]==1
        plan=pair({"action":"prepare","srtBase64":b64(numeric)})["result"]
        assert plan["chunks"][0]["coreSentences"][1]["text"]=="93."
        assert plan["chunks"][0]["coreSentences"][1]["quality"]["eligibleKinds"]==[]
        _,numeric_doc=roundtrip(numeric,[],["numeric"])
        assert decode(numeric_doc)["sentences"][1]["text"]=="93."
        malformed=b"1\n00:00:99,000 --> 00:00:02,000\nBad."
        assert pair({"action":"preflight","srtBase64":b64(malformed)})["result"]["status"]=="blocked"
        marked=("1\n00:00:00,000 --> 00:00:02,000\n[Spoken Chinese, translated:] We agree.\n\n"
                "2\n00:00:02,000 --> 00:00:04,000\nWe agree with the proposal.").encode()
        mp=pair({"action":"prepare","srtBase64":b64(marked)})["result"]
        mc=mp["chunks"][0]["chunkId"]
        mi=copy.deepcopy(word)
        mi["occurrences"]=[{"sentenceId":"s0","matchedText":"agree"}]
        assert_status(pair({"action":"assemble","srtBase64":b64(marked),"jobId":mp["jobId"],
            "generatedAt":STAMP,"responses":{mc:{"chunkId":mc,"topics":[],"items":[mi]}}}),"ineligibleSourceOccurrence")
        print("PASS native VM/compiled JS parity",checked,"protocol cases")
        # Actual CLI outside the repository, no Flutter invocation.
        src=root/"sources";src.mkdir()
        paths=[]
        for sample in samples:
            path=src/(sample["name"]+".srt");path.write_text(sample["srt"],encoding="utf-8");paths.append(path)
        broken=src/"broken.srt";broken.write_text("bad")
        work=root/"work";out=root/"deliverables"
        cli=["python3",str(kit/"learning_kit.py")]
        def call(*args,rc=0):
            r=subprocess.run(cli+list(map(str,args)),cwd=root,capture_output=True,text=True)
            assert r.returncode==rc,(args,r.returncode,r.stdout,r.stderr)
            return decode(r.stdout or r.stderr)
        assert call("check")["results"][0]["status"]=="ready"
        args1=["prepare","--work",work]
        for f in paths+[broken]:args1+=["--srt",f]
        result=call(*args1,rc=1)["results"]
        assert [r["status"] for r in result].count("prepared")==3
        assert [r["status"] for r in result].count("failed")==1
        assert all(r["status"]=="waitingCandidates" for r in call("assemble","--work",work,rc=1)["results"])
        data=decode((work/"manifest.json").read_bytes())
        by_name={s["name"]:s for s in samples}
        for j in data["jobs"]:
            sample=by_name[Path(j["sourcePath"]).stem]
            chunk=j["chunks"][0]
            f=work/j["jobId"]/(chunk+".response.json")
            f.write_bytes(encode({"chunkId":chunk,"topics":sample["topics"],"items":sample["items"]}))
        assert call(*args1,rc=1)["results"]==result
        report=call("assemble","--work",work)["results"]
        assert all(r["status"]=="readyForReview" and r["items"]==4 for r in report)
        assert call("assemble","--work",work)["results"]==report
        j=data["jobs"][0]
        candidate=work/j["jobId"]/(j["chunks"][0]+".response.json")
        original_candidate=candidate.read_bytes()
        candidate.write_bytes(b'{"chunkId":"a","chunkId":"b","topics":[],"items":[]}')
        invalid=call("assemble","--work",work,rc=1)["results"]
        assert invalid[0]["code"]=="duplicateJsonKey" and all(x["status"]=="readyForReview" for x in invalid[1:])
        candidate.write_bytes(b'{"chunkId":1.0,"topics":[],"items":[]}')
        assert call("assemble","--work",work,rc=1)["results"][0]["code"]=="invalidJsonNumber"
        candidate.write_bytes(original_candidate)
        assert call("assemble","--work",work)["results"]==report
        invalid=call("publish","--work",work,"--out",out,"--approve",j["jobId"]+"="+"0"*64,"--dry-run",rc=1)["results"]
        assert invalid[0]["status"]=="failed" and not out.exists()

        publish=["publish","--work",work,"--out",out]
        for r in report:publish+=["--approve",r["jobId"]+"="+r["sha256"]]
        assert all(r["status"]=="wouldPublish" for r in call(*publish,"--dry-run")["results"])
        assert not out.exists()
        assert all(r["status"]=="written" for r in call(*publish)["results"])
        assert all(r["status"]=="unchanged" for r in call(*publish)["results"])
        for j,r in zip(data["jobs"],report):
            f=Path(j["sourcePath"]);o=out/j["outputName"]
            assert sha(o.read_bytes())==r["sha256"]
            assert call("validate","--srt",f,"--document",o)["results"][0]["status"]=="valid"
        # Reject stale source and conflicting destination without touching others.
        first=Path(data["jobs"][0]["sourcePath"]);old=first.read_bytes()
        first.write_bytes(old+b"\n")
        res=call(*publish,rc=1)["results"];assert res[0]["code"]=="sourceOrPlanChanged" and all(r["status"]=="unchanged" for r in res[1:])
        first.write_bytes(old)
        target=out/data["jobs"][0]["outputName"];target.write_bytes(b"keep existing")
        res=call(*publish,rc=1)["results"];assert res[0]["code"]=="existingFileConflict" and target.read_bytes()==b"keep existing"
        assert all(sha(Path(j["sourcePath"]).read_bytes())==j["fingerprint"]["originalBytesHash"] for j in data["jobs"])
        readme=kit/"README.md"
        raw=readme.read_bytes()
        readme.write_bytes(raw+b"corrupt")
        assert call("check",rc=2)["error"]=="distributionDigestMismatch"
        readme.write_bytes(raw)
        assert call("check")["results"][0]["status"]=="ready"
        print("PASS detached ZIP: 3 real CLI synthetic exports, failures isolated, no overwrite, resume, integrity")
if __name__=="__main__":main()
