#!/usr/bin/env bash
#
# `gh api graphql` の問い合わせを、間を空けて 3 回まで試す。source して `query_graphql_with_retry` を呼ぶ。
#
# **再試行するのは、GitHub の API が一時的に 5xx を返すため。** 通らなかっただけで赤くすると、
# 本来の赤(閉じ忘れ等)と区別が付かない赤になる。3 回とも駄目なら失敗を返す(握りつぶさない)。
# 失敗の種類では分けない。再試行で変わらない権限エラーも結局失敗になり、分けても結果が変わらない。
#
# 使う側: `.github/scripts/check-pr-closing-issue.sh` / `.github/scripts/check-duplicate-issue-pr.sh` /
# `.github/scripts/sync-record-auto-merge.sh` / `.github/scripts/select-pr-pages-treatment.sh`

# 問い合わせ結果の JSON を標準出力へ出す。n 回目の失敗の後に n × 待ちの単位(秒)待つ。
#
# $1 待ちの単位(秒)。判定表は 0 を渡して待ちを消す
# $2 以降 `gh api graphql` へそのまま渡す引数
# @returns 3 回とも失敗したら 1
query_graphql_with_retry() {
  local wait_unit="$1" attempt response
  shift
  for attempt in 1 2 3; do
    if response="$(gh api graphql "$@")"; then
      printf '%s' "$response"
      return 0
    fi
    [ "$attempt" = 3 ] && break
    printf '問い合わせに失敗した(%s 回目)。待って再試行する\n' "$attempt" >&2
    sleep $((attempt * wait_unit))
  done
  return 1
}
