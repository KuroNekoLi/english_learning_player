"""Resolve trusted local media and approved public YouTube metadata. No job/sync API."""
from hashlib import sha256
from pathlib import Path
from urllib.parse import parse_qs, urlsplit, urlencode
from urllib.request import urlopen
import json
import re

def digest(data):
    return sha256(data).hexdigest()

def read(path):
    return json.loads(path.read_text(encoding='utf-8-sig'))

def write(path, obj):
    path.write_text(json.dumps(obj, ensure_ascii=False, sort_keys=True, indent=2), encoding='utf-8')

def video_id(url):
    u = urlsplit(url)
    if u.scheme == 'https' and u.hostname in ('www.youtube.com', 'youtube.com', 'm.youtube.com') and u.path == '/watch':
        v = parse_qs(u.query).get('v', [''])[0]
    elif u.scheme == 'https' and u.hostname == 'youtu.be':
        v = u.path[1:]
    else:
        raise ValueError('Only canonical YouTube watch / youtu.be URLs accepted')
    if not re.fullmatch(r'[A-Za-z0-9_-]{11}', v):
        raise ValueError('Bad YouTube ID')
    return v

def resolve(item, root, local):
    if 'local' in item:
        stem = item['local']
        if not re.fullmatch(r'[\w -]+', stem):
            raise ValueError('Use a basename inside the approved import directory')
        a = next((local / (stem + ext) for ext in ('.m4a', '.mp3', '.mp4') if (local / (stem + ext)).is_file()), None)
        return '', local/(stem+'.srt'), a, local/(stem+'.learning.json')
    vid = video_id(item['url'])
    candidates = []
    for a in root.glob('*/*.m4a'):
        if '['+vid+']' not in a.name or a.parent.name.startswith('validation-'):
            continue
        for kit in a.parent.glob('*.learning.json'):
            srt = kit.with_name(kit.name[:-14]+'.srt')
            if srt.is_file() and (not item.get('srtSha256') or digest(srt.read_bytes()) == item['srtSha256']):
                candidates.append((vid, srt, a, kit))
    if len(candidates) != 1:
        raise ValueError(f'{vid}: expected one local approved SRT + kit + media bundle, found {len(candidates)}. Supply a dedicated root or srtSha256. No live sync attempted.')
    return candidates[0]

def public_bytes(url, limit):
    with urlopen(url, timeout=7) as response:
        b = response.read(limit+1)
        if len(b) > limit:
            raise ValueError('Oversize metadata')
        return b

def media_info(vid, audio, cache, fetch):
    """Use only the exact publisher's metadata and cover. Never search for lookalikes."""
    dest = cache/(vid+'.json')
    original = 'https://www.youtube.com/watch?v='+vid
    meta = read(dest) if dest.exists() else {
        'publisher':'YouTube', 'sourceTitle':audio.stem.split(' ['+vid+']')[0], 'sourceUrl':original}
    if fetch and not dest.exists():
        try:
            info = json.loads(public_bytes('https://www.youtube.com/oembed?'+urlencode({'url':original,'format':'json'}), 65536))
            meta.update(publisher=info['author_name'], sourceTitle=info['title'])
            write(dest,meta)
        except (OSError, ValueError, KeyError) as error:
            print(vid,'oEmbed unavailable',type(error).__name__)
    if meta.get('sourceUrl') != original:
        raise ValueError('Mismatched cached identity')
    for size in ('maxresdefault', 'hqdefault'):
        thumb = cache/(vid+'-'+size+'.jpg')
        address = f'https://i.ytimg.com/vi/{vid}/{size}.jpg'
        if fetch and not thumb.exists():
            try:
                data = public_bytes(address, 4_000_000)
                if data.startswith(b'\xff\xd8') and data.endswith(b'\xff\xd9') and len(data)>4000:
                    thumb.write_bytes(data)
            except (OSError, ValueError):
                pass
        if thumb.is_file():
            return meta, thumb, address
    return meta, None, ''

def ms(s):
    h,m,sec,frac = map(int,re.split('[:,]',s))
    if m>59 or sec>59:
        raise ValueError('Invalid clock')
    return ((h*60+m)*60+sec)*1000+frac

def parse_srt(raw):
    timings, english = [], []
    for block in re.split(r'\n\s*\n',raw.replace('\r','').strip()):
        rows = block.strip().splitlines()
        if len(rows)<3 or not rows[0].isdigit():
            raise ValueError('Invalid cue')
        times = re.fullmatch(r'(\d+:\d\d:\d\d,\d{3})\s*-->\s*(\d+:\d\d:\d\d,\d{3})',rows[1].strip())
        if not times:
            raise ValueError('Invalid timecode')
        start,end = map(ms,times.groups())
        if start>=end or (timings and start<timings[-1][0]) or end-start>60000:
            raise ValueError('Unordered or invalid cue')
        lines = [re.sub('<[^>]+>', '', s).strip() for s in rows[2:]]
        en = ' '.join(s for s in lines if not re.search(r'[\u3400-\u9fff]',s))
        if not any(lines):
            raise ValueError('Empty cue')
        timings.append((start,end))
        english.append(en)
    if not any(english) or not re.search(r'[\u3400-\u9fff]',raw):
        raise ValueError('Bilingual SRT required')
    return timings, english

def annotations(kit, srt_hash, times, lines):
    if not kit:
        return {}
    if kit['source']['originalBytesHash'] != srt_hash:
        raise ValueError('Learning Kit does not match these exact subtitle bytes')
    refs = {s['sentenceId']:s for s in kit['sentences'] if not s.get('uncertain')}
    notes = {}
    for term in kit['items']:
        for hit in term.get('occurrences',[]):
            phrase = hit['matchedText']
            for span in refs.get(hit['sentenceId'],{}).get('sourceSpans',[]):
                i = span['cueOrdinal']
                if not 0<=i<len(lines) or times[i] != (span['rawStartMs'],span['rawEndMs']):
                    raise ValueError('Stale cue reference')
                if phrase and phrase in lines[i]:
                    row = [phrase,term['explanationZhTw']]
                    if row not in notes.setdefault(i,[]):
                        notes[i].append(row)
    return notes
