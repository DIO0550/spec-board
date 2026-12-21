#!/usr/bin/env bash
#
# `sync-record-auto-merge.sh` の判定表。`gh` を差し替え、問い合わせ結果を模した JSON と失敗のさせ方を
# 置いて走らせ、終了コードと `gh` の呼ばれ方が期待どおりかを 1 コマンドで確かめる。
#
# 使い方: bash .github/scripts/sync-record-auto-merge-cases.sh
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら振る舞いが変わっている。
#
# 配線は層 2(`pre-push`)と CI(`frontend.yml` の `rules-check`)の両方。
#
# 判定は `<結果>/<問い合わせの回数>/<mutation(有効化・解除)の回数>`。結果は次の 5 つ。
#
# | 結果 | 意味 |
# | --- | --- |
# | `failed` | exit 0 以外 |
# | `skipped` | exit 0 で、mutation を 1 度も呼んでいない |
# | `enabled` | exit 0 で、どの有効化も、問い合わせで返した PR と head に、マージコミットで付けている |
# | `disabled` | exit 0 で、どの mutation も、問い合わせで返した PR の auto-merge の解除 |
# | `enabled-other` | exit 0 で mutation を呼んだが、`enabled` にも `disabled` にも当たらない |
#
# 差し替えた `gh` は、引数に `mutation` を含む呼び出しを有効化か解除、含まない呼び出しを問い合わせとして扱う。
# 問い合わせは回数を数え、`STUB_REPLIES` の n 語目が `fail` なら n 回目を 5xx で落とし、それ以外は
# 置いた JSON を返す。mutation は引数を 1 行に残し、`STUB_MUTATION=fail` なら GitHub が拒んだ形で落とす。
# 有効化と解除は、残した引数の mutation 名で見分ける。
# 待ち時間は `RECORD_AUTO_MERGE_RETRY_WAIT=0` で消す。
#
# **クエリ本体は覆えない。** 差し替えた `gh` はクエリを読まずに置いた JSON を返すので、問い合わせから
# `headRefOid` 等のフィールドを外しても表は落ちない。
set -uo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$scripts_dir/../.." && pwd)"
script="$scripts_dir/sync-record-auto-merge.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

source "$repo_root/.claude/hooks/lib/cases-report.sh"

pull_request_id=PR_kwDOtest1570
head_oid=1570aaaa0000000000000000000000000000beef

# 同じリポジトリのブランチから出た、auto-merge がまだ無い記録 PR(形は `lib/record-pull-request.sh`)の
# 問い合わせ結果。各ケースはここから 1 か所だけ変える。
record_pull_request="$(
  jq -nc --arg id "$pull_request_id" --arg head "$head_oid" '{
    data: { repository: { pullRequest: {
      id: $id,
      headRefOid: $head,
      isCrossRepository: false,
      autoMergeRequest: null,
      files: { totalCount: 1, nodes: [{ path: "harness/records/pr-1570.md", changeType: "ADDED" }] }
    } } }
  }'
)"

mkdir -p "$work/bin"
cat >"$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *mutation*)
    printf '%s\n' "${*//$'\n'/ }" >>"$STUB_DIR/mutations"
    if [ "${STUB_MUTATION:-}" = fail ]; then
      echo "gh: Pull request is in clean status" >&2
      exit 1
    fi
    echo '{"data":{"enablePullRequestAutoMerge":{"pullRequest":{"number":1570}}}}'
    ;;
  *)
    echo query >>"$STUB_DIR/queries"
    calls="$(grep -c '' "$STUB_DIR/queries")"
    read -ra replies <<<"${STUB_REPLIES:-}"
    if [ "${replies[$((calls - 1))]:-reply}" = fail ]; then
      echo "gh: HTTP 502" >&2
      exit 1
    fi
    cat "$STUB_DIR/reply.json"
    ;;
esac
STUB
chmod +x "$work/bin/gh"

