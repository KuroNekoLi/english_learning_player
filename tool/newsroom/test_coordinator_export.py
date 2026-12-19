from copy import deepcopy
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase

from export_coordinator import export_package, canonical_sha
from worker_input import load_batch
from sources import digest, write

class CoordinatorExportTests(TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.blobs = self.root/"blobs"
        self.blobs.mkdir()
        self.out = self.root/"batch"
        self.out.mkdir()
        roles = ("subtitle","media","learning_content")
        self.hashes = {role:digest(role.encode()) for role in roles}
        for role, sha in self.hashes.items():
            (self.blobs/sha).write_bytes(role.encode())
        self.job = {"job_id":"job-1","title":"Test material","checkpoint":{"hashes":self.hashes,"source_channel_name":"Station"}}
        native = {"engine":"ELP Dart VM","status":"PASSED","native_manifest_sha256":"a"*64}
        native.update({role+"_sha256":sha for role,sha in self.hashes.items()})
        self.native = {"job_id":"job-1","stage":"NATIVE_VALIDATION","receipt_type":"native_validation",
                       "receipt_id":"native-test","payload":native,"receipt_sha256":canonical_sha(native),
                       "dependency_hash":canonical_sha(self.hashes)}
        quality = {"quality_review_status":"PASSED","quality_gate":{
            "subtitle_reviewed":True,"learning_reviewed":True,"content_validation":True,"native_validation":True},
            "manifest_hash":"a"*64,"native_validation_receipt_id":"native-test"}
        quality.update({role+"_sha256":sha for role,sha in self.hashes.items()})
        self.snapshot = {
            "workPackage":{"job":dict(self.job,video_id="NMHXDRtTRoM"),
              "publication":{"job_id":"job-1","manifest_hash":"a"*64,"reconciliation_required":False},
              "target":{"material_id":"bbc_NMHXDRtTRoM","uid":"owner-1"},
              "artifacts":{k:{"sha256":v,"size_bytes":len(k)} for k,v in self.hashes.items()},
              "quality_receipt":{"receipt_id":"quality-test","receipt_sha256":canonical_sha(quality),"payload":quality}},
            "nativeReceipt":self.native}

    def test_bbc_package_produces_worker_input(self):
        row = export_package(self.snapshot,self.blobs,self.out,"owner-1")
        path = self.out/"batch.json"
        write(path,{"schema":"elp.newsroom-worker-batch/1","scope":"local-preview","sources":[row]})
        src = load_batch(path,digest(path.read_bytes()))["bbc_NMHXDRtTRoM"]
        self.assertEqual(src["hashes"],self.hashes)
        self.assertNotIn("owner-1",path.read_text())

    def test_unified_original_package(self):
        pkg = self.snapshot['workPackage']
        pkg['target']["material_id"]="content_example"
        pkg['job'].pop('video_id')
        pkg['job']['content_identity']={"productionType":"ai_generated","sourceId":"topic",
            "ref":{"scope":"private","ownerId":"owner-1","materialId":"content_example","releaseId":"original-1"}}
        pkg['quality_receipt']={k:self.native[k] for k in ('receipt_id','receipt_sha256','payload')}
        self.assertEqual(export_package(self.snapshot,self.blobs,self.out,"owner-1")["sourceKind"],"original")

    def test_authentic_uses_exact_candidate_citation(self):
        pkg = self.snapshot['workPackage']
        pkg['target']["material_id"]="content_example"
        pkg['job'].pop('video_id')
        pkg['job']['content_identity']={"productionType":"authentic","sourceId":"example",
            "ref":{"scope":"private","ownerId":"owner-1","materialId":"content_example","releaseId":"source-1"}}
        pkg['job']['checkpoint']['source_candidate']={"sourceUrl":"https://example.org/story"}
        pkg['quality_receipt']={k:self.native[k] for k in ('receipt_id','receipt_sha256','payload')}
        item = export_package(self.snapshot,self.blobs,self.out,"owner-1")
        self.assertEqual(item["sourceUrl"],"https://example.org/story")
        self.assertEqual(item["publisher"],"example")

    def test_wrong_owner_or_receipt_fails_before_copy(self):
        with self.assertRaisesRegex(ValueError,'scope'):
            export_package(self.snapshot,self.blobs,self.out,"owner-2")
        snapshot=deepcopy(self.snapshot)
        snapshot["nativeReceipt"]["payload"]["status"]="FAIL"
        with self.assertRaisesRegex(ValueError,'receipt digest'):
            export_package(snapshot,self.blobs,self.out,"owner-1")
        self.assertEqual(list(self.out.iterdir()),[])
