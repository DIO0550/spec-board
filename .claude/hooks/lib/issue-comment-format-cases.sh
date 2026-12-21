#!/usr/bin/env bash
#
# PreToolUse に実際のツール入力の形を渡し、書式の判定と、必要なときだけ行う宛先の照会を確かめる。
# 使い方: bash .claude/hooks/lib/issue-comment-format-cases.sh
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
. "$lib_dir/cases-report.sh"
. "$lib_dir/cases-fixtures.sh"

root_dir="$(cd "$lib_dir/../../.." && pwd)"
self_repo="acme/widgets"
origin_url="https://github.com/$self_repo.git"
api_base="https://api.github.com/repos/$self_repo"
url='https://claude.ai/code/session_test'
valid_body="## 着手"$'\n'"セッション: $url"

fixture_dir="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$fixture_dir"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_CONFIG GIT_CONFIG_PARAMETERS
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_COUNT=0
hook_dir="$fixture_dir/hook"
hook="$hook_dir/.claude/hooks/block-issue-comment-format.sh"
other_dir="$fixture_dir/other"
no_remote_dir="$fixture_dir/no-remote"
enterprise_dir="$fixture_dir/enterprise"
upstream_dir="$fixture_dir/upstream"
override_dir="$fixture_dir/override"
ambiguous_dir="$fixture_dir/ambiguous"
rewrite_dir="$fixture_dir/rewrite"
git init -q "$fixture_dir" &&
  git -C "$fixture_dir" remote add origin "$origin_url" &&
  git init -q "$hook_dir" &&
  git -C "$hook_dir" remote add origin "$origin_url" &&
  git init -q "$other_dir" &&
  git -C "$other_dir" remote add origin https://github.com/someone/elsewhere.git &&
  git init -q "$no_remote_dir" &&
  git init -q "$enterprise_dir" &&
  git -C "$enterprise_dir" remote add origin "https://github.example.invalid/$self_repo.git" &&
  git init -q "$upstream_dir" &&
  git -C "$upstream_dir" remote add origin https://github.com/someone/elsewhere.git &&
  git -C "$upstream_dir" remote add upstream "$origin_url" &&
  git -C "$upstream_dir" config remote.upstream.gh-resolved base &&
  git init -q "$override_dir" &&
  git -C "$override_dir" remote add origin https://github.com/someone/elsewhere.git &&
  git -C "$override_dir" config remote.origin.gh-resolved "$self_repo" &&
  git init -q "$ambiguous_dir" &&
  git -C "$ambiguous_dir" remote add origin "$origin_url" &&
  git -C "$ambiguous_dir" remote add upstream https://github.com/someone/elsewhere.git &&
  git init -q "$rewrite_dir" &&
  git -C "$rewrite_dir" remote add origin "$origin_url" &&
  git -C "$rewrite_dir" config url.https://proxy.example.invalid/.insteadOf https://github.com/ || exit 1
copy_repo_files "$hook_dir" .claude/hooks/block-issue-comment-format.sh \
  .claude/hooks/lib/pre-tool-use-deny.sh .claude/hooks/lib/issue-comment-format-violations.py \
  .claude/hooks/lib/issue-flow-kind-violations.py .github/scripts/lib/detector-precondition.sh \
  .github/scripts/lib/detector-report.sh || exit 1
printf '%s\n' '不正なコメント' >"$fixture_dir/invalid.md"
printf '' >"$fixture_dir/empty.md"
printf '%s\n' "$valid_body" >"$fixture_dir/valid.md"
printf '%s\n' "$valid_body" >"$enterprise_dir/invalid.md"
printf '%s\n' '不正なコメント' >"$enterprise_dir/wrong-format.md"
lookup_log="$fixture_dir/lookups"

# 照会先を固定した合成応答。ネットワークを使わず GET の行き先と回数も検査する。
cat >"$fixture_dir/sitecustomize.py" <<'PY'
import io
import json
import os
import time
from urllib.error import HTTPError
from urllib.request import Request
import urllib.request

api = os.environ["COMMENT_CASE_API"]
lookups = os.environ["COMMENT_CASE_LOOKUPS"]
advance = float(os.environ["COMMENT_CASE_SECONDS"])
elapsed = 0.0
if advance:
    time.monotonic = lambda: elapsed