# ファイルの行数を出す。ファイルが無ければ 0。
#
# $1 数えるファイル
count_lines() {
  if [ ! -f "$1" ]; then
    echo 0
    return 0
  fi
  grep -c '' "$1"
}

# ファイルのどの行も、与えた文字列をすべて含むか。
#
# $1 調べるファイル
# $2 以降 各行が含むべき文字列
all_lines_contain() {
  local file="$1" required
  shift
  for required in "$@"; do
    grep -vF -- "$required" "$file" | grep -q . && return 1
  done
  return 0
}

# 残した mutation の呼び出しがどれも、問い合わせで返した PR と head に、マージコミットで付ける有効化か。
#
# $1 mutation の呼び出しを 1 行ずつ残したファイル
all_mutations_enable_queried_head_by_merge() {
  all_lines_contain "$1" enablePullRequestAutoMerge 'mergeMethod: MERGE' 'expectedHeadOid: $head' \
    "id=$pull_request_id" "head=$head_oid"
}

# 残した mutation の呼び出しがどれも、問い合わせで返した PR の auto-merge の解除か。
#
# $1 mutation の呼び出しを 1 行ずつ残したファイル
all_mutations_disable_queried_pull_request() {
  all_lines_contain "$1" disablePullRequestAutoMerge "id=$pull_request_id"
}

# 記録 PR の問い合わせ結果の `pullRequest` に jq 式を当てて置き、スクリプトを走らせて判定を出す。
#
# $1 `pullRequest` に当てる jq 式(記録 PR のままなら `.`)
verdict() {
  local dir status=0
  dir="$(mktemp -d "$work/case.XXXXXX")"
  jq -c ".data.repository.pullRequest |= ($1)" <<<"$record_pull_request" >"$dir/reply.json"

  PATH="$work/bin:$PATH" STUB_DIR="$dir" RECORD_AUTO_MERGE_RETRY_WAIT=0 \
    bash "$script" >/dev/null 2>&1 || status=$?
  echo "$(outcome "$status" "$dir/mutations")/$(count_lines "$dir/queries")/$(count_lines "$dir/mutations")"
}

# 終了コードと mutation の呼び出しから、結果(冒頭の表の 5 つ)を出す。
#
# $1 スクリプトの終了コード
# $2 mutation(有効化・解除)の呼び出しを 1 行ずつ残したファイル(呼んでいなければ無い)
outcome() {
  if [ "$1" != 0 ]; then
    echo failed
    return 0
  fi
  if [ "$(count_lines "$2")" = 0 ]; then
    echo skipped
    return 0
  fi
  if all_mutations_disable_queried_pull_request "$2"; then
    echo disabled
    return 0
  fi
  if ! all_mutations_enable_queried_head_by_merge "$2"; then
    echo enabled-other
    return 0
  fi
  echo enabled
}

export GITHUB_REPOSITORY=owner/repo PR_NUMBER=1570

report failed/0/0 "$(GITHUB_REPOSITORY='' verdict '.')" \
  'GITHUB_REPOSITORY が渡らなければ、問い合わせずに赤にする'
report failed/0/0 "$(PR_NUMBER='' verdict '.')" \
  'PR 番号が渡らなければ、問い合わせずに赤にする'
report skipped/1/0 "$(verdict '.files.nodes[0].path = "AGENTS.md"')" \
  'harness/records/ の外の 1 ファイルだけの PR には何もしない'
report skipped/1/0 "$(verdict '.files.totalCount = 2')" \
  '1 件目が記録でも、2 ファイル以上ある PR には何もしない'
report skipped/1/0 "$(verdict '.files.nodes[0].changeType = "MODIFIED"')" \
  '記録ファイルの変更だけの PR には何もしない'
report enabled/1/1 "$(verdict '.')" \
  '記録 PR の形で同じリポジトリのブランチから出た PR は、マージコミットで auto-merge を有効にする'
