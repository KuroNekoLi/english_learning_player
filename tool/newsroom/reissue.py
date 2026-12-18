"""Unattended two-run check. Delete the first selected pair from the input, never from disk."""
import argparse
from pathlib import Path
from subprocess import run
import sys
from pack import HERE, BASE
from sources import read,write
from review_gate import prepare

def two_issues(links,original=None,fetch=False,root=BASE):
    main=root/'automatic'
    other=root/'alternate'
    cmd=[sys.executable,'-B','-X','utf8',str(HERE/'compose.py')]
    opts=['--fetch'] if fetch else []
    inputs=['--original',str(original)] if original else []
    run(cmd+['--links',str(links),'--output',str(main)]+inputs+opts,check=True)
    prepare(main)
    print('Local preview only. Pending independent review and use rights.')
    first=read(main/'selection.json')
    drop={r['videoId'] for r in first['selection'] if r['role'] in ('lead','comparison')}
    keep=sorted(set(first['eligible'])-drop)
    if not keep:
        write(root/'comparison.json',dict(first=first['release'],second=None,removed=sorted(drop),remaining=0))
        print('Not enough remaining links for an alternate.')
        return False
    batch=root/'remaining.txt'
    batch.write_text('\n'.join('https://youtu.be/'+v for v in keep),encoding='utf8')
    run(cmd+['--links',str(batch),'--limit','5','--output',str(other)]+opts,check=True)
    prepare(other)
    second=read(other/'selection.json')
    if drop.intersection(second['eligible']) or first['release']==second['release']:
        raise ValueError('Substitution check failed')
    write(root/'comparison.json',dict(first=first['release'],second=second['release'],
          removed=sorted(drop),inputCount=len(first['eligible']),remaining=len(keep),
          topics=[read(d/'generated.json')['edition'] for d in [main,other]]))

    return True

if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--links',type=Path,default=HERE/'links.txt')
    p.add_argument('--original',type=Path)
    p.add_argument('--fetch',action='store_true')
    p.add_argument('--root',type=Path,default=BASE)
    a=p.parse_args()
    two_issues(a.links,a.original,a.fetch,a.root)
