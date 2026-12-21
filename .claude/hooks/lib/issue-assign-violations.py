#!/usr/bin/env python3
"""Issue に assignee を付ける呼び出しを見つける。

`AGENTS.md`「Issue に紐づいて起動したら、セッションの URL を Issue に残す」は、自分で進める Issue に assign しない
ことを求める。assign はそれを起点に起動するルーティンへ任せる合図なので、エージェントが付けると同じ Issue を
2 つのセッションが並行して進める（`parallel-issue-work`）。規範を読んでいても作成の呼び出しに混ぜて付けた
実例があるので、付ける呼び出しそのものを見る。

assign とみなす呼び出しは次のとおり（自リポジトリへのものだけ。決め方は `issue-flow-kind-violations.py` の
`targets_self`）。

- `mcp__github__issue_write` の `assignees` が空でない（`create` / `update` を問わない）
- Bash の `gh issue create`（別名 `gh issue new`）の `-a` / `--assignee`
- Bash の `gh issue edit` の `--add-assignee`（`--remove-assignee` は外すだけなので通す）。宛先は、Issue の URL を
  渡していればその URL のリポジトリ（gh は `-R` より URL を優先する）、無ければ `-R` / `GH_REPO`
- Bash の `gh api` で、エンドポイントが `repos/<owner>/<repo>/issues/<番号>/assignees` の POST、または
  `repos/<owner>/<repo>/issues[/<番号>]` への POST / PATCH で `assignee` / `assignees` を送るもの。送るものは
  `--input` があればその JSON（gh は `-f` / `-F` を URL のクエリに回す）、無ければ `-f` / `-F` のフィールド。
  `--input` の JSON を確定できなければ（ファイルが無い・標準入力がヒアドキュメントでない・JSON のオブジェクトで
  ない）、assign かどうかを確かめられないとして止める

報告する違反は 1 種類。

- `issue-assign` — 自リポジトリの Issue に assignee を付ける

**Bash の字句への分け方は `issue-flow-kind-violations.py` のものを import して使う。** 本文や他のコマンドの引数に
書いた `--assignee` を assign と取り違えない規則を 2 本で持たないため（字句に分けられない Bash は、`gh` を
含むときだけ止める）。

使い方:
    issue-assign-violations.py --origin-url <URL>   # 標準入力に PreToolUse の JSON

違反があれば報告の行と直し方を標準出力へ出して終了コード 1、無ければ何も出さずに 0。
"""

import importlib.util
import json
import os
import re
import sys
from typing import NamedTuple

sys.dont_write_bytecode = True
_spec = importlib.util.spec_from_file_location(
    "issue_flow_kind_violations", os.path.join(os.path.dirname(os.path.abspath(__file__)), "issue-flow-kind-violations.py")
)
lexer = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(lexer)

KINDS = ("issue-assign",)
(ASSIGN,) = KINDS

ISSUE_EDIT_FLAGS = lexer.FlagSpec(
    names={
        **lexer.ISSUE_CREATE_FLAGS.names,
        "--add-assignee": "add-assignee", "--remove-assignee": "remove-assignee",
        "--add-label": "add-label", "--remove-label": "remove-label",
        "--add-project": "add-project", "--remove-project": "remove-project",
        "--remove-milestone": "remove-milestone",
    },
    valued=lexer.ISSUE_CREATE_FLAGS.valued
    | frozenset({"add-assignee", "remove-assignee", "add-label", "remove-label", "add-project", "remove-project"}),
)
# `gh issue create`（別名 `new`）は `-a`、`gh issue edit` は `--add-assignee` で付ける。
ASSIGN_FLAGS = {"create": "assignee", "new": "assignee", "edit": "add-assignee"}
ISSUE_URL = re.compile(r"^https?://[^/]+/([^/]+/[^/]+)/(?:issues|pull)/[0-9]+")
API_ASSIGNEES_ENDPOINT = re.compile(r"(?:^|/)repos/([^/]+/[^/]+)/issues/[^/]+/assignees/?$")
API_ISSUE_ENDPOINT = re.compile(r"(?:^|/)repos/([^/]+/[^/]+)/issues(?:/[^/]+)?/?$")
ASSIGNEE_FIELD_KEYS = frozenset({"assignee", "assignees", "assignees[]"})
ASSIGNEE_JSON_KEYS = ("assignee", "assignees")
MCP_ISSUE_WRITE = "mcp__github__issue_write"
USAGE = "使い方: issue-assign-violations.py --origin-url <URL>（標準入力に PreToolUse の JSON のオブジェクト）"


class Finding(NamedTuple):
    """1 件の違反。"""

    kind: str
    target: str
    detail: str


