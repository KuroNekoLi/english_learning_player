"""One-click local demonstration; it never changes Coordinator or publication state."""
from pathlib import Path
import os
import argparse
import sys
import subprocess
from urllib.request import urlopen
from pack import BASE, HERE, ROOT
from check_issue import check
from sources import read
from reissue import two_issues

def invoke(*parts):
    return subprocess.run([sys.executable,'-B','-X','utf8',*map(str,parts)],cwd=ROOT,check=True)

if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--edition',choices=['automatic','alternate'],default='automatic')
    p.add_argument('--rebuild',action='store_true')
    p.add_argument('--no-open',action='store_true')
    p.add_argument('--links',type=Path,default=HERE/'links.txt')
    p.add_argument('--fetch',action='store_true')
    a=p.parse_args()
    source=os.environ.get('ELP_ORIGINAL_DIR')
    folder=BASE/a.edition
    if a.rebuild or not (folder/'CURRENT').is_file():
        two_issues(a.links,Path(source) if source else None,a.fetch)
    if a.edition=='alternate' and (BASE/'comparison.json').exists():
        if read(BASE/'comparison.json').get('second')!=(folder/'CURRENT').read_text(encoding='ascii'):
            raise SystemExit('No matching alternate edition for this input')
    if not (folder/'CURRENT').is_file():
        raise SystemExit('No edition available')
    revision=check(folder)
    if a.no_open:raise SystemExit
    if not (BASE/'app/index.html').is_file():invoke(HERE/'preview.py','--build')
    for port in [48131 if a.edition=='automatic' else 48132,*range(48133,48146)]:
        try:
            with urlopen(f'http://127.0.0.1:{port}/',timeout=1) as r:
                if r.headers.get('X-ELP-Issue')!=revision: continue
        except OSError:pass
        invoke(HERE/'preview.py','--port',port,'--output',folder,'--open')
        break
    else:raise SystemExit('No available preview port')
