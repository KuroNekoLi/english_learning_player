"""Local, append-only editions. No Firebase or upstream writes."""
import argparse
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import re
import shutil
from tempfile import TemporaryDirectory
from threading import Lock

from pack import verify
from sources import read, write

TAIPEI = timezone(timedelta(hours=8))
INDEX = 'DAILY.json'
ASSET = '/assets/assets/newsroom/current.json'
SCHEMA = 'elp.newsroom.timeline/1'


def stamp(value):
    if not isinstance(value, str):
        raise ValueError('Missing issue date')
    dt = datetime.fromisoformat(value)
    if dt.tzinfo is None:
        raise ValueError('Specify a timezone for the editorial issue time')
    return dt.astimezone(TAIPEI).isoformat(timespec='seconds')


def load_release(root, revision):
    if not isinstance(revision, str) or not re.fullmatch('[0-9a-f]{20}', revision):
        raise ValueError('Invalid release')
    path = root / revision
    if path.is_symlink() or path.resolve().parent != root.resolve():
        raise ValueError('Invalid release folder')
    verify(path)
    manifest = read(path / 'manifest.json')
    if manifest['scope'] != 'local-preview' or 'assets/news.json' not in manifest['files']:
        raise ValueError('Require local issue manifest')
    rows = read(path / 'assets/news.json')
    if not rows or len(rows) != len(manifest['sources']):
        raise ValueError('Incomplete edition')
    files = {}
    for row, record in zip(rows, manifest['sources'], strict=True):
        key = row['id']
        if key != record['id'] or type(key) is not int:
            raise ValueError('Material identity changed')
        row['materialId'] = record.get('upstream', {}).get('materialId', '')
        row['audioSha256'] = record.get('audioSha256') or ''
        row['subtitleSha256'] = record['srtSha256']
        row['clipCount'] = record['cueCount']
        names = []
        if row['sound']:
            names.extend(f'edition/{key}-{i}.wav' for i in range(record['cueCount']))
        if recording := row.get('recording'):
            if not row['sound'] or not re.fullmatch(rf'{key}-[0-9a-f]{{16}}[.]m4a', recording):
                raise ValueError('Unrecognized full recording')
            names.append(f'edition/{recording}')
        if row['cover']:
            if not re.fullmatch(rf'edition/{key}\.(png|jpg|jpeg|webp)', row['cover']):
                raise ValueError('Unrecognized image')
            names.append(row['cover'])
        for name in names:
            if name not in manifest['files'] or (path/name).is_symlink():
                raise ValueError('Missing or unsafe public media')
            files[f'/edition/{revision}/{Path(name).name}'] = path/name
    return rows, files


def assemble(root, timeline):
    if timeline['schema'] != SCHEMA or timeline['scope'] != 'local-preview':
        raise ValueError('Bad timeline scope')
    seen, files, rows = set(), {}, []
    for slot in sorted(reversed(timeline['issues']), key=lambda x: stamp(x['issuedAt']), reverse=True):
        revision = slot['revision']
        items, media = load_release(root, revision)
        files.update(media)
        fresh = []
        for item in items:
            identity = item['materialId'] or item['video'] or item['id']
            if identity in seen:
                continue
            seen.add(identity)
            item.update(issuedAt=stamp(slot['issuedAt']), editionId=revision)
            fresh.append(item)
        if sum(bool(r.get('pair')) for r in fresh) != 2:
            for r in fresh:
                r.update(pair='', compare='', intro='')
        rows.extend(fresh)
    if not rows:
        raise ValueError('Empty timeline')
    return rows, files


def append(root, revision, issued_at):
    # A single writer per output directory. Refuse races instead of losing an edition.
    root = root.resolve()
    lock = root/'.daily.lock'
    with lock.open('x'):
        pass
    try:
        current = root/INDEX
        timeline = read(current) if current.exists() else dict(
            schema=SCHEMA, scope='local-preview', issues=[])
        if not any(r['revision'] == revision for r in timeline['issues']):
            timeline['issues'].append(dict(revision=revision, issuedAt=stamp(issued_at)))
        rows, _ = assemble(root,timeline)
        with TemporaryDirectory(dir=root) as tmp:
            stage = Path(tmp)/INDEX
            write(stage, timeline)
            os.replace(stage, current)
        return len(rows)
    finally:
        lock.unlink()


class LiveFeed:
    def __init__(self, root):
        self.root = root.resolve()
        self.lock = Lock()
        self.last = None
        self.reload()

    def reload(self):
        with self.lock:
            index = self.root/INDEX
            indexed = index.exists()
            raw = index.read_bytes() if indexed else (self.root/'CURRENT').read_bytes()
            if (indexed,raw) == self.last:
                return
            if indexed:
                rows, files = assemble(self.root, json.loads(raw))
            else:
                rev = raw.decode('ascii')
                dt = datetime.fromtimestamp((self.root/rev/'manifest.json').stat().st_mtime, TAIPEI) if re.fullmatch('[0-9a-f]{20}',rev) else None
                if dt is None:
                    raise ValueError('Invalid CURRENT')
                rows,files = assemble(self.root,dict(schema=SCHEMA,scope='local-preview',
                    issues=[dict(revision=rev,issuedAt=dt.isoformat())]))
            self.snapshot = (json.dumps(rows, ensure_ascii=False).encode('utf8'), files)
            self.last = (indexed,raw)


def bundle(root, target):
    """Write only in an isolated build copy, never the tracked app."""
    if target.exists():
        raise ValueError('Choose an empty new destination')
    raw, files = LiveFeed(root).snapshot
    target.mkdir(parents=True)
    (target/'current.json').write_bytes(raw)
    for key, source in files.items():
        dest = target/key.lstrip('/')
        dest.parent.mkdir(exist_ok=True,parents=True)
        shutil.copyfile(source, dest)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--revision')
    parser.add_argument('--issued-at')
    parser.add_argument('--bundle', type=Path)
    args = parser.parse_args()
    if args.bundle:
        bundle(args.output,args.bundle)
    else:
        revision = args.revision or (args.output/'CURRENT').read_text(encoding='ascii')
        print('Local articles:',append(args.output, revision,
            args.issued_at or datetime.now(TAIPEI).isoformat()))