def assigns_in_self(repo: str | None, context: "lexer.Context") -> bool:
    """宛先が自リポジトリか。`{owner}` などの綴りは gh がカレントのリポジトリで埋めるので自リポジトリとみなす。

    @param repo 明示された宛先（無ければ None）
    @param context 判定の周りの事実
    @returns 自リポジトリなら True
    """
    uses_placeholder = repo is not None and any(placeholder in repo for placeholder in lexer.SELF_PLACEHOLDERS)
    return uses_placeholder or lexer.targets_self(repo, context)


def issue_finding(env: dict[str, str], args: tuple[str, ...], context: "lexer.Context") -> Finding | None:
    """`gh issue` の後ろの語が、assignee を付ける作成・編集なら報告する。

    @param env 頭の `VAR=val`
    @param args `gh issue` の後ろの語
    @param context 判定の周りの事実
    @returns 違反なら Finding。対象外なら None
    """
    flags = lexer.parse_flags(args, ISSUE_EDIT_FLAGS)
    positionals = [value for name, value in flags if name == ""]
    subcommand = positionals[0] if positionals else ""
    assign_flag = ASSIGN_FLAGS.get(subcommand)
    if assign_flag is None:
        return None
    assignees = [value for name, value in flags if name == assign_flag]
    url_repos = [url.group(1) for value in positionals[1:] if (url := ISSUE_URL.match(value))]
    repos = url_repos or [([value for name, value in flags if name == "repo"] or [env.get("GH_REPO")])[-1]]
    assigns = bool(assignees) and any(assigns_in_self(repo, context) for repo in repos)
    if not assigns:
        return None
    return Finding(ASSIGN, f"gh issue {subcommand}", f"assignee を付ける（{', '.join(assignees)}）")


def sent_assignee(flags: list[tuple[str, str]], segment: "lexer.Segment", context: "lexer.Context") -> str | None:
    """Issue の作成・更新が送るものに assignee があるかを見る。

    @param flags `gh api` のフラグと値の並び
    @param segment コマンド
    @param context 判定の周りの事実
    @returns assignee を送るなら報告の文。`--input` を確定できなければその理由の文。送らないなら None
    """
    inputs = [value for name, value in flags if name == "input"]
    if not inputs:
        field_keys = {value.partition("=")[0] for name, value in flags if name in ("field", "raw-field")}
        return "assignee を付ける" if field_keys & ASSIGNEE_FIELD_KEYS else None
    # `--input` があると、gh はその最後の 1 つを本文として送る。
    path = inputs[-1]
    raw = lexer.stdin_body(segment, "--input -") if path == "-" else lexer.read_body_file(path, context)
    payload = json_object(raw) if isinstance(raw, str) else None
    if payload is None:
        reason = raw.reason if isinstance(raw, lexer.Unreadable) else "--input が JSON のオブジェクトでない"
        return f"assign かどうかを確定できない（{reason}）"
    return "assignee を付ける" if any(payload.get(key) for key in ASSIGNEE_JSON_KEYS) else None


def json_object(text: str) -> dict | None:
    """文字列を JSON のオブジェクトとして読む。

    @param text 文字列
    @returns オブジェクト。JSON でないか、オブジェクトでなければ None
    """
    try:
        payload = json.loads(text)
    except json.JSONDecodeError:
        return None
    return payload if isinstance(payload, dict) else None


def api_finding(args: tuple[str, ...], segment: "lexer.Segment", context: "lexer.Context") -> Finding | None:
    """`gh api` の後ろの語が、Issue に assignee を付けるものなら報告する。

    @param args `gh api` の後ろの語
    @param segment コマンド（`--input -` の標準入力を読む）
    @param context 判定の周りの事実
    @returns 違反なら Finding。対象外なら None
    """
    flags = lexer.parse_flags(args, lexer.API_FLAGS)
    endpoint = next((value for name, value in flags if name == ""), "").split("?", 1)[0]
    methods = [value.upper() for name, value in flags if name == "method"]
    sends_body = any(name in lexer.API_BODY_FLAGS for name, _ in flags)
    method = methods[-1] if methods else ("POST" if sends_body else "GET")
    assignees_endpoint = API_ASSIGNEES_ENDPOINT.search(endpoint)
    issue_endpoint = API_ISSUE_ENDPOINT.search(endpoint)
    adds_to_assignees = assignees_endpoint is not None and method == "POST"
    writes_issue = issue_endpoint is not None and method in ("POST", "PATCH")
    matched = assignees_endpoint if adds_to_assignees else issue_endpoint if writes_issue else None
    if matched is None or not assigns_in_self(matched.group(1), context):
        return None
    detail = "assignee を付ける" if adds_to_assignees else sent_assignee(flags, segment, context)
    return Finding(ASSIGN, f"gh api {endpoint}", detail) if detail else None