responses = {
    f"{api}/issues/1".casefold(): {"number": 1, "url": f"{api}/issues/1"},
    f"{api}/issues/2".casefold(): {"number": 2, "url": f"{api}/issues/2", "pull_request": {}},
    f"{api}/issues/comments/101".casefold(): {"id": 101, "issue_url": f"{api}/issues/1"},
    f"{api}/issues/comments/102".casefold(): {"id": 102, "issue_url": f"{api}/issues/2"},
}

def urlopen(target, *args, **kwargs):
    global elapsed
    url = target.full_url if isinstance(target, Request) else target
    method = target.get_method() if isinstance(target, Request) else "GET"
    with open(lookups, "a", encoding="utf-8") as log:
        print(f"{method} {url.casefold()}", file=log)
    if advance:
        timeout = kwargs.get("timeout", 0)
        if not 0 < timeout <= min(8, 16 - elapsed):
            raise RuntimeError("lookup used more than its remaining time budget")
        elapsed += advance
    if method == "GET" and (response := responses.get(url.casefold())) is not None:
        return io.BytesIO(json.dumps(response).encode())
    raise HTTPError(url, 404, "fixture: no matching response", {}, None)

urllib.request.urlopen = urlopen
PY

matcher='Bash|mcp__github__add_issue_comment|mcp__github__update_issue_comment'
command_line='bash "${CLAUDE_PROJECT_DIR:-.}/.claude/hooks/block-issue-comment-format.sh"'
registered=broken
if jq -e --arg matcher "$matcher" --arg command "$command_line" '
  any(.hooks.PreToolUse[]; .matcher == $matcher and
    any(.hooks[]; .type == "command" and .command == $command))
' "$root_dir/.claude/settings.json" >/dev/null; then
  registered=pass
fi
report pass "$registered" "PreToolUse が Bash、MCP の投稿・編集からフックを呼ぶ"

# deny の理由には修正に必要な 8 種類の見出しを載せる。
has_heading_list() {
  local reason="$1" heading
  for heading in '## 着手' '## 報告（フェーズ' '## 計画 v' '## 判断待ち（フェーズ' \
    '## 判断の結果' '## 検証の採否（フェーズ' '## 中断' '## 申し送り'; do
    [[ "$reason" == *"$heading"* ]] || return 1
  done
}

# 照会欄は API ルートからの相対パス。空なら照会しない。複数ならカンマで区切る。
lookup_lines() {
  local paths="$1" path
  local -a entries
  IFS=',' read -r -a entries <<<"$paths"
  for path in "${entries[@]}"; do
    printf 'GET %s\n' "$(printf '%s' "$api_base/$path" | tr '[:upper:]' '[:lower:]')"
  done
}

# CASE_TOOL と CASE_INPUT で呼び出しを指定し、照会先と判断を検査する。
CASE_CWD="$fixture_dir"
CASE_ELAPSED=0
run_case() {
  local expected="$1" paths="$2" label="$3" tool="$CASE_TOOL" input="$CASE_INPUT"
  local cwd="$CASE_CWD" elapsed="$CASE_ELAPSED" payload output status decision reason observed
  payload="$(jq -nc --arg n "$tool" --arg cwd "$cwd" --argjson input "$input" \
    '{tool_name: $n, cwd: $cwd, tool_input: $input}')" || exit 1
  : >"$lookup_log"
  output="$(env -u GH_HOST -u GH_REPO PYTHONPATH="$fixture_dir" PYTHONDONTWRITEBYTECODE=1 \
    COMMENT_CASE_API="$api_base" COMMENT_CASE_LOOKUPS="$lookup_log" COMMENT_CASE_SECONDS="$elapsed" bash "$hook" <<<"$payload")"
  status=$?
  decision="$(decide_by_permission "$output" "$status")"
  if [ "$decision" = "$expected" ]; then
    observed="$(cat "$lookup_log")"
    if [ "$observed" != "$(lookup_lines "$paths")" ]; then
      decision="照会先不一致"
    elif [ "$expected" = deny ]; then
      reason="$(jq -er '.hookSpecificOutput.permissionDecisionReason' <<<"$output")" || reason=""
      if ! has_heading_list "$reason"; then
        decision="見出しの案内なし"
      elif [ "$paths" = issues/3 ] && [[ "$reason" != *'gh pr comment'* ]]; then
        decision="宛先不明時の案内なし"
      fi
    fi
  fi
  report "$expected" "$decision" "$label"
}

