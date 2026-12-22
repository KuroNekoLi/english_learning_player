"""A link list -> a complete issue. No editor overrides, model calls or network except optional official metadata."""
from itertools import combinations
from pathlib import Path
import re
import shutil
from pack import parser, compile_issue, BASE
from sources import resolve, media_info, video_id, read, write, digest, annotations, parse_srt

# Only generic editorial policies live here. No source ID, headline or per-video question.
HAN = r'[\u3400-\u9fff]'
STOP = set("they this that there these other about after being their which where what would could should would could you've there's again really people because before going going think things something years country united states right first second well been with more just from have will much only very also some time still said since today than when into across those while much never already yeah want like been take look need going it's know think meant thing actually really look going".split())
BAD = re.compile(r'\[|［|（|…|unclear|inaudible|condensed|聽不清|不確定字|音譯|辨識保留|概述',re.I)

class InsufficientQuizCues(ValueError):
    pass


def scan(args):
    if args.links:
        return sorted({video_id(line.strip()) for line in args.links.read_text(encoding='utf-8-sig').splitlines() if line.strip()})
    vids=set()
    for f in args.artifacts.glob('*/*.learning.json'):
        if f.parent.name.startswith(('validation-','review-')):
            continue
        for a in f.parent.glob('*.m4a'):
            match=re.search(r'\[([a-zA-Z0-9_-]{11})\]',a.name)
            if match:
                vids.add(match[1])
    return sorted(vids)

def clean_title(s):
    return re.sub(r'\s*[|｜]\s*[^|｜]{1,35}$','',s).strip()

def analyse(srt,kpath,source):
    raw=srt.read_bytes()
    text=raw.decode('utf-8-sig')
    times,lines=parse_srt(text)
    kit=read(kpath) if kpath and kpath.is_file() else {}
    notes=annotations(kit,digest(raw),times,lines)
    blocks=re.split(r'\n\s*\n',text.replace('\r','').strip())
    zh=[''.join(r.strip() for r in b.splitlines()[2:] if re.search(HAN,r)) for b in blocks]
    candidates=[]
    for i,line in enumerate(lines):
        length=times[i][1]-times[i][0]
        if not (1100<=length<=12000 and 5<=len(zh[i])<=66 and re.fullmatch(r'[A-Z][^/\n]{11,147}[.?!]',line)):
            continue
        if BAD.search(line+zh[i]) or zh[i][-1] not in '。！？' or sum(line in t for t in lines)!=1:
            continue
        teach=[(w,why) for w,why in notes.get(i,[]) if 2<=len(w)<=30 and len(w.split())<=5 and not BAD.search(why)]
        teach.sort(key=lambda row:(not 2<=len(row[0].split())<=4,len(row[0])))
        score=(4 if teach else 0)+(2 if teach and ' ' in teach[0][0] else 0)+int(2600<=length<=8300)+int(len(zh[i])<=35)
        candidates.append(dict(index=i,en=line,zh=zh[i],ms=length,teach=teach,score=score))
    if len({c['zh'] for c in candidates})<3:
        raise InsufficientQuizCues('Fewer than three unambiguous, complete bilingual cues')
    candidates.sort(key=lambda x:(-x['score'],x['index']))
    grammar={t['displayText'].lower():t.get('details',{}).get('partOfSpeech') for t in kit.get('items',[])
             if re.fullmatch('[A-Za-z]{3,18}',t['displayText'])}
    return dict(source=source,grammar=grammar,topics=(kit.get('summary',{}).get('topics') or []),
                cues=candidates,duration=times[-1][1],pins={'srtSha256':digest(raw),
                'kitSha256':digest(kpath.read_bytes()) if kit else None})

def words(line):
    return [w for w in re.findall(r"[A-Za-z]+",line.lower())]

def keywords(line):
    tokens=words(line)
    return { ' '.join(g) for n in (1,2) for i in range(len(tokens)-n+1)
        if (g:=tokens[i:i+n]) and all(w not in STOP and len(w)>=3 for w in g) and
        (n>1 or len(g[0])>=5) and ' '.join(g) in line.lower() }

