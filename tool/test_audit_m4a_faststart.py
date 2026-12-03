import struct
import tempfile
import unittest
from pathlib import Path
from audit_m4a_faststart import audit, classify


def atom(kind, payload=b"12345678"):
    return struct.pack(">I4s", 8 + len(payload), kind) + payload


class FastStartAuditTest(unittest.TestCase):
    def test_order_and_truncation_without_writes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            front = root / "front.m4a"
            tail = root / "tail.MP4"
            bad = root / "bad.m4a"
            front.write_bytes(atom(b"ftyp") + atom(b"moov") + atom(b"mdat"))
            tail.write_bytes(atom(b"ftyp") + atom(b"mdat") + atom(b"moov"))
            bad.write_bytes(struct.pack(">I4s", 99, b"moov"))
            before = front.read_bytes()
            self.assertEqual(classify(front), "faststart")
            self.assertEqual(classify(tail), "tail_moov")
            self.assertEqual(classify(bad), "invalid_container")
            self.assertEqual(dict(audit(root)), {
                "faststart": 1, "tail_moov": 1, "invalid_container": 1,
            })
            self.assertEqual(front.read_bytes(), before)

    def test_extended_atom_and_symlink(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            f = root / "fixture.m4a"
            f.write_bytes(struct.pack(">I4sQ", 1, b"moov", 24) + b"12345678" + atom(b"mdat"))
            self.assertEqual(classify(f), "faststart")
            link = root / "link.m4a"
            link.symlink_to(f)
            self.assertEqual(classify(link), "not_regular")


if __name__ == "__main__":
    unittest.main()
