#!/usr/bin/env bash
#
# `fetch-visual-baseline.sh` の判定表。手元の bare リポジトリを origin に置き、gh-pages の有無・
# `visual-baseline/` の有無・origin に届かない形で走らせ、終了コードと取り出した中身を確かめる。
#
# 使い方: bash .github/scripts/fetch-visual-baseline-cases.sh
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら振る舞いが変わっている。
#
# 配線は層 2(`pre-push`)と CI(`frontend.yml` の `rules-check`)。bash と git だけで走る。
set -uo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$scripts_dir/../.." && pwd)"
script="$scripts_dir/fetch-visual-baseline.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

source "$repo_root/.claude/hooks/lib/cases-report.sh"

# 利用者の git 設定（insteadOf 等）が判定に混ざらないよう切り離す。
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=cases GIT_AUTHOR_EMAIL=cases@example.invalid
export GIT_COMMITTER_NAME=cases GIT_COMMITTER_EMAIL=cases@example.invalid

# origin とその clone を作り、clone のパスを標準出力へ返す。
# $1 gh-pages に置くもの（none: gh-pages を作らない / empty: visual-baseline/ の無い gh-pages /
#    baseline: visual-baseline/a.png を持つ gh-pages）
new_case() {
  local dir
  dir="$(mktemp -d "$work/case-XXXXXX")"
  git init -q --bare "$dir/origin.git"
  git init -q "$dir/seed"
  git -C "$dir/seed" commit -q --allow-empty -m main
  git -C "$dir/seed" push -q "$dir/origin.git" HEAD:refs/heads/main 2>/dev/null
  if [ "$1" != none ]; then
    git -C "$dir/seed" checkout -q --orphan gh-pages
    mkdir -p "$dir/seed/pr-preview"
    printf 'preview' >"$dir/seed/pr-preview/index.html"
    if [ "$1" = baseline ]; then
      mkdir -p "$dir/seed/visual-baseline"
      printf 'png' >"$dir/seed/visual-baseline/a.png"
    fi
    git -C "$dir/seed" add -A
    git -C "$dir/seed" commit -q -m gh-pages
    git -C "$dir/seed" push -q "$dir/origin.git" HEAD:refs/heads/gh-pages 2>/dev/null
  fi
  # CI の checkout と同じく gh-pages を持たない clone にし、取得をスクリプト自身に踏ませる。
  git clone -q --no-local --single-branch --branch main "$dir/origin.git" "$dir/clone" 2>/dev/null
  printf '%s' "$dir/clone"
}

# clone $1 で取り出し先 `out` へ走らせ、`exit=<終了コード> files=<取り出したファイル>` を返す。
run_fetch() {
  local status files
  (cd "$1" && bash "$script" out) >/dev/null 2>&1
  status=$?
  files="$(cd "$1" && find out -type f 2>/dev/null | sort | tr '\n' ' ' | sed 's/ $//')"
  printf 'exit=%s files=%s' "$status" "$files"
}

clone="$(new_case baseline)"
report 'exit=0 files=out/a.png' "$(run_fetch "$clone")" \
  'gh-pages に visual-baseline/ があれば、その中身を取り出し先の直下へ取り出す'

clone="$(new_case baseline)"
run_fetch "$clone" >/dev/null
report 'clean' "$(git -C "$clone" status --porcelain --untracked-files=no | grep -q . && echo dirty || echo clean)" \
  '取り出しても、作業ツリーの visual-baseline/ と index を書き換えない'

clone="$(new_case none)"
report 'exit=0 files=' "$(run_fetch "$clone")" \
  'gh-pages がまだ無ければ、初回として比較元なしで通す'

clone="$(new_case empty)"
report 'exit=0 files=' "$(run_fetch "$clone")" \
  'gh-pages に visual-baseline/ がまだ無ければ、初回として比較元なしで通す'

clone="$(new_case baseline)"
git -C "$clone" remote set-url origin "$work/missing.git"
report 'exit=1 files=' "$(run_fetch "$clone")" \
  'origin に届かなければ、比較元なしで緑にせず失敗で終わる'

# ref は残したまま中身を消し、問い合わせは通るが取得で落ちる形を作る。
clone="$(new_case baseline)"
find "$(dirname "$clone")/origin.git/objects" -mindepth 1 -maxdepth 1 -name '[0-9a-f][0-9a-f]' \
  -exec rm -rf {} +
report 'exit=1 files=' "$(run_fetch "$clone")" \
  'gh-pages はあるのに取得に失敗したら、比較元なしで緑にせず失敗で終わる'

exit "$cases_failed"
