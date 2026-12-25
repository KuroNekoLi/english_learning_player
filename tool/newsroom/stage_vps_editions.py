"""Generate private Newsroom candidates from the VPS Coordinator's committed publications."""
from datetime import datetime, time, timedelta
from hashlib import sha256
import argparse
import json
from pathlib import Path
import sqlite3
import subprocess
from tempfile import TemporaryDirectory

from daily import TAIPEI, stamp
from export_coordinator import export_list
from sources import write
from worker_input import LIMITS, SHA256

QUERY = """
SELECT p.*, j.title, j.workflow_id, j.job_key, j.checkpoint_json,
       q.payload_json AS quality, q.receipt_sha256 AS quality_sha256
FROM coordinator_publications p
JOIN coordinator_jobs j ON j.job_id=p.job_id
JOIN coordinator_quality_receipts q ON q.receipt_id=p.quality_receipt_id AND q.job_id=p.job_id
WHERE p.state='COMPLETED' AND j.status='COMPLETED' AND p.updated_at_ms>=?
ORDER BY p.updated_at_ms DESC, p.publication_generation DESC
"""


def publication_time(row):
    return datetime.fromtimestamp(row['updated_at_ms'] / 1000, TAIPEI)


def check_scope(row, project, catalog):
    receipt = json.loads(row['receipt_json'])
    target = json.loads(row['target_json'])
    if target.get('project') != project:
        return False
    if catalog is not None:
        record = catalog.get(target['material_id'])
        if record is None:
            return False
        hashes = json.loads(row['checkpoint_json']).get('hashes') or {}
        # Publication can canonicalize the Learning Kit. The spoken recording
        # and subtitle bytes must still match the catalog, and the native receipt
        # independently authenticates the older Kit used to re-edit this issue.
        if any(hashes.get(slot) != record['hashes'][slot] for slot in ('media', 'subtitle')):
            return False
    elif receipt.get('catalog_scope') != 'platform':
        return False
    if (receipt.get('publication_id') != row['publication_id'] or
            receipt.get('publication_generation') != row['publication_generation'] or
            receipt.get('manifest_hash') != row['manifest_hash'] or
            receipt.get('quality_receipt_id') != row['quality_receipt_id']):
        raise ValueError('Publication receipt binding failed')
    return True


def _quality_receipt_id(quality, key, evidence_key, required=True):
    value = quality.get(key)
    if isinstance(value, str) and value:
        return value
    if quality.get('source') == 'recovery-explicit-v3-verified':
        evidence = quality.get('evidence')
        if isinstance(evidence, dict):
            nested = evidence.get(evidence_key)
            if isinstance(nested, str) and nested:
                return nested
    if required:
        raise ValueError(f'Missing {key}')
    return None


