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

    def test_split_receipts_require_same_job_full_decode_and_bound_report(self):
        payload = self.native['payload']
        del payload['media_sha256'],payload['native_manifest_sha256']
        payload['report'] = {'sha256':self.hashes['learning_content'],
            'source':{'originalBytesHash':self.hashes['subtitle']}}
        self.native['receipt_sha256'] = canonical_sha(payload)
        quality = self.snapshot['workPackage']['quality_receipt']
        quality['payload']['media_validation_receipt_id'] = 'media-1'
        quality['receipt_sha256'] = canonical_sha(quality['payload'])
        media = {'ok':True,'full_decode':True,'media_sha256':self.hashes['media']}
        self.snapshot['mediaReceipt'] = dict(receipt_id='media-1',job_id='job-1',
            stage='DOWNLOAD',receipt_type='media_validation',payload=media,receipt_sha256=canonical_sha(media))
        from export_coordinator import bound_native
        result = bound_native(self.snapshot,self.hashes)
        self.assertEqual(result['report_digest'],canonical_sha(payload['report']))
        for key,value in [('job_id','other'),('receipt_id','other'),('receipt_sha256','0'*64)]:
            bad = deepcopy(self.snapshot)
            bad['mediaReceipt'][key] = value
            with self.assertRaises(ValueError):
                bound_native(bad,self.hashes)
        media['full_decode'] = False
        self.snapshot['mediaReceipt']['receipt_sha256'] = canonical_sha(media)
        with self.assertRaises(ValueError):
            bound_native(self.snapshot,self.hashes)

    def test_legacy_podcast_binds_reviewed_audio_and_script_before_export(self):
        pkg = self.snapshot["workPackage"]
        job = pkg["job"]
        job.pop("video_id")
        script = "c"*64
        key = "orig_" + script[:16]
        pkg["target"]["material_id"] = key
        job["original_job_key"] = "orig-" + script
        job["checkpoint"].update(source_type="original",original={
            "script_sha256":script,"material_id":key,"media_sha256":"e"*64,
            "rights":{"script":"original","voice_license":"licensed"}})
        q = pkg["quality_receipt"]
        q["payload"]["quality_gate"]["media_decoded"] = True
        q["payload"]["subtitle_review_receipt_id"] = "review"
        q["receipt_sha256"] = canonical_sha(q["payload"])
        payload = dict(decision="SEMANTIC_ACCEPTED", script_sha256=script,
                       subtitle_sha256=self.hashes["subtitle"],media_sha256=self.hashes["media"])
        self.snapshot["scriptReview"] = dict(job_id="job-1",receipt_id="review",stage="SUBTITLE_REVIEW",
            receipt_type="subtitle_review",payload=payload,receipt_sha256=canonical_sha(payload))
        for field in ("script_sha256","media_sha256","subtitle_sha256","decision"):
            bad = deepcopy(self.snapshot)
            review = bad["scriptReview"]
            review["payload"][field]="0"*64
            review["receipt_sha256"]=canonical_sha(review["payload"])
            with self.assertRaisesRegex(ValueError,"script review"):
                export_package(bad,self.blobs,self.out,"owner-1")
        row = export_package(self.snapshot,self.blobs,self.out,"owner-1")
        self.assertEqual((row["sourceKind"],row["sourceId"],row["sourceUrl"]),("original",key,""))

    def test_recovery_explicit_v3_verified_receipt_binds_native_and_manifest(self):
        from export_coordinator import bound_native
        snap = deepcopy(self.snapshot)
        q = snap["workPackage"]["quality_receipt"]
        q["payload"] = {
            "schema_version": 1,
            "source": "recovery-explicit-v3-verified",
            "quality_review_status": "PASSED",
            "quality_gate": {
                "media_decoded": True,
                "subtitle_reviewed": True,
                "learning_reviewed": True,
                "content_validation": True,
                "native_validation": True,
                "local_publication": True,
            },
            "evidence": {
                "media_validation": "media-1",
                "native_validation": "native-test",
            },
            "manifest_hash": "a" * 64,
        }
        q["receipt_sha256"] = canonical_sha(q["payload"])
        payload = bound_native(snap, self.hashes)
        self.assertEqual(payload["status"], "PASSED")

        bad_manifest = deepcopy(snap)
        bad_manifest["workPackage"]["publication"]["manifest_hash"] = "b" * 64
        with self.assertRaisesRegex(ValueError, "stale or incomplete"):
            bound_native(bad_manifest, self.hashes)

        bad_native = deepcopy(snap)
        bad_native["nativeReceipt"]["receipt_id"] = "other-native"
        with self.assertRaisesRegex(ValueError, "native receipt binding"):
            bound_native(bad_native, self.hashes)

        bad_dep = deepcopy(snap)
        bad_dep["nativeReceipt"]["dependency_hash"] = "0" * 64
        with self.assertRaisesRegex(ValueError, "native receipt binding"):
            bound_native(bad_dep, self.hashes)

    def test_original_script_review_links_pass_through_to_load_batch(self):
        import json
        script_obj = {
            "schema": "elp.muse-original-script/1",
            "reviewLinks": [
                {
                    "sourceMaterialId": "bbc_PlCKFy9U2BA",
                    "sourceAudioSha256": "1" * 64,
                    "sourceSubtitleSha256": "2" * 64,
                    "sourceCue": 4,
                    "targetCue": 1,
                    "term": "consumer confidence",
                    "exactSpan": "consumer confidence",
                    "senseId": "consumer_confidence.abc123",
                    "whySameUseZh": "兩者皆指消費者信心。",
                    "scenarioZh": "咖啡店討論",
                    "voiceKind": "synthetic",
                    "verified": True,
                    "availableFrom": "2026-12-25T00:00:00+08:00",
                },
                {
                    "sourceMaterialId": "bbc_bad",
                    "sourceAudioSha256": "not-a-sha",
                    "sourceSubtitleSha256": "2" * 64,
                    "sourceCue": 0,
                    "targetCue": 0,
                    "term": "bad",
                    "exactSpan": "bad",
                    "senseId": "bad",
                    "whySameUseZh": "無效雜湊應該被過濾。",
                    "scenarioZh": "測試",
                    "voiceKind": "synthetic",
                    "verified": True,
                    "availableFrom": "2026-12-25T00:00:00+08:00",
                },
            ],
        }
        script_bytes = json.dumps(script_obj, ensure_ascii=False).encode("utf-8")
        script_sha = digest(script_bytes)
        (self.blobs / script_sha).write_bytes(script_bytes)
        key = "orig_" + script_sha[:16]
        snap = deepcopy(self.snapshot)
        pkg = snap["workPackage"]
        job = pkg["job"]
        job.pop("video_id")
        pkg["target"]["material_id"] = key
        job["original_job_key"] = "orig-" + script_sha
        job["checkpoint"].update(
            source_type="original",
            original={
                "script_sha256": script_sha,
                "material_id": key,
                "media_sha256": "e" * 64,
                "rights": {"script": "original", "voice_license": "licensed"},
            },
        )
        q = pkg["quality_receipt"]
        q["payload"]["quality_gate"]["media_decoded"] = True
        q["payload"]["subtitle_review_receipt_id"] = "review"
        q["receipt_sha256"] = canonical_sha(q["payload"])
        payload = dict(
            decision="SEMANTIC_ACCEPTED",
            script_sha256=script_sha,
            subtitle_sha256=self.hashes["subtitle"],
            media_sha256=self.hashes["media"],
        )
        snap["scriptReview"] = dict(
            job_id="job-1",
            receipt_id="review",
            stage="SUBTITLE_REVIEW",
            receipt_type="subtitle_review",
            payload=payload,
            receipt_sha256=canonical_sha(payload),
        )
        row = export_package(snap, self.blobs, self.out, "owner-1")
        self.assertEqual(len(row["reviewLinks"]), 1)
        self.assertEqual(row["reviewLinks"][0]["sourceMaterialId"], "bbc_PlCKFy9U2BA")
        path = self.out / "batch.json"
        write(path, {"schema": "elp.newsroom-worker-batch/1", "scope": "local-preview", "sources": [row]})
        src = load_batch(path, digest(path.read_bytes()))[key]
        self.assertEqual(len(src["reviewLinks"]), 1)