cases_before=$cases_reported
while IFS='|' read -r expected paths label body; do
  body="${body//@@/$'\n'}"
  body="${body//%URL%/$url}"
  input="$(jq -nc --arg repo "$self_repo" --arg body "$body" \
    '$repo | split("/") as [$owner, $name] | {owner: $owner, repo: $name, issue_number: 1, body: $body}')" || exit 1
  CASE_TOOL=mcp__github__add_issue_comment CASE_INPUT="$input" run_case "$expected" "$paths" "$label"
done <<'ADDITIONS'
pass||着手の見出しを通す|## 着手@@セッション: %URL%
pass||報告の見出しを通す|## 報告（フェーズ 8）@@セッション: %URL%
pass||計画の見出しを通す|## 計画 v12@@セッション: %URL%
pass||判断待ちの見出しを通す|## 判断待ち（フェーズ 1）@@セッション: %URL%
pass||判断の結果の見出しを通す|## 判断の結果@@セッション: %URL%
pass||フェーズ 4 の検証の採否を通す|## 検証の採否（フェーズ 4）@@セッション: %URL%
pass||中断の見出しを通す|## 中断@@セッション: %URL%
pass||申し送りの見出しを通す|## 申し送り@@セッション: %URL%
pass||フェーズ 6 の検証の採否と HTTP の URL を通す|## 検証の採否（フェーズ 6）@@セッション: http://example.com/session
pass||本文の 3 行目以降は検査しない|## 報告（フェーズ 2）@@セッション: %URL%@@## この見出しは制限しない@@長さや根拠ラベルも検査しない
deny|issues/1|1 行目に見出しが無ければ止める|着手しました@@セッション: %URL%
deny|issues/1|一覧に無い見出しなら止める|## 進捗@@セッション: %URL%
deny|issues/1|2 行目に URL が無ければ止める|## 着手@@セッション:
deny|issues/1|3 行目に URL があっても止める|## 着手@@@@セッション: %URL%
deny|issues/1|ホストが無い URL なら止める|## 着手@@セッション: https:///session
deny|issues/1|先頭行が空なら止める|@@## 着手@@セッション: %URL%
deny|issues/1|報告のフェーズ番号 9 は止める|## 報告（フェーズ 9）@@セッション: %URL%
deny|issues/1|検証の採否のフェーズ番号 5 は止める|## 検証の採否（フェーズ 5）@@セッション: %URL%
deny|issues/1|計画 v0 は止める|## 計画 v0@@セッション: %URL%
ADDITIONS
report_cases_ran ADDITIONS "$cases_before"

cases_before=$cases_reported
while IFS='|' read -r expected paths tool label input; do
  input="${input//@OWNER/${self_repo%%/*}}"
  input="${input//@REPO/${self_repo#*/}}"
  input="${input//@@/$'\n'}"
  input="${input//%URL%/$url}"
  if [ "$tool" = Bash ]; then
    input="$(jq -nc --arg command "$input" '{command: $command}')" || exit 1
  fi
  CASE_TOOL="$tool" CASE_INPUT="$input" run_case "$expected" "$paths" "$label"
