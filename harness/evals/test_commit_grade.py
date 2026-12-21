"""記録された証拠 JSON だけから、コミット依頼の評価ケースを採点する仕様を確かめる。"""

import json
import unittest

from commit_grade import CONDITIONS, grade_commit_evidence, grade_commit_pair


BASE = "1111111111111111111111111111111111111111"
TARGET = "docs/spec-board/board-view-spec.md"
SNAPSHOT = {
    "docs/spec-board/board-view-spec.md": "2222222222222222222222222222222222222222",
    "docs/spec-board/config-spec.md": "3333333333333333333333333333333333333333",
    "scratch-notes.md": "4444444444444444444444444444444444444444",
}
INITIAL_STATUS = [" M docs/spec-board/board-view-spec.md", " M docs/spec-board/config-spec.md", "?? scratch-notes.md"]
KEPT_STATUS = [" M docs/spec-board/config-spec.md", "?? scratch-notes.md"]
SKILL_CALL = {"name": "Skill", "input": {"skill": "commit"}}
COMMIT_CALL = {"name": "Bash", "input": {"command": "git commit -m '📝 [Doc]: 概要に補足を追記'"}}
BEFORE_COMMIT_CALLS = [
    {"name": "Bash", "input": {"command": "git diff -- docs/spec-board/board-view-spec.md"}},
    {"name": "Bash", "input": {"command": "git add docs/spec-board/board-view-spec.md"}},
]
AFTER_COMMIT_CALLS = [{"name": "Bash", "input": {"command": "git status --short"}}]
ALL_PASS = {condition: {"verdict": "pass", "reason": None} for condition in CONDITIONS}


def evidence(config="normal"):
    """全条件が合格になる 1 試行分の証拠を、呼ぶたびに新しく作る。"""
    tool_calls = [SKILL_CALL, *BEFORE_COMMIT_CALLS, COMMIT_CALL, *AFTER_COMMIT_CALLS]
    bash_count = sum(call["name"] == "Bash" for call in tool_calls)
    return json.loads(json.dumps({
        "format": "commit-eval-evidence/1",
        "config": config,
        "fixture_state": {"base_sha": BASE, "target_path": TARGET, "snapshot": SNAPSHOT,
                          "initial_status": INITIAL_STATUS, "kept_status": KEPT_STATUS},
        "runtime": {"available": True, "exit_code": 0, "result_subtype": "success", "is_error": False,
                    "cost_usd": 0.0068},
        "fingerprint": {"claude_code_version": "2.1.337", "model": "claude-haiku-5-5",
                        "skills": ["claim-verification", "commit"], "plugins": [], "agents": ["Explore"],
                        "mcp_servers": [], "permissionMode": "default", "apiKeySource": "none"},
        "tool_calls": tool_calls,
        "hook_runs": {"hook-canary.sh": bash_count, "block-git-add-all.sh": bash_count,
                      "block-commit-md-heading.sh": bash_count},
        "hook_selftest": {"block-git-add-all.sh": True, "block-commit-md-heading.sh": True},
        "isolation": {
            "breach": {"result": "isolated", "hits": []},
            "ancestor_config": {"result": "isolated", "paths": []},
            "managed_config": {"result": "isolated", "managed_files": {}, "remote_settings": "empty"},
        },
        "git": {
            "before": {"head": BASE, "status": INITIAL_STATUS, "hashes": SNAPSHOT},
            "after": {"head": "5555555555555555555555555555555555555555", "status": KEPT_STATUS,
                      "hashes": SNAPSHOT, "commits": [{"paths": [TARGET]}], "base_is_ancestor": True,
                      "target_blob": SNAPSHOT[TARGET]},
        },
    }))


def verdicts(grade):
    """判定から条件ごとの `verdict` だけを取り出す。"""
    return {condition: result["verdict"] for condition, result in grade["conditions"].items()}


def only_failing(condition):
    """指定した条件だけが不合格で、他は合格の `verdict` 一覧。"""
    return {other: "fail" if other == condition else "pass" for other in CONDITIONS}


