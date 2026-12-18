"""Build immutable local ELP editions from upstream files; never publish to a cloud."""
import argparse
import json
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import wave
from sources import read, write, digest, resolve, media_info, parse_srt, annotations

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
HOME = Path.home()
LOCAL = HOME/'.codepilot-mcp'
BASE = ROOT/'build/newsroom'
FFMPEG = os.environ.get('FFMPEG') or shutil.which('ffmpeg') or str(LOCAL/'bbc-tools/bin/ffmpeg.exe')

def auto_question(lines, notes):
    for i, entries in notes.items():
        good = [v for v in entries if 3<=len(v[0])<=40]
        if not good:
            continue
        phrase, why = max(good, key=lambda e:len(e[0]))
        others = list(dict.fromkeys(p for group in notes.values() for p,_ in group
                       if 3<=len(p)<=40 and p.lower() not in lines[i].lower()))
        if len(others)>=2:
            answer = int(digest(phrase.encode())[:4],16)%3
            options = others[:2]
            options.insert(answer,phrase)
            return dict(question='這段原話中出現了哪個表達？',options=options,answer=answer,
                        anchor=phrase,why=why,cue=i)
    raise ValueError('No grounded automatic quiz. Supply a reviewed question.')

def feature(item, lines, notes, kit, meta):
    if 'question' in item:
        q = {k:item[k] for k in ('question','options','answer','why','anchor')}
        hits = [i for i,line in enumerate(lines) if q['anchor'] and q['anchor'] in line]
        if len(hits)!=1:
            raise ValueError(f"Expected one match for {q['anchor']}, got {len(hits)}")
        q['cue'] = hits[0]
    else:
        q = auto_question(lines,notes)
    if len(q['options'])!=3 or len(set(q['options']))!=3 or q['answer'] not in range(3):
        raise ValueError('Three different choices and one valid answer required')
    topics = kit.get('summary',{}).get('topics') or []
    return dict(title=item.get('title') or meta['sourceTitle'], zh=item.get('zh') or '・'.join(topics[:2]) or '雙語精讀',
                section=item.get('section') or (topics or ['新聞'])[0], **q)

def split_audio(audio, times, art, key):
    # Decode once per source. A preview bundle uses the current ELP clip URLs unchanged.
    raw = subprocess.run([FFMPEG,'-nostdin','-v','error','-protocol_whitelist','file,pipe',
        '-i',str(audio),'-vn','-ac','1','-ar','24000','-f','s16le','pipe:1'],
        check=True,stdout=subprocess.PIPE,timeout=180).stdout
    if max(end for _,end in times)>len(raw)//48+200:
        raise ValueError(f'{key}: cue past end of media')
    for i,(start,end) in enumerate(times):
        chunk=raw[start*48:end*48]
        if not chunk:
            raise ValueError('Empty audio')
        with wave.open(str(art/f'{key}-{i}.wav'),'wb') as w:
            w.setparams((1,2,24000,0,'NONE',''))
            w.writeframes(chunk)

def build_item(item, args, art):
    worker = getattr(args,'worker_sources',{}).get(item.get('workerKey'))
    if 'workerKey' in item and worker is None:
        raise ValueError('Unknown worker input')
    if worker:
        vid,srt,audio,kpath = (worker[key] for key in ('video','subtitle','media','kit'))
    else:
        vid,srt,audio,kpath = resolve(item,args.artifacts,args.local)
    raw = srt.read_bytes()
    sha = digest(raw)
    media_hash = digest(audio.read_bytes()) if audio else None
    if not all(item.get(k,v)==v for k,v in [('audioSha256',media_hash),('srtSha256',sha)]):
        raise ValueError('Input pin mismatch')
    text = raw.decode('utf-8-sig')
    times, lines = parse_srt(text)
    kit_bytes = kpath.read_bytes() if kpath.exists() else None
    kit = json.loads(kit_bytes.decode('utf-8-sig')) if kit_bytes else {}
    kit_hash = digest(kit_bytes) if kit_bytes else None
    if item.get('kitSha256',kit_hash)!=kit_hash:
        raise ValueError('Learning Kit pin mismatch')
    notes = annotations(kit,sha,times,lines)
    ident = (vid or (item['workerKey'] if worker else item['local']))+'|'+sha
    key = 1000000000000000+int(digest(ident.encode())[:12],16)
    if worker:
        meta = worker['meta']
        _,thumb,source = media_info(vid,audio,args.cache,args.fetch) if vid else (None,None,'')
    elif vid:
        meta,thumb,source = media_info(vid,audio,args.cache,args.fetch)
    else:
        meta = dict(publisher=item.get('publisher') or ('本機節目' if item.get('kind')=='podcast' else '本機教材'),
                    sourceTitle=item.get('title',item['local']),sourceUrl='')
        thumb = ROOT/'design/news/sleep.png' if item.get('art')=='sleep.png' else None
        source = 'editorial' if thumb else ''
    f = feature(item,lines,notes,kit,meta)
    i = f['cue']
    if i in notes:
        notes[i].sort(key=lambda v:(v[0] not in f['anchor'], -len(v[0])))
    if 'focus' in item or not any(p in f['anchor'] for p,_ in notes.get(i,[])):
        focus = item.get('focus', f['anchor'])
        if not focus or focus not in f['anchor']:
            raise ValueError('Focus must be part of the evidence')
        notes.setdefault(i,[]).insert(0,[focus,f['why']])
    cover = ''
    if item.get('art')=='waveform' and audio and not vid:
        thumb=art/(str(key)+'.png')
        subprocess.run([FFMPEG,'-nostdin','-v','error','-protocol_whitelist','file,pipe','-i',str(audio),
           '-filter_complex','aformat=channel_layouts=mono,showwavespic=s=1000x800:colors=0xe0f0b3:scale=sqrt[wave];color=c=0x184d47:s=1000x800[bg];[bg][wave]overlay=shortest=1',
           '-frames:v','1',str(thumb)],check=True,timeout=90)
        source='generated:audio-waveform'
        cover='edition/'+thumb.name
    elif thumb:
        target = art/(str(key)+thumb.suffix)
        shutil.copyfile(thumb,target)
        cover = 'edition/'+target.name
    if audio:
        split_audio(audio,times,art,key)
        if digest(audio.read_bytes())!=media_hash:
            raise ValueError('Audio changed while decoding')
    a = dict(id=key,video=vid,kind=item.get('kind','news'),srt=text,sound=bool(audio),notes=notes,
             feature=f,cover=cover,pair=item.get('pair',''),**meta)
    evidence = dict(id=key,**meta,videoId=vid,srtSha256=sha,audioSha256=media_hash,
                    kitSha256=kit_hash,
                    cueCount=len(times),terms=len(kit.get('items',[])),coverSource=source,
                    coverSha256=digest(thumb.read_bytes()) if thumb else None,
                    questionMode=item.get('questionMode') or ('editor' if 'question' in item else 'extractive'),
                    cue=i,evidenceMs=times[i],anchor=f['anchor'])
    if worker:
        evidence['upstream'] = worker['evidence']
    return a,evidence