def capture(db, row, source_blobs):
    kind = row['workflow_id']
    checkpoint = json.loads(row['checkpoint_json'])
    target = {**json.loads(row['target_json']), "catalog_scope": "platform"}
    key = target['material_id']
    quality = json.loads(row['quality'])
    pins = checkpoint.get('hashes') or {}
    hashes = {slot: pins.get(slot) for slot in LIMITS}
    if not all(isinstance(value, str) for value in hashes.values()):
        raise ValueError('Missing bound artifact identities')
    job = {'job_id': row['job_id'], 'title': row['title'], 'checkpoint': checkpoint}
    native = None
    if kind == 'bbc-pipeline-v1':
        if key.startswith('bbc_'):
            job['video_id'] = key[4:]
        elif checkpoint.get('source_type') == 'original' and key.startswith('orig_'):
            job['original_job_key'] = row['job_key']
        else:
            raise ValueError('Unrecognized pipeline source')
        native_id = _quality_receipt_id(quality, 'native_validation_receipt_id', 'native_validation')
        native = db.execute(
            "SELECT * FROM coordinator_quality_receipts WHERE receipt_id=? AND job_id=?",
            (native_id, row['job_id']),
        ).fetchone()
        if native is None:
            raise ValueError('Missing bound native verification')
    elif kind in ('original-content-v1', 'authentic-content-v1'):
        identity = checkpoint['content_identity']
        expected = 'ai_generated' if kind == 'original-content-v1' else 'authentic'
        if identity.get('productionType') != expected or not identity.get('sourceId'):
            raise ValueError('Unified source identity is incomplete')
        job['content_identity'] = {
            'productionType': expected, 'sourceId': identity['sourceId'],
            'ref': {'scope': 'platform', 'ownerId': target['uid'], 'materialId': key,
                    'releaseId': row['manifest_hash']},
        }
    else:
        raise ValueError('Shared publication has no verified source adapter')
    artifacts = {}
    for slot, digest in hashes.items():
        if not SHA256.fullmatch(digest):
            raise ValueError('Invalid artifact digest')
        path = source_blobs / digest[:2] / digest
        if path.is_symlink() or path.resolve() != path or not path.is_file():
            raise ValueError('Source artifact missing or moved')
        size = path.stat().st_size
        if not 0 < size <= LIMITS[slot]:
            raise ValueError('Source artifact size exceeds limit')
        artifacts[slot] = {'sha256': digest, 'size_bytes': size}

    snapshot = {
        'workPackage': {
            'job': job,
            'publication': {'job_id': row['job_id'], 'manifest_hash': row['manifest_hash'],
                            'reconciliation_required': False},
            'target': target, 'quality_receipt': {'payload': quality,
                                               'receipt_sha256': row['quality_sha256']},
            'artifacts': artifacts,
        },
    }
    if native is not None:
        snapshot['nativeReceipt'] = {
            'receipt_id': native['receipt_id'], 'job_id': native['job_id'],
            'stage': native['stage'], 'receipt_type': native['receipt_type'],
            'dependency_hash': native['dependency_hash'],
            'payload': json.loads(native['payload_json']),
            'receipt_sha256': native['receipt_sha256'],
        }
        if 'original_job_key' in job:
            review_id = _quality_receipt_id(quality, 'subtitle_review_receipt_id', 'subtitle_review')
            review = db.execute(
                'SELECT * FROM coordinator_quality_receipts WHERE receipt_id=? AND job_id=?',
                (review_id, row['job_id'])).fetchone()
            if not review:
                raise ValueError('Missing original script review')
            snapshot['scriptReview'] = {k:review[k] for k in
                ('job_id','stage','receipt_id','receipt_type','receipt_sha256')}
            snapshot['scriptReview']['payload'] = json.loads(review['payload_json'])
        media_id = _quality_receipt_id(quality, 'media_validation_receipt_id', 'media_validation', required=False)
        if media_id and "media_sha256" not in snapshot["nativeReceipt"]["payload"]:
            media = db.execute(
                "SELECT * FROM coordinator_quality_receipts WHERE receipt_id=? AND job_id=?",
                (media_id, row["job_id"])).fetchone()
            if media:
                snapshot["mediaReceipt"] = {k: media[k] for k in
                    ("job_id","stage","receipt_id","receipt_type","receipt_sha256")}
                snapshot["mediaReceipt"]["payload"] = json.loads(media["payload_json"])
    return snapshot



def read_catalog(path, expected_pin, cutoff, now):
    if not path and not expected_pin:
        return None
    if not path or not expected_pin or not SHA256.fullmatch(expected_pin):
        raise ValueError('Provide pinned retained catalog metadata')
    raw = path.read_bytes()
    if len(raw) > 512 * 1024 or sha256(raw).hexdigest() != expected_pin:
        raise ValueError('Catalog evidence pin mismatch')
    evidence = json.loads(raw)
    if (evidence['scope'] != 'platform' or
            datetime.fromisoformat(stamp(evidence['cutoff'])) != cutoff):
        raise ValueError('Catalog evidence belongs to another window')
    records = {}
    for row in evidence['materials']:
        issued = datetime.fromisoformat(stamp(row['publishedAt']))
        if (row['materialId'] in records or
                not cutoff <= issued <= now or set(row['hashes']) != set(LIMITS) or
                not all(SHA256.fullmatch(d) for d in row['hashes'].values())):
            raise ValueError('Invalid retained material reference')
        records[row['materialId']] = row
    return records


