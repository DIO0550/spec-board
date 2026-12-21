"""SpecBoard への段階導入で既存診断を許容する範囲を確かめる。"""
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location("check_added", Path(__file__).parents[1] / "check-added.py")
check = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(check)


class AddedDiagnostics(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.base = Path(work.name)
        self.head = self.base / "head"
        self.head.mkdir()
        (self.base / "x.ts").write_text("bad()\n")
        (self.head / "x.ts").write_text("\nbad()\nbad()\nother()\n")

    def changes(self, lines):
        results = [["x.ts:1:2: violation"], lines]
        with patch.object(check, "ROOT", self.head), patch.object(check, "diagnostics", side_effect=results):
            return list(check.additions("syntax", self.base))

    def test_move_does_not_create_debt(self):
        self.assertEqual(self.changes(["x.ts:2:3: violation"]), [])

    def test_duplicates_count(self):
        extra = "x.ts:3:2: violation"
        self.assertEqual(self.changes(["x.ts:2:2: violation", extra]), [extra])

    def test_replacement_is_not_grandfathered(self):
        other = "x.ts:4:2: violation"
        self.assertEqual(self.changes([other]), [other])

    def test_detector_failure_is_not_clean(self):
        with patch.object(check.subprocess, "run") as run:
            run.return_value = check.subprocess.CompletedProcess([], 2, "", "failure")
            with self.assertRaises(ValueError):
                check.diagnostics("syntax", self.head)
