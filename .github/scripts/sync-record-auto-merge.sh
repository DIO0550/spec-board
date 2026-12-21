#!/usr/bin/env bash
#
# 記録 PR(形の定義は `lib/record-pull-request.sh`)に、マージコミットでの auto-merge を有効にする。
# 必須チェックが揃った時点で GitHub がマージする。記録 PR の形でない PR からは、人(GraphQL の `User`)
# 以外が付けた auto-merge を外す。人が付けた auto-merge・フォークから出た PR・既に auto-merge が
# 有効な記録 PR には何もしない。
#
# 使い方:
#   GITHUB_REPOSITORY=<owner>/<repo> PR_NUMBER=<番号> bash .github/scripts/sync-record-auto-merge.sh
#
# 環境変数:
#   GITHUB_REPOSITORY             問い合わせる PR のリポジトリ(`<owner>/<repo>`)。必須
#   PR_NUMBER                     対象の PR の番号。必須
#   RECORD_AUTO_MERGE_RETRY_WAIT  問い合わせを再試行する前の待ちの単位(秒。既定 5)。判定表が待ちを 0 にするための差し替え口
#
# 終了コード:
#   0       auto-merge を有効にした / 外した、または対象外として何もしなかった
#   0 以外  GITHUB_REPOSITORY・PR_NUMBER が無い / 問い合わせが 3 回とも失敗した / 有効化か解除を GitHub が拒んだ(重ねて試さない)
#
# 振る舞いは判定表 `sync-record-auto-merge-cases.sh` が固定する。
set -euo pipefail

: "${GITHUB_REPOSITORY:?owner/repo が要る}"
: "${PR_NUMBER:?PR 番号が要る}"

. "$(dirname "$0")/lib/graphql-retry.sh" || exit 1
. "$(dirname "$0")/lib/record-pull-request.sh" || exit 1

result="$(query_graphql_with_retry "${RECORD_AUTO_MERGE_RETRY_WAIT:-5}" \
  -F owner="${GITHUB_REPOSITORY%%/*}" \
  -F repo="${GITHUB_REPOSITORY##*/}" \
  -F number="${PR_NUMBER}" \
  -f query='
    query($owner: String!, $repo: String!, $number: Int!) {
      repository(owner: $owner, name: $repo) {
        pullRequest(number: $number) {
          id
          headRefOid
          isCrossRepository
          autoMergeRequest { mergeMethod enabledBy { __typename login } }
          '"$record_pull_request_files_selection"'
        }
      }
    }')"

# フォークから出た PR は除く。そのトークンは読み取り専用で(record-auto-merge.yml の冒頭)、除かないと記録形の
# フォークの PR で有効化が拒まれ、このジョブが赤になる見込み。
if [ "$(jq -r '.data.repository.pullRequest.isCrossRepository' <<<"$result")" = true ]; then
  echo "フォークから出た PR のため対象外"
  exit 0
fi

pull_request_id="$(jq -r '.data.repository.pullRequest.id' <<<"$result")"

# auto-merge があり、付けた主体が人(`User`)でないか。
#
# 付けた主体は login ではなく型で見る。login の値に頼らずに済み、付けた主体が消えて `enabledBy` が
# null になった auto-merge も外す側に入る。
#
# $1 問い合わせ結果の JSON
has_auto_merge_enabled_by_non_user() {
  [ "$(jq -r '.data.repository.pullRequest.autoMergeRequest
              | . != null and .enabledBy.__typename != "User"' <<<"$1")" = true ]
}

# 記録 PR の形でない PR に auto-merge を残すと、記録でない変更がレビューなしで main へ入る。
# 解除も 1 回だけ試す(重ねたときの振る舞いを確かめていないのは、下の有効化と同じ)。
if ! is_record_pull_request "$result"; then
  jq -r '.data.repository.pullRequest.autoMergeRequest
         | if . == null then "auto-merge なし"
           else "auto-merge を付けた主体: \(.enabledBy.__typename // "null") \(.enabledBy.login // "null")" end' <<<"$result"
  if has_auto_merge_enabled_by_non_user "$result"; then
    gh api graphql \
      -f id="$pull_request_id" \
      -f query='
        mutation($id: ID!) {
          disablePullRequestAutoMerge(input: {pullRequestId: $id}) {
            pullRequest { number }
          }
        }' >/dev/null
    echo "記録 PR の形でないため、人以外が付けた auto-merge を外した"
    exit 0
  fi
  echo "記録 PR の形でないため対象外"
  exit 0
fi

if [ "$(jq -r '.data.repository.pullRequest.autoMergeRequest != null' <<<"$result")" = true ]; then
  echo "auto-merge が既に有効なため何もしない"
  exit 0
fi

# 有効化は 1 回だけ試し、再試行しない。有効化を重ねたときの振る舞いを確かめていないため。赤なら人の
# マージに戻り、有効化が実は通っていたなら再実行は「既に有効」で止まる。
# `expectedHeadOid` は、判定した中身と auto-merge を付ける中身を揃えるために渡す。間に head が進めば
# 拒まれて赤になる見込みで(不一致の扱いは確かめていない)、進んだ先の push で改めて判定する。
head_oid="$(jq -r '.data.repository.pullRequest.headRefOid' <<<"$result")"
gh api graphql \
  -f id="$pull_request_id" \
  -f head="$head_oid" \
  -f query='
    mutation($id: ID!, $head: GitObjectID!) {
      enablePullRequestAutoMerge(input: {pullRequestId: $id, mergeMethod: MERGE, expectedHeadOid: $head}) {
        pullRequest { number }
      }
    }' >/dev/null
echo "記録 PR の auto-merge(マージコミット)を有効にした: $(record_pull_request_file_path "$result")"
