"""Stage a verified Newsroom issue from a pinned CodePilot artifact export."""
import argparse
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from check_issue import check
from compose import analyse, article, compose, question
from pack import BASE, compile_issue, parser, verify
from review_gate import prepare
from sources import read, write
from worker_input import load_batch


def candidates(source_key, source):
    spec = {"workerKey":source_key}
    if source["kind"] == "original":
        spec.update(kind="podcast",art="waveform")
    candidate = analyse(source["subtitle"], source["kit"], spec)
    candidate.update(title=source["meta"]["sourceTitle"],publisher=source["meta"]["publisher"])
    hashes = source["hashes"]
    expected = dict(srtSha256=hashes["subtitle"], kitSha256=hashes["learning_content"])
    if candidate["pins"] != expected:
        raise ValueError("Worker document changed during selection")
    candidate["pins"]["audioSha256"] = hashes["media"]
    question(candidate,candidate["cues"][0])
    return candidate


def generate_worker(args):
    sources = load_batch(args.worker_batch,args.batch_sha256)
    news, podcasts, skipped, eligible = [],[],{},[]
    for source_key, source in sorted(sources.items()):
        try:
            candidate = candidates(source_key,source)
            if source["kind"] == "original":
                podcasts.append(candidate)
            else:
                news.append(candidate)
            eligible.append(source_key)
        except (ValueError,KeyError,TypeError,IndexError) as exc:
            skipped[source_key] = str(exc)[:150]
    issue = compose(news,args.limit)
    for candidate in podcasts[:max(0,args.limit-len(issue['items']))]:
        issue["items"].append(article(candidate,candidate["cues"][0]))
    if not issue["items"]:
        raise ValueError("No usable worker sources. "+str(skipped)[:500])
    for item in issue["items"]:
        item["questionMode"] = "generated-cloze" if "_____" in item["question"] else "generated-meaning"
    output = args.output.resolve()
    output.mkdir(exist_ok=True,parents=True)
    args.cache = args.cache.resolve()
    with TemporaryDirectory(prefix=".newsroom-",dir=output) as tmp:
        stage = Path(tmp)
        args.output, args.issue, args.worker_sources = stage, stage/"issue.json", sources
        write(args.issue,issue)
        release = compile_issue(args)
        private = release/"worker"
        private.mkdir()
        report = dict(schema="elp.newsroom-worker-result/1",scope="local-preview",status="HOLD",
                      release=release.name,batchSha256=args.batch_sha256,editorOverrides=False,
                      eligible=eligible,skipped=skipped,
                      selection=[dict(materialId=item["workerKey"],role=("lead" if i==0 else
                          "comparison" if item.get("pair") else item.get("kind","brief")))
                          for i,item in enumerate(issue["items"])])
        write(private/"selection.json",report)
        write(private/"generated.json",issue)
        prepare(stage)
        for evidence in stage.glob("*-"+release.name+".json"):
            evidence.rename(private/evidence.name)
        dest = output/release.name
        try:
            release.rename(dest)
        except OSError:
            if not dest.is_dir():
                raise
            verify(dest)
            if read(dest/"worker"/"selection.json") != report:
                raise ValueError("Conflicting worker results for this release")
        os.replace(stage/"CURRENT",output/"CURRENT")
    print("HOLD: local preview requires independent review and rights before release")
    return check(output)


if __name__ == "__main__":
    p = parser()
    p.set_defaults(output=BASE/"worker")
    p.add_argument("--worker-batch",type=Path,required=True)
    p.add_argument("--batch-sha256",required=True,help="Expected index SHA from the authorized export")
    p.add_argument("--limit",type=int,choices=range(1,21),default=8)
    args = p.parse_args()
    if args.url or args.issue != p.get_default("issue"):
        p.error("Use a pinned worker batch only")
    generate_worker(args)