report skipped/1/0 "$(verdict '.isCrossRepository = true')" \
  'フォークから出た PR は、記録 PR の形でも何もしない'
report skipped/1/0 "$(verdict '.autoMergeRequest = { mergeMethod: "MERGE" }')" \
  '既に auto-merge が有効な記録 PR には、有効化を重ねない'
report failed/1/1 "$(STUB_MUTATION=fail verdict '.')" \
  'auto-merge の有効化を GitHub が拒んだら、重ねて試さずに赤にする'
report enabled/2/1 "$(STUB_REPLIES=fail verdict '.')" \
  '問い合わせの一時的な 5xx は再試行して有効にする'
report failed/3/0 "$(STUB_REPLIES='fail fail fail' verdict '.')" \
  '問い合わせが 3 回とも失敗したら、有効にせず赤にする'

# $1 が付けた auto-merge を置く jq 式。
#
# $1 `enabledBy` に置く jq 式(付けた主体が消えた形は `null`)
auto_merge_enabled_by() {
  printf '.autoMergeRequest = { mergeMethod: "MERGE", enabledBy: %s }' "$1"
}

# 記録 PR の形でない PR に、$1 が付けた auto-merge がある問い合わせ結果を作る jq 式。
#
# $1 `enabledBy` に置く jq 式(付けた主体が消えた形は `null`)
not_record_with_auto_merge_by() {
  printf '.files.nodes[0].path = "AGENTS.md" | %s' "$(auto_merge_enabled_by "$1")"
}

workflow_actor='{ __typename: "Bot", login: "github-actions" }'
person_actor='{ __typename: "User", login: "DIO0550" }'

report disabled/1/1 "$(verdict "$(not_record_with_auto_merge_by "$workflow_actor")")" \
  '記録 PR の形でなくなった PR からは、このワークフローが付けた auto-merge を外す'
report skipped/1/0 "$(verdict "$(not_record_with_auto_merge_by "$person_actor")")" \
  '人が付けた auto-merge は、記録 PR の形でない PR でも外さない'
report failed/1/1 "$(STUB_MUTATION=fail verdict "$(not_record_with_auto_merge_by "$workflow_actor")")" \
  'auto-merge の解除を GitHub が拒んだら、重ねて試さずに赤にする'
report skipped/1/0 "$(verdict "$(auto_merge_enabled_by "$workflow_actor")")" \
  'このワークフローが付けた auto-merge でも、記録 PR の形のままなら外さない'
report skipped/1/0 "$(verdict '.files.nodes[0].path = "harness/records/pr-1570.md\n"')" \
  '記録ファイルのパスの末尾に改行が付いた PR には何もしない'
report disabled/1/1 "$(verdict "$(not_record_with_auto_merge_by null)")" \
  '付けた主体が消えた(enabledBy が null の)auto-merge も、記録 PR の形でない PR からは外す'
report disabled/1/1 "$(verdict "$(not_record_with_auto_merge_by '{ __typename: "Bot", login: "dependabot" }')")" \
  'github-actions 以外の Bot が付けた auto-merge も、記録 PR の形でない PR からは外す'
report skipped/1/0 "$(verdict "$(auto_merge_enabled_by "$person_actor") | .autoMergeRequest.mergeMethod = \"SQUASH\"")" \
  '人が別のマージ方法で付けた auto-merge がある記録 PR には、有効化を重ねない'
report disabled/1/1 "$(verdict "$(not_record_with_auto_merge_by '{ __typename: "Mannequin", login: "imported-user" }')")" \
  '人(User)以外の主体が付けた auto-merge は、Bot でなくても記録 PR の形でない PR からは外す'
report skipped/1/0 "$(verdict "$(not_record_with_auto_merge_by "$workflow_actor") | .isCrossRepository = true")" \
  'フォークから出た PR は、このワークフローが付けた auto-merge があっても外さない'

exit "$cases_failed"