def shared_zh(a,b):
    return max((a[i:i+n] for n in range(2,8) for i in range(len(a)-n+1)
        if re.fullmatch(HAN+'+',a[i:i+n]) and a[i:i+n] in b and
        not re.search('我們|他們|這個|可以|已經|一個|因為|這些|沒有|但是|而且|表示|以及|正在|認為|可能|所以',a[i:i+n])),key=len,default='')

def find_pair(stories):
    # Both languages must overlap. A shared expression does not establish the same event.
    index={}
    for j,s in enumerate(stories):
        for c in s['cues']:
            for w in sorted(keywords(c['en'])):
                index.setdefault(w,[]).append((j,c))
    best=None
    for key,rows in index.items():
        if len(rows)>60: continue
        for (a,x),(b,y) in combinations(rows,2):
            if a==b or x['en'].lower()==y['en'].lower() or x['zh']==y['zh']:continue
            zh=shared_zh(x['zh'],y['zh'])
            if not zh:continue
            # Require an existing learning annotation or an exact two-word expression.
            linked=any(key==v.lower() for c in [x,y] for v,_ in c['teach'])
            if not linked and ' ' not in key:continue
            if ' ' not in key and (len(key)<6 or min(len(x['en']),len(y['en']))<18):continue
            overlap = headline_overlap(stories[a], x) + headline_overlap(stories[b], y)
            if not overlap and any(s.get('title') for s in (stories[a], stories[b])) and not linked:
                continue
            rank=(14*int(linked)+5*int(' ' in key)+x['score']+y['score']+4*min(overlap,4)+
                  2*min(4,len(zh))+int(zh in ''.join(stories[a]['topics']+stories[b]['topics']))*4)
            if best is None or rank>best[0]:
                best=(rank,key,zh,[(a,x),(b,y)])
    return best

def question(s,c):
    # Prefer a minimal listening test with distractors of the same part of speech.
    for term,meaning in c['teach']:
        pos=s['grammar'].get(term.lower())
        if pos not in ('noun','adjective','verb','adverb') or c['en'].lower().count(term.lower())!=1:continue
        other=[word for word,tag in s['grammar'].items() if tag==pos and word not in c['en'].lower()]
        if len(other)<2:continue
        other.sort(key=lambda word: (abs(len(word)-len(term)),word))
        options=other[:2]+[term.lower()]
        options.sort(key=lambda word:digest((word+c['en']).encode()))
        return dict(anchor=c['en'],focus=term,question='原音用了哪個字？'+chr(10)+c['en'].replace(term,'_____'),
                    options=options,answer=options.index(term.lower()),why=term+'　'+meaning)
    # Numeric recall is useful for a dated report or A1 dialogue. Only the correct figure is a claim.
    nums=re.findall(r'\b[1-9]\d{1,2}\b',c['en'])
    if len(nums)==1 and re.search(r'\b'+nums[0]+r'\s+[a-zA-Z]+',c['en']):
        v=nums[0]
        alt=[v[::-1],str(int(v)+10),str(int(v)-1),str(int(v)+1)]
        options=[v]+list(dict.fromkeys(x for x in alt if x!=v and not x.startswith('0')))[:2]
        options.sort(key=lambda word:digest((word+c['en']).encode()))
        focus=re.search(r'\b'+v+r'\s+[a-zA-Z]+',c['en'])[0]
        return dict(anchor=c['en'],focus=focus,question='你聽到哪個數字？'+chr(10)+c['en'].replace(v,'_____'),
                    options=options,answer=options.index(v),why='聽清楚數字和單位。原文說的是 '+focus+'。')
    # Real, complete and nonidentical translations from this source. No invented factual decoys.
    def grams(z): return {z[i:i+2] for i in range(len(z)-1)}
    def distance(row):return abs(len(row['zh'])-len(c['zh']))
    pool=sorted(s['cues'],key=lambda row:(row['zh'][-1]!=c['zh'][-1],distance(row)))
    choices=[c['zh']]
    for row in pool:
        z=row['zh']
        if all(z not in p and p not in z and len(grams(z)&grams(p))/max(1,len(grams(z)|grams(p)))<.42 for p in choices):
            choices.append(z)
        if len(choices)==3:break
    if len(choices)<3:raise ValueError('Distractors too similar')
    choices.sort(key=lambda z:digest((c['en']+z).encode()))
    focus,why=c['teach'][0] if c['teach'] else ('','')
    if not focus:
        focus=max(re.findall(r"[A-Za-z]+",c['en']),key=len)
        why='對照原句中的「'+focus+'」，再回到段落聽一次。'
    return dict(anchor=c['en'],focus=focus,question='哪一句最接近你聽到的意思？',
                options=choices,answer=choices.index(c['zh']),why=why)