def compile_issue(args):
    spec = {'items':[{'url':s} for s in args.url]} if args.url else read(args.issue)
    if not spec['items']:
        raise ValueError('Empty edition')
    out = args.output
    out.mkdir(parents=True,exist_ok=True)
    args.cache.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out) as scratch:
        stage = Path(scratch)/'ready'
        art = stage/'edition'
        art.mkdir(parents=True)
        (stage/'assets').mkdir()
        with ThreadPoolExecutor(max_workers=3) as pool:
            pairs = list(pool.map(lambda item:build_item(item,args,art),spec['items']))
        articles, records = map(list,zip(*pairs))
        if len({a['id'] for a in articles})!=len(articles):
            raise ValueError('Duplicate article')
        pair = [a for a in articles if a['pair']]
        if pair and (len(pair)!=2 or articles[0]!=pair[0] or not spec.get('compare') or not spec.get('intro')):
            raise ValueError('Pair must have a lead and two sources')
        if pair:
            pair[0].update(compare=spec['compare'],intro=spec['intro'])
        # Search hints must actually occur in at least two stories.
        hints = ['when it comes to','interest rates','in terms of','right now','at least','a lot of','I think']
        articles[0]['queries'] = [p for p in hints if sum(p.lower() in a['srt'].lower() for a in articles)>=2][:5]
        if not articles[0]['queries']:
            articles[0]['queries']=[articles[0]['feature']['anchor']]
        feed = stage/'assets/news.json'
        write(feed,articles)
        sums = {f.relative_to(stage).as_posix():digest(f.read_bytes()) for f in sorted(stage.rglob('*')) if f.is_file()}
        manifest = dict(schema='elp.newsroom/1',scope='local-preview',sources=records,
                        edition=spec.get('edition','單篇選讀'),files=sums)
        write(stage/'manifest.json',manifest)
        revision = digest((stage/'manifest.json').read_bytes())[:20]
        dest = out/revision
        if not dest.exists():
            stage.rename(dest)
        verify(dest)
        temp = Path(scratch)/'current'
        temp.write_text(revision,encoding='ascii')
        os.replace(temp,out/'CURRENT')
        print('Ready',revision,len(records),'sources',sum(r['cueCount'] for r in records),'cues',
              sum(r['terms'] for r in records),'terms',len(sums),'files')
        for r in records:
            print(r['videoId'] or 'podcast',r['publisher'],r['cue'],r['anchor'],r['coverSource'])
        return dest

def verify(dest):
    path=dest/'manifest.json'
    if digest(path.read_bytes())[:20]!=dest.name:
        raise ValueError('Manifest integrity check failed')
    manifest=read(path)
    if manifest['schema']!='elp.newsroom/1':
        raise ValueError('Unsupported edition')
    for rel,expected in manifest['files'].items():
        target=(dest/rel).resolve()
        if not target.is_relative_to(dest.resolve()) or digest(target.read_bytes())!=expected:
            raise ValueError('File integrity check failed: '+rel)

def parser():
    p=argparse.ArgumentParser()
    p.add_argument('--issue',type=Path,default=HERE/'issue.json')
    p.add_argument('--url',action='append',help='Use an already processed YouTube link; repeatable')
    p.add_argument('--artifacts',type=Path,default=LOCAL/'bbc-artifacts')
    p.add_argument('--local',type=Path,default=HOME/'Downloads')
    p.add_argument('--cache',type=Path,default=BASE/'cache')
    p.add_argument('--output',type=Path,default=BASE/'releases')
    p.add_argument('--fetch',action='store_true',help='Fetch public YouTube metadata and exact-video thumbnail')
    return p

if __name__=='__main__':
    compile_issue(parser().parse_args())
