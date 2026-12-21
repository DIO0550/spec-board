#!/usr/bin/env bash
#
# PR の Storybook プレビューと VRT レポートを gh-pages に置く(`publish`)か、置いたものを消す(`remove`)かを
# 1 語で標準出力に出す。`closed` イベントでは PR の状態を問い合わせずに `remove`、それ以外のイベントでは
# 記録 PR(形の定義は `lib/record-pull-request.sh`)なら `remove`、そうでなければ `publish`。
# 対象は Storybook プレビュー(`pr-preview/pr-N`)と VRT レポート(`visual-regression/pr-N`)だけで、PR 解説ページ(`pr-explain/pr-N`)は扱わない。
#
# 使い方:
#   PR_ACTION=<イベント種別> GITHUB_REPOSITORY=<owner>/<repo> PR_NUMBER=<番号> \
#     bash .github/scripts/select-pr-pages-treatment.sh
#
# 環境変数:
#   PR_ACTION             `pull_request` のイベント種別(`github.event.action`)。必須。`closed` なら問い合わせずに `remove`
#   GITHUB_REPOSITORY     問い合わせる PR のリポジトリ(`<owner>/<repo>`)。`closed` 以外で必須
#   PR_NUMBER             対象の PR の番号。`closed` 以外で必須
#   PR_PAGES_RETRY_WAIT   問い合わせを再試行する前の待ちの単位(秒。既定 5)。判定表が待ちを 0 にするための差し替え口
#   PR_PAGES_FILES_WAIT   問い合わせ結果が変更ファイルを持たないとき問い合わせ直す前の待ちの単位(秒。既定 10)。同上
#
# 終了コード:
#   0       `publish` か `remove` を出した
#   0 以外  PR_ACTION・GITHUB_REPOSITORY・PR_NUMBER が無い / 問い合わせが 3 回とも失敗した /
#           問い合わせ直しを尽くしても問い合わせ結果が変更ファイルを持たない。何も出さない
#
# **記録 PR を closed の後片付けに任せない。** 記録 PR のマージでは closed を受けて走るワークフローが
# 起きない見込み(`.github/workflows/record-auto-merge.yml` の冒頭)。開いている間に置かず、置いたものを消す。
#
# **問い合わせ結果が変更ファイルを持たないままなら `publish` にも `remove` にもせず赤にする。** `publish` に倒すと記録 PR に
# 置いたまま残りうる。`remove` に倒すと普通の PR のプレビューを黙って消し、緑のまま気づけない。
#
# 振る舞いは判定表 `select-pr-pages-treatment-cases.sh` が固定する。
set -euo pipefail

: "${PR_ACTION:?PR のイベント種別(opened 等)が要る}"

if [ "$PR_ACTION" = closed ]; then
  echo remove
  exit 0
fi

: "${GITHUB_REPOSITORY:?owner/repo が要る}"
: "${PR_NUMBER:?PR 番号が要る}"

. "$(dirname "$0")/lib/graphql-retry.sh" || exit 1
. "$(dirname "$0")/lib/record-pull-request.sh" || exit 1

# PR の変更ファイルを問い合わせる。5xx に備えて間を空けて 3 回まで試す(理由は `lib/graphql-retry.sh`)。
fetch_pull_request_files() {
  query_graphql_with_retry "${PR_PAGES_RETRY_WAIT:-5}" \
    -F owner="${GITHUB_REPOSITORY%%/*}" \
    -F repo="${GITHUB_REPOSITORY##*/}" \
    -F number="${PR_NUMBER}" \
    -f query='
      query($owner: String!, $repo: String!, $number: Int!) {
        repository(owner: $owner, name: $repo) {
          pullRequest(number: $number) {
            '"$record_pull_request_files_selection"'
          }
        }
      }'
}

# 問い合わせ結果が変更ファイルを持つか。`pullRequest` が null・`files` が無い・0 件なら持たない。
# 記録 PR の形かどうかは見ない(形の判定は `is_record_pull_request` だけが持つ)。
#
# $1 問い合わせ結果の JSON
has_pull_request_files() {
  [ "$(jq -r '(.data.repository.pullRequest.files.totalCount // 0) > 0' <<<"$1")" = true ]
}

# 変更ファイルを持たない間(`has_pull_request_files` が偽の間)だけ、間を空けて 3 回まで問い合わせ直し、最後の結果を返す。
#
# $1 最初の問い合わせ結果の JSON
refetch_while_lacking_files() {
  local result="$1" attempt
  for attempt in 1 2 3; do
    has_pull_request_files "$result" && break
    printf '問い合わせ結果がまだ変更ファイルを持たない(%s 回目)。反映を待って問い合わせ直す\n' "$attempt" >&2
    sleep $((attempt * ${PR_PAGES_FILES_WAIT:-10}))
    result="$(fetch_pull_request_files)" || return 1
  done
  printf '%s' "$result"
}

result="$(fetch_pull_request_files)"
result="$(refetch_while_lacking_files "$result")"
if ! has_pull_request_files "$result"; then
  echo "問い合わせ直しを尽くしても PR #${PR_NUMBER} の問い合わせ結果が変更ファイルを持たない。置くとも消すとも決めずに止める" >&2
  exit 1
fi

if is_record_pull_request "$result"; then
  echo remove
  exit 0
fi
echo publish