def headline_overlap(s, cue):
    # Use source words only. "LIV Golf" outranks a generic term later in the interview.
    terms = set(words(s.get('title',''))) - STOP - {'says', 'said', 'from', 'than', 'with'}
    return len({w for w in terms if len(w) >= 3} & set(words(cue['en'])))


def focus_cue(s):
    return max(s['cues'], key=lambda row: (
        headline_overlap(s, row), row['score'], -row['index']))


def article(s,c):
    # A translated excerpt is attributable. Don't pass unrelated kit tags off as a summary.
    other = [r for r in s['cues'] if r['zh'] != c['zh'] and
             (headline_overlap(s, r) or (headline_overlap(s, c) and
                                         abs(r['index']-c['index']) == 1))]
    excerpt = max(other, key=lambda r: (headline_overlap(s, r),
                  -abs(r['index']-c['index']), r['score']), default=None)
    # A question, accusation or opposing guest may say the reverse of the headline.
    # Avoid turning it into a deck, especially when names or negation disagree.
    if excerpt and (re.search(r"\b(?:not|never|no)\b|n['’]t\b", s['title'], re.I)
                     or re.search(r'[A-Z][a-z]+ [A-Z][a-z]+', excerpt['zh'])):
        excerpt = None
    quiz = question(s,c)
    subtitle = ('原文節選　「'+excerpt['zh']+'」' if excerpt else
                '聽力焦點　'+quiz['focus']+'　／　對照逐句翻譯，聽清楚上下文。')
    section = '原創節目' if s['source'].get('kind') == 'podcast' else '新聞聽讀'
    return {**s['source'],**s['pins'],**quiz, 'title':clean_title(s['title']),
            'section':section, 'zh':subtitle}

def compose(stories,limit):
    pair=find_pair(stories) if limit>=2 else None
    spec={'edition':'原音選讀','items':[]}
    seen=set()
    if pair:
        score,key,zh,rows=pair
        spec.update(edition=key,compare='兩則報導中的 '+key,
            intro='兩段原音都出現了 '+key+'。先聽語氣，再比較這個說法前後各接了哪些字。')
        for n,(i,c) in enumerate(rows):
            story=stories[i]
            a=article(story,c)
            a['pair']=('A　' if n==0 else 'B　')+story['publisher']
            word=re.search(r'\b'+re.escape(key)+r'\b',c['en'],re.I)
            tail=c['en'][word.end():].strip().rstrip('.?!')
            if re.fullmatch(r"(?:'s )?[A-Za-z-]+(?: [a-zA-Z-]+){1,3}",tail):
                a['focus']=tail.removeprefix("'s ")
                if not c['teach'] or not any(t[0] in tail for t in c['teach']):
                    if tail.startswith("'s too "):
                        a['why']=word[0]+"'s 在這裡是 "+word[0]+" is 的縮寫。too 表示程度超出合適的範圍。"
                    else:
                        a['why']='留意「'+a['focus']+'」在這段話裡的語氣。對照譯文「'+c['zh']+'」'
            else:
                a['focus']=word[0]
                note=next((meaning for term,meaning in c['teach'] if term.lower()==key),None)
                a['why']=note or '原句與另一段都有「'+key+'」和「'+zh+'」。聽聽這次說的是什麼。'
            if a['zh'].startswith('聽力焦點'):
                a['zh']='對照兩段原音，聽聽「'+word[0]+'」在不同語境中的用法。'
            spec['items'].append(a)
            seen.add(i)
    others=[(i,s) for i,s in enumerate(stories) if i not in seen]
    others.sort(key=lambda p:(-p[1]['cues'][0]['score'],p[1]['duration']))
    for i,s in others:
        if len(spec['items'])>=limit:break
        spec['items'].append(article(s,focus_cue(s)))
    return spec

