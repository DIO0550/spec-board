#!/usr/bin/env bash
#
# 記録 PR(`harness-record` が出す振り返りの記録)かどうかを、GraphQL の問い合わせ結果から判定する。
# source して、問い合わせの `pullRequest { … }` に `record_pull_request_files_selection` を埋め、
# 結果を `is_record_pull_request` に渡す。
#
# **記録 PR の形の定義はここが正。** 形は「`harness/records/pr-<番号>.md` の新規 1 ファイルだけ」で、
# `.claude/skills/harness-record/SKILL.md`「Step 3」・使う側のスクリプトとワークフローはここを指す。
# 形を変えると、閉じる Issue を持たなくてよい PR の例外・auto-merge を有効にする対象・
# Storybook プレビューと VRT レポートを gh-pages に置かない対象の 3 つが変わる。
#
# 判定が読むのは `.data.repository.pullRequest.files` で、下のクエリ断片の形で取ってあることが前提。
# ファイルの件数は `totalCount` が正確に返すので、`nodes` は 1 件目の中身を見るためだけに取る
# (`first: 1`)。
#
# 使う側: `.github/scripts/check-pr-closing-issue.sh` / `.github/scripts/sync-record-auto-merge.sh` /
# `.github/scripts/select-pr-pages-treatment.sh`

record_pull_request_files_selection='files(first: 1) { totalCount nodes { path changeType } }'

# 記録 PR かどうか。
#
# パスは `\A`〜`\z` で全体に当てる。`^`〜`$` だと jq では末尾に改行が付いたパスも通る。
#
# $1 `record_pull_request_files_selection` を含めて問い合わせた結果の JSON
is_record_pull_request() {
  local verdict
  verdict="$(
    jq -r '.data.repository.pullRequest.files
           | .totalCount == 1
             and .nodes[0].changeType == "ADDED"
             and (.nodes[0].path | test("\\Aharness/records/pr-[0-9]+\\.md\\z"))' <<<"$1"
  )"
  [ "$verdict" = "true" ]
}

# 記録 PR の記録ファイルのパスを出す。`is_record_pull_request` が通った結果に使う。
#
# $1 `record_pull_request_files_selection` を含めて問い合わせた結果の JSON
record_pull_request_file_path() {
  jq -r '.data.repository.pullRequest.files.nodes[0].path' <<<"$1"
}
