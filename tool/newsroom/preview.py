"""Loopback-only preview for a verified release. No filesystem path accepted from a client."""
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit
from urllib.request import urlopen
from pathlib import Path
import argparse
import io
import re
import shutil
import subprocess
import webbrowser
from pack import ROOT, BASE
from daily import LiveFeed, ASSET

WEB=BASE/'app'

def build(debug=False):
    subprocess.run([shutil.which('flutter') or 'flutter','build','web','--no-pub',
      '--no-web-resources-cdn','--no-wasm-dry-run',
      '--output=build/newsroom/app', '--debug' if debug else '--release'],cwd=ROOT,check=True)
class Preview(SimpleHTTPRequestHandler):
    def __init__(self,*args,**kwargs):
        super().__init__(*args,directory=str(WEB),**kwargs)
    def list_directory(self,path):
        self.send_error(404)
    def log_message(self,*args):
        pass
    def end_headers(self):
        self.send_header('Cache-Control','no-store')
        self.send_header('Cross-Origin-Resource-Policy','same-origin')
        self.send_header('X-ELP-Issue',revision)
        super().end_headers()
    def send_head(self):
        if self.headers.get('Host')!=host or self.headers.get('Sec-Fetch-Site')=='cross-site' and self.headers.get('Sec-Fetch-Mode')!='navigate':
            self.send_error(403)
            return
        path=urlsplit(self.path).path
        if path == ASSET:
            try:
                feed.reload()
            except (OSError, ValueError, KeyError, TypeError):
                # Never switch to an incomplete issue. Keep the previous media available.
                self.send_error(503)
                return
            data = feed.snapshot[0]
            self.send_response(200)
            self.send_header('Content-Type','application/json; charset=utf-8')
            self.send_header('Content-Length',str(len(data)))
            self.end_headers()
            return io.BytesIO(data)
        files = feed.snapshot[1]
        if path not in files:
            return super().send_head()
        target=files[path]
        data=target.read_bytes()
        span=re.fullmatch(r'bytes=(\d+)-(\d*)',self.headers.get('Range',''))
        if span:
            start=int(span[1])
            end=min(int(span[2] or len(data)-1),len(data)-1)
            if start>end:
                self.send_error(416)
                return
            self.send_response(206)
            self.send_header('Content-Range',f'bytes {start}-{end}/{len(data)}')
            data=data[start:end+1]
        else:
            self.send_response(200)
        self.send_header('Content-Type',self.guess_type(str(target)))
        self.send_header('Accept-Ranges','bytes')
        self.send_header('Content-Length',str(len(data)))
        self.end_headers()
        return io.BytesIO(data)

if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--build',action='store_true')
    p.add_argument('--debug',action='store_true',help='Build the Newsroom Web entry in debug mode')
    p.add_argument('--open',action='store_true')
    p.add_argument('--output',type=Path,default=BASE/'releases')
    p.add_argument('--port',type=int,default=48129)
    args=p.parse_args()
    if args.build:
        build(args.debug)
        raise SystemExit
    revision=(args.output/'CURRENT').read_text(encoding='ascii')
    if not re.fullmatch('[0-9a-f]{20}',revision):
        raise ValueError('Invalid edition revision')
    feed=LiveFeed(args.output)
    host=f'127.0.0.1:{args.port}'
    url='http://'+host+'/'
    if not (WEB/'index.html').exists():
        raise SystemExit('Build the app with --build before serving.')
    if args.open:
        try:
            with urlopen(url,timeout=2) as response:
                if response.headers.get('X-ELP-Issue')!=revision:
                    raise SystemExit('Port in use or earlier edition still serving. Close the old preview first.')
            webbrowser.open(url)
            raise SystemExit
        except OSError:
            pass
    with ThreadingHTTPServer(('127.0.0.1',args.port),Preview) as server:
        print('ELP',revision,url,flush=True)
        if args.open:
            webbrowser.open(url)
        server.serve_forever()
