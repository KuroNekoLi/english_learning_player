"""Build immutable local ELP editions from upstream files; never publish to a cloud."""
import argparse
import re
import json
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import wave
from sources import read, write, digest, resolve, media_info, parse_srt, annotations
from analyze import analyze_article, analysis_rebuild_key, DEFAULT_LEXICON_PATH, load_lexicon

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
HOME = Path.home()
LOCAL = HOME/'.codepilot-mcp'
BASE = ROOT/'build/newsroom'
FFMPEG = os.environ.get('FFMPEG') or shutil.which('ffmpeg') or str(LOCAL/'bbc-tools/bin/ffmpeg.exe')

def add_dialogue_notes(notes, kit, links, lines, times):
    """Use the verified original-script turn when transcription heuristics omit a phrase.

    Do not infer a term from the subtitle or relax the news transcription filter.
    Require the same span, meaning and exact cue boundaries in the validated Kit.
    """
    sentences = {s['sentenceId']:s for s in kit.get('sentences', [])}
    for link in links:
        cue = link.get('targetCue')
        term = link.get('exactSpan')
        meaning = link.get('whySameUseZh')
        if (link.get('verified') is not True or link.get('voiceKind') != 'synthetic'
                or type(cue) is not int or not 0 <= cue < len(lines)
                or not term or not meaning or not re.search(r'(?<!\w)' + re.escape(term) + r'(?!\w)', lines[cue])):
            continue
        for item in kit.get('items', []):
            if item.get('explanationZhTw') != meaning:
                continue
            for hit in item.get('occurrences', []):
                spans = sentences.get(hit['sentenceId'], {}).get('sourceSpans', [])
                if hit.get('matchedText') != term or len(spans) != 1:
                    continue
                span = spans[0]
                if span.get('cueOrdinal') != cue or times[cue] != (span.get('rawStartMs'),span.get('rawEndMs')):
                    continue
                group = notes.setdefault(cue, [])
                if not any(entry[0].casefold() == term.casefold() for entry in group):
                    group.append([term,meaning])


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
    decoded_ms = len(raw) // 48
    if max(end for _,end in times)>decoded_ms+200:
        raise ValueError(f'{key}: cue past end of media')
    for i,(start,end) in enumerate(times):
        chunk=raw[start*48:end*48]
        if not chunk:
            raise ValueError('Empty audio')
        with wave.open(str(art/f'{key}-{i}.wav'),'wb') as w:
            w.setparams((1,2,24000,0,'NONE',''))
            w.writeframes(chunk)
    return decoded_ms

def full_recording(audio, art, key):
    # A single audio stream preserves the full timeline and original pauses.
    pending = art / f'{key}.pending.m4a'
    subprocess.run([
        FFMPEG, '-nostdin', '-v', 'error', '-y', '-protocol_whitelist', 'file',
        '-i', str(audio), '-map', '0:a:0', '-vn', '-map_metadata', '-1',
        '-ac', '1', '-c:a', 'aac', '-b:a', '64k', '-movflags', '+faststart',
        str(pending),
    ], check=True, timeout=240)
    if not 0 < pending.stat().st_size <= 10 * 1024 * 1024:
        raise ValueError('Full recording exceeds the Debug media limit')
    name = f'{key}-{digest(pending.read_bytes())[:16]}.m4a'
    pending.replace(art / name)
    return name


