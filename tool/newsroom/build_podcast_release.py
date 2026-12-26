"""Package only the VPS runtime, never state, developer auth, or a worker token."""
from hashlib import sha256
from io import BytesIO
from pathlib import Path
import argparse
import tarfile

ROOT = Path(__file__).resolve().parent
FILES = (
    "podcast_pipeline.py", "daily_podcast.py", "sources.py", "lexicon_v1.json",
    "analyze.py", "run_vps_podcast.py", "watch_podcast.py",
    "vps_podcast/activate.sh", "vps_podcast/broker.mjs", "vps_podcast/elp-newsroom-podcast.service",
    "vps_podcast/elp-newsroom-podcast.timer", "vps_podcast/enroll.mjs",
    "vps_podcast/run_daily_podcast_prompt.py",
)


def package():
    buf = BytesIO()
    with tarfile.open(fileobj=buf, mode="w") as archive:
        for name in FILES:
            content = (ROOT / name).read_bytes().replace(b"\r\n", b"\n")
            info = tarfile.TarInfo("tool/newsroom/" + name)
            info.mode = 0o644
            info.size = len(content)
            archive.addfile(info, BytesIO(content))
    return buf.getvalue()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    data = package()
    with parser.parse_args().output.open("xb") as dest:
        dest.write(data)
    print(sha256(data).hexdigest())
