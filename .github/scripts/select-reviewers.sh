#!/usr/bin/env bash
#
# `implementation-flow` フェーズ 6 で呼ぶレビューエージェントを、`origin/main` との共通祖先からの差分
# （コミット前の変更と未追跡ファイルを含む）から選んで出す。
#
# 使い方: bash .github/scripts/select-reviewers.sh
# 出力: 第 1 段で呼ぶエージェントを `第 1 段: <エージェント>` の 1 行ずつと、
# `第 2 段: test-reviewer` か `第 2 段: 無し` の 1 行。語は大文字・小文字を区別せずに当てる。
# 作業ツリーのルートの特定・一時ディレクトリの作成・`origin/main` との共通祖先・差分の取得・本文の読み取りの
# どれかに失敗すると、一覧を出さず標準エラーへ理由を出して exit 1 で終わる。
set -uo pipefail

# SKILL.md の「実行されるコード」が指すパス。書き方は `reviewer_conditions` のパス条件と同じ。
executed_code_paths='src/ src-tauri/ .claude/hooks/ .github/scripts/ harness/githooks/ harness/records/*.sh'

# SKILL.md フェーズ 6 の表の呼ぶ条件を、`エージェント|段|パス|語` の 1 行 1 エージェントで表の順に出す。
# パスは空白区切りで、`常に` / `実行されるコード` を綴りのまま置く。語は `/` 区切り。
# 表と食い違うと `select-reviewers-cases.sh` が落ちる。
# 実行時に SKILL.md の表を読まないのは、読むと表の書き換えが「実行されるコード」の変更に当たらず
# test-reviewer が呼ばれなくなり、人向けの言い回しが構文になるため。
reviewer_conditions() {
  cat <<'REVIEWER_CONDITIONS'
solution-reviewer|1|常に|
duplication-reviewer|1|常に|
comment-reviewer|1|常に|
naming-reviewer|1|常に|
structure-reviewer|1|src/|
performance-reviewer|1|src/ src-tauri/|
over-guard-reviewer|1|実行されるコード|
ui-reviewer|1|.tsx docs/spec-board/board-view-spec.md|UI 案/spec-board.html
security-reviewer|1|src/lib/ src/domains/markdown/ src-tauri/ package.json pnpm-lock.yaml .github/ .claude/hooks/ .claude/agents/ .claude/settings.json harness/githooks/|innerHTML/url(
harness-reviewer|1|AGENTS.md rules/ docs/ .claude/ .github/ harness/|
test-reviewer|2|実行されるコード|
REVIEWER_CONDITIONS
}

# 変更パスがパス条件と同じディレクトリにあり、ファイル名部分で glob に当たるか。
# パス全体を glob に当てると `*` が `/` をまたぎ、`harness/records/a/b.sh` まで当たる。
#
# $1 変更パス
# $2 `*` を含むパス条件
glob_matches_in_same_dir() {
  [ "${1%/*}" = "${2%/*}" ] || return 1
  [[ "${1##*/}" == ${2##*/} ]]
}

# 変更パス 1 つがパス条件 1 つに当たるか。`/` で終わる条件はルートからの前方一致、`*` を含む条件は
# ファイル名部分だけの glob、`.` で始まり `/` を含まない条件は拡張子、それ以外は完全一致で当てる。
#
# $1 変更パス
# $2 パス条件
path_matches() {
  case "$2" in
    */) [[ "$1" == "$2"* ]] ;;
    *'*'*) glob_matches_in_same_dir "$1" "$2" ;;
    */*) [ "$1" = "$2" ] ;;
    .*) [[ "$1" == *"$2" ]] ;;
    *) [ "$1" = "$2" ] ;;
  esac
}

# 変更パスのどれかが、空白区切りのパス条件のどれかに当たるか。
#
# $1 空白区切りのパス条件
any_path_matches() {
  local patterns pattern path
  read -ra patterns <<<"$1"
  for pattern in "${patterns[@]}"; do
    for path in "${changed_paths[@]}"; do
      path_matches "$path" "$pattern" && return 0
    done
  done
  return 1
}

# 差分の本文が、`/` 区切りの語のどれかを大文字・小文字を区別せずに含むか。本文を読めなければ、
# 標準エラーへ理由を出して exit 1 で終わる。
#
# $1 `/` 区切りの語
any_word_matches() {
  local words word status
  IFS='/' read -ra words <<<"$1"
  for word in "${words[@]}"; do
    grep -qiF -- "$word" "$diff_text"
    status=$?
    [ "$status" -eq 0 ] && return 0
    [ "$status" -eq 1 ] && continue
    echo 'select-reviewers: 差分の本文を読めないため、一覧を出さずに止める' >&2
    exit 1
  done
  return 1
}

# 1 行の呼ぶ条件に差分が当たるか。
#
# $1 空白区切りのパス条件
# $2 `/` 区切りの語
condition_matches() {
  local paths="$1"
  [ "$paths" = 常に ] && return 0
  [ "$paths" = 実行されるコード ] && paths="$executed_code_paths"
  any_path_matches "$paths" && return 0
  any_word_matches "$2"
}

# 未追跡ファイルの一覧を NUL 区切りで `untracked_list` へ書く。
write_untracked_list() {
  git ls-files --others --exclude-standard -z >"$untracked_list"
}

# 変更パスの一覧（`base` からの差分と未追跡ファイル）を NUL 区切りで `path_list` へ書く。
write_changed_paths() {
  {
    git diff --no-renames --name-only -z "$base" &&
      cat -- "$untracked_list"
  } >"$path_list"
}

# 未追跡のパス 1 つの中身を `diff_text` へ足す。シンボリックリンクはリンク先を読まずリンク先のパス文字列を、
# ディレクトリ（入れ子のリポジトリ・worktree）は何も足さない。どちらも git が差分で中身を辿らない形に合わせる。
# ファイルの中身の後ろには改行を足し、改行で終わらないファイルの末尾と次のファイルの先頭で語がつながらないようにする。
#
# $1 未追跡のパス
append_untracked_content() {
  if [ -L "$1" ]; then
    readlink -- "$1" >>"$diff_text"
    return
  fi
  [ -d "$1" ] && return 0
  # 引数で渡すと `-` という名前のファイルを cat が標準入力と読み、呼び出し側のループが読む一覧の残りを食う。
  cat <"$1" >>"$diff_text" || return 1
  echo >>"$diff_text"
}

# 語を当てる本文（`base` からの差分と未追跡ファイルの中身）を `diff_text` へ書く。
# 利用者の diff.external や textconv が本文を差し替えると、語が当たらなくなるため切る。
write_diff_text() {
  local path
  git diff --no-renames --no-ext-diff --no-textconv "$base" >"$diff_text" || return 1
  while IFS= read -r -d '' path; do
    append_untracked_content "$path" || return 1
  done <"$untracked_list"
}

# 判定に使う一時ファイル（未追跡ファイルの一覧・変更パスの一覧・差分の本文）をすべて書く。
write_diff_inputs() {
  write_untracked_list && write_changed_paths && write_diff_text
}

cd "$(git rev-parse --show-toplevel)" || exit 1

if ! base="$(git merge-base origin/main HEAD)"; then
  echo 'select-reviewers: origin/main との共通祖先が取れないため、一覧を出さずに止める' >&2
  exit 1
fi

# 失敗を「当たらない」と取り違えないよう、一時ファイルへ書いてから終了コードを確かめる。
if ! scratch="$(mktemp -d)"; then
  echo 'select-reviewers: 一時ディレクトリを作れないため、一覧を出さずに止める' >&2
  exit 1
fi
trap 'rm -rf "$scratch"' EXIT
path_list="$scratch/paths"
# 語を当てる本文。変数に入れずファイルにするのは、未追跡のバイナリの NUL でコマンド置換が警告を出すため。
diff_text="$scratch/diff"
untracked_list="$scratch/untracked"
if ! write_diff_inputs; then
  echo 'select-reviewers: 差分を取れないため、一覧を出さずに止める' >&2
  exit 1
fi

changed_paths=()
while IFS= read -r -d '' path; do
  changed_paths+=("$path")
done <"$path_list"

# 途中で止まったときに一覧の一部だけが出ないよう、すべて判定してから出す。
first_stage=()
second_stage=無し
while IFS='|' read -r agent stage paths words; do
  condition_matches "$paths" "$words" || continue
  if [ "$stage" = 2 ]; then
    second_stage="$agent"
    continue
  fi
  first_stage+=("$agent")
done < <(reviewer_conditions)
printf '第 1 段: %s\n' "${first_stage[@]}"
printf '第 2 段: %s\n' "$second_stage"