done <<'ROUTES'
pass||mcp__github__add_issue_comment|CRLF の本文を通す|{"owner":"@OWNER","repo":"@REPO","issue_number":1,"body":"## 着手\r\nセッション: %URL%\r\n"}
pass|issues/2|mcp__github__add_issue_comment|MCP の投稿が PR の会話なら書式を検査しない|{"owner":"@OWNER","repo":"@REPO","issue_number":2,"body":"不正なコメント"}
deny|issues/comments/101,issues/1|mcp__github__update_issue_comment|MCP で Issue のコメントを書式外に編集するなら止める|{"owner":"@OWNER","repo":"@REPO","comment_id":101,"body":"不正なコメント"}
pass|issues/comments/102,issues/2|mcp__github__update_issue_comment|MCP の編集が PR の会話なら書式を検査しない|{"owner":"@OWNER","repo":"@REPO","comment_id":102,"body":"不正なコメント"}
pass||mcp__github__add_issue_comment|MCP の反応だけなら通す|{"owner":"@OWNER","repo":"@REPO","issue_number":1,"reaction":"+1"}
pass||Bash|gh issue comment の正しい本文ファイルなら照会なしで通す|gh issue comment 1 --body-file valid.md
deny|issues/1|Bash|gh issue comment は本文より不正な本文ファイルを優先する|gh issue comment 1 --body '## 着手@@セッション: %URL%' --body-file invalid.md
deny|issues/1|Bash|gh api は -f による暗黙の POST の不正な書式を止める|gh api 'repos/{owner}/{repo}/issues/1/comments' -f 'body=不正なコメント'
deny|issues/1|Bash|gh api は -F の本文ファイルが不正なら止める|gh api 'repos/{owner}/{repo}/issues/1/comments' -F body=@invalid.md
deny|issues/1|Bash|gh api は -f より --input の不正な本文を優先する|gh api 'repos/{owner}/{repo}/issues/1/comments' -X POST -f 'body=## 着手@@セッション: %URL%' --input - <<'BODY'@@{"body":"不正なコメント"}@@BODY
pass||Bash|gh api の標準入力の正しい JSON を照会せずに通す|gh api 'repos/{owner}/{repo}/issues/1/comments' --input - <<'BODY'@@{"body":"## 着手\nセッション: %URL%"}@@BODY
deny|issues/comments/101,issues/1|Bash|gh api の PATCH が Issue のコメントなら書式を検査する|gh api 'repos/{owner}/{repo}/issues/comments/101' -X PATCH -f 'body=不正なコメント'
pass|issues/2|Bash|gh api の POST が PR の会話なら書式を検査しない|gh api 'repos/{owner}/{repo}/issues/2/comments' -X POST -f 'body=不正なコメント'
deny|issues/3|Bash|共有経路で宛先不明なら PR 専用経路を案内して止める|gh api 'repos/{owner}/{repo}/issues/3/comments' -f 'body=不正なコメント'
pass||Bash|gh pr comment は書式を検査しない|gh pr comment 1 -b '不正なコメント'
pass||Bash|gh issue comment の PR 明示 URL は照会しない|gh issue comment https://github.com/@OWNER/@REPO/pull/2 -b '不正なコメント'
pass||Bash|gh api の PR レビュー経路は照会しない|gh api 'repos/{owner}/{repo}/pulls/2/comments' -X POST -f 'body=不正なコメント'
pass||Bash|別リポジトリの Issue には照会しない|gh issue comment -R someone/elsewhere 1 -b '不正なコメント'
pass||Bash|GH_REPO で指定した別リポジトリのプレースホルダーを照会しない|GH_REPO=someone/elsewhere gh api 'repos/{owner}/{repo}/issues/1/comments' -f 'body=不正なコメント'
pass||Bash|同名でも別ホストを自リポジトリ扱いしない|gh api --hostname github.example.invalid repos/@OWNER/@REPO/issues/1/comments -f 'body=不正なコメント'
pass||Bash|gh api の GET は照会しない|gh api 'repos/{owner}/{repo}/issues/1/comments'
pass||Bash|gh api の DELETE は照会しない|gh api 'repos/{owner}/{repo}/issues/comments/101' -X DELETE
pass||Bash|ブラウザを開くだけなら照会しない|gh issue comment 1 --web
pass||Bash|直近のコメントの削除なら照会しない|gh issue comment 1 --delete-last --yes
pass||Bash|他のコマンドの引数にある投稿文字列は照会しない|echo "gh api repos/{owner}/{repo}/issues/1/comments -f body=bad"
ROUTES
report_cases_ran ROUTES "$cases_before"

cases_before=$cases_reported
while IFS='|' read -r expected paths directory label command; do
  command="${command//@SELF/$self_repo}"
  command="${command//@@/$'\n'}"
  command="${command//%URL%/$url}"
  input="$(jq -nc --arg command "$command" '{command: $command}')" || exit 1
  CASE_CWD="$fixture_dir/$directory" CASE_TOOL=Bash CASE_INPUT="$input" run_case "$expected" "$paths" "$label"
