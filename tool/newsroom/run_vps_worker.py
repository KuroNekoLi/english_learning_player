"""Run the Newsroom candidate producer on the VPS from a consistent SQLite snapshot."""
from datetime import datetime, timezone, timedelta
from hashlib import sha256
from pathlib import Path
from tempfile import TemporaryDirectory
import argparse
import fcntl
import json
import os
import re
import shutil
import sqlite3
import subprocess

DB = Path('/var/lib/docker/volumes/migration_workflow_coordinator_production_data/_data/coordinator.sqlite3')
ARTIFACTS = Path('/var/lib/docker/volumes/migration_workflow_coordinator_production_artifacts/_data')
ROOT = Path('/var/lib/elp-newsroom')
OFFICIAL_PROJECT = 'english-learning-player-auth'
DOCKER = '/usr/bin/docker'
TAIPEI = timezone(timedelta(hours=8))
PUBLISHER_CREDENTIAL = Path('/opt/migration/secrets/publisher-v6/firebase-service-account.json')



def snapshot(path):
    with sqlite3.connect(DB.as_uri()+'?mode=ro', uri=True, timeout=15) as live:
        with sqlite3.connect(path) as target:
            live.backup(target)
            if target.execute('PRAGMA quick_check').fetchall() != [('ok',)]:
                raise ValueError('Coordinator snapshot failed its consistency check')
            target.execute('PRAGMA journal_mode=DELETE')


def version(source, image):
    cutoff = datetime.now(TAIPEI).date() - timedelta(days=2)
    start = datetime.combine(cutoff, datetime.min.time(), tzinfo=TAIPEI)
    with sqlite3.connect(DB.as_uri()+'?mode=ro', uri=True, timeout=15) as db:
        rows = db.execute("""
            SELECT publication_id, manifest_hash, publication_generation, updated_at_ms
            FROM coordinator_publications
            WHERE state='COMPLETED' AND updated_at_ms>=?
            ORDER BY publication_id
            """, (int(start.timestamp()*1000),)).fetchall()
    files = {f.name: sha256(f.read_bytes()).hexdigest() for f in sorted(source.iterdir())
             if f.suffix in {'.py', '.mjs', '.json'}}
    evidence = [files, image, rows, start.isoformat()]
    return sha256(json.dumps(evidence, sort_keys=True).encode()).hexdigest()


def publish(args, source, release, signature):
    if args.publish_platform:
        publish_target(args, source, release, signature, 'platform')
    if args.publish_debug:
        try:
            publish_target(args, source, release, signature, 'debug')
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            if not args.publish_platform:
                raise
            print('Debug mirror unavailable. Retaining its last index and retrying separately.')


def publish_target(args, source, release, marker_signature, target):
    marker = ROOT/(target.upper() + '-PUBLISHED')
    if marker.exists() and marker.read_text().strip() == marker_signature:
        return
    from daily import bundle
    credential = PUBLISHER_CREDENTIAL
    info = credential.stat()
    if (credential.is_symlink() or not credential.is_file() or
            info.st_mode & 0o077 or info.st_uid <= 0):
        raise ValueError('Expected existing protected Publisher credential')
    with TemporaryDirectory(dir=ROOT,prefix=f'.{target}-') as tmp:
        directory = Path(tmp)/'bundle'
        bundle(release,directory)
        for path in (directory, *directory.rglob('*')):
            os.chown(path, info.st_uid, info.st_gid)
        subprocess.run([DOCKER,'run','--rm','--cap-drop','ALL',
                        '--security-opt','no-new-privileges','--read-only',
                        '--cpus','1','--memory','256m','--user',f'{info.st_uid}:{info.st_gid}',
                        '-v',f'{directory}:/bundle:ro',
                        '-v',f'{source}/publish_vps_{target}.mjs:/publisher.mjs:ro',
                        '-v',f'{credential}:/run/secrets/firebase_service_account:ro',
                        '--entrypoint','/usr/local/bin/node',args.image,
                        '/publisher.mjs','/bundle'],check=True,timeout=600)
        staged = Path(tmp)/'ticket'
        staged.write_text(marker_signature+'\n',encoding='ascii')
        staged.replace(marker)