def stage_group(args, db, group, date, skipped):
    # Bisect failed batches down to one source. Successful groups retain
    # cross-story pairing. Never manufacture a missing validation receipt.
    try:
        with TemporaryDirectory(dir=args.output, prefix='.input-') as tmp:
            private = Path(tmp)
            captures, owners = [], set()
            for row in group:
                snapshot = capture(db, row, args.artifacts.resolve())
                name = private/f'{len(captures)}.json'
                write(name, snapshot)
                captures.append((name, sha256(name.read_bytes()).hexdigest()))
                owners.add(json.loads(row['target_json'])['uid'])
            if len(owners) != 1:
                raise ValueError('Mixed publisher identities require separate batches')
            batch = private/'batch'
            pin = export_list(captures, args.artifacts.resolve(), batch, owners.pop(),
                              catalog_scope="platform", sharded=True)
            issued = datetime.combine(date, time(0), tzinfo=TAIPEI).isoformat()
            subprocess.run([args.python, '-B', str(Path(__file__).with_name('worker.py')),
                            '--strict-batch', '--worker-batch', str(batch/'batch.json'), '--batch-sha256', pin,
                            '--issued-at', issued, '--limit', '20', '--cache', str(args.cache),
                            '--output', str(args.output/'releases')], check=True)
    except (ValueError, KeyError, TypeError, IndexError, subprocess.CalledProcessError) as error:
        if len(group) == 1:
            skipped[group[0]['publication_id']] = type(error).__name__ + ': ' + str(error)[:180]
            print('HELD publication', group[0]['publication_id'], type(error).__name__)
            return
        mid = len(group)//2
        stage_group(args, db, group[:mid], date, skipped)
        stage_group(args, db, group[mid:], date, skipped)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--database', type=Path, required=True)
    parser.add_argument('--artifacts', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--project', required=True)
    parser.add_argument('--as-of', help='Optional timezone-aware edition clock for replay')
    parser.add_argument('--retained-catalog', type=Path)
    parser.add_argument('--catalog-pin')
    parser.add_argument('--cache', type=Path, required=True)
    parser.add_argument('--python', default='python3')
    args = parser.parse_args()
    args.output.mkdir(exist_ok=True, parents=True)
    now = datetime.fromisoformat(stamp(args.as_of)) if args.as_of else datetime.now(TAIPEI)
    cutoff = datetime.combine(now.date() - timedelta(days=2), time(), tzinfo=TAIPEI)
    catalog = read_catalog(args.retained_catalog, args.catalog_pin, cutoff, now)
    resolved = args.database.resolve()
    if not resolved.is_file():
        raise ValueError('Missing Coordinator database')
    db = sqlite3.connect(resolved.as_uri()+'?mode=ro', uri=True)
    db.row_factory = sqlite3.Row
    today = {}
    skipped = {}
    seen = set()
    with db:
        db.execute('BEGIN')
        for row in db.execute(QUERY, (int(cutoff.timestamp()*1000),)):
            if publication_time(row) > now or not check_scope(row, args.project, catalog):
                continue
            target = json.loads(row['target_json'])
            material = target['material_id']
            if material in seen:
                continue
            seen.add(material)
            if catalog is not None:
                issued = datetime.fromisoformat(stamp(catalog[material]['publishedAt']))
            else:
                source_time = json.loads(row['checkpoint_json']).get('published_at')
                issued = (datetime.fromisoformat(stamp(source_time))
                          if source_time else publication_time(row))
                # Newly published lessons may use historical source footage.
                # Keep them discoverable by actual platform publication day.
                if issued < cutoff:
                    issued = publication_time(row)
            if not cutoff <= issued <= now:
                continue
            date = issued.date()
            today.setdefault(date, []).append(row)
        db.commit()
        for date, group in sorted(today.items()):
            for start in range(0, len(group), 20):
                stage_group(args, db, group[start:start+20], date, skipped)
    write(args.output/'inventory.json',
          {'candidateCount': len(seen), 'dates': [day.isoformat() for day in sorted(today)],
           'missingFromCoordinator': sorted(set(catalog or {}) - seen),
           'skipped': skipped, 'scope': 'local-preview', 'status': 'HOLD'})
    print('VPS protected candidates', len(seen), 'days', len(today), 'skipped', len(skipped))


if __name__ == '__main__':
    main()