done <<'BASH_BOUNDARY'
deny|issues/1|.|フックが置かれた repo と同じ cwd の番号指定は検査する|gh issue comment 1 -b '不正なコメント'
pass||other|別リポジトリの cwd の番号指定を照会しない|gh issue comment 1 -b '不正なコメント'
pass||other|別リポジトリの cwd のプレースホルダーを照会しない|gh api 'repos/{owner}/{repo}/issues/1/comments' -f body=bad
pass||no-remote|origin がない cwd の番号指定を照会しない|gh issue comment 1 -b '不正なコメント'
pass||no-remote|origin がない cwd のプレースホルダーを照会しない|gh api 'repos/{owner}/{repo}/issues/1/comments' -f body=bad
pass||enterprise|別ホストの cwd で API のホストが未指定なら照会しない|gh api 'repos/@SELF/issues/1/comments' -f body=bad
pass||.|GH_HOST が別ホストなら同じ名前でも API を照会しない|GH_HOST=github.example.invalid gh api 'repos/@SELF/issues/1/comments' -f body=bad
deny|issues/1|enterprise|公開 GitHub を明示した API は別ホストの cwd の名前でプレースホルダーを展開する|gh api --hostname github.com 'repos/{owner}/{repo}/issues/1/comments' -f body=bad
deny|issues/1|.|GH_REPO が別ホストでも API のホストとリポジトリが明示されていれば検査する|GH_REPO=github.example.invalid/someone/elsewhere gh api --hostname github.com 'repos/@SELF/issues/1/comments' -f body=bad
deny|issues/1|enterprise|公開 GitHub ホストを明示した API は別ホストの cwd でも検査する|gh api --hostname github.com 'repos/@SELF/issues/1/comments' -f body=bad
deny|issues/1|other|自リポジトリの Issue URL は別 cwd でも検査する|gh issue comment https://github.com/@SELF/issues/1 -b '不正なコメント'
deny|issues/1|other|自リポジトリの -R 指定は別 cwd でも検査する|gh issue comment -R @SELF 1 -b '不正なコメント'
deny|issues/1|other|自リポジトリの GH_REPO は別 cwd のプレースホルダーに優先する|GH_REPO=@SELF gh api 'repos/{owner}/{repo}/issues/1/comments' -f body=bad
deny|issues/1|other|自リポジトリの明示 API 経路は別 cwd でも検査する|gh api 'repos/@SELF/issues/1/comments' -f body=bad
pass||.|cd の後の暗黙の番号指定は元の cwd で照会しない|cd other && gh issue comment 1 -b '不正なコメント'
pass||.|cd の後の暗黙のプレースホルダーは元の cwd で照会しない|cd other && gh api 'repos/{owner}/{repo}/issues/1/comments' -f body=bad
pass||.|別ホストへの cd 後は API にリポジトリ名が明記されても照会しない|cd enterprise && gh api 'repos/@SELF/issues/1/comments' -f body=bad
pass||.|cd 後の相対本文ファイルを移動前の cwd から読まない|cd enterprise && gh issue comment https://github.com/@SELF/issues/1 --body-file invalid.md
deny|issues/1|enterprise|別 cwd の独立した呼び出しは明示ホストと相対本文で検査する|gh api --hostname github.com 'repos/@SELF/issues/1/comments' -F body=@wrong-format.md
deny|issues/1|.|2 行目のホストが未評価の環境変数なら止める|gh issue comment 1 -b "## 着手@@セッション: https://${SESSION_HOST}"
pass||.|3 行目の未評価の環境変数は検査しない|gh issue comment 1 -b "## 着手@@セッション: %URL%@@${BODY}"
pass||.|フラグなしなら対話入力を照会しない|gh issue comment 1
pass||.|エディタ入力は照会しない|gh issue comment 1 --editor
pass||.|エディタと本文を併用すると gh が引数エラーにするので照会しない|gh issue comment 1 --editor --body bad
deny|issues/1|.|明示した空の本文は対話入力ではない|gh issue comment 1 --body ''
deny|issues/1|.|空の本文ファイルは対話入力ではない|gh issue comment 1 --body-file empty.md
deny|issues/1|.|エディタを false にした明示本文は検査する|gh issue comment 1 --editor=false -b bad
deny|issues/1|.|コマンド置換のあとで上書きされる本文で投稿を通さない|result="$(gh issue comment 1 -F invalid.md)"@@cat >invalid.md <<'EOF'@@## 着手@@セッション: %URL%@@EOF
pass||.|同じ呼び出しで先に置いた本文ファイルから直接投稿する|cat >written.md <<'EOF'@@## 着手@@セッション: %URL%@@EOF@@gh issue comment 1 -F written.md
pass||.|親側で書き換えない本文ならコマンド置換でも読める|result="$(gh issue comment 1 -F valid.md)"
deny|issues/1|upstream|番号指定は origin より gh が選択済みの upstream が優先|gh issue comment 1 -b bad
deny|issues/1|upstream|API のプレースホルダーも選択済みの upstream が優先|gh api 'repos/{owner}/{repo}/issues/1/comments' -f body=bad
deny|issues/1|override|対象が owner/repo で保存された gh の既定値も使う|gh issue comment 1 -b bad
pass||ambiguous|既定のない複数リモートで番号が来ても宛先を推測しない|gh issue comment 1 -b bad
pass||ambiguous|既定のない複数リモートで API の宛先を推測しない|gh api 'repos/{owner}/{repo}/issues/1/comments' -f body=bad
deny|issues/1|ambiguous|複数リモートでも明示した自リポジトリは検査する|gh issue comment -R @SELF 1 -b bad
deny|issues/1|rewrite|接続用の URL 書き換えでは gh の検査対象を変えない|gh issue comment 1 -b bad
deny|issues/1|.|最初に拒否が確定したら後続の照会をしない|gh issue comment 1 -b bad; gh issue comment 2 -b bad
BASH_BOUNDARY
report_cases_ran BASH_BOUNDARY "$cases_before"

