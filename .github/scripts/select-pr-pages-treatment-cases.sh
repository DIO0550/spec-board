#!/usr/bin/env bash
#
# `select-pr-pages-treatment.sh` の判定表。`gh` を差し替え、問い合わせ結果を模した JSON を呼び出しごとに
# 返して走らせ、出した語と `gh` の呼ばれた回数が期待どおりかを 1 コマンドで確かめる。
#
# 使い方: bash .github/scripts/select-pr-pages-treatment-cases.sh
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら振る舞いが変わっている。
#
# 配線は層 2(`pre-push`)と CI(`frontend.yml` の `rules-check`)の両方。
#
# 判定は `<結果>/<gh の呼び出し回数>`。結果は exit 0 以外なら `failed`、exit 0 なら標準出力(空なら `empty`)。
#
# 差し替えた `gh` は `cases-fixtures.sh` の `place_gh_reply_stub`。n 回目の呼び出しは `STUB_REPLIES` の
# n 語目を返し、語が尽きたら `other`。語は `fail`(5xx)か、下で置く問い合わせ結果の名前。
# 待ち時間は `PR_PAGES_RETRY_WAIT=0` と `PR_PAGES_FILES_WAIT=0` で消す。
#
# **クエリ本体とワークフローの `if:` の配線は覆えない。** 差し替えた `gh` はクエリを読まずに置いた JSON を返す。
set -uo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$scripts_dir/../.." && pwd)"
script="$scripts_dir/select-pr-pages-treatment.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

source "$repo_root/.claude/hooks/lib/cases-report.sh"
source "$repo_root/.claude/hooks/lib/cases-fixtures.sh"

place_gh_reply_stub "$work" other

# 変更ファイルの総数と返ってきた 1 件目から問い合わせ結果を組み、`$work/<名前>.json` に置く。
#
# $1 置く名前(`STUB_REPLIES` の語)
# $2 `pullRequest` に置く jq 式
place_reply() {
  jq -n "{ data: { repository: { pullRequest: ($2) } } }" >"$work/$1.json"
}

place_reply other '{ files: { totalCount: 1, nodes: [{ path: "AGENTS.md", changeType: "MODIFIED" }] } }'
place_reply record '{ files: { totalCount: 1, nodes: [{ path: "harness/records/pr-1.md", changeType: "ADDED" }] } }'
place_reply record-and-more '{ files: { totalCount: 2, nodes: [{ path: "harness/records/pr-1.md", changeType: "ADDED" }] } }'
place_reply record-modified '{ files: { totalCount: 1, nodes: [{ path: "harness/records/pr-1.md", changeType: "MODIFIED" }] } }'
place_reply unreflected '{ files: { totalCount: 0, nodes: [] } }'
place_reply no-pull-request 'null'

# スクリプトを走らせて判定を出す。
verdict() {
  local status=0 output
  rm -f "$work/count"
  output="$(
    PATH="$work/bin:$PATH" STUB_DIR="$work" STUB_COUNT_FILE="$work/count" STUB_REPLIES="${STUB_REPLIES:-}" \
      bash "$script" 2>/dev/null
  )" || status=$?
  echo "$(outcome "$status" "$output")/$(cat "$work/count" 2>/dev/null || echo 0)"
}

# 終了コードと標準出力から結果を出す。
#
# $1 スクリプトの終了コード
# $2 スクリプトの標準出力
outcome() {
  if [ "$1" != 0 ]; then
    echo failed
    return 0
  fi
  echo "${2:-empty}"
}

export GITHUB_REPOSITORY=owner/repo PR_NUMBER=1 PR_ACTION=synchronize PR_PAGES_RETRY_WAIT=0 PR_PAGES_FILES_WAIT=0

report remove/0 "$(PR_ACTION=closed verdict)" \
  '閉じた PR は、問い合わせずに置いたものを消す'
report remove/0 "$(PR_ACTION=closed GITHUB_REPOSITORY='' PR_NUMBER='' verdict)" \
  '閉じた PR では、リポジトリと PR 番号が渡らなくても問い合わせずに消す'
report failed/0 "$(PR_ACTION='' verdict)" \
  'イベント種別が渡らなければ、問い合わせずに赤にする'
report failed/0 "$(GITHUB_REPOSITORY='' verdict)" \
  '閉じていない PR で GITHUB_REPOSITORY が渡らなければ、問い合わせずに赤にする'
report failed/0 "$(PR_NUMBER='' verdict)" \
  '閉じていない PR で PR 番号が渡らなければ、問い合わせずに赤にする'
report publish/1 "$(verdict)" \
  '記録 PR の形でない PR には置く'
report remove/1 "$(STUB_REPLIES=record verdict)" \
  '記録 PR には置かず、置いたものを消す'
report remove/1 "$(PR_ACTION=labeled STUB_REPLIES=record verdict)" \
  '承認ラベルの付け外しで走っても、記録 PR には置かない'
report publish/1 "$(STUB_REPLIES=record-and-more verdict)" \
  '1 件目が記録でも、2 ファイル以上ある PR には置く'
report publish/1 "$(STUB_REPLIES=record-modified verdict)" \
  '記録ファイルの変更だけの PR には置く'
report remove/2 "$(STUB_REPLIES='fail record' verdict)" \
  '問い合わせの一時的な 5xx は再試行し、記録 PR なら消す'
report failed/3 "$(STUB_REPLIES='fail fail fail' verdict)" \
  '問い合わせが 3 回とも失敗したら、置くとも消すとも決めずに赤にする'
report remove/2 "$(STUB_REPLIES='unreflected record' verdict)" \
  '変更ファイルが 0 件と返っても、問い合わせ直して揃えば記録 PR から消す'
report remove/2 "$(STUB_REPLIES='no-pull-request record' verdict)" \
  'PR が見つからないと返っても、問い合わせ直して揃えば記録 PR から消す'
report failed/4 "$(STUB_REPLIES='unreflected unreflected unreflected unreflected' verdict)" \
  '問い合わせ直しを尽くして変更ファイルが揃わなければ、置かずに赤にする'
report failed/4 "$(STUB_REPLIES='unreflected fail fail fail' verdict)" \
  '問い合わせ直しの途中で 5xx が 3 回続いたら赤にする'

exit "$cases_failed"
