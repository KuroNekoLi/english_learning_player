"""Local evidence intake only. Never issues a production or independent-review receipt."""
import argparse
from pathlib import Path
import re
from check_issue import check, require
from sources import read, write, digest, parse_srt
from pack import BASE

RULES={
    'identity':'核對來源、標題、發言者與畫面。縮圖不得聲稱為精確時間截圖。',
    'rights':'核對音訊、逐字稿、翻譯與封面在目標受眾的使用範圍及期限。',
    'upstream':'取得實際上游驗證紀錄。新聞需原稿來源或 ASR 與凍結證據，原創需事實來源、腳本、合成與對齊。',
    'bilingual':'逐段檢查人名、數字、單位、否定、推測、引述及自然繁中。記錄每段範圍。',
    'listening':'實際聽目標片段及前後文，逐項記錄截字、音訊、敘述及答案證據。音訊時間推進不足以證明聽過。',
    'quiz':'遮住答案獨立作答，逐一排除兩個干擾項。核對題幹、封面、圖片字幕會否洩題。',
    'pedagogy':'逐項比對原句、詞義、語法、語氣、翻譯、例句及答案解說。核對每日三句候選。',
    'presentation':'在實際 ELP 檢查窄版與桌面、圖、音訊、跳回原文、收藏、重新開啟。'
}
PAIR='兩側各核對一次來源、語境及共用詞義。不同事件不可寫成同一事件。'

def tasks(folder):
    revision=check(folder)
    root=folder/revision
    source=read(root/'manifest.json')['sources']
    feed=read(root/'assets/news.json')
    packet=[]
    for a,r in zip(feed,source,strict=True):
        f=a['feature']
        i=r['cue']
        times,lines=parse_srt(a['srt'])
        key=str(a['id'])
        clip=f'edition/{key}-{i}.wav'
        require(r['videoId']==a['video'] and r['sourceTitle']==a['sourceTitle'],'Source mismatch')
        require(a['sound'] and r['audioSha256'],'Missing audio binding')
        if a['video']:
            require(r['sourceUrl']=='https://www.youtube.com/watch?v='+a['video'],'Incorrect source link')
            require(r['kitSha256'],'Missing lesson binding')
        instructions=dict(RULES)
        if f is None:
            instructions.pop('quiz')
        else:
            require(len({x.strip().casefold() for x in f['options']})==3,'Repeated option')
            require(not re.search(r'condensed|unclear|inaudible|聽不清|辨識保留',lines[i],re.I),'Uncertain evidence')
        if a['pair']: instructions['pair']=PAIR
        packet.append(dict(id=key,source=r,clip=clip,clipHash=digest((root/clip).read_bytes()),
             allCues=len(lines),context=[dict(cue=j,ms=times[j],en=lines[j])
             for j in range(max(0,i-1),min(len(lines),i+2))],
             blind=None if f is None else dict(question=f['question'],options=f['options']),
             answer=None if f is None else f['answer'],checks=instructions))
    return dict(schema='elp.review-request/1',revision=revision,
         manifestSha256=digest((root/'manifest.json').read_bytes()),items=packet)

def assess(packet,review,evidence):
    require(review['schema']=='elp.review-result/1','Review version')
    for k in ['revision','manifestSha256']:
        require(review[k]==packet[k],'Stale '+k)
    require(review['reviewer'].strip() and review['author'].strip() and
            review['reviewer'].strip().casefold()!=review['author'].strip().casefold(),'Self review')
    require(review['scope']=='local-preview','No publication authority here')
    require(len(review['items'])==len(packet['items']),'Incomplete article coverage')
    indexed={x['id']:x for x in review['items']}
    files=set()
    for request in packet['items']:
        r=indexed[request['id']]
        require(r['clipHash']==request['clipHash'],'Wrong audio')
        require(r['reviewedCues']==list(range(request['allCues'])),'Missing or duplicate cues')
        if request['answer'] is not None:
            require(type(r['blindAnswer']) is int and r['blindAnswer']==request['answer'],'Blind answer mismatch')
            require(len(r['optionReasons'])==3 and all(isinstance(t,str) and len(t.strip())>=6 for t in r['optionReasons']),'Explain every choice')
        else:
            require(r['blindAnswer'] is None and r['optionReasons']==[],'Reading-only entry has no question')
        require(r['openIssues']==[],'Unresolved issue')
        require(set(r['checks'])==set(request['checks']),'Incomplete criteria')
        for name,rule in r['checks'].items():
            require(rule['status']=='PASS' and len(rule['note'].strip())>=12,'Missing review: '+name)
            sha=rule['evidenceSha256']
            require(re.fullmatch('[a-f0-9]{64}',sha) and sha not in files,'Invalid or reused evidence')
            path=evidence/sha
            require(path.is_file() and not path.is_symlink() and path.stat().st_size>=24 and
                    digest(path.read_bytes())==sha,'Evidence absent/changed')
            files.add(sha)
    return 'EVIDENCE_COMPLETE_PENDING_AUTHORITY'

def prepare(folder):
    bundle=tasks(folder)
    out=folder/('review-request-'+bundle['revision']+'.json')
    write(out,bundle)
    write(folder/('blind-'+bundle['revision']+'.json'),dict(revision=bundle['revision'],
          items=[{k:x[k] for k in ('id','clip','clipHash','blind')} for x in bundle['items']]))
    draft=folder/('review-template-'+bundle['revision']+'.json')
    if not draft.exists():
        write(draft,dict(schema='elp.review-result/1',revision=bundle['revision'],
             manifestSha256=bundle['manifestSha256'],scope='local-preview',author='',reviewer='',
             items=[dict(id=x['id'],clipHash=x['clipHash'],blindAnswer=None,optionReasons=[] if x['blind'] is None else ['','',''],
                reviewedCues=[],openIssues=['NOT_REVIEWED'],checks={k:dict(status='PENDING',note='',evidenceSha256='')
                for k in x['checks']}) for x in bundle['items']]))
    print('Review request',out,len(bundle['items']),'articles')
    return bundle

if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--folder',type=Path,default=BASE/'automatic')
    p.add_argument('--review',type=Path)
    p.add_argument('--evidence',type=Path)
    a=p.parse_args()
    bundle=prepare(a.folder)
    if a.review is None:
        print('HOLD: independent review and use rights not established. Local preview only.')
        raise SystemExit(2)
    if a.evidence is None:p.error('--evidence is required with --review')
    try:print(assess(bundle,read(a.review),a.evidence))
    except (KeyError,ValueError,TypeError,AttributeError,OSError) as exc:
        print('HOLD:',exc)
        raise SystemExit(2)
