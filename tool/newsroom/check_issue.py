"""Verify the complete release independently of the UI, without a network connection."""
import argparse
import re
import wave
from pathlib import Path
from pack import BASE, verify
from sources import read,parse_srt
from analyze import validate_analysis

def require(cond,why):
    if not cond:raise ValueError(why)

def check(folder):
    revision=(folder/'CURRENT').read_text(encoding='ascii')
    require(re.fullmatch('[0-9a-f]{20}',revision),'Invalid revision')
    release=folder/revision
    verify(release)
    report=read(release/'worker'/'selection.json' if (release/'worker'/'selection.json').is_file() else folder/'selection.json')
    require(report['release']==revision and not report['editorOverrides'],'Wrong selection log')
    feed=read(release/'assets/news.json')
    sources=read(release/'manifest.json')['sources']
    require(len(feed)==len(sources),'Incomplete manifest')
    total=0
    for item,record in zip(feed,sources):
        times,lines=parse_srt(item['srt'])
        guide = item.get('guide', {})
        picks = guide.get('cues', [])
        quote = guide.get('quote')
        require(len(picks)<=3 and picks==sorted(set(picks)) and
                all(type(n) is int and 0<=n<len(lines) and lines[n]
                    for n in picks + ([] if quote is None else [quote])), 'Invalid guide cue')
        if 'analysis' in item:
            validate_analysis(item['analysis'], len(lines), kind=item.get('kind', 'news'))
        f=item['feature']
        reading = record['questionMode'] == 'reading-only'
        i = record['cue']
        require(item['id']==record['id'] and len(times)==record['cueCount'],'Cues')
        require(lines[i]==record['anchor'] and list(times[i])==record['evidenceMs'],'Evidence')
        if reading:
            require(f is None and item['name'] and not item['pair'],'Reading-only entry')
        else:
            require(f['cue']==i and f['anchor']==lines[i],'Question anchor')
            require(len(set(f['options']))==3 and 0<=f['answer']<3,'Choices')
            answer=f['options'][f['answer']]
            if record['questionMode']=='generated-cloze':
                require(f['question'].split('\n')[-1].replace('_____',answer).lower()==lines[i].lower(),'Cloze answer')
            else:
                text=re.split(r'\n\s*\n',item['srt'].replace('\r','').strip())[i]
                require(answer in text.replace('\n',''),'Meaning answer')
        if item['cover']:require((release/item['cover']).is_file(),'Cover missing')
        for j,(start,end) in enumerate(times):
            if not item['sound']: continue
            with wave.open(str(release/'edition'/f"{item['id']}-{j}.wav"),'rb') as w:
                require(w.getnchannels()==1 and w.getframerate()==24000 and w.getnframes()>0,'Audio')
                require(abs(w.getnframes()/24-(end-start))<=200,'Audio duration')
                if i==j:require(any(w.readframes(w.getnframes())),'Silent sample')
                total+=1
    print(revision,len(feed),'articles',total,'verified audio clips, all questions grounded')
    return revision

if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--root',type=Path,default=BASE)
    root=p.parse_args().root
    record=read(root/'comparison.json')
    require(check(root/'automatic')==record['first'],'First revision')
    require(check(root/'alternate')==record['second'],'Second revision')
    require(set(record['removed']).isdisjoint(read(root/'alternate/selection.json')['eligible']),'Old sources leaked')
    print('PASS',record['topics'])
