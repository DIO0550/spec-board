"""試作 CLI の比較条件・変更範囲・後片付けを実際の Git リポジトリで確認する。"""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


CLI = Path(__file__).resolve().with_name("arena.py")
LITERAL = "two words; $HOME *"
PROBE = """
import json, subprocess, sys
from pathlib import Path

def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()

value = Path("value").read_text().strip()
print(json.dumps([value, git("rev-parse", "HEAD"), git("rev-parse", "--show-toplevel"), sys.argv[1]]))
print("checked " + value, file=sys.stderr)
sys.exit(7 if value == "fail" else 0)
"""


def patch(value, path="value"):
    """基準の1行を差し替える統一差分を作る。"""
    return f"--- a/{path}\n+++ b/{path}\n@@ -1 +1 @@\n-base\n+{value}\n"


class ArenaTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
        self.env["HOME"] = str(self.root)
        self.git("init", "-q")
        for path in ("value", "protected"):
            (self.repo / path).write_text("base\n")
        self.git("add", "value", "protected")
        self.git("-c", "user.name=test", "-c", "user.email=test@example.org", "commit", "-qm", "base")
        self.sha = self.git("rev-parse", "HEAD").strip()
        self.trees = self.git("worktree", "list", "--porcelain")

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo, env=self.env, text=True)

    def run_cli(self, patches, env=None):
        files = []
        for index, content in enumerate(patches):
            path = self.root / f"attempt {index}.patch"
            path.write_text(content)
            files.append(str(path))
        args = [sys.executable, str(CLI), "--allow", "value", "--allow", "renamed", *files,
                "--", sys.executable, "-c", PROBE, LITERAL]
        return subprocess.run(args, cwd=self.repo, env=env or self.env, text=True, capture_output=True, timeout=30)

    def results(self, process, expected=0):
        self.assertEqual(process.returncode, expected, process.stderr)
        self.assertTrue(process.stdout.strip(), "候補別の出力がない")
        return json.loads(process.stdout)

    def test_one_candidate_is_rejected(self):
        self.assertEqual(self.run_cli([patch("a")]).returncode, 2)

    def test_four_candidates_are_rejected(self):
        self.assertEqual(self.run_cli([patch(v) for v in "abcd"]).returncode, 2)

    def test_two_candidates_share_a_commit_but_have_distinct_worktrees(self):
        rows = self.results(self.run_cli([patch("a"), patch("b")]))
        self.assertEqual([row["status"] for row in rows], ["checked", "checked"])
        self.assertEqual([row["returncode"] for row in rows], [0, 0])
        probes = [json.loads(row["stdout"]) for row in rows]
        self.assertEqual([(v, sha, arg) for v, sha, _, arg in probes], [(v, self.sha, LITERAL) for v in "ab"])
        roots = {Path(probe[2]) for probe in probes}
        self.assertEqual(len(roots), 2)
        self.assertNotIn(self.repo, roots)
        for root in roots:
            self.assertFalse(root.exists())
        self.assertEqual(self.git("worktree", "list", "--porcelain"), self.trees)

    def test_three_candidates_are_checked(self):
        rows = self.results(self.run_cli([patch(v) for v in "abc"]))
        self.assertEqual([row["stderr"] for row in rows], [f"checked {v}\n" for v in "abc"])

    def assert_rejected(self, candidate):
        rows = self.results(self.run_cli([candidate, patch("ok")]), 1)
        self.assertEqual([row["status"] for row in rows], ["rejected", "checked"])
        self.assertNotIn("checked ", rows[0].get("stderr", ""))
        self.assertEqual(rows[1]["returncode"], 0)
        self.assertEqual(self.git("worktree", "list", "--porcelain"), self.trees)

    def test_patch_without_matching_context_is_rejected(self):
        self.assert_rejected(patch("a").replace("-base", "-missing"))

    def test_disallowed_file_among_allowed_changes_rejects_the_whole_candidate(self):
        self.assert_rejected(patch("a") + patch("a", "protected"))

    def test_renaming_a_protected_file_into_an_allowed_path_is_rejected(self):
        self.assert_rejected("diff --git a/protected b/renamed\nsimilarity index 100%\n"
                             "rename from protected\nrename to renamed\n")

    def test_failed_check_does_not_prevent_the_next_check(self):
        rows = self.results(self.run_cli([patch("fail"), patch("ok")]), 1)
        self.assertEqual([row["returncode"] for row in rows], [7, 0])
        self.assertEqual([row["stderr"] for row in rows], ["checked fail\n", "checked ok\n"])
        self.assertEqual(self.git("worktree", "list", "--porcelain"), self.trees)

    def test_parent_index_local_edits_and_unrelated_worktree_survive(self):
        other = self.root / "other"
        self.git("worktree", "add", "-q", "--detach", str(other), self.sha)
        trees = self.git("worktree", "list", "--porcelain")
        value = self.repo / "value"
        value.write_text("staged\n")
        self.git("add", "value")
        value.write_text("local\n")
        env = dict(self.env, GIT_DIR=str(self.repo / ".git"), GIT_WORK_TREE=str(self.repo),
                   GIT_INDEX_FILE=str(self.repo / ".git/index"))
        rows = self.results(self.run_cli([patch("a"), patch("b")], env))
        self.assertEqual([json.loads(row["stdout"])[0] for row in rows], ["a", "b"])
        self.assertEqual(self.git("show", ":value"), "staged\n")
        self.assertEqual(value.read_text(), "local\n")
        self.assertEqual((other / "value").read_text(), "base\n")
        self.assertEqual(self.git("worktree", "list", "--porcelain"), trees)

    def test_unchanged_patch_is_rejected(self):
        self.assert_rejected(patch("base"))

    def test_failed_post_checkout_leaves_no_worktrees(self):
        self.git("config", "--local", "core.hooksPath", str(self.root))
        hook = self.root / "post-checkout"
        hook.write_text("#!/bin/sh\nexit 1\n")
        hook.chmod(0o755)
        rows = self.results(self.run_cli([patch("a"), patch("b")]), 1)
        self.assertEqual([row["status"] for row in rows], ["rejected", "rejected"])
        self.assertEqual(self.git("worktree", "list", "--porcelain"), self.trees)