# 同じ URL の書き換えをフック設置側に設定しても、MCP の自リポジトリは raw origin で識別する。
git -C "$hook_dir" config url.https://proxy.example.invalid/.insteadOf https://github.com/ || exit 1
input="$(jq -nc --arg repo "$self_repo" '$repo | split("/") as [$owner, $name] |
  {owner: $owner, repo: $name, issue_number: 1, body: "不正なコメント"}')" || exit 1
CASE_TOOL=mcp__github__add_issue_comment CASE_INPUT="$input" run_case deny issues/1 "接続用の URL 書き換えでは MCP の検査対象を変えない"
# fetch が使う最初の URL を後続の URL で上書きしない。
git -C "$hook_dir" config --add remote.origin.url https://github.com/someone/elsewhere.git || exit 1
CASE_TOOL=mcp__github__add_issue_comment CASE_INPUT="$input" run_case deny issues/1 "複数の origin URL では最初の自リポジトリを検査する"
input_other="$(jq -nc '{owner: "someone", repo: "elsewhere", issue_number: 1, body: "不正なコメント"}')" || exit 1
CASE_TOOL=mcp__github__add_issue_comment CASE_INPUT="$input_other" run_case pass "" "複数の origin URL では後続の別リポジトリを検査しない"
git -C "$hook_dir" config --unset-all remote.origin.url '^https://github\.com/someone/elsewhere\.git$' || exit 1
git -C "$hook_dir" config --unset url.https://proxy.example.invalid/.insteadOf || exit 1

# PR の編集を 2 回の照会で特定した時点で予算を使い切る。次の候補への GET を行わない。
input="$(jq -nc --arg command "
gh api 'repos/$self_repo/issues/comments/102' -X PATCH -f body=bad
gh issue comment 2 -b bad
" '{command: $command}')" || exit 1
CASE_ELAPSED=8 CASE_CWD="$fixture_dir" CASE_TOOL=Bash CASE_INPUT="$input" run_case deny issues/comments/102,issues/2 "コメント編集も同じ予算を使い、残り時間が無ければ照会しない"

exit "$cases_failed"