def listening_guide(kit, text, lines, notes, target):
    """Keep only verbatim references. A fragment can teach a phrase, never become a summary."""
    topics = list(dict.fromkeys(v.strip() for v in (kit.get('summary',{}).get('topics') or [])
                                if isinstance(v,str) and 2 <= len(v.strip()) <= 44))[:3]
    blocks = re.split(r'\n\s*\n', text.replace('\r','').strip())
    ranked = []
    for i,line in enumerate(lines):
        zh = ''.join(re.sub('<[^>]+>', '', r).strip() for r in blocks[i].splitlines()[2:]
                     if re.search(r'[\u3400-\u9fff]',r))
        if not zh or not line or len(line)>200:
            continue
        complete = bool(re.fullmatch(r'[A-Z].{12,159}[.?!]',line) and
                        7 <= len(zh) <= 68 and zh[-1] in '。？！')
        terms = [term for term,meaning in notes.get(i,[]) if meaning and term in line]
        ranked.append((i, complete, bool(terms), any(' ' in v for v in terms)))
    quote = next((i for i,complete,_,_ in ranked if complete and i != target), None)
    # Spread selected moments through the report instead of three adjacent lines.
    picks = []
    for i,_,_,_ in sorted(ranked,key=lambda r:(r[0]==target,r[2],r[1],r[3]),reverse=True):
        if any(abs(j-i)<max(1,len(lines)//8) for j in picks):
            continue
        picks.append(i)
        if len(picks)==3:
            break
    guide = dict(topics=topics, quote=quote, cues=sorted(picks))
    # Only an intact sentence from this report may provide background.
    # Never promote glossary meanings, generated prose or a quiz answer.
    for i, complete, _, _ in ranked:
        if i in (target, quote) or not complete:
            continue
        if re.search(r'\b(?:because|following|previously|last (?:month|year|week)|in the wake of|as a result of|since 20\d\d)\b', lines[i], re.I):
            guide['backgroundCue'] = i
            break
    return guide


def video_still(media, target, at_ms):
    """Use only a real, non-attached video stream of the verified source."""
    try:
        result = subprocess.run([
            FFMPEG, '-nostdin', '-v', 'error', '-protocol_whitelist', 'file,pipe',
            '-ss', f'{at_ms / 1000:.3f}', '-i', str(media), '-map', '0:V:0', '-an',
            '-frames:v', '1', '-vf', 'scale=960:-2,blackframe=0:32,metadata=mode=select:key=lavfi.blackframe.pblack:value=98:function=less',
            '-q:v', '3', '-threads', '1', str(target)
        ], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=25)
        if result.returncode == 0 and target.exists() and 1000 <= target.stat().st_size <= 4000000:
            return True
    except subprocess.TimeoutExpired:
        pass
    target.unlink(missing_ok=True)
    return False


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
    reading = item.get('questionMode') == 'reading-only'
    if reading and (not worker or item.get('pair')):
        raise ValueError('Reading-only requires verified worker input')
    f = None if reading else feature(item,lines,notes,kit,meta)
    i = 0 if reading else f['cue']
    if f is not None:
        if i in notes:
            notes[i].sort(key=lambda v:(v[0] not in f['anchor'], -len(v[0])))
        if 'focus' in item or not any(p in f['anchor'] for p,_ in notes.get(i,[])):
            focus = item.get('focus', f['anchor'])
            if not focus or focus not in f['anchor']:
                raise ValueError('Focus must be part of the evidence')
            notes.setdefault(i,[]).insert(0,[focus,f['why']])
    cover = ''
    frame_ms = (times[i][0] + times[i][1]) // 2
    still = art / f'{key}.jpg'
    if audio and (not worker or worker['kind'] != 'original') and video_still(audio,still,frame_ms):
        thumb, source = still, f'video-frame:{frame_ms}ms'
        cover='edition/'+thumb.name
    elif audio and not vid and (item.get('art')=='waveform' or worker and worker['kind']=='authentic'):
        thumb=art/(str(key)+'.png')
        subprocess.run([FFMPEG,'-nostdin','-v','error','-protocol_whitelist','file,pipe','-i',str(audio),
           '-filter_complex','aformat=channel_layouts=mono,showwavespic=s=1000x800:colors=0xe0f0b3:scale=sqrt[wave];color=c=0x184d47:s=1000x800[bg];[bg][wave]overlay=shortest=1',
           '-frames:v','1','-threads','1',str(thumb)],check=True,timeout=90)
        source='generated:audio-waveform'
        cover='edition/'+thumb.name
    elif thumb:
        target = art/(str(key)+thumb.suffix)
        shutil.copyfile(thumb,target)
        cover = 'edition/'+target.name
    recording = None
    decoded_ms = None
    if audio:
        decoded_ms = split_audio(audio,times,art,key)
        # Long-form shared material streams the canonical original. Never fail
        # official publication just because Debug has a smaller file limit.
        if max(end for _,end in times) < 1240000:
            recording = full_recording(audio, art, key)
        if digest(audio.read_bytes())!=media_hash:
            raise ValueError('Audio changed while decoding')
    a = dict(id=key,video=vid,kind=item.get('kind','news'),srt=text,sound=bool(audio),notes=notes,
             feature=f,cover=cover,pair=item.get('pair',''),**meta)
    a['guide'] = listening_guide(kit, text, lines, notes, i if f else None)
    lex_path = getattr(args, 'lexicon', DEFAULT_LEXICON_PATH)
    lex = load_lexicon(lex_path)
    a['analysis'] = analyze_article(
        srt_text=text, times=times, lines=lines, notes=notes, guide=a['guide'],
        sound=bool(audio), kind=a['kind'], decoded_duration_ms=decoded_ms,
        quiz_cue=(f['cue'] if f else None), quiz_anchor=(f['anchor'] if f else ''),
        lexicon_path=lex_path,
    )
    if worker and worker.get('reviewLinks'):
        valid_links = []
        for rl in worker['reviewLinks']:
            if not isinstance(rl, dict) or rl.get('verified') is not True:
                continue
            tcue = rl.get('targetCue')
            span = rl.get('exactSpan')
            if (type(tcue) is int and 0 <= tcue < len(lines) and
                    isinstance(span, str) and span and span.lower() in lines[tcue].lower() and
                    re.fullmatch(r'[a-f0-9]{64}', str(rl.get('sourceAudioSha256', ''))) and
                    re.fullmatch(r'[a-f0-9]{64}', str(rl.get('sourceSubtitleSha256', '')))):
                valid_links.append(rl)
        if valid_links:
            a['reviewLinks'] = valid_links
            if a['kind'] == 'podcast':
                add_dialogue_notes(notes, kit, valid_links, lines, times)
    if recording:
        a['recording'] = recording
    if reading:
        a['name'] = item['title']
    evidence = dict(id=key,**meta,videoId=vid,srtSha256=sha,audioSha256=media_hash,
                    kitSha256=kit_hash,
                    cueCount=len(times),terms=len(kit.get('items',[])),coverSource=source,
                    coverSha256=digest(thumb.read_bytes()) if thumb else None,
                    questionMode=item.get('questionMode') or ('editor' if 'question' in item else 'extractive'),
                    cue=i,evidenceMs=times[i],anchor=lines[i] if reading else f['anchor'],
                    analysisKey=analysis_rebuild_key(
                        source_id=str(vid or item.get('workerKey') or item.get('local') or key),
                        audio_sha256=media_hash, srt_sha256=sha, kit_sha256=kit_hash,
                        lexicon_id=lex['lexicon'] if lex else None,
                    ))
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
            # Only editor-verified comparisons get an event ID. Word overlap alone is never an event.
            event = spec.get('eventId', '')
            if event and (not re.fullmatch(r'[a-z0-9][a-z0-9_-]{5,80}', event)
                          or not all(item.get('eventId') == event for item in spec['items'] if item.get('pair'))
                          or not spec['intro'].rstrip().endswith(('?', '？'))):
                raise ValueError('Expected matching editorial event IDs and a listening question')
            for side in pair:
                side.update(compare=spec['compare'],intro=spec['intro'])
                if event:
                    side['eventId'] = event
        # Search hints must actually occur in at least two stories.
        hints = ['when it comes to','interest rates','in terms of','right now','at least','a lot of','I think']
        articles[0]['queries'] = [p for p in hints if sum(p.lower() in a['srt'].lower() for a in articles)>=2][:5]
        # Suggest only brief, literal expressions from this issue. Never an entire answer.
        if pair:
            common = spec.get('edition','').strip()
            if common and len(common)<=36 and all(common.lower() in a['srt'].lower() for a in pair):
                articles[0]['queries'] = list(dict.fromkeys([common]+articles[0]['queries']))[:5]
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