def prefetch_covers(db, cache, since, retained=()):
    # Host retrieves only the public image for an admitted YouTube ID.
    # Never give a network or credentials to the converter.
    from concurrent.futures import ThreadPoolExecutor
    from urllib.request import build_opener, HTTPRedirectHandler
    class NoRedirect(HTTPRedirectHandler):
        def redirect_request(self, *args):
            return None
    ids = set()
    with sqlite3.connect(db.as_uri()+'?mode=ro',uri=True) as conn:
        for a,b in conn.execute("""SELECT target_json,receipt_json FROM coordinator_publications
                                WHERE state='COMPLETED' AND updated_at_ms>=?""",(since,)):
            target = json.loads(a)
            key = target.get("material_id","")
            if (target.get("project")==OFFICIAL_PROJECT and re.fullmatch(r'bbc_[A-Za-z0-9_-]{11}',key)
                    and (json.loads(b).get('catalog_scope')=='platform' or key in retained)):
                ids.add(key[4:])
    def fetch(vid):
        for size in ('maxresdefault','hqdefault'):
            try:
                url = f'https://i.ytimg.com/vi/{vid}/{size}.jpg'
                with build_opener(NoRedirect).open(url,timeout=5) as response:
                    if response.headers.get_content_type()!='image/jpeg':
                        continue
                    body = response.read(4000001)
                if (4000 < len(body) <= 4000000 and body.startswith(bytes.fromhex('ffd8'))
                        and body.endswith(bytes.fromhex('ffd9'))):
                    path = cache/f'{vid}-{size}.jpg'
                    path.write_bytes(body)
                    path.chmod(0o444)
                    return 1
            except (OSError,ValueError):
                continue
        return 0
    with ThreadPoolExecutor(max_workers=6) as pool:
        count = sum(pool.map(fetch,sorted(ids)))
    print('Exact video covers',count,'of',len(ids),flush=True)


