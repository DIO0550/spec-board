#!/usr/bin/env bash
#
# `block-issue-assign.sh`(と、それが呼ぶ `issue-assign-violations.py`)の判定表。PreToolUse の入力をフックへ流し、
# Issue に assignee を付ける呼び出しの拒否と素通りが期待どおりかを 1 コマンドで確かめる。
#
# 使い方: bash .claude/hooks/lib/issue-assign-cases.sh
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# 表は 2 つで、どちらも `期待|ケース名|入力`(入力は最後の列なので `|` を含んでよい)。期待の種類は `cases-report.sh` の
# `normalize_miss`。入力の `@@` は改行、`¦` は `|` に戻してから渡す。Bash の表の入力はコマンド、MCP の表の入力は `mcp__github__issue_write` の `tool_input` の JSON。
# `cases-fixtures.sh` の `report_bash_call_cases` を使わないのは、検出器が `tool_name` で Bash を見分けるのに、
# あちらの入力(`bash_call_input`)は `tool_name` を載せないため。自リポジトリはフックがリポジトリの origin から決めるので、MCP の表の
# 自リポジトリは `@SELF_OWNER` / `@SELF_REPO`(origin の末尾 2 要素。origin が無ければどのリポジトリも自分とみなすので任意)と書く。
#
# 入力を組むのに jq を、検出器に python3 を使う。どちらかが無いと deny の行が NG になる。
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
. "$lib_dir/cases-report.sh"

hook="$lib_dir/../block-issue-assign.sh"
origin_url="$(git -C "$lib_dir/../../.." remote get-url origin 2>/dev/null || true)"
self_repo="$(python3 -c 'import re, sys; t = sys.argv[1].strip().rstrip("/").removesuffix(".git"); print("/".join([p for p in re.split(r"[/:]", t) if p][-2:]) or "o/r")' "$origin_url")"

# 表を 1 行ずつ PreToolUse の入力にしてフックへ流し、`report` で報告する。
#
# $1 ツール名(`Bash` / `mcp__github__issue_write`)
report_cases() {
  local tool_name="$1" expected label text tool_input verdict
  while IFS='|' read -r expected label text; do
    text="${text//@SELF_OWNER/${self_repo%%/*}}"
    text="${text//@SELF_REPO/${self_repo#*/}}"
    text="${text//@@/$'\n'}"
    text="${text//¦/|}"
    if [ "$tool_name" = "Bash" ]; then
      tool_input="$(jq -n --arg c "$text" '{command: $c}')"
    else
      tool_input="$text"
    fi
    verdict="$(hook_verdict_by_permission "$hook" <<<"$(jq -n --arg n "$tool_name" --argjson t "$tool_input" '{tool_name: $n, tool_input: $t}')")"
    report "$expected" "$(normalize_miss "$expected" "$verdict")" "$label"
  done
}

