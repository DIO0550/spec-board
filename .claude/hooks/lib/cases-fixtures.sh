#!/usr/bin/env bash
#
# フックの判定表(`*-cases.sh`)が共有する、ケースの前提の置き方。落ちる検出器・起動できないコマンド・
# 本体が同じテストヘルパーを渡されたパスへ置くものと、呼ばれるたびに決めた応答を返す `gh` を置くものと、
# サブエージェントの中の呼び出しの入力と Bash の呼び出しの入力を組むものと、フックを一時ディレクトリへ
# 写すものと、Bash の呼び出しの判定表をフックへ流すもの。
#
# 使う側: lib/pre-push-detector-cases.sh / lib/edit-detector-cases.sh / lib/import-rule-cases.sh /
# lib/verification-agent-cases.sh / lib/parent-session-edit-cases.sh / lib/issue-flow-kind-cases.sh /
# lib/git-add-all-cases.sh / lib/commit-md-heading-cases.sh / lib/issue-comment-format-cases.sh /
# .github/scripts/check-pr-closing-issue-cases.sh / .github/scripts/check-red-tests-cases.sh /
# .github/scripts/select-pr-pages-treatment-cases.sh
#
# 終了コードと出力の組を実物の検出器や GitHub の API から決まった形で作れないので、判定表はそれらを
# スタブで作る(ここに置くのは 2 本以上の判定表が同じ形で使うスタブ。報告の行を出すスタブは報告の綴りが
# 違うので各判定表が持つ)。
#
# 起動できない python3 は、起動すると 127 で落ちる。`command -v python3` で疎通を見る実装は
# これを見つけてしまい、検出器を走らせて「落ちた」と読む(起動して見る `python3_usable` は
# 無いものと扱う)。

cases_fixtures_repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"

# サブエージェントの中の PreToolUse で、session_id と tool_input の間に挟むフィールドを出す(`,` で終わる)。
# サブエージェントの中の呼び出しは、入力に `agent_id` / `agent_type` が載る(並びは実物の入力に合わせた)。
#
# $1 ツール名
subagent_call_fields() {
  printf '"agent_id":"ab90e859b438c06a1","agent_type":"implementer","hook_event_name":"PreToolUse","tool_name":"%s",' "$1"
}

# 起動するとすぐ落ちる検出器のスタブを置く。どれも報告の行を出さない。
#
# $1 落ち方(`crash` は traceback、`summary-exit1` は要約の行だけを出して exit 1、
#    `usage` は使い方を出して exit 2)
# $2 スタブを書くパス
place_failing_detector() {
  local failure="$1" target="$2"
  case "$failure" in
    crash) printf 'raise RuntimeError("判定表: 検出器が途中で落ちる")\n' >"$target" ;;
    summary-exit1) printf 'import sys\nprint("違反は 0 件")\nsys.exit(1)\n' >"$target" ;;
    usage) printf 'import sys\nprint("使い方: 検査する対象を渡す")\nsys.exit(2)\n' >"$target" ;;
  esac
}

# 起動すると 127 で落ちるコマンドを置き、PATH の先頭に足す値を返す。`broken` 以外なら空。
#
# $1 コマンド名(`python3` / `jq` など)
# $2 `broken` なら置く
# $3 置き場のディレクトリ(その下の `broken-bin/` に置く。後ろのケースへ残さないよう呼び出し側が消す)
broken_command_path_prefix() {
  [ "$2" = "broken" ] || return 0
  mkdir -p "$3/broken-bin"
  printf '#!/usr/bin/env bash\nexit 127\n' >"$3/broken-bin/$1"
  chmod +x "$3/broken-bin/$1"
  printf '%s:' "$3/broken-bin"
}

# 呼ばれるたびに `STUB_REPLIES` の語を 1 つずつ応答にする `gh` のスタブを `<置き場>/bin/gh` に置く。
# n 回目の呼び出しは n 語目を使い、語が尽きたら $2 を使う。語が `fail` なら `gh: HTTP 502` を出して
# exit 1、それ以外は `$STUB_DIR/<語>.json` を出す。呼ばれた回数は `$STUB_COUNT_FILE` に書く。
# 引数(クエリ)は読まない。
#
# $1 置き場のディレクトリ(PATH の先頭に `<置き場>/bin` を足して使う)
# $2 語が尽きたときの語
place_gh_reply_stub() {
  local dir="$1" exhausted="$2"
  mkdir -p "$dir/bin"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'exhausted_reply=%q\n' "$exhausted"
    cat <<'STUB'
calls=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
echo "$calls" >"$STUB_COUNT_FILE"
read -ra replies <<<"$STUB_REPLIES"
reply="${replies[$((calls - 1))]:-$exhausted_reply}"
if [ "$reply" = fail ]; then
  echo "gh: HTTP 502" >&2
  exit 1
fi
cat "$STUB_DIR/$reply.json"
STUB
  } >"$dir/bin/gh"
  chmod +x "$dir/bin/gh"
}

# リポジトリのファイルを、リポジトリと同じ相対位置で写し先へ写す(判定表がフックを一時ディレクトリで走らせるため)。
#
# $1 写し先のディレクトリ
# $2 以降 リポジトリのルートからの相対パス
copy_repo_files() {
  local dest="$1" path
  shift
  for path in "$@"; do
    mkdir -p "$dest/$(dirname "$path")"
    cp "$cases_fixtures_repo_dir/$path" "$dest/$path"
  done
}

# 深さの違う 2 つの `__tests__/`(`a/__tests__/` と `b/c/__tests__/`)の `setup.ts` に、本体が同じヘルパーを置く。
#
# $1 置き場のディレクトリ(`src` にあたるもの)
place_duplicate_helpers() {
  local folder
  for folder in "$1/a/__tests__" "$1/b/c/__tests__"; do
    mkdir -p "$folder"
    printf 'function openedAt(path: string) {\n  return OpenedDocument.create({ path, document: sampleDocument() });\n}\n' \
      >"$folder/setup.ts"
  done
}

# Bash の PreToolUse でフックへ渡す JSON を書く(`tool_input.command` だけを載せる)。
#
# $1 フックへ渡すコマンド
bash_call_input() {
  jq -n --arg c "$1" '{tool_input: {command: $c}}'
}

# 標準入力の判定表を 1 行ずつ Bash の PreToolUse の入力にして PreToolUse フックへ流し、`report` で報告する。
# `cases-report.sh` を source した判定表から呼ぶ。
#
# 表の 1 行は `期待|ケース名|コマンド`(コマンドは最後の列なので `|` を含んでよい)。期待の種類は `cases-report.sh` の
# `normalize_miss`。コマンドの `@@` は改行に、`⇥` はタブに戻してから渡す。判定は `cases-report.sh` の
# `hook_verdict_by_permission`。
#
# ケースをファイルに置くのは、Bash で打って確かめると、deny の行は配線したあとのフック自身に止められるから。
#
# 入力を組むのに jq を使う(`bash_call_input`)ので、jq が無いと deny の行が NG になる。
# `harness/githooks/pre-push` は jq がある環境でだけ走らせる。
#
# $1 フックのパス
report_bash_call_cases() {
  local hook="$1" expected label command verdict
  while IFS='|' read -r expected label command; do
    command="${command//@@/$'\n'}"
    command="${command//⇥/$'\t'}"
    verdict="$(hook_verdict_by_permission "$hook" <<<"$(bash_call_input "$command")")"
    report "$expected" "$(normalize_miss "$expected" "$verdict")" "$label"
  done
}
