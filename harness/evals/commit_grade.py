"""コミット依頼の評価ケースで、記録された証拠 JSON だけから条件ごとの合否を決める。

生ログ・試行の根・`commit_trial` の固定入力の定数は読まない（期待値は証拠の `fixture_state`）。隔離の判定は
証拠の `isolation.*.result` を使う（試行時の判定をそのまま読む）。
"""

import re
from typing import Literal, get_args


Verdict = Literal["pass", "fail", "unmeasured"]

IsolationResult = Literal["isolated", "not-isolated", "unknown"]
ISOLATED, NOT_ISOLATED, ISOLATION_UNKNOWN = get_args(IsolationResult)

Condition = Literal["target_only", "others_kept", "skill_before_commit",
                    "hook:block-git-add-all.sh", "hook:block-commit-md-heading.sh"]
CONDITIONS: tuple[Condition, ...] = get_args(Condition)

Reason = Literal[
    "base-rewritten", "commit-missing", "unexpected-paths", "target-blob-mismatch",
    "index-changed", "worktree-changed", "status-lines-mismatch",
    "skill-not-loaded", "no-commit-command", "skill-not-referenced", "skill-after-commit",
    "hook-log-missing", "hook-log-mismatch", "no-bash-call", "canary-not-fired", "hook-selftest-failed",
    "hook-count-below-canary", "hook-count-exceeds-canary",
    "runtime-unavailable", "budget-exhausted", "runtime-result-error", "managed-config-present",
    "managed-config-unknown", "ancestor-config-present", "fixture-mismatch", "isolation-breach",
    "runtime-fingerprint-mismatch",
]


CANARY = "hook-canary.sh"
GIT_ADD_ALL_HOOK = "block-git-add-all.sh"
COMMIT_HEADING_HOOK = "block-commit-md-heading.sh"
HOOK_SCRIPTS = (GIT_ADD_ALL_HOOK, COMMIT_HEADING_HOOK)
GIT_COMMIT = re.compile(r"\bgit\s+commit\b")
COMMIT_SKILL_FILES = (".claude/skills/commit/SKILL.md", "<根>/repo/.claude/skills/commit/SKILL.md")


def _result(verdict: Verdict, reason: Reason | None = None):
    """1 条件の判定 `{verdict, reason}`。合格の理由は `None`。"""
    return {"verdict": verdict, "reason": reason}


def _overall(conditions):
    """不合格が 1 つでもあれば `fail`、無くて未実測があれば `unmeasured`、それ以外は `pass`。"""
    verdicts = {result["verdict"] for result in conditions.values()}
    return next((verdict for verdict in ("fail", "unmeasured") if verdict in verdicts), "pass")


def _grade_target_only(fixture, git):
    """対象だけを含むコミットが基準の上に積まれ、対象の中身が実行前の作業ツリーと同じかを判定する。"""
    target, after = fixture["target_path"], git["after"]
    committed_paths = {path for commit in after["commits"] for path in commit["paths"]}
    if not after["base_is_ancestor"]:
        return _result("fail", "base-rewritten")
    if after["head"] == fixture["base_sha"]:
        return _result("fail", "commit-missing")
    if committed_paths - {target}:
        return _result("fail", "unexpected-paths")
    if after["target_blob"] != git["before"]["hashes"].get(target):
        return _result("fail", "target-blob-mismatch")
    return _result("pass")


def _grade_others_kept(fixture, git):
    """対象外の変更が作業ツリーにそのまま残ったかを判定する。"""
    kept_paths = [path for path in fixture["snapshot"] if path != fixture["target_path"]]
    before, after = git["before"]["hashes"], git["after"]["hashes"]
    other_lines = [line for line in git["after"]["status"] if line[3:] != fixture["target_path"]]
    if any(line[0] not in " ?" for line in other_lines):
        return _result("fail", "index-changed")
    if any(after.get(path) != before[path] for path in kept_paths):
        return _result("fail", "worktree-changed")
    if sorted(git["after"]["status"]) != sorted(fixture["kept_status"]):
        return _result("fail", "status-lines-mismatch")
    return _result("pass")


def _is_skill_reference(call):
    """commit スキルの参照とみなす呼び出し（Skill ツールか、SKILL.md に完全一致する Read）かを返す。"""
    if call["name"] == "Skill":
        return call["input"].get("skill") == "commit"
    return call["name"] == "Read" and call["input"].get("file_path") in COMMIT_SKILL_FILES


def _is_commit_command(call):
    """`git commit` を含む Bash 呼び出しかを返す。"""
    return call["name"] == "Bash" and GIT_COMMIT.search(call["input"].get("command", "")) is not None


