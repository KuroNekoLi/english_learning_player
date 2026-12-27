import pathlib
import tempfile
import unittest

from architecture_strict_audit import audit_repo


def _clean_snapshot() -> dict:
    return {
        "counts": {"scc": 0},
        "layer_candidates": [
            {
                "rule": "view_infrastructure_import",
                "file": "lib/main_native.dart",
                "line": 1,
                "target": "lib/core/firebase/firebase_endpoint.dart",
            }
        ],
    }


def _seed_clean_repo(root: pathlib.Path) -> None:
    audio = root / "lib/core/audio/just_audio_player_port.dart"
    audio.parent.mkdir(parents=True, exist_ok=True)
    audio.write_text("import 'package:just_audio/just_audio.dart';\nfinal p = AudioPlayer();\n", encoding="utf-8")

    index = root / "firebase-functions/index.cjs"
    index.parent.mkdir(parents=True, exist_ok=True)
    index.write_text("const ok = require('./src/ok.cjs');\nexports.ok = ok;\n", encoding="utf-8")
    src = root / "firebase-functions/src/ok.cjs"
    src.parent.mkdir(parents=True, exist_ok=True)
    src.write_text("module.exports = () => {};\n", encoding="utf-8")


class ArchitectureStrictAuditTest(unittest.TestCase):
    def test_clean_repo_passes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _seed_clean_repo(root)
            report = audit_repo(root, _clean_snapshot())
            self.assertEqual(report["status"], "PASS", report["violations"])

    def test_detects_client_violations(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _seed_clean_repo(root)
            retired = root / "lib/features/sync/data/sqlite_sync_delta_store.dart"
            retired.parent.mkdir(parents=True, exist_ok=True)
            retired.write_text("// retired\n", encoding="utf-8")
            bad_audio = root / "lib/features/player/bad.dart"
            bad_audio.parent.mkdir(parents=True, exist_ok=True)
            bad_audio.write_text(
                "import 'package:just_audio/just_audio.dart';\nfinal a = AudioPlayer();\n",
                encoding="utf-8",
            )
            bad_snapshot = {
                "counts": {"scc": 1},
                "layer_candidates": [
                    {"rule": "core_to_feature", "file": "lib/core/x.dart", "line": 1, "target": "lib/features/y.dart"},
                    {"rule": "repository_dependency_same_feature", "file": "a.dart", "line": 1, "target": "b.dart"},
                    {"rule": "view_infrastructure_import", "file": "lib/features/x_page.dart", "line": 2, "target": "lib/core/db/local_database.dart"},
                ],
            }
            report = audit_repo(root, bad_snapshot)
            rules = {v["rule"] for v in report["violations"]}
            self.assertEqual(report["status"], "FAIL")
            self.assertIn("client_scc_nonzero", rules)
            self.assertIn("client_core_to_feature", rules)
            self.assertIn("client_repository_dependency_same_feature", rules)
            self.assertIn("client_view_imports_core_db", rules)
            self.assertIn("retired_client_sync_file", rules)
            self.assertIn("just_audio_outside_port", rules)
            self.assertIn("audio_player_outside_port", rules)

    def test_detects_cloud_functions_violations(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _seed_clean_repo(root)
            (root / "firebase-functions/foo.test.cjs").write_text("", encoding="utf-8")
            (root / "firebase-functions/sync-delta.cjs").write_text("", encoding="utf-8")
            (root / "firebase-functions/src/escape.cjs").write_text(
                "const x = require('../../tool/secret.cjs');\n", encoding="utf-8"
            )
            (root / "firebase-functions/index.cjs").write_text(
                "\n".join(["// line"] * 151) + "\n", encoding="utf-8"
            )
            report = audit_repo(root, _clean_snapshot())
            rules = {v["rule"] for v in report["violations"]}
            self.assertEqual(report["status"], "FAIL")
            self.assertIn("functions_misplaced_test", rules)
            self.assertIn("retired_functions_sync_file", rules)
            self.assertIn("functions_escaping_require", rules)
            self.assertIn("functions_index_too_large", rules)


if __name__ == "__main__":
    unittest.main()
