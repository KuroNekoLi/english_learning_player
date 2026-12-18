import json
from hashlib import sha256
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase

from worker_input import load_batch

def dig(data):
    return sha256(data).hexdigest()

class WorkerBatchTests(TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.bundle = self.root/'export'
        self.bundle.mkdir()
        self.receipt = {"engine":"ELP Dart VM","status":"PASSED","validation_scope":"native document validation only"}
        files = {}
        for slot, name in [('media','a.m4a'),('subtitle','clip.srt'),('learning_content','clip.learning.json')]:
            content = slot.encode()
            (self.bundle/name).write_bytes(content)
            files[slot] = {"path":name,"sha256":dig(content),"size":len(content)}
            self.receipt[slot+'_sha256'] = dig(content)
        self.source = {
            "sourceKind":"youtube","sourceId":"NMHXDRtTRoM",
            "sourceUrl":"https://www.youtube.com/watch?v=NMHXDRtTRoM",
            "publisher":"Bloomberg Television","title":"Test source","materialId":"mat-1","releaseId":"r-1",
            "artifacts":files,"nativeValidation":self.receipt,
        }
        self.batch = {"schema":"elp.newsroom-worker-batch/1","scope":"local-preview","sources":[self.source]}
        self.index = self.bundle/'batch.json'

    def load(self):
        raw = json.dumps(self.batch).encode()
        self.index.write_bytes(raw)
        return load_batch(self.index, dig(raw))

    def test_verified_paths_and_provenance(self):
        item = self.load()['mat-1']
        self.assertEqual(item['media'],self.bundle/'a.m4a')
        self.assertEqual(item['video'],'NMHXDRtTRoM')
        self.assertEqual(item['release'],'r-1')
        self.assertEqual(item['hashes']['subtitle'],dig(b'subtitle'))

    def test_unexpected_index_digest_rejected(self):
        self.load()
        with self.assertRaisesRegex(ValueError,'batch SHA'):
            load_batch(self.index, '0'*64)

    def test_bad_artifact_bytes_rejected(self):
        (self.bundle/'clip.srt').write_bytes(b'something else')
        with self.assertRaisesRegex(ValueError,'subtitle.*integrity'):
            self.load()

    def test_bad_receipt_binding_rejected(self):
        self.receipt['subtitle_sha256'] = '0'*64
        with self.assertRaisesRegex(ValueError,'native.*subtitle'):
            self.load()

    def test_fixture_is_not_native_validation(self):
        self.receipt['validation_scope'] = 'portable-kit-fixture'
        with self.assertRaisesRegex(ValueError,'native'):
            self.load()

    def test_artifact_cannot_escape_batch(self):
        self.source['artifacts']['media']['path'] = '../a.m4a'
        with self.assertRaisesRegex(ValueError,'media.*path'):
            self.load()

    def test_bad_input_scope_and_video_identity(self):
        self.batch['scope'] = 'platform'
        with self.assertRaisesRegex(ValueError,'local-preview'):
            self.load()
        self.batch['scope'] = 'local-preview'
        self.source['sourceUrl'] = 'https://youtu.be/ooooooooooo'
        with self.assertRaisesRegex(ValueError,'source identity'):
            self.load()

    def test_duplicate_material_rejected(self):
        self.batch['sources'].append(dict(self.source, releaseId='r-2'))
        with self.assertRaisesRegex(ValueError,'Duplicate material'):
            self.load()