def run(args):
    source = Path(__file__).resolve().parent
    if not re.fullmatch(r'sha256:[a-f0-9]{64}', args.image):
        raise ValueError('Use the complete installed Publisher image ID')
    if ROOT.is_symlink() or ROOT.resolve() != ROOT:
        raise ValueError('Invalid VPS output location')
    os.umask(0o077)
    ROOT.mkdir(mode=0o700, exist_ok=True)
    with (ROOT/'worker.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        pinned = version(source, args.image)
        if args.backfill:
            pin = sha256(args.backfill.read_bytes()).hexdigest()
            if pin != args.catalog_pin:
                raise ValueError("Retained catalog pin mismatch")
        pointer = ROOT/'CURRENT'
        previous = pointer.read_text().strip() if pointer.exists() else ''
        if not args.backfill and previous == pinned and (ROOT/pinned/'releases'/'DAILY.json').is_file():
            print('Verified candidate inputs unchanged')
            publish(args, source, ROOT/pinned/'releases', pinned)
            return
        if shutil.disk_usage(ROOT).free < 1536*1024**2:
            raise RuntimeError('Insufficient disk space for the next candidate')
        uid, gid = DB.stat().st_uid, DB.stat().st_gid
        with TemporaryDirectory(dir=ROOT, prefix='.run-') as work:
            stage = Path(work)
            os.chown(stage, uid, gid)
            db = stage/'coordinator.sqlite3'
            snapshot(db)
            os.chown(db, uid, gid)
            os.chmod(db, 0o400)
            cache = stage/'cache'
            cache.mkdir()
            os.chown(cache,uid,gid)
            cutoff = datetime.now(TAIPEI).date()-timedelta(days=2)
            since = datetime.combine(cutoff,datetime.min.time(),tzinfo=TAIPEI)
            retained = set()
            if args.backfill:
                raw = args.backfill.read_bytes()
                if sha256(raw).hexdigest()!=pin:
                    raise ValueError("Retained catalog changed")
                evidence = json.loads(raw)
                since = datetime.fromisoformat(evidence['cutoff'])
                retained = {row['materialId'] for row in evidence['materials']}
                (stage/'retained.json').write_bytes(raw)
                os.chown(stage/'retained.json',uid,gid)
            prefetch_covers(db,cache,int(since.timestamp()*1000),retained)
            cmd = [DOCKER,'run','--rm','--network','none','--cap-drop','ALL',
                   '--security-opt','no-new-privileges','--user',f'{uid}:{gid}',
                   '--cpus','1','--memory','640m','--read-only',
                   '--tmpfs','/tmp:rw,size=128m',
                   '-v',f'{source}:/app/tool/newsroom:ro','-v',f'{stage}:/stage',
                   '-v',f'{ARTIFACTS}:/artifacts:ro','--entrypoint','/usr/bin/python3',
                   args.image,'-B','/app/tool/newsroom/stage_vps_editions.py',
                   '--database','/stage/coordinator.sqlite3','--artifacts','/artifacts',
                   '--cache','/stage/cache','--output','/stage/output',
                   '--project',OFFICIAL_PROJECT]
            if args.backfill:
                replay = (since+timedelta(days=3)-timedelta(seconds=1)).isoformat()
                subprocess.run(cmd+['--as-of',replay,'--retained-catalog','/stage/retained.json',
                                    '--catalog-pin',pin], check=True, timeout=570)
                inventory = json.loads((stage/'output/inventory.json').read_bytes())
                if inventory['skipped'] or inventory['missingFromCoordinator']:
                    raise ValueError('Incomplete historical replay')
            subprocess.run(cmd, check=True, timeout=570)
            result = stage/'output'
            if not (result/'releases'/'DAILY.json').is_file():
                print('No eligible completed publications. Previous candidate kept.')
                if re.fullmatch('[a-f0-9]{64}',previous):
                    publish(args, source, ROOT/previous/'releases', pinned)
                return
            if version(source, args.image) != pinned:
                print('Publication list changed during generation. Next run will retry.')
                return
            destination = ROOT/pinned
            if destination.exists() and args.backfill:
                raise ValueError("Use a distinct release for a historical replay")
            if not destination.exists():
                result.rename(destination)
            if not (destination/'releases'/'DAILY.json').is_file():
                raise ValueError('Completed candidate is unavailable')
            candidate = stage/'CURRENT'
            candidate.write_text(pinned+'\n', encoding='ascii')
            candidate.replace(pointer)
            # Keep only the active candidate and its predecessor. Dedicated
            # output names cannot point at Coordinator volumes or service backups.
            for item in ROOT.iterdir():
                if item.name in (pinned, previous) or not re.fullmatch('[a-f0-9]{64}', item.name):
                    continue
                if item.is_symlink() or item.resolve().parent != ROOT or not item.is_dir():
                    raise ValueError('Unexpected candidate path')
                shutil.rmtree(item)
            print('Protected candidate active on VPS', pinned, 'review required for live release')
            publish(args, source, destination/'releases', pinned)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--image', required=True)
    parser.add_argument('--publish-debug', action='store_true')
    parser.add_argument('--publish-platform', action='store_true')
    parser.add_argument('--backfill',type=Path)
    parser.add_argument('--catalog-pin')
    args = parser.parse_args()
    if args.backfill:
        if not re.fullmatch('[a-f0-9]{64}', args.catalog_pin or ''):
            raise ValueError('A pinned platform catalog is required')
        ROOT = ROOT/('replay-'+args.catalog_pin[:16])
    run(args)
