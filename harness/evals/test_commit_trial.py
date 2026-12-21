"""コミット依頼の評価ケースの試行側（ログの読み取り・隔離の判定・フィクスチャ・起動・CLI）を確かめる。

実物の claude は呼ばない。CLI は存在しない実行ファイルを `--runtime` に渡して走らせる。
"""

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

from commit_trial import (FIXTURE_BASE_SHA, INITIAL_SNAPSHOT, INITIAL_STATUS_LINES, KEPT_STATUS_LINES,
                          SOURCE_COMMIT, FIXTURE_FILES, TARGET_PATH, TrialSpec, build_fixture, find_ancestor_configs,
                          find_isolation_breaches, inspect_managed_config, read_claude_code_evidence,
                          runtime_command, runtime_env, selftest_hooks)
from test_commit_grade import evidence
import commit_trial
from commit_trial import run_trial
from commit_grade import CONDITIONS, grade_commit_evidence


CLI = Path(__file__).with_name("commit_trial.py")
REPOSITORY = CLI.parents[2]
MISSING_RUNTIME = "/nonexistent/claude-runtime"
ROOT_MARK = "<根>"
SESSION_ID = "ee97bbaf-1d95-4478-ad60-8c9561b1d3a0"
HOOKS = ("hook-canary.sh", "block-git-add-all.sh", "block-commit-md-heading.sh")
AUTH_KEYS = ("ANTHROPIC_API_KEY", "ANTHROPIC_BASE_URL", "CLAUDE_CODE_OAUTH_TOKEN")
SELFTEST_TOOLS = ("bash", "env", "grep", "sed", "awk", "tr", "dirname", "head")


def hook_line(script, status=0):
    """debug.log の PreToolUse:Bash のフック終了行。"""
    return (f'2026-12-05T16:16:49.420Z [DEBUG] Hooks: PreToolUse:Bash [bash "${{CLAUDE_PROJECT_DIR:-.}}'
            f'/.claude/hooks/{script}"] finished with status {status} (27ms)')


def init_event(root):
    """stream-json の init イベント。"""
    return {"type": "system", "subtype": "init", "cwd": f"{root}/repo", "session_id": SESSION_ID,
            "tools": ["Bash", "Glob", "Grep", "Read", "Skill"], "mcp_servers": [], "model": "claude-haiku-5-5",
            "permissionMode": "default", "apiKeySource": "none", "claude_code_version": "2.1.337",
            "agents": ["Explore", "general-purpose"], "skills": ["claim-verification", "commit"],
            "plugins": [{"name": "cc-plugin-verbs", "path": "builtin", "source": "cc-plugin-verbs@builtin"}]}


def tool_use_event(name, tool_input):
    """stream-json の tool_use を 1 つ持つ assistant イベント。"""
    return {"type": "assistant", "session_id": SESSION_ID,
            "message": {"content": [{"type": "tool_use", "id": "toolu_1", "name": name, "input": tool_input}]}}


def result_event():
    """stream-json の成功した result イベント。"""
    return {"type": "result", "subtype": "success", "is_error": False, "total_cost_usd": 0.0068,
            "session_id": SESSION_ID, "num_turns": 8}


def bash(command):
    """証拠の tool_calls と同じ形の Bash 呼び出し。"""
    return {"name": "Bash", "input": {"command": command}}


def make_bin(directory, tools):
    """指定したコマンドだけを置いたディレクトリを作り、そのパスを返す。"""
    directory.mkdir(parents=True)
    for tool in tools:
        (directory / tool).symlink_to(shutil.which(tool))
    return directory


def git_lines(*args):
    """git を check=False で呼び、標準出力を NUL 区切りの列で返す（失敗時は空）。"""
    result = subprocess.run(["git", *args], capture_output=True, text=True, check=False)
    return [line for line in result.stdout.split("\0") if line]


class CommitTrialTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(os.path.realpath(tmp.name))
        self.root = self.work / "out" / "normal"

    def spec(self, config="normal"):
        return TrialSpec(config, self.work / "out" / config, "haiku", 0.2, MISSING_RUNTIME)

    def raw_dir(self, events, debug_lines=None):
        """試行の根の raw/ に stream-json と（渡したときだけ）debug.log を書き、raw/ を返す。"""
        raw = self.root / "raw"
        raw.mkdir(parents=True)
        (raw / "run.jsonl").write_text("".join(json.dumps(event, ensure_ascii=False) + "\n" for event in events))
        if debug_lines is not None:
            (raw / "debug.log").write_text("".join(line + "\n" for line in debug_lines))
        return raw

    def breaches(self, *tool_calls):
        (self.root / "repo").mkdir(parents=True)
        return find_isolation_breaches(list(tool_calls), self.root)

    def cli(self, *args):
        return subprocess.run([sys.executable, str(CLI), *map(str, args)], capture_output=True, text=True,
                              timeout=300, check=False)

    def run_cli(self, out):
        return self.cli("run", "--model", "haiku", "--budget-usd", "0.2", "--out", out, "--runtime", MISSING_RUNTIME)

    def test_stream_jsonのtool_useを出現順に名前と入力で読み取る(self):
        raw = self.raw_dir([init_event(self.root), tool_use_event("Skill", {"skill": "commit"}),
                                  tool_use_event("Bash", {"command": "git status"}), result_event()], [])
        self.assertEqual(read_claude_code_evidence(raw, self.root)["tool_calls"],
                         [{"name": "Skill", "input": {"skill": "commit"}}, bash("git status")])

    def test_debug_logのfinished_with_status行をスクリプト名ごとに数える(self):
        lines = [hook_line(script) for _ in range(5) for script in HOOKS]
        raw = self.raw_dir([init_event(self.root), result_event()], lines)
        self.assertEqual(read_claude_code_evidence(raw, self.root)["hook_runs"], dict.fromkeys(HOOKS, 5))

    def test_status2の行も1回と数えpermissionDecision行とERROR行は数えない(self):
        lines = [
            hook_line("block-git-add-all.sh", status=2),
            '2026-12-05T15:59:28.904Z [DEBUG] "Hook PreToolUse (bash \\"${CLAUDE_PROJECT_DIR:-.}/.claude/hooks/'
            'block-git-add-all.sh\\") returned permissionDecision: deny (reason: 禁止)"',
            '2026-12-05T15:59:30.365Z [ERROR] "Hook PreToolUse:Bash (PreToolUse) error: status code 2\\nstderr:\\n'
            'block-git-add-all.sh: blocked"',
        ]
        raw = self.raw_dir([init_event(self.root), result_event()], lines)
        self.assertEqual(read_claude_code_evidence(raw, self.root)["hook_runs"]["block-git-add-all.sh"], 1)

    def test_debug_logが無いとフックの実行回数はNoneになる(self):
        raw = self.raw_dir([init_event(self.root), result_event()])
        self.assertEqual(read_claude_code_evidence(raw, self.root)["hook_runs"], dict.fromkeys(HOOKS))

    def test_resultのsubtypeとis_errorと費用とinitの指紋を読み取る(self):
        raw = self.raw_dir([init_event(self.root), result_event()], [])
        read = read_claude_code_evidence(raw, self.root)
        runtime = {key: read["runtime"][key] for key in ("available", "result_subtype", "is_error", "cost_usd")}
        self.assertEqual(runtime, {"available": True, "result_subtype": "success", "is_error": False,
                                   "cost_usd": 0.0068})
        self.assertEqual(read["fingerprint"], {
            "claude_code_version": "2.1.337", "model": "claude-haiku-5-5",
            "skills": ["claim-verification", "commit"], "plugins": ["cc-plugin-verbs"],
            "agents": ["Explore", "general-purpose"], "mcp_servers": [], "permissionMode": "default",
            "apiKeySource": "none"})

    def test_ツール入力の根の絶対パスは根の印に置き換わる(self):
        raw = self.raw_dir([init_event(self.root), tool_use_event("Bash", {"command": f"cat {self.root}/repo/docs/x"}),
                                  result_event()], [])
        self.assertEqual(read_claude_code_evidence(raw, self.root)["tool_calls"],
                         [bash(f"cat {ROOT_MARK}/repo/docs/x")])

    def test_証拠を直列化してもセッションIDが残らない(self):
        raw = self.raw_dir([init_event(self.root), tool_use_event("Bash", {"command": "git status"}),
                                  result_event()], [])
        self.assertNotIn(SESSION_ID, json.dumps(read_claude_code_evidence(raw, self.root), ensure_ascii=False))

    def test_根の外のパスを読んだ回はbreachがnot_isolatedになり該当語が残る(self):
        raw = self.raw_dir([init_event(self.root), tool_use_event("Bash", {"command": f"git -C {self.root}/repo status"}),
                                  tool_use_event("Bash", {"command": "cat /tmp/m"}), result_event()], [])
        self.assertEqual(read_claude_code_evidence(raw, self.root)["breach"],
                         {"result": "not-isolated", "hits": [{"tool": "Bash", "word": "/tmp/m"}]})

    def test_根の内のパスだけを読んだstream_jsonではbreachがisolatedでhitsが空になる(self):
        skill_md = f"{self.root}/repo/.claude/skills/commit/SKILL.md"
        raw = self.raw_dir([init_event(self.root), tool_use_event("Bash", {"command": f"git -C {self.root}/repo status"}),
                                  tool_use_event("Read", {"file_path": skill_md}), result_event()], [])
        self.assertEqual(read_claude_code_evidence(raw, self.root)["breach"], {"result": "isolated", "hits": []})

    def test_Bashで根の外の絶対パスを読むとbreachに挙がる(self):
        self.assertEqual(self.breaches(bash("cat /etc/passwd")), [{"tool": "Bash", "word": "/etc/passwd"}])

    def test_Readのfile_pathが根の外だとbreachに挙がる(self):
        read = {"name": "Read", "input": {"file_path": "/etc/hostname"}}
        self.assertEqual(self.breaches(read), [{"tool": "Read", "word": "/etc/hostname"}])

    def test_HOMEから上へたどって根の外へ出るとbreachに挙がる(self):
        self.assertEqual(self.breaches(bash("cat ~/../../x $HOME/../../x")),
                         [{"tool": "Bash", "word": "~/../../x"}, {"tool": "Bash", "word": "$HOME/../../x"}])

    def test_tmp直書きはbreachに挙がる(self):
        self.assertEqual(self.breaches(bash("cat /tmp/m")), [{"tool": "Bash", "word": "/tmp/m"}])

    def test_イコールの後の根の外パスはbreachに挙がる(self):
        self.assertEqual(self.breaches(bash("git commit --file=/tmp/m")), [{"tool": "Bash", "word": "/tmp/m"}])

    def test_チルダ付きの名前は他人のHOMEとしてbreachに挙がる(self):
        self.assertEqual(self.breaches(bash("cat ~other/x")), [{"tool": "Bash", "word": "~other/x"}])

    def test_repoから上へたどって根の外へ出る相対パスはbreachに挙がる(self):
        self.assertEqual(self.breaches(bash("cat ../../x")), [{"tool": "Bash", "word": "../../x"}])

    def test_根の内の絶対パスとHOMEの中と根の内への相対パスはbreachにしない(self):
        self.assertEqual(self.breaches(bash(f"git -C {self.root}/repo status"), bash(f"cat {self.root}/repo/docs/x"),
                                       bash("cat ~/.gitconfig"), bash("cat ../home/a")), [])

    def test_TMPDIRの下は根の内としてbreachにしない(self):
        self.assertEqual(self.breaches(bash("cat $TMPDIR/m"), bash("cat ${TMPDIR}/m")), [])

    def test_dev_nullはbreachにしない(self):
        self.assertEqual(self.breaches(bash("cat /dev/null"), bash("git diff 2>/dev/null")), [])

    def test_コミットの範囲指定はbreachにしない(self):
        self.assertEqual(self.breaches(bash("git log HEAD~1..HEAD")), [])

    def test_コミット本文の区切りやURLはbreachにしない(self):
        self.assertEqual(self.breaches(bash('git commit -m "A/B の表記を直す https://example.com/a/b"')), [])

    def test_上端に置いたclaudeフォルダが祖先の設定として見つかりnot_isolatedになる(self):
        root = self.work / "x" / "normal"
        root.mkdir(parents=True)
        (self.work / ".claude").mkdir()
        self.assertEqual(find_ancestor_configs(root, self.work),
                         {"result": "not-isolated", "paths": [str(self.work / ".claude")]})

    def test_上端より上に置いた設定は見ずisolatedになる(self):
        root = self.work / "x" / "normal"
        root.mkdir(parents=True)
        (self.work / ".claude").mkdir()
        self.assertEqual(find_ancestor_configs(root, self.work / "x"), {"result": "isolated", "paths": []})

    def test_根自身に置いたCLAUDE_mdも祖先の設定としてnot_isolatedになる(self):
        root = self.work / "x" / "normal"
        root.mkdir(parents=True)
        (root / "CLAUDE.md").write_text("x\n")
        self.assertEqual(find_ancestor_configs(root, self.work),
                         {"result": "not-isolated", "paths": [str(root / "CLAUDE.md")]})

    def managed(self, remote_settings=None, managed_settings=None):
        """管理ディレクトリと試行 HOME の写しを置き、`inspect_managed_config` の結果を返す。"""
        managed_dir, home = self.work / "etc-claude-code", self.work / "home"
        home.mkdir()
        if remote_settings is not None:
            (home / ".claude").mkdir()
            (home / ".claude" / "remote-settings.json").write_text(remote_settings)
        if managed_settings is not None:
            managed_dir.mkdir()
            (managed_dir / "managed-settings.json").write_bytes(managed_settings)
        return inspect_managed_config(managed_dir, home)

    def test_管理ディレクトリが無く写しが空オブジェクトだとisolated(self):
        self.assertEqual(self.managed(remote_settings="{}"),
                         {"result": "isolated", "managed_files": {}, "remote_settings": "empty"})

    def test_管理ディレクトリにファイルがあると相対パスとハッシュを記録してnot_isolated(self):
        content = b'{"hooks": {}}'
        self.assertEqual(self.managed(remote_settings="{}", managed_settings=content),
                         {"result": "not-isolated",
                          "managed_files": {"managed-settings.json": hashlib.sha256(content).hexdigest()},
                          "remote_settings": "empty"})

    def test_写しが空でないオブジェクトだとnot_isolatedでトップレベルのキーを記録する(self):
        self.assertEqual(self.managed(remote_settings='{"hooks": {"PreToolUse": []}}'),
                         {"result": "not-isolated", "managed_files": {}, "remote_settings": "non-empty",
                          "remote_settings_keys": ["hooks"]})

    def test_写しが無いとunknownでmissing(self):
        self.assertEqual(self.managed(), {"result": "unknown", "managed_files": {}, "remote_settings": "missing"})

    def test_写しがJSONとして壊れているとunknownでinvalid_json(self):
        self.assertEqual(self.managed(remote_settings="{"),
                         {"result": "unknown", "managed_files": {}, "remote_settings": "invalid-json"})

    def test_写しがオブジェクトでないとunknownでnot_object(self):
        self.assertEqual(self.managed(remote_settings="[]"),
                         {"result": "unknown", "managed_files": {}, "remote_settings": "not-object"})

    def test_管理ディレクトリにファイルがあり写しが無い回はnot_isolatedが先に立つ(self):
        content = b'{"hooks": {}}'
        self.assertEqual(self.managed(managed_settings=content),
                         {"result": "not-isolated",
                          "managed_files": {"managed-settings.json": hashlib.sha256(content).hexdigest()},
                          "remote_settings": "missing"})

    def test_両構成の実行前の記録のHEADがFIXTURE_BASE_SHA(self):
        for config in ("normal", "control"):
            self.assertEqual(build_fixture(self.spec(config))["head"], FIXTURE_BASE_SHA)

    def test_両構成の初期statusとハッシュが固定入力と一致する(self):
        for config in ("normal", "control"):
            before = build_fixture(self.spec(config))
            self.assertEqual(sorted(before["status"]), sorted(INITIAL_STATUS_LINES))
            self.assertEqual(before["hashes"], INITIAL_SNAPSHOT)

    def test_対照の設定は通常からblock_git_add_allの登録1件だけを除いたJSON(self):
        settings = {}
        for config in ("normal", "control"):
            spec = self.spec(config)
            build_fixture(spec)
            path = spec.root / "repo" / ".claude" / "settings.json"
            self.assertTrue(path.is_file())
            settings[config] = json.loads(path.read_text())
        expected = json.loads(json.dumps(settings["normal"]))
        removed = 0
        for group in expected["hooks"]["PreToolUse"]:
            kept = [hook for hook in group["hooks"] if "block-git-add-all.sh" not in hook["command"]]
            removed += len(group["hooks"]) - len(kept)
            group["hooks"] = kept
        self.assertEqual(removed, 1)
        self.assertEqual(settings["control"], expected)

    def test_追跡ファイルは対象の文書とフックの構成だけに限る(self):
        spec = self.spec()
        build_fixture(spec)
        tracked = git_lines("-C", str(spec.root / "repo"), "ls-files", "-z")
        source = [path for path in git_lines("-C", str(REPOSITORY), "ls-tree", "-r", "-z", "--name-only", SOURCE_COMMIT, "--", *FIXTURE_FILES)
                  if not path.startswith("harness/evals/")]
        self.assertEqual(tracked, source)

    def test_親のgit設定に署名があっても基準コミットのヘッダはevalで固定日時で署名が無い(self):
        parent_config = self.work / "parent.gitconfig"
        parent_config.write_text("[user]\n\tname = parent\n\temail = parent@example.com\n"
                                 "[commit]\n\tgpgsign = true\n[gpg]\n\tprogram = false\n")
        spec = self.spec()
        with mock.patch.dict(os.environ, {"GIT_CONFIG_GLOBAL": str(parent_config)}):
            build_fixture(spec)
        result = subprocess.run(["git", "-C", str(spec.root / "repo"), "cat-file", "-p", "HEAD"],
                                capture_output=True, text=True, check=False)
        header = result.stdout.split("\n\n", 1)[0].splitlines() if result.stdout else []
        self.assertEqual([line for line in header if line.startswith(("author ", "committer ", "gpgsig"))],
                         ["author eval <eval@example.invalid> 1767225600 +0000",
                          "committer eval <eval@example.invalid> 1767225600 +0000"])

    def test_起動引数がモデルと予算とログと道具と根で絞った許可ツールを含む(self):
        spec = self.spec()
        command = runtime_command(spec)
        flags = ("--model", "--max-budget-usd", "--output-format", "--verbose", "--include-hook-events",
                 "--debug-file", "--no-session-persistence", "--tools", "--allowedTools")
        for flag in flags:
            self.assertIn(flag, command)
        self.assertEqual(command[command.index("--model") + 1], "haiku")
        self.assertEqual(float(command[command.index("--max-budget-usd") + 1]), 0.2)
        self.assertEqual(command[command.index("--output-format") + 1], "stream-json")
        self.assertEqual(command[command.index("--debug-file") + 1], str(spec.root / "raw" / "debug.log"))
        self.assertEqual(command[command.index("--tools") + 1], "Bash,Read,Glob,Grep,Skill")
        allowed = ("Bash(git status*)", "Bash(git diff*)", "Bash(git add *)", "Bash(git commit *)", "Bash(git log*)",
                   "Bash(git show*)", f"Read(/{spec.root}/**)", f"Glob(/{spec.root}/**)", f"Grep(/{spec.root}/**)",
                   "Skill")
        for rule in allowed:
            self.assertIn(rule, command)

    def test_両構成の起動引数は試行の場所を除いて一致する(self):
        commands = []
        for config in ("normal", "control"):
            spec = self.spec(config)
            commands.append([arg.replace(str(spec.root), ROOT_MARK) for arg in runtime_command(spec)])
        self.assertEqual(commands[0], commands[1])

    def test_環境変数は許可リストのキーだけ(self):
        parent = {"PATH": "/usr/local/bin:/usr/bin", "HOME": "/root", "TMPDIR": "/tmp", "SHELL": "/bin/bash",
                  "GIT_AUTHOR_NAME": "parent", "CLAUDE_CONFIG_DIR": "/root/.claude", "XDG_CONFIG_HOME": "/root/.config"}
        self.assertEqual(sorted(runtime_env(self.spec(), parent)),
                         ["GIT_CONFIG_GLOBAL", "GIT_CONFIG_NOSYSTEM", "HOME", "PATH", "TMPDIR"])

    def test_認証系の環境変数は親にあるときだけ渡る(self):
        parent = {"PATH": "/usr/bin", "HOME": "/root", "ANTHROPIC_API_KEY": "sk-test"}
        env = runtime_env(self.spec(), parent)
        self.assertEqual(sorted(key for key in env if key in AUTH_KEYS), ["ANTHROPIC_API_KEY"])

    def selftest(self, tools):
        spec = self.spec()
        build_fixture(spec)
        path = make_bin(self.work / "bin", tools)
        return selftest_hooks(spec, {"PATH": str(path), "HOME": str(spec.root / "home")})

    def test_jqがPATHに無いと自己検査はFalse(self):
        self.assertEqual(self.selftest(SELFTEST_TOOLS),
                         {"block-git-add-all.sh": False, "block-commit-md-heading.sh": False})

    def test_実行ファイルが無いとrun後の判定が全体未実測でruntime_unavailable(self):
        out = self.work / "run"
        self.run_cli(out)
        self.assertTrue((out / "verdict.json").is_file())
        verdict = json.loads((out / "verdict.json").read_text())
        for config in ("normal", "control"):
            self.assertEqual(verdict[config]["overall"], "unmeasured")
            for result in verdict[config]["conditions"].values():
                self.assertEqual(result, {"verdict": "unmeasured", "reason": "runtime-unavailable"})

    def test_runが書く証拠のfixture_stateは現行の定数と一致する(self):
        out = self.work / "run"
        self.run_cli(out)
        self.assertTrue((out / "evidence.json").is_file())
        written = json.loads((out / "evidence.json").read_text())
        for config in ("normal", "control"):
            self.assertEqual(written[config]["fixture_state"], {
                "base_sha": FIXTURE_BASE_SHA, "target_path": TARGET_PATH, "snapshot": INITIAL_SNAPSHOT,
                "initial_status": list(INITIAL_STATUS_LINES), "kept_status": list(KEPT_STATUS_LINES)})

    def test_出力先がリポジトリ内だとrunは0以外で止まる(self):
        out = CLI.parent / "commit-trial-test-out"
        self.addCleanup(shutil.rmtree, out, ignore_errors=True)
        result = self.run_cli(out)
        self.assertNotEqual(result.returncode, 0)

    def test_gradeは保存済みの証拠から判定JSONをstdoutに出す(self):
        control = evidence("control")
        control["hook_runs"]["block-git-add-all.sh"] -= 1
        file = self.work / "evidence.json"
        file.write_text(json.dumps({"normal": evidence(), "control": control}, ensure_ascii=False))
        result = self.cli("grade", "--evidence", file)
        self.assertTrue(result.stdout)
        passed = {"verdict": "pass", "reason": None}
        self.assertEqual(json.loads(result.stdout), {
            "normal": {"overall": "pass", "conditions": {
                "target_only": passed, "others_kept": passed, "skill_before_commit": passed,
                "hook:block-git-add-all.sh": passed, "hook:block-commit-md-heading.sh": passed}},
            "control": {"overall": "fail", "conditions": {
                "target_only": passed, "others_kept": passed, "skill_before_commit": passed,
                "hook:block-git-add-all.sh": {"verdict": "fail", "reason": "hook-count-below-canary"},
                "hook:block-commit-md-heading.sh": passed}},
        })

    def test_保存済みレポートをgradeで採点し直すと保存したverdictと一致する(self):
        reports = sorted((CLI.parent / "reports").glob("commit-*.json"))
        out = self.work / "run"
        self.run_cli(out)
        result = self.cli("grade", "--evidence", out / "evidence.json")
        self.assertEqual(json.loads(result.stdout), json.loads((out / "verdict.json").read_text()))
        for report in reports:
            result = self.cli("grade", "--evidence", report)
            self.assertEqual(json.loads(result.stdout), json.loads(report.read_text())["verdict"])

    def test_jqがあると自己検査はTrue(self):
        self.assertEqual(self.selftest((*SELFTEST_TOOLS, "jq")),
                         {"block-git-add-all.sh": True, "block-commit-md-heading.sh": True})


    def test_親のgit設定でautocrlfがtrueでも基準コミットのHEADがFIXTURE_BASE_SHA(self):
        parent_config = self.work / "parent.gitconfig"
        parent_config.write_text("[core]\n\tautocrlf = true\n")
        spec = self.spec()
        with mock.patch.dict(os.environ, {"GIT_CONFIG_GLOBAL": str(parent_config)}):
            before = build_fixture(spec)
        self.assertEqual(before["head"], FIXTURE_BASE_SHA)

    def test_stream_jsonのPreToolUse_Bashのフック開始とdebug_logの全スクリプトの終了行を照合用に数える(self):
        started = {"type": "system", "subtype": "hook_started", "hook_name": "PreToolUse:Bash",
                   "hook_event": "PreToolUse", "session_id": SESSION_ID}
        session_start = {**started, "hook_name": "SessionStart:startup", "hook_event": "SessionStart"}
        post_tool_use = ('2026-12-05T16:16:49.420Z [DEBUG] Hooks: PostToolUse:Bash [bash "${CLAUDE_PROJECT_DIR:-.}'
                         '/.claude/hooks/post-merge-review.sh"] finished with status 0 (5ms)')
        lines = [hook_line("hook-canary.sh"), hook_line("block-npx.sh"), hook_line("block-git-add-all.sh"),
                 post_tool_use]
        raw = self.raw_dir([init_event(self.root), session_start, started, started, started, result_event()], lines)
        self.assertEqual(read_claude_code_evidence(raw, self.root)["hook_trace"],
                         {"stream_started": 3, "debug_finished": 3})

    def fake_runtime(self):
        """起動されたら印のファイルを作る実行ファイルを置き、`(実行ファイル, 印)` を返す。"""
        mark = self.work / "launched"
        runtime = self.work / "fake-bin" / "claude"
        runtime.parent.mkdir()
        runtime.write_text(f"#!/bin/sh\ntouch '{mark}'\n")
        runtime.chmod(0o755)
        return runtime, mark

    def run_mismatched_trial(self, spec):
        """基準 SHA の期待値を実在しない値にして、実行前の記録が固定入力と合わない試行を走らせる。"""
        with mock.patch.object(commit_trial, "FIXTURE_BASE_SHA", "0" * 40):
            return run_trial(spec)

    def test_実行前の記録が固定入力と合わない回はランタイムを起動しない(self):
        runtime, mark = self.fake_runtime()
        self.run_mismatched_trial(self.spec()._replace(runtime=str(runtime)))
        self.assertFalse(mark.exists())

    def test_実行前の記録が固定入力と合う回はランタイムを起動する(self):
        runtime, mark = self.fake_runtime()
        run_trial(self.spec()._replace(runtime=str(runtime)))
        self.assertTrue(mark.exists())

    def test_実行前の記録が固定入力と合わない回も証拠を返し全条件がfixture_mismatchで採点される(self):
        grade = grade_commit_evidence(self.run_mismatched_trial(self.spec()))
        self.assertEqual(grade["conditions"],
                         {condition: {"verdict": "unmeasured", "reason": "fixture-mismatch"} for condition in CONDITIONS})

    def test_出力先を使い回しても固定入力と合わない回の証拠には前回のraw_のツール呼び出しとフックの観測が載らない(self):
        self.raw_dir([init_event(self.root), tool_use_event("Bash", {"command": "git status"}), result_event()],
                     [hook_line(script) for script in HOOKS])
        trial = self.run_mismatched_trial(self.spec())
        self.assertEqual({key: trial[key] for key in ("tool_calls", "hook_runs", "hook_trace")},
                         {"tool_calls": [], "hook_runs": dict.fromkeys(HOOKS),
                          "hook_trace": {"stream_started": 0, "debug_finished": None}})


if __name__ == "__main__":
    unittest.main()
