#!/usr/bin/env bash
#
# VRT の比較元（gh-pages の `visual-baseline/`）を取り出す。
#
# 使い方: bash .github/scripts/fetch-visual-baseline.sh <取り出し先>
#
# 比較元が無いと全ストーリーが New になり、New は差分に数えないので VRT は緑になる。
# そのため「まだ比較元が作られていない」と「取得に失敗した」を分け、後者は落とす（pr-1518 の
# Devin 指摘。比較元なしの比較が `new=N / passed=0` のまま終了コード 0 で終わることを再現済み）。
#
# @returns 終了コード 0: 比較元を取り出した、または gh-pages か `visual-baseline/` がまだ無い（初回）。
#   1: リモートへの問い合わせ・取得・取り出しのどれかに失敗した
set -uo pipefail

out="${1:?取り出し先を渡す}"
mkdir -p "$out" || exit 1

# `--exit-code` は ref が無ければ 2、到達できない等の失敗では 128 を返す（実測）。
git ls-remote --exit-code --heads origin gh-pages >/dev/null
status=$?
if [ "$status" -eq 2 ]; then
  echo "gh-pages がまだ無いので、比較元なしで比べる（初回）"
  exit 0
fi
if [ "$status" -ne 0 ]; then
  echo "gh-pages を問い合わせられなかった（exit $status）。比較元なしで緑にしないよう落とす" >&2
  exit 1
fi

if ! git fetch origin +gh-pages:refs/remotes/origin/gh-pages; then
  echo "gh-pages を取得できなかった。比較元なしで緑にしないよう落とす" >&2
  exit 1
fi

if ! listing="$(git ls-tree origin/gh-pages -- visual-baseline)"; then
  echo "gh-pages の木を読めなかった" >&2
  exit 1
fi
if [ -z "$listing" ]; then
  echo "gh-pages に visual-baseline/ がまだ無いので、比較元なしで比べる（初回）"
  exit 0
fi

# 作業ツリーと index を触らずに中身だけを取り出す。
git archive origin/gh-pages visual-baseline | tar -x -C "$out" --strip-components=1 || exit 1
