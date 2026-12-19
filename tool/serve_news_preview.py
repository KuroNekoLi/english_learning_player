"""ELP Newsroom: serve the local collection on loopback only, never copy media into git."""
import argparse
from functools import lru_cache
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import io
import json
from pathlib import Path
import re
import shutil
import subprocess
import webbrowser
from urllib.parse import urlsplit
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'build/news'
HOME = Path.home()
LOCAL = HOME / '.codepilot-mcp'
FFMPEG = LOCAL / 'bbc-tools/bin/ffmpeg.exe'
URL = 'http://127.0.0.1:48128/'
# Stable IDs are independent of the order in which local files were found.
FILES = {
    100: ('9POBe7XUnCc', '9POBe7XUnCc-final-fence8'),
    101: ('Vt_CZ2Qus9I', 'Vt_CZ2Qus9I-final-fence9'),
    102: ('dot-20261212-4xlH_IGokOM', '4xlH_IGokOM'),
    103: ('827jYp3SkhM', '827jYp3SkhM'),
    104: ('wnkdEtb0vto', 'wnkdEtb0vto-frozen-learning-fence7'),
    105: ('aqEJIjLw_cc', 'aqEJIjLw_cc-final-candidate-fence7'),
    106: (None, 'Why_Your_Brain_Fights_Sleep'),
}
TIMES = re.compile(r'(?m)^(\d+):(\d\d):(\d\d),(\d{3})\s*-->\s*(\d+):(\d\d):(\d\d),(\d{3})')


def seconds(values):
    h, m, s, ms = map(int, values)
    return 3600*h + 60*m + s + ms/1000


def terms(path):
    if not path.exists():
        return {}
    kit = json.loads(path.read_text(encoding='utf-8-sig'))
    refs = {s['sentenceId']: s['sourceSpans'] for s in kit['sentences']}
    result = {}
    for term in kit['items']:
        for hit in term.get('occurrences', []):
            for span in refs.get(hit['sentenceId'], []):
                result.setdefault(span['cueOrdinal'], []).append(
                    [hit['matchedText'], term['explanationZhTw']])
    return result


def collect():
    articles, sound = [], {}
    for key, (folder, stem) in FILES.items():
        base = LOCAL / 'bbc-artifacts' / folder if folder else HOME / 'Downloads'
        path = base / (stem + '.srt')
        if not path.is_file():
            continue
        text = path.read_text(encoding='utf-8-sig')
        ranges = [(seconds(t[:4]), seconds(t[4:])) for t in TIMES.findall(text)]
        if not ranges:
            continue
        video = stem[:11] if folder else ''
        audio = next((p for p in base.glob('*.m4a') if f'[{video}]' in p.name), None) if folder else base / (stem+'.m4a')
        playable = bool(audio and audio.exists() and FFMPEG.exists())
        # Only serve intervals defined by the local SRT, never client-supplied paths.
        if playable:
            for i, (start, end) in enumerate(ranges):
                sound[f'/edition/{key}-{i}.wav'] = (str(audio), start, end)
            if key in (100, 101):
                sound[f'/edition/{key}-999.wav'] = (str(audio), ranges[0][0], ranges[3 if key==100 else 1][1])
        articles.append(dict(id=key, video=video, srt=text, sound=playable,
                             notes=terms(base / (stem+'.learning.json'))))
    return json.dumps(articles, ensure_ascii=False).encode(), sound


@lru_cache(maxsize=40)
def decode(path, start, end):
    return subprocess.run([str(FFMPEG), '-nostdin', '-hide_banner', '-loglevel', 'error',
        '-ss', str(start), '-i', path, '-t', str(min(60, end-start)), '-vn', '-ac', '1',
        '-ar', '24000', '-f', 's16le', 'pipe:1'], check=True,
        stdout=subprocess.PIPE, timeout=12).stdout


def recording(item):
    import wave
    stream = io.BytesIO()
    with wave.open(stream, 'wb') as w:
        w.setparams((1, 2, 24000, 0, 'NONE', ''))
        w.writeframes(decode(*item))
    return stream.getvalue()


class Preview(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(OUT), **kwargs)

    def list_directory(self, path):
        self.send_error(404)

    def end_headers(self):
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Cross-Origin-Resource-Policy', 'same-origin')
        super().end_headers()

    def send_head(self):
        if self.headers.get('Host') != '127.0.0.1:48128':
            self.send_error(403)
            return
        path = urlsplit(self.path).path
        if path == '/assets/news.json':
            data, kind = catalog, 'application/json; charset=utf-8'
        elif path in clips:
            try:
                data, kind = recording(clips[path]), 'audio/wav'
            except (OSError, subprocess.SubprocessError):
                self.send_error(503)
                return
        else:
            return super().send_head()
        span = re.fullmatch(r'bytes=(\d+)-(\d*)', self.headers.get('Range', ''))
        if span:
            start = int(span[1])
            end = min(int(span[2] or len(data)-1), len(data)-1)
            if start > end:
                self.send_error(416)
                return
            self.send_response(206)
            self.send_header('Content-Range', f'bytes {start}-{end}/{len(data)}')
            data = data[start:end+1]
        else:
            self.send_response(200)
        self.send_header('Content-Type', kind)
        self.send_header('Accept-Ranges', 'bytes')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        return io.BytesIO(data)


def build():
    subprocess.run([shutil.which('flutter') or 'flutter', 'build', 'web', '--no-pub',
        '--no-web-resources-cdn', '--no-wasm-dry-run', '--dart-define=ELP_WORKER_ISSUE=true',
        '--output=build/news'], cwd=ROOT, check=True)
    (OUT/'index.html').write_text("""<!doctype html><html lang="zh-Hant"><head>
<base href="./"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>ELP Newsroom</title><link rel="icon" href="favicon.png">
<style>body{margin:0;background:#f7f5ef}#load{font:600 34px Georgia;color:#38634f;display:grid;place-items:center;height:100vh}</style>
</head><body><div id="load">ELP Newsroom</div>
<script>addEventListener('flutter-first-frame',()=>document.getElementById('load')?.remove())</script>
<script src="flutter_bootstrap.js" async></script></body></html>""", encoding='utf8')
    for img in (ROOT/'design/news').glob('*.png'):
        shutil.copy2(img, OUT/img.name)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--build', action='store_true')
    parser.add_argument('--open', action='store_true')
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    if args.build:
        build()
        raise SystemExit(0)
    catalog, clips = collect()
    if args.check:
        print([(a['id'], a['sound'], len(a['notes'])) for a in json.loads(catalog)])
        print(len(clips), len(recording(clips['/edition/100-999.wav'])))
        raise SystemExit(0)
    if args.open:
        try:
            with urlopen(URL, timeout=1) as response:
                if b'<title>ELP Newsroom</title>' not in response.read(4096):
                    raise SystemExit('Port already in use')
            webbrowser.open(URL)
            raise SystemExit(0)
        except OSError:
            pass
    with ThreadingHTTPServer(('127.0.0.1',48128), Preview) as http:
        if args.open:
            webbrowser.open(URL)
        http.serve_forever()