def original(path,args):
    # Deliberately only read the two public-facing assets. Never copy a worker's private folder.
    s=analyse(path/'content.srt',None,{'local':'original','kind':'podcast'})
    media=path/'media.m4a'
    args.local.mkdir(exist_ok=True,parents=True)
    shutil.copyfile(media,args.local/'original.m4a')
    shutil.copyfile(path/'content.srt',args.local/'original.srt')
    start=min(s['cues'],key=lambda c:c['index'])
    target=max(s['cues'],key=lambda c:(bool(re.search(r'\d',c['en'])),c['index']))
    s['title']=start['en'].rstrip('.')
    item=article(s,target)
    item.update(zh=start['zh'],section='ELP Original',publisher='ELP Original',
                audioSha256=digest(media.read_bytes()),art='waveform')
    return item

def generate(args):
    if not 1<=args.limit<=20: raise ValueError('Use 1..20 articles')
    args.cache.mkdir(exist_ok=True,parents=True)
    stories=[]
    report={'skipped':{},'eligible':[],'policy':'bilingual-overlap-v1','editorOverrides':False}
    for v in scan(args):
        src={'url':'https://www.youtube.com/watch?v='+v}
        try:
            vid,srt,audio,kit=resolve(src,args.artifacts,args.local)
            story=analyse(srt,kit,src)
            if not args.links and story['duration']>240000: raise ValueError('Long format')
            question(story,story['cues'][0])
            info,thumb,_=media_info(vid,audio,args.cache,args.fetch)
            story.update(title=info['sourceTitle'],publisher=info['publisher'])
            story['pins']['audioSha256']=digest(audio.read_bytes())
            stories.append(story)
            report['eligible'].append(v)
        except (ValueError,KeyError,OSError,IndexError) as err:
            report['skipped'][v]=str(err)[:180]
    if not stories:raise ValueError('No eligible sources. Current release preserved. '+str(report['skipped'])[:500])
    issue=compose(stories,args.limit)
    report['selection']=[dict(videoId=video_id(x['url']),role=('lead' if n==0 else 'comparison' if x.get('pair') else 'brief'),
        focus=x['focus'],mode='cloze' if '_____' in x['question'] else 'meaning',
        evidence=x['anchor']) for n,x in enumerate(issue['items'])]
    if args.original:
        args.local=args.output/'original-input'
        issue['items'].append(original(args.original,args))
    args.output.mkdir(parents=True,exist_ok=True)
    for a in issue['items']:
        a['questionMode']='generated-cloze' if '_____' in a['question'] else 'generated-meaning'
    args.issue=args.output/'candidate.json'
    write(args.issue,issue)
    print('Eligible',len(stories),'skipped',len(report['skipped']),'edition',issue['edition'])
    dest=compile_issue(args)
    report['release']=dest.name
    args.issue.replace(args.output/'generated.json')
    write(args.output/'selection.json',report)
    return dest

if __name__=='__main__':
    p=parser()
    p.add_argument('--links',type=Path,help='One source link per line. No editorial fields.')
    p.add_argument('--original',type=Path,help='Approved original media.m4a + content.srt directory')
    p.add_argument('--limit',type=int,default=8)
    p.set_defaults(output=BASE/'automatic')
    args=p.parse_args()
    if args.url: p.error('Use --links instead of --url for automatic issues')
    generate(args)