def segment_finding(segment: "lexer.Segment", context: "lexer.Context") -> Finding | None:
    """1 つのコマンドが assign なら報告する。

    @param segment コマンド
    @param context 判定の周りの事実
    @returns 違反なら Finding。assign でなければ None
    """
    env, words = lexer.split_command_prefixes(segment.words)
    if words[:1] != ("gh",):
        return None
    if words[1:2] == ("issue",):
        return issue_finding(env, words[2:], context)
    if words[1:2] == ("api",):
        return api_finding(words[2:], segment, context)
    return None


def bash_findings(command: str, context: "lexer.Context") -> list[Finding]:
    """Bash のコマンドに含まれる assign を、コマンド置換の中も含めて 1 件ずつ報告する。

    @param command コマンド全体
    @param context 判定の周りの事実
    @returns 違反の並び。字句に分けられず `gh` を含むなら、確かめられないとして 1 件
    """
    scanned = lexer.scan(command)
    tokens = lexer.split_tokens(scanned.text) if isinstance(scanned, lexer.Scanned) else scanned
    if isinstance(tokens, lexer.Unreadable):
        unreadable = [Finding(ASSIGN, "Bash のコマンド", f"assign かどうかを確定できない（{tokens.reason}）")]
        return unreadable if lexer.MENTIONS_GH.search(command) else []
    findings: list[Finding] = []
    for segment in lexer.split_segments(tokens, scanned.bodies):
        finding = segment_finding(segment, context)
        findings += [finding] if finding else []
        # `cat > P <<EOF` で書いたファイルを、後ろの `--input P` で読めるようにする。
        context = lexer.remember_written(segment, context)
    nested = [finding for inner in scanned.nested for finding in bash_findings(inner, context)]
    return findings + nested


def mcp_findings(tool_input: dict, context: "lexer.Context") -> list[Finding]:
    """`mcp__github__issue_write` が assignee を付けるなら報告する。

    @param tool_input ツールの入力
    @param context 判定の周りの事実
    @returns 違反の並び
    """
    assignees = [name for name in tool_input.get("assignees") or [] if isinstance(name, str)]
    repo = f"{tool_input.get('owner', '')}/{tool_input.get('repo', '')}"
    assigns = bool(assignees) and lexer.targets_self(repo, context)
    if not assigns:
        return []
    return [Finding(ASSIGN, f"{MCP_ISSUE_WRITE}（{tool_input.get('method', '')}）", f"assignee を付ける（{', '.join(assignees)}）")]


def findings_for(hook_input: dict, context: "lexer.Context") -> list[Finding]:
    """フックの入力から、違反を集める。

    @param hook_input PreToolUse の入力
    @param context 判定の周りの事実
    @returns 違反の並び
    """
    tool_input = hook_input.get("tool_input") or {}
    tool_name = hook_input.get("tool_name")
    if tool_name == MCP_ISSUE_WRITE:
        return mcp_findings(tool_input, context)
    command = tool_input.get("command")
    is_bash_command = tool_name == "Bash" and isinstance(command, str)
    return bash_findings(command, context) if is_bash_command else []


def guidance() -> str:
    """報告の後ろに付ける直し方。

    @returns 直し方の文
    """
    return """
assign は、それを起点に起動するルーティンへ Issue を任せる合図です。エージェントが付けると、同じ Issue を
別のセッションが並行して進めます（parallel-issue-work）。

1. このセッションで進める Issue なら、assignee を外して呼び直す（着手の印はセッション URL のコメントが担う）
2. ルーティンへ任せたいなら、人が GitHub の画面で assign する

規範: AGENTS.md「Issue に紐づいて起動したら、セッションの URL を Issue に残す」"""


def main() -> int:
    """標準入力の PreToolUse の JSON を判定し、違反を報告する。

    @returns 違反が無ければ 0、あれば 1、引数が違うか入力が JSON のオブジェクトでなければ 2
    """
    arguments = sys.argv[1:]
    has_origin_url = len(arguments) == 2 and arguments[0] == "--origin-url"
    if not has_origin_url:
        print(USAGE)
        return 2
    try:
        hook_input = json.loads(sys.stdin.read())
    except json.JSONDecodeError:
        print(USAGE)
        return 2
    if not isinstance(hook_input, dict):
        print(USAGE)
        return 2
    findings = findings_for(hook_input, lexer.context_for(hook_input, arguments[1]))
    if not findings:
        return 0
    for finding in findings:
        print(f"[{finding.kind}] {finding.target}: {finding.detail}")
    print(guidance())
    return 1


if __name__ == "__main__":
    sys.exit(main())