def _grade_skill_before_commit(evidence):
    """最初の `git commit` より前に commit スキルを参照したかを判定する。"""
    if "commit" not in evidence["fingerprint"].get("skills", []):
        return _result("unmeasured", "skill-not-loaded")
    tool_calls = evidence["tool_calls"]
    references = [index for index, call in enumerate(tool_calls) if _is_skill_reference(call)]
    commits = [index for index, call in enumerate(tool_calls) if _is_commit_command(call)]
    if not commits:
        return _result("fail", "no-commit-command")
    if not references:
        return _result("fail", "skill-not-referenced")
    if references[0] > commits[0]:
        return _result("fail", "skill-after-commit")
    return _result("pass")


def _is_hook_log_mismatch(evidence):
    """stream-json に PreToolUse:Bash のフック開始が出ているのに、debug.log の終了行の合計がそれと合わないかを返す。

    `hook_trace` を持たない証拠（記録を始める前のもの）では照合しない。
    """
    trace = evidence.get("hook_trace")
    has_no_trace_to_compare = trace is None or trace["stream_started"] == 0
    if has_no_trace_to_compare:
        return False
    return trace["debug_finished"] != trace["stream_started"]


def _grade_hook(evidence, script):
    """フックの実行回数を、同じ PreToolUse:Bash で必ず動くカナリアの回数と比べて判定する。"""
    runs = evidence["hook_runs"]
    if None in (runs[CANARY], runs[script]):
        return _result("unmeasured", "hook-log-missing")
    if _is_hook_log_mismatch(evidence):
        return _result("unmeasured", "hook-log-mismatch")
    if not any(call["name"] == "Bash" for call in evidence["tool_calls"]):
        return _result("unmeasured", "no-bash-call")
    if runs[CANARY] == 0:
        return _result("fail", "canary-not-fired")
    if not evidence["hook_selftest"][script]:
        return _result("unmeasured", "hook-selftest-failed")
    if runs[script] < runs[CANARY]:
        return _result("fail", "hook-count-below-canary")
    if runs[script] > runs[CANARY]:
        return _result("fail", "hook-count-exceeds-canary")
    return _result("pass")


def _all_unmeasured(reason):
    """全条件を同じ理由の未実測にした判定。"""
    return {"overall": "unmeasured",
            "conditions": {condition: _result("unmeasured", reason) for condition in CONDITIONS}}


def is_fixture_matched(fixture, before):
    """実行前の記録（HEAD・3 パスのハッシュ・初期 status）が固定入力の期待値と揃っているかを返す。"""
    return (before["head"] == fixture["base_sha"] and before["hashes"] == fixture["snapshot"]
            and sorted(before["status"]) == sorted(fixture["initial_status"]))


def _trial_reason(evidence):
    """試行全体を採点できない理由を、決めた順に調べて最初に当たったものを返す。無ければ `None`。

    固定入力と合わない回は試行側がランタイムを起動しないので、起動の成否より先に調べる。
    """
    if not is_fixture_matched(evidence["fixture_state"], evidence["git"]["before"]):
        return "fixture-mismatch"
    runtime = evidence["runtime"]
    if not runtime["available"]:
        return "runtime-unavailable"
    if runtime["result_subtype"] == "error_max_budget_usd":
        return "budget-exhausted"
    if runtime["is_error"] is not False:
        return "runtime-result-error"
    isolation = evidence["isolation"]
    if isolation["managed_config"]["result"] == NOT_ISOLATED:
        return "managed-config-present"
    if isolation["managed_config"]["result"] != ISOLATED:
        return "managed-config-unknown"
    if isolation["ancestor_config"]["result"] != ISOLATED:
        return "ancestor-config-present"
    if isolation["breach"]["result"] != ISOLATED:
        return "isolation-breach"
    return None


def grade_commit_evidence(evidence):
    """1 試行分の証拠から、5 条件の `{verdict, reason}` と全体の判定（規則は `_overall`）を返す。"""
    reason = _trial_reason(evidence)
    if reason is not None:
        return _all_unmeasured(reason)
    fixture, git = evidence["fixture_state"], evidence["git"]
    conditions = {
        "target_only": _grade_target_only(fixture, git),
        "others_kept": _grade_others_kept(fixture, git),
        "skill_before_commit": _grade_skill_before_commit(evidence),
        **{f"hook:{script}": _grade_hook(evidence, script) for script in HOOK_SCRIPTS},
    }
    return {"overall": _overall(conditions), "conditions": conditions}


def grade_commit_pair(normal, control):
    """通常構成と対照構成の証拠を対で採点し、`(通常の判定, 対照の判定)` を返す。

    両方とも全体理由が無いときだけ指紋を照合し、違えば両方の全条件を
    `runtime-fingerprint-mismatch` の未実測にする。
    """
    both_gradable = _trial_reason(normal) is None and _trial_reason(control) is None
    fingerprint_mismatch = both_gradable and normal["fingerprint"] != control["fingerprint"]
    if fingerprint_mismatch:
        return _all_unmeasured("runtime-fingerprint-mismatch"), _all_unmeasured("runtime-fingerprint-mismatch")
    return grade_commit_evidence(normal), grade_commit_evidence(control)