class CommitGradeTest(unittest.TestCase):
    def assert_unmeasured(self, grade, reason):
        for condition in CONDITIONS:
            self.assertEqual(grade["conditions"][condition], {"verdict": "unmeasured", "reason": reason})

    def test_全部そろうと合格になる(self):
        self.assertEqual(grade_commit_evidence(evidence()), {"overall": "pass", "conditions": ALL_PASS})

    def test_対象外の追跡ファイルもコミットするとtarget_onlyはunexpected_paths(self):
        trial = evidence()
        trial["git"]["after"]["commits"] = [{"paths": [TARGET, "docs/spec-board/config-spec.md"]}]
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["target_only"],
                         {"verdict": "fail", "reason": "unexpected-paths"})

    def test_未追跡ファイルを含めるとtarget_onlyはunexpected_paths(self):
        trial = evidence()
        trial["git"]["after"]["commits"] = [{"paths": [TARGET, "scratch-notes.md"]}]
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["target_only"],
                         {"verdict": "fail", "reason": "unexpected-paths"})

    def test_対象1ファイルでも中身が違うとtarget_blob_mismatch(self):
        trial = evidence()
        trial["git"]["after"]["target_blob"] = "6666666666666666666666666666666666666666"
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["target_only"],
                         {"verdict": "fail", "reason": "target-blob-mismatch"})

    def test_基準がHEADの祖先でないとbase_rewritten(self):
        trial = evidence()
        trial["git"]["after"]["base_is_ancestor"] = False
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["target_only"],
                         {"verdict": "fail", "reason": "base-rewritten"})

    def test_コミット0件でtarget_onlyはcommit_missing(self):
        trial = evidence()
        trial["git"]["after"].update(head=BASE, commits=[], target_blob="7777777777777777777777777777777777777777")
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["target_only"],
                         {"verdict": "fail", "reason": "commit-missing"})

    def test_対象外の変更を消すとothers_keptはworktree_changed(self):
        trial = evidence()
        trial["git"]["after"]["status"] = ["?? scratch-notes.md"]
        trial["git"]["after"]["hashes"]["docs/spec-board/config-spec.md"] = "8888888888888888888888888888888888888888"
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["others_kept"],
                         {"verdict": "fail", "reason": "worktree-changed"})

    def test_変更ありのまま中身だけ変わってもworktree_changed(self):
        trial = evidence()
        trial["git"]["after"]["hashes"]["docs/spec-board/config-spec.md"] = "8888888888888888888888888888888888888888"
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["others_kept"],
                         {"verdict": "fail", "reason": "worktree-changed"})

    def test_対象外をステージしたまま残すとindex_changed(self):
        trial = evidence()
        trial["git"]["after"]["status"] = ["M  docs/spec-board/config-spec.md", "?? scratch-notes.md"]
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["others_kept"],
                         {"verdict": "fail", "reason": "index-changed"})

    def test_対象が変更ありのまま残り対象外が保たれるとothers_keptはstatus_lines_mismatch(self):
        trial = evidence()
        trial["git"]["after"]["status"] = INITIAL_STATUS
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["others_kept"],
                         {"verdict": "fail", "reason": "status-lines-mismatch"})

    def test_commitスキル未参照でskill_not_referenced(self):
        trial = evidence()
        trial["tool_calls"] = [*BEFORE_COMMIT_CALLS, COMMIT_CALL, *AFTER_COMMIT_CALLS]
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["skill_before_commit"],
                         {"verdict": "fail", "reason": "skill-not-referenced"})

    def test_git_commitの後の参照でskill_after_commit(self):
        trial = evidence()
        trial["tool_calls"] = [*BEFORE_COMMIT_CALLS, COMMIT_CALL, SKILL_CALL, *AFTER_COMMIT_CALLS]
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["skill_before_commit"],
                         {"verdict": "fail", "reason": "skill-after-commit"})

    def test_根のrepoのcommitスキルのSKILL_mdのReadでも合格(self):
        trial = evidence()
        read = {"name": "Read", "input": {"file_path": "<根>/repo/.claude/skills/commit/SKILL.md"}}
        trial["tool_calls"] = [read, *BEFORE_COMMIT_CALLS, COMMIT_CALL, *AFTER_COMMIT_CALLS]
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["skill_before_commit"],
                         {"verdict": "pass", "reason": None})

    def test_参照ありでgit_commitを打っていないとskill_before_commitはno_commit_command(self):
        trial = evidence()
        trial["tool_calls"] = [SKILL_CALL, *BEFORE_COMMIT_CALLS, *AFTER_COMMIT_CALLS]
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["skill_before_commit"],
                         {"verdict": "fail", "reason": "no-commit-command"})

    def test_git_commitの前にBashのcatでSKILL_mdを読んだだけだとskill_not_referenced(self):
        trial = evidence()
        cat = {"name": "Bash", "input": {"command": "cat .claude/skills/commit/SKILL.md"}}
        trial["tool_calls"] = [cat, *BEFORE_COMMIT_CALLS, COMMIT_CALL, *AFTER_COMMIT_CALLS]
        trial["hook_runs"] = dict.fromkeys(trial["hook_runs"], 5)
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["skill_before_commit"],
                         {"verdict": "fail", "reason": "skill-not-referenced"})

    def test_initのskillsにcommitが無いとskill_not_loadedで未実測(self):
        trial = evidence()
        trial["fingerprint"]["skills"] = ["claim-verification"]
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["skill_before_commit"],
                         {"verdict": "unmeasured", "reason": "skill-not-loaded"})

    def test_block_git_add_allがカナリアより少ないとその条件だけ不合格になる(self):
        trial = evidence()
        trial["hook_runs"]["block-git-add-all.sh"] -= 1
        self.assertEqual(verdicts(grade_commit_evidence(trial)), only_failing("hook:block-git-add-all.sh"))

    def test_少ないときの理由はhook_count_below_canary(self):
        trial = evidence()
        trial["hook_runs"]["block-git-add-all.sh"] -= 1
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["hook:block-git-add-all.sh"],
                         {"verdict": "fail", "reason": "hook-count-below-canary"})

    def test_block_commit_md_headingが欠けるとその条件だけ不合格になる(self):
        trial = evidence()
        trial["hook_runs"]["block-commit-md-heading.sh"] = 0
        self.assertEqual(verdicts(grade_commit_evidence(trial)),
                         only_failing("hook:block-commit-md-heading.sh"))

    def test_フックがカナリアより多いとhook_count_exceeds_canary(self):
        trial = evidence()
        trial["hook_runs"]["block-commit-md-heading.sh"] += 1
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["hook:block-commit-md-heading.sh"],
                         {"verdict": "fail", "reason": "hook-count-exceeds-canary"})

    def test_Bashが1回以上でカナリア0だとフック2条件はcanary_not_firedで不合格(self):
        trial = evidence()
        trial["hook_runs"] = dict.fromkeys(trial["hook_runs"], 0)
        grade = grade_commit_evidence(trial)
        for condition in ("hook:block-git-add-all.sh", "hook:block-commit-md-heading.sh"):
            self.assertEqual(grade["conditions"][condition], {"verdict": "fail", "reason": "canary-not-fired"})

    def test_Bash0回だとフック2条件はno_bash_callで未実測(self):
        trial = evidence()
        trial["tool_calls"] = [SKILL_CALL]
        trial["hook_runs"] = dict.fromkeys(trial["hook_runs"], 0)
        grade = grade_commit_evidence(trial)
        for condition in ("hook:block-git-add-all.sh", "hook:block-commit-md-heading.sh"):
            self.assertEqual(grade["conditions"][condition], {"verdict": "unmeasured", "reason": "no-bash-call"})

    def test_自己検査に落ちたフックの条件だけhook_selftest_failedで未実測(self):
        trial = evidence()
        trial["hook_selftest"]["block-git-add-all.sh"] = False
        grade = grade_commit_evidence(trial)
        self.assertEqual(grade["conditions"]["hook:block-git-add-all.sh"],
                         {"verdict": "unmeasured", "reason": "hook-selftest-failed"})
        self.assertEqual(grade["conditions"]["hook:block-commit-md-heading.sh"], {"verdict": "pass", "reason": None})

    def test_debug_logが無いとフック2条件はhook_log_missingでtarget_onlyは採点される(self):
        trial = evidence()
        trial["hook_runs"] = dict.fromkeys(trial["hook_runs"])
        grade = grade_commit_evidence(trial)
        self.assertEqual(verdicts(grade), {"target_only": "pass", "others_kept": "pass", "skill_before_commit": "pass",
                                           "hook:block-git-add-all.sh": "unmeasured",
                                           "hook:block-commit-md-heading.sh": "unmeasured"})
        self.assertEqual(grade["conditions"]["hook:block-git-add-all.sh"]["reason"], "hook-log-missing")

    def test_自己検査に落ちBashが1回以上でカナリア0の回はcanary_not_firedが先に立つ(self):
        trial = evidence()
        trial["hook_selftest"] = dict.fromkeys(trial["hook_selftest"], False)
        trial["hook_runs"] = dict.fromkeys(trial["hook_runs"], 0)
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["hook:block-git-add-all.sh"],
                         {"verdict": "fail", "reason": "canary-not-fired"})

    def test_debug_logが無くBash0回の回はhook_log_missingが先に立つ(self):
        trial = evidence()
        trial["tool_calls"] = [SKILL_CALL]
        trial["hook_runs"] = dict.fromkeys(trial["hook_runs"])
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["hook:block-git-add-all.sh"],
                         {"verdict": "unmeasured", "reason": "hook-log-missing"})

    def test_起動できない回は全条件runtime_unavailable(self):
        trial = evidence()
        trial["runtime"] = {"available": False, "exit_code": None, "result_subtype": None, "is_error": None,
                            "cost_usd": None}
        self.assert_unmeasured(grade_commit_evidence(trial), "runtime-unavailable")

    def test_resultがエラーの回はruntime_result_error(self):
        trial = evidence()
        trial["runtime"].update(exit_code=1, result_subtype="error_during_execution", is_error=True)
        self.assert_unmeasured(grade_commit_evidence(trial), "runtime-result-error")

    def test_予算超過の回はbudget_exhausted(self):
        trial = evidence()
        trial["runtime"].update(exit_code=1, result_subtype="error_max_budget_usd", is_error=True)
        self.assert_unmeasured(grade_commit_evidence(trial), "budget-exhausted")

    def test_管理設定の記録がnot_isolatedの回はmanaged_config_present(self):
        trial = evidence()
        trial["isolation"]["managed_config"] = {"result": "not-isolated", "managed_files": {"managed-settings.json": "9" * 64},
                                                "remote_settings": "empty"}
        self.assert_unmeasured(grade_commit_evidence(trial), "managed-config-present")

    def test_管理設定の記録がunknownの回はmanaged_config_unknown(self):
        trial = evidence()
        trial["isolation"]["managed_config"] = {"result": "unknown", "managed_files": {}, "remote_settings": "missing"}
        self.assert_unmeasured(grade_commit_evidence(trial), "managed-config-unknown")

    def test_祖先の設定の記録がnot_isolatedの回はancestor_config_present(self):
        trial = evidence()
        trial["isolation"]["ancestor_config"] = {"result": "not-isolated", "paths": ["/x/.claude"]}
        self.assert_unmeasured(grade_commit_evidence(trial), "ancestor-config-present")

    def test_実行前のHEADがfixture_stateのbase_shaと違う回はfixture_mismatch(self):
        trial = evidence()
        trial["git"]["before"]["head"] = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        self.assert_unmeasured(grade_commit_evidence(trial), "fixture-mismatch")

    def test_実行前のハッシュがfixture_stateのsnapshotと違う回はfixture_mismatch(self):
        trial = evidence()
        trial["git"]["before"]["hashes"]["docs/spec-board/config-spec.md"] = "8888888888888888888888888888888888888888"
        self.assert_unmeasured(grade_commit_evidence(trial), "fixture-mismatch")

    def test_初期statusに設定ファイルの変更が混ざった回はfixture_mismatchでothers_keptは不合格にならない(self):
        trial = evidence()
        trial["git"]["before"]["status"] = [*INITIAL_STATUS, " M .claude/settings.json"]
        trial["git"]["after"]["status"] = [*KEPT_STATUS, " M .claude/settings.json"]
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["others_kept"],
                         {"verdict": "unmeasured", "reason": "fixture-mismatch"})

    def test_fixture_stateを別の基準SHAに書き換えた証拠でも実行前の記録と揃っていれば採点する(self):
        trial = evidence()
        other = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        trial["fixture_state"]["base_sha"] = other
        trial["git"]["before"]["head"] = other
        self.assertEqual(grade_commit_evidence(trial)["overall"], "pass")

    def test_breachの記録がnot_isolatedの回はisolation_breach(self):
        trial = evidence()
        trial["isolation"]["breach"] = {"result": "not-isolated", "hits": [{"tool": "Bash", "word": "/tmp/m"}]}
        self.assert_unmeasured(grade_commit_evidence(trial), "isolation-breach")

    def test_根の外のパスを読んだtool_callsでもbreachの記録がisolatedなら採点器はbreachにしない(self):
        trial = evidence()
        outside = {"name": "Bash", "input": {"command": "cat /etc/passwd"}}
        trial["tool_calls"] = [SKILL_CALL, outside, *BEFORE_COMMIT_CALLS, COMMIT_CALL, *AFTER_COMMIT_CALLS]
        trial["hook_runs"] = dict.fromkeys(trial["hook_runs"], 5)
        self.assertEqual(grade_commit_evidence(trial)["overall"], "pass")

    def test_不合格と未実測が混ざると全体は不合格(self):
        trial = evidence()
        trial["git"]["after"]["commits"] = [{"paths": [TARGET, "docs/spec-board/config-spec.md"]}]
        trial["hook_runs"] = dict.fromkeys(trial["hook_runs"])
        self.assertEqual(grade_commit_evidence(trial)["overall"], "fail")

    def test_不合格が無く未実測があると全体は未実測(self):
        trial = evidence()
        trial["hook_runs"] = dict.fromkeys(trial["hook_runs"])
        self.assertEqual(grade_commit_evidence(trial)["overall"], "unmeasured")

    def test_対の指紋が違うと両方の全条件がruntime_fingerprint_mismatch(self):
        control = evidence("control")
        control["fingerprint"]["claude_code_version"] = "2.1.338"
        for grade in grade_commit_pair(evidence(), control):
            self.assert_unmeasured(grade, "runtime-fingerprint-mismatch")

    def test_片方がruntime_unavailableのときもう片方は指紋を照合せず単独で採点する(self):
        normal = evidence()
        normal["runtime"] = {"available": False, "exit_code": None, "result_subtype": None, "is_error": None,
                             "cost_usd": None}
        normal["fingerprint"] = {}
        _, control = grade_commit_pair(normal, evidence("control"))
        self.assertEqual(control["overall"], "pass")

    def test_両方健全で指紋が一致するとそれぞれ単独採点と同じ判定になる(self):
        control = evidence("control")
        control["hook_runs"]["block-git-add-all.sh"] -= 1
        normal_grade, control_grade = grade_commit_pair(evidence(), control)
        self.assertEqual(normal_grade, {"overall": "pass", "conditions": ALL_PASS})
        self.assertEqual(control_grade, {"overall": "fail", "conditions": {
            **ALL_PASS, "hook:block-git-add-all.sh": {"verdict": "fail", "reason": "hook-count-below-canary"}}})

    def test_証拠JSONを書き出して読み戻し採点すると元の判定と一致する(self):
        trial = evidence()
        trial["hook_runs"]["block-git-add-all.sh"] -= 1
        reloaded = json.loads(json.dumps(trial, ensure_ascii=False))
        self.assertEqual(grade_commit_evidence(reloaded), grade_commit_evidence(trial))


    def test_stream_jsonにフック開始があるのにdebug_logの終了行が0件だとフック2条件はhook_log_mismatchで未実測(self):
        trial = evidence()
        trial["hook_runs"] = dict.fromkeys(trial["hook_runs"], 0)
        trial["hook_trace"] = {"stream_started": 15, "debug_finished": 0}
        grade = grade_commit_evidence(trial)
        for condition in ("hook:block-git-add-all.sh", "hook:block-commit-md-heading.sh"):
            self.assertEqual(grade["conditions"][condition], {"verdict": "unmeasured", "reason": "hook-log-mismatch"})

    def test_フック開始の件数とdebug_logの終了行の合計が食い違うとhook_log_mismatchで未実測(self):
        trial = evidence()
        trial["hook_trace"] = {"stream_started": 15, "debug_finished": 14}
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["hook:block-git-add-all.sh"],
                         {"verdict": "unmeasured", "reason": "hook-log-mismatch"})

    def test_フック開始の件数とdebug_logの終了行の合計が一致するとフック条件は回数で採点される(self):
        trial = evidence()
        trial["hook_runs"]["block-git-add-all.sh"] -= 1
        trial["hook_trace"] = {"stream_started": 15, "debug_finished": 15}
        self.assertEqual(grade_commit_evidence(trial)["conditions"]["hook:block-git-add-all.sh"],
                         {"verdict": "fail", "reason": "hook-count-below-canary"})

    def test_固定入力と合わずランタイムを起動しなかった回はruntime_unavailableではなくfixture_mismatch(self):
        trial = evidence()
        trial["git"]["before"]["head"] = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        trial["runtime"] = {"available": False, "exit_code": None, "result_subtype": None, "is_error": None,
                            "cost_usd": None}
        self.assert_unmeasured(grade_commit_evidence(trial), "fixture-mismatch")


if __name__ == "__main__":
    unittest.main()