cases_before=$cases_reported
report_cases Bash <<'CASES'
deny|gh issue create の --assignee を止める（pr-1077 の形）|gh issue create --title t --body b --assignee @me
deny|gh issue create の -a を止める|gh issue create -t t -b b -a DIO0550
deny|gh issue create の --assignee=値 を止める|gh issue create -t t -b b --assignee=@me
deny|gh issue edit の --add-assignee を止める（pr-1455 の形）|gh issue edit 1437 --add-assignee @me
deny|&& の後ろの gh issue edit --add-assignee を止める|gh issue view 1 && gh issue edit 1 --add-assignee @me
deny|コマンド置換の中の gh issue create --assignee を止める|url="$(gh issue create -t t -b b --assignee @me)"
deny|-R に自リポジトリを書いた assign を止める|gh issue edit 1 -R {owner}/{repo} --add-assignee @me
deny|gh api の assignees への POST を止める|gh api -X POST repos/{owner}/{repo}/issues/1/assignees -f 'assignees[]=DIO0550'
deny|-X を省いて -f を送る assignees への gh api を止める|gh api repos/{owner}/{repo}/issues/1/assignees -f 'assignees[]=DIO0550'
deny|gh api で Issue を作るときの assignees[] を止める|gh api repos/{owner}/{repo}/issues -f title=t -f 'assignees[]=DIO0550'
deny|gh api の PATCH で assignees[] を送るのを止める|gh api -X PATCH repos/{owner}/{repo}/issues/1 -f 'assignees[]=DIO0550'
deny|別名 gh issue new の -a を止める|gh issue new -t t -b b -a @me
deny|-R に他リポジトリを書いても、自リポジトリの Issue の URL への assign は止める（gh は URL を優先する）|gh issue edit https://github.com/@SELF_OWNER/@SELF_REPO/issues/1 -R someone/elsewhere --add-assignee @me
deny|gh api の PATCH で --input - のヒアドキュメントに assignees を書くのを止める|gh api -X PATCH repos/{owner}/{repo}/issues/1 --input - <<'EOF'@@{"assignees":["DIO0550"]}@@EOF
deny|前の断片で書いたファイルを --input で送る assignees を止める|cat > body.json <<'EOF'@@{"assignee":"DIO0550"}@@EOF@@gh api -X PATCH repos/{owner}/{repo}/issues/1 --input body.json
deny|--input の標準入力がヒアドキュメントでないなら、確かめられないとして止める|echo '{"assignees":["x"]}' ¦ gh api -X PATCH repos/{owner}/{repo}/issues/1 --input -
pass|assignee を付けない gh issue create は通す|gh issue create -t t -b b --label flow:feature
pass|gh issue edit の --remove-assignee は通す|gh issue edit 1 --remove-assignee @me
pass|gh issue list の --assignee は通す（絞り込みで付けない）|gh issue list --assignee @me
pass|他リポジトリへの assign は通す|gh issue edit 1 -R someone/elsewhere --add-assignee @me
pass|他リポジトリの Issue の URL への assign は通す|gh issue edit https://github.com/someone/elsewhere/issues/1 --add-assignee @me
pass|gh api の PATCH で --input の JSON に assignees が無ければ通す|gh api -X PATCH repos/{owner}/{repo}/issues/1 --input - <<'EOF'@@{"title":"t"}@@EOF
pass|gh api の PATCH で assignees を空にするのは通す（外すだけ）|gh api -X PATCH repos/{owner}/{repo}/issues/1 --input - <<'EOF'@@{"assignees":[]}@@EOF
pass|本文に書いた --assignee は通す|gh issue comment 1 --body 'gh issue edit 1 --add-assignee @me はしない'
pass|gh api の assignees の GET は通す|gh api repos/{owner}/{repo}/issues/1/assignees
pass|gh api の assignees からの DELETE は通す|gh api -X DELETE repos/{owner}/{repo}/issues/1/assignees -f 'assignees[]=DIO0550'
pass|grep の引数の --add-assignee は通す|grep -rn -- "--add-assignee" .
CASES
report_cases_ran CASES "$cases_before"

cases_before=$cases_reported
report_cases mcp__github__issue_write <<'MCP_CASES'
deny|作成の assignees を止める（pr-1455 の形）|{"method":"create","owner":"@SELF_OWNER","repo":"@SELF_REPO","title":"t","body":"b","assignees":["DIO0550"]}
deny|更新の assignees を止める|{"method":"update","owner":"@SELF_OWNER","repo":"@SELF_REPO","issue_number":1,"assignees":["DIO0550"]}
pass|assignees の無い作成は通す|{"method":"create","owner":"@SELF_OWNER","repo":"@SELF_REPO","title":"t","body":"b","labels":["flow:feature"]}
pass|assignees を空にする更新は通す（外すだけ）|{"method":"update","owner":"@SELF_OWNER","repo":"@SELF_REPO","issue_number":1,"assignees":[]}
pass|他リポジトリへの assign は通す|{"method":"update","owner":"someone","repo":"elsewhere","issue_number":1,"assignees":["DIO0550"]}
MCP_CASES
report_cases_ran MCP_CASES "$cases_before"

exit "$cases_failed"
