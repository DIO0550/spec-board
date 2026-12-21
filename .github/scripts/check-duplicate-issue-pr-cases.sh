#!/usr/bin/env bash
#
# `check-duplicate-issue-pr.sh` の判定表。問い合わせ結果を模した JSON を食わせ、
# 「重複を拾うか」「閉じる Issue が既にクローズされていることを知らせるか」を 1 コマンドで
# 確かめる(`check-pr-closing-issue-cases.sh` に倣う)。
#
# 使い方: bash .github/scripts/check-duplicate-issue-pr-cases.sh
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# **再発の実例で再生する。** `harness/records/pr-604.md` 指摘 1 / `pr-605.md` 指摘 1 は、
# それぞれ Issue #595 / #600 を 2 つの PR(#602 と #604、#601 と #605)が並行して閉じ、
# 気づくまでに実装・レビュー・PR 作成が終わっていた実例。この判定表はその状態
# (両方 open だったときの形)を JSON で再現し、検出器が捕まえることを確かめる。
# 両 Issue とも現在はマージ済みで片方が closed になっているため、GitHub への実際の
# 問い合わせでは当時の状態を再現できない。
#
# 相手が先にマージされていた形は `harness/records/pr-631.md`(Issue #628 を #627 がマージで
# 閉じた 37 分後に #631 が開いた)と、#635 を #636 がマージで閉じた後も #639 が open の
# ままだった実例で再生する。
set -uo pipefail

script="$(dirname "$0")/check-duplicate-issue-pr.sh"
failed=0

# 問い合わせ結果を組み立てる。この PR が閉じる Issue(Issue ごとの状態と、その Issue を
# 閉じる PR の逆向きの一覧を含む)と、他の open な PR の一覧を差し替える。
#
# **閉じる Issue の `state` と `closedByPullRequestsReferences` は省略できる。** 省略したときは
# open・逆向きの一覧は空にする(逆向きの一覧を足す前からある表の形)。既定値をスクリプトではなく
# ここで補うのは、実際の問い合わせで `closedByPullRequestsReferences` が欠けたときに、補った
# 既定値で黙って通らず jq のエラーで赤にするため。
# この PR 自身の `state` は $SELF_STATE(省略したときは open)。ワークフローは本文の編集
# (`edited`)でマージ後にも走るので、その形は `SELF_STATE=MERGED` で作る
#
# **件数(`totalCount`)は中身(`nodes`)と別に渡せる。** クエリは `first: 100` なので、GitHub は
# 101 件以上ある repository でも `nodes` を 100 件しか返さない。`nodes` の数からしか
# `totalCount` を作れないと、その切り詰められた形を表で 1 度も踏めなくなる。
# 省略したときは `nodes` の数(切り詰めが起きていない形)にする
result_json() {
  jq -n --argjson closing "$1" --argjson others "$2" --arg total "${3:-}" \
    --arg self_state "${SELF_STATE:-OPEN}" '{
    data: { repository: {
      pullRequest: {
        state: $self_state,
        closingIssuesReferences: { nodes: (
          $closing
          | map({state: "OPEN", closedByPullRequestsReferences: {totalCount: 0, nodes: []}} + .)
        ) }
      },
      pullRequests: {
        totalCount: (if $total == "" then ($others | length) else ($total | tonumber) end),
        nodes: $others
      }
    } }
  }'
}

run_case() {
  local expected="$1" self="$2" label="$3"
  local json actual

  json="$(mktemp)"
  cat >"$json"
  actual="$(PR_NUMBER="$self" bash "$script" "$json" 2>&1)"
  rm -f "$json"

  if [ "$actual" = "$expected" ]; then
    printf 'ok   %s\n' "$label"
    return
  fi
  printf 'NG   実際=%s (期待 %s)  %s\n' "$actual" "$expected" "$label"
  failed=1
}

no_closing='[]'
issue_595='[{"number":595}]'
issue_600='[{"number":600}]'

# 例 1: #631 が閉じる #628 は、#627 がマージで閉じてクローズ済み(#631 も逆向きの一覧に載る)
issue_628_closed_by_627='[{"number":628,"state":"CLOSED","closedByPullRequestsReferences":{"totalCount":2,"nodes":[{"number":627,"state":"MERGED"},{"number":631,"state":"OPEN"}]}}]'
# 例 2: #639 が閉じる #635 は、#636 がマージで閉じてクローズ済み
issue_635_closed_by_636='[{"number":635,"state":"CLOSED","closedByPullRequestsReferences":{"totalCount":2,"nodes":[{"number":636,"state":"MERGED"},{"number":639,"state":"OPEN"}]}}]'
# マージ済みの相手がいるが、Issue は開き直されて open
issue_628_reopened='[{"number":628,"state":"OPEN","closedByPullRequestsReferences":{"totalCount":2,"nodes":[{"number":627,"state":"MERGED"},{"number":631,"state":"OPEN"}]}}]'
# 手でクローズされ、閉じる PR は自分(#604。コメント・本文のケースの自分)だけ
issue_628_closed_by_hand_for_604='[{"number":628,"state":"CLOSED","closedByPullRequestsReferences":{"totalCount":1,"nodes":[{"number":604,"state":"OPEN"}]}}]'
# 手でクローズされ、閉じる PR は自分だけ
issue_628_closed_by_hand='[{"number":628,"state":"CLOSED","closedByPullRequestsReferences":{"totalCount":1,"nodes":[{"number":631,"state":"OPEN"}]}}]'
# 自分がマージで閉じた後(自分は MERGED で載る)
issue_628_closed_by_self='[{"number":628,"state":"CLOSED","closedByPullRequestsReferences":{"totalCount":1,"nodes":[{"number":631,"state":"MERGED"}]}}]'
# 自分がマージで閉じた後に開き直された
issue_628_reopened_after_self='[{"number":628,"state":"OPEN","closedByPullRequestsReferences":{"totalCount":1,"nodes":[{"number":631,"state":"MERGED"}]}}]'
# 自分(#604)が #595 と #596 を閉じ、#602 は #595 を open な PR の一覧で、#596 を逆向きの一覧で閉じる
issues_595_596_open_602='[{"number":595},{"number":596,"state":"OPEN","closedByPullRequestsReferences":{"totalCount":2,"nodes":[{"number":602,"state":"OPEN"},{"number":604,"state":"OPEN"}]}}]'
# 相手 #602 が open で、逆向きの一覧にも載る
issue_595_open_602='[{"number":595,"state":"OPEN","closedByPullRequestsReferences":{"totalCount":2,"nodes":[{"number":602,"state":"OPEN"},{"number":604,"state":"OPEN"}]}}]'
# 相手 #612 はマージされずに閉じた
issue_595_closed_unmerged_612='[{"number":595,"state":"OPEN","closedByPullRequestsReferences":{"totalCount":2,"nodes":[{"number":612,"state":"CLOSED"},{"number":604,"state":"OPEN"}]}}]'
# 逆向きの一覧が 25 件あり、1 件だけ返った
issue_595_truncated='[{"number":595,"state":"OPEN","closedByPullRequestsReferences":{"totalCount":25,"nodes":[{"number":604,"state":"OPEN"}]}}]'

no_others='[]'
self_only='[{"number":604,"closingIssuesReferences":{"nodes":[{"number":595}]}}]'
unrelated='[{"number":610,"closingIssuesReferences":{"nodes":[{"number":700}]}}]'
duplicate_595='[{"number":602,"closingIssuesReferences":{"nodes":[{"number":595}]}}]'
duplicate_600='[{"number":601,"closingIssuesReferences":{"nodes":[{"number":600}]}}]'
two_duplicates='[{"number":601,"closingIssuesReferences":{"nodes":[{"number":600}]}},{"number":602,"closingIssuesReferences":{"nodes":[{"number":600}]}}]'
partial_overlap='[{"number":611,"closingIssuesReferences":{"nodes":[{"number":595},{"number":999}]}}]'

run_case '[]' 604 '閉じる Issue が無ければ重複なし' \
  <<<"$(result_json "$no_closing" "$no_others")"
run_case '[]' 604 '他に open な PR が無ければ重複なし' \
  <<<"$(result_json "$issue_595" "$no_others")"
run_case '[]' 604 '自分自身(同じ PR 番号)は候補から除く' \
  <<<"$(result_json "$issue_595" "$self_only")"
run_case '[]' 604 '別の Issue を閉じる PR は重複ではない' \
  <<<"$(result_json "$issue_595" "$unrelated")"
run_case '[{"pr":602,"issues":[595]}]' 604 'pr-604 の実例(Issue #595 を #602 も閉じている)を捕まえる' \
  <<<"$(result_json "$issue_595" "$duplicate_595")"
run_case '[{"pr":601,"issues":[600]}]' 605 'pr-605 の実例(Issue #600 を #601 も閉じている)を捕まえる' \
  <<<"$(result_json "$issue_600" "$duplicate_600")"
run_case '[{"pr":601,"issues":[600]},{"pr":602,"issues":[600]}]' 605 '重複が 2 件あれば両方拾う' \
  <<<"$(result_json "$issue_600" "$two_duplicates")"
run_case '[{"pr":611,"issues":[595]}]' 604 '閉じる Issue が複数あっても、重なった番号だけを報告する' \
  <<<"$(result_json "$issue_595" "$partial_overlap")"

# --- マージ済みの相手・クローズ済みの Issue ---

run_case '[{"pr":627,"issues":[628],"merged":true}]
注意: この PR が閉じようとしている Issue #628 は既にクローズされています' 631 'pr-631 の実例(#628 を先に #627 がマージで閉じていた)を捕まえる' \
  <<<"$(result_json "$issue_628_closed_by_627" "$no_others")"
run_case '[{"pr":636,"issues":[635],"merged":true}]
注意: この PR が閉じようとしている Issue #635 は既にクローズされています' 639 '#639 の実例(#635 を先に #636 がマージで閉じていた)を捕まえる' \
  <<<"$(result_json "$issue_635_closed_by_636" "$no_others")"
run_case '[{"pr":627,"issues":[628],"merged":true}]' 631 'Issue が開き直されていても、マージ済みの相手は知らせる（クローズの注意は出さない）' \
  <<<"$(result_json "$issue_628_reopened" "$no_others")"
run_case '[]
注意: この PR が閉じようとしている Issue #628 は既にクローズされています' 631 '閉じる Issue がクローズ済みなら、相手の PR が無くても知らせる' \
  <<<"$(result_json "$issue_628_closed_by_hand" "$no_others")"
run_case '[{"pr":602,"issues":[595]}]' 604 'open な相手が両方の一覧に載っていても 1 回だけ出す' \
  <<<"$(result_json "$issue_595_open_602" "$duplicate_595")"
run_case '[{"pr":602,"issues":[595]}]' 604 'open な PR の一覧から漏れた open な相手も、逆向きの一覧から拾う' \
  <<<"$(result_json "$issue_595_open_602" "$no_others")"
run_case '[{"pr":602,"issues":[595,596]}]' 604 '同じ相手が 2 つの一覧にまたがって複数の Issue を閉じていれば、1 件に束ねて全部並べる' \
  <<<"$(result_json "$issues_595_596_open_602" "$duplicate_595")"
run_case '[]' 604 'マージされずに閉じた PR は重複ではない' \
  <<<"$(result_json "$issue_595_closed_unmerged_612" "$no_others")"

# 自分は MERGED で載せる。OPEN で載せると MERGED / OPEN の絞り込みを素通りするだけで、
# 自分を除く条件を壊しても落ちない
run_case '[]' 631 'マージ済みの自分は、逆向きの一覧に載っていても相手に数えない' \
  <<<"$(SELF_STATE=MERGED result_json "$issue_628_reopened_after_self" "$no_others")"
run_case '[]' 631 '自分がマージで閉じた後は、閉じる Issue がクローズ済みでも注意を出さない' \
  <<<"$(SELF_STATE=MERGED result_json "$issue_628_closed_by_self" "$no_others")"

# --- 切り詰め ---

run_case '[]
注記: open な PR は 120 件あり、更新の新しい 1 件だけを見た' 604 'open な PR が全部は見られなかったときは、見た範囲を添える' \
  <<<"$(result_json "$issue_595" "$unrelated" 120)"
run_case '[]
注記: Issue #595 を閉じる PR は 25 件あり、1 件だけを見た' 604 'Issue を閉じる PR が全部は見られなかったときは、見た範囲を添える' \
  <<<"$(result_json "$issue_595_truncated" "$no_others")"

# --- コメントの投稿 ---
#
# 貼る / 貼らないのどちらを共通スクリプトへ渡すかを、差し替えた `gh` の呼ばれ方で固定する。
# 共通スクリプトが失敗したときは、呼ばれ方ではなく終了コード(3 回失敗なら 0・それ以外は赤)を見る
# (やり直しの並びは `upsert-sticky-comment-cases.sh` が持つ)。ここが無いと、**コメントを 1 度も
# 投稿しない実装でも上のケースは全部緑**になる(判定の JSON しか見ていないため)。
#
# `gh` は呼ばれ方を $STUB_CALL_FILE へ、body=@<file> の先のファイルを読んで $STUB_BODY_FILE へ
# 落とすだけにする。$FAIL_ON に GET / POST / PATCH を渡すと、その種類の呼び出しを毎回失敗させる
install_gh_stub() {
  mkdir -p "$1/bin"
  cat >"$1/bin/gh" <<'STUB'
#!/usr/bin/env bash
kind=GET
for arg in "$@"; do
  case "$arg" in
    PATCH|POST) kind="$arg" ;;
    body=@*) cat "${arg#body=@}" >"$STUB_BODY_FILE" ;;
  esac
done
if [ "$kind" = "${FAIL_ON:-}" ]; then
  echo "${kind}-FAILED" >>"$STUB_CALL_FILE"
  echo "gh: HTTP 502" >&2
  exit 1
fi
echo "$kind" >>"$STUB_CALL_FILE"
[ "$kind" = GET ] && printf '%s' "${EXISTING_COMMENT_ID:-}"
exit 0
STUB
  chmod +x "$1/bin/gh"
}

# 差し替えた `gh` を置いて走らせ、$dir に calls / body と、この検査の標準出力・標準エラーを合わせた output を
# 残す。標準入力は組み立て済みの問い合わせ結果
run_with_gh_stub() {
  local dir="$1" existing="$2" fail_on="$3"

  install_gh_stub "$dir"
  cat >"$dir/result.json"
  PATH="$dir/bin:$PATH" STUB_CALL_FILE="$dir/calls" STUB_BODY_FILE="$dir/body" \
    EXISTING_COMMENT_ID="$existing" FAIL_ON="$fail_on" STICKY_COMMENT_RETRY_WAIT=0 \
    GITHUB_REPOSITORY=owner/repo PR_NUMBER=604 \
    bash "$script" --comment "$dir/result.json" >"$dir/output" 2>&1
}

run_comment_case() {
  local expected="$1" existing="$2" label="$3"
  local dir calls actual=0

  dir="$(mktemp -d)"
  run_with_gh_stub "$dir" "$existing" '' || actual=$?
  calls="$(tr '\n' ' ' <"$dir/calls" 2>/dev/null || true)"
  rm -rf "$dir"

  local called_as_expected=false
  [ "${calls% }" = "$expected" ] && [ "$actual" = 0 ] && called_as_expected=true
  if [ "$called_as_expected" = true ]; then
    printf 'ok   %s\n' "$label"
    return
  fi
  printf 'NG   exit=%s 呼び出し=%s (期待 exit=0 呼び出し=%s)  %s\n' \
    "$actual" "${calls% }" "$expected" "$label"
  failed=1
}

# 共通スクリプトが 3 回とも失敗しても、この検査は赤にしない(exit 0)が、`::warning::` を残して要約で
# 気付けることを見る
run_comment_failure_case() {
  local existing="$1" fail_on="$2" label="$3"
  local dir actual=0 warned=false

  dir="$(mktemp -d)"
  run_with_gh_stub "$dir" "$existing" "$fail_on" <<<"$with_duplicate" || actual=$?
  grep -qF '::warning::' "$dir/output" && warned=true
  rm -rf "$dir"

  local passed_with_warning=false
  [ "$actual" = 0 ] && [ "$warned" = true ] && passed_with_warning=true
  if [ "$passed_with_warning" = true ]; then
    printf 'ok   %s\n' "$label"
    return
  fi
  printf 'NG   exit=%s 警告=%s (期待 exit=0 警告=true)  %s\n' "$actual" "$warned" "$label"
  failed=1
}

with_duplicate="$(result_json "$issue_595" "$duplicate_595")"
without_duplicate="$(result_json "$issue_595" "$unrelated")"
with_closed_issue="$(result_json "$issue_628_closed_by_hand_for_604" "$no_others")"

run_comment_case 'GET POST' '' '重複があってコメントがまだ無ければ、新しく貼る' <<<"$with_duplicate"
run_comment_case 'GET PATCH' '12345' '重複があってコメントが既にあれば、差し替える' <<<"$with_duplicate"
run_comment_case 'GET PATCH' '12345' '重複が無くなったら、貼ってあるコメントを差し替える' <<<"$without_duplicate"
run_comment_case 'GET' '' '重複が無くてコメントも無ければ、何も貼らない' <<<"$without_duplicate"
run_comment_case 'GET POST' '' '閉じる Issue がクローズ済みなら、重複が無くても新しく貼る' <<<"$with_closed_issue"
run_comment_failure_case ''      GET   'コメントの一覧を取れなくても赤にしない'
run_comment_failure_case ''      POST  'コメントの投稿に失敗しても赤にしない'
run_comment_failure_case '12345' PATCH 'コメントの差し替えに失敗しても赤にしない'

# 共通スクリプトが 3 回失敗(exit 1)以外で終わったら、その終了コードで赤にすることを見る。一時ファイルの
# 置き場を無くすと、共通スクリプトだけが exit 3 で終わる(この検査自身は一時ファイルを作らない)
run_upsert_temp_file_failure_case() {
  local label="$1" dir actual=0

  dir="$(mktemp -d)"
  TMPDIR="$dir/missing-dir" run_with_gh_stub "$dir" '' '' <<<"$with_duplicate" || actual=$?
  rm -rf "$dir"

  if [ "$actual" = 3 ]; then
    printf 'ok   exit=%s  %s\n' "$actual" "$label"
    return
  fi
  printf 'NG   exit=%s (期待 3)  %s\n' "$actual" "$label"
  failed=1
}

run_upsert_temp_file_failure_case 'コメントの共通スクリプトが一時ファイルを作れずに終わったら赤にする（3 回失敗と同じには握らない）'

# `--comment` が無ければ、投げ先の環境変数が置かれていてもコメントしない(`gh` を 1 度も呼ばない)
run_without_comment_flag_case() {
  local label="$1" dir calls

  dir="$(mktemp -d)"
  install_gh_stub "$dir"
  printf '%s' "$with_duplicate" >"$dir/result.json"
  : >"$dir/calls"
  PATH="$dir/bin:$PATH" STUB_CALL_FILE="$dir/calls" STUB_BODY_FILE="$dir/body" \
    STICKY_COMMENT_RETRY_WAIT=0 GITHUB_REPOSITORY=owner/repo PR_NUMBER=604 \
    bash "$script" "$dir/result.json" >/dev/null 2>&1
  calls="$(tr '\n' ' ' <"$dir/calls")"
  rm -rf "$dir"

  if [ -z "$calls" ]; then
    printf 'ok   %s\n' "$label"
    return
  fi
  printf 'NG   呼び出し=%s (期待 呼び出し無し)  %s\n' "${calls% }" "$label"
  failed=1
}

run_without_comment_flag_case 'コメントの指定が無ければ、リポジトリと PR 番号が置かれていても gh を呼ばない'

# 受け流すのは共通スクリプトの 3 回失敗(exit 1)だけ。この検査だけを一時ディレクトリへ写し、
# 共通スクリプトが隣に無い形で走らせる
run_without_upsert_case() {
  local label="$1" dir actual=0

  dir="$(mktemp -d)"
  install_gh_stub "$dir"
  cp "$script" "$dir/check-duplicate-issue-pr.sh"
  printf '%s' "$with_duplicate" >"$dir/result.json"
  PATH="$dir/bin:$PATH" STUB_CALL_FILE="$dir/calls" STUB_BODY_FILE="$dir/body" \
    STICKY_COMMENT_RETRY_WAIT=0 GITHUB_REPOSITORY=owner/repo PR_NUMBER=604 \
    bash "$dir/check-duplicate-issue-pr.sh" --comment "$dir/result.json" >/dev/null 2>&1 || actual=$?
  rm -rf "$dir"

  if [ "$actual" = 127 ]; then
    printf 'ok   exit=%s  %s\n' "$actual" "$label"
    return
  fi
  printf 'NG   exit=%s (期待 127)  %s\n' "$actual" "$label"
  failed=1
}

run_without_upsert_case 'コメントの共通スクリプトが見つからなければ赤にする（3 回失敗と同じには握らない）'

# --- 投稿する本文 ---
#
# 呼ばれ方だけを見ていると、**marker も相手の PR 番号も無い本文**で緑になる。marker は共通
# スクリプトが先頭に付けるので、ここでは duplicate が渡した marker の綴りと行の中身が、投稿される
# 本文に届くかを見る。
run_body_case() {
  local expected="$1" result="$2" label="$3"
  local dir body

  dir="$(mktemp -d)"
  run_with_gh_stub "$dir" '' '' <<<"$result"
  body="$(cat "$dir/body" 2>/dev/null || true)"
  rm -rf "$dir"

  if grep -qF -- "$expected" <<<"$body"; then
    printf 'ok   %s\n' "$label"
    return
  fi
  printf 'NG   本文に %s が無い  %s\n' "$expected" "$label"
  failed=1
}

run_body_case '<!-- sticky-comment: duplicate-issue-pr -->' "$with_duplicate" \
  '貼る本文に marker の綴りが入る'
run_body_case 'Issue #595 は PR #602 も閉じています。' "$with_duplicate" \
  '貼る本文に、閉じる Issue と相手の PR の行が入る'
run_body_case 'Issue #628 はマージ済みの PR #627 も閉じています。' \
  "$(result_json "$issue_628_reopened" "$no_others")" \
  '貼る本文に、マージ済みの相手の行が入る'
run_body_case 'この PR が閉じようとしている Issue は既にクローズされています。' "$with_closed_issue" \
  '貼る本文に、閉じる Issue が既にクローズされている旨が入る'
run_body_case '- Issue #628' "$with_closed_issue" \
  '貼る本文に、クローズ済みの Issue の番号が入る'

# --- 問い合わせの再試行 ---
#
# `gh` を差し替えて、GitHub の API が 5xx を返したときの振る舞いを固定する。
# **待ち時間があるのでこの 2 ケースだけで 20 秒ほどかかる。**
# いちばん守りたいのは「3 回とも駄目なら赤」。この検査は判定では赤にしないので、
# ここが黙って通るようになると、検査が動いていないことに誰も気づけない。
run_fetch_case() {
  local expected="$1" expected_calls="$2" label="$3"
  local dir actual=0 calls

  dir="$(mktemp -d)"
  mkdir -p "$dir/bin"
  cat >"$dir/bin/gh" <<'STUB'
#!/usr/bin/env bash
calls=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
echo "$calls" >"$STUB_COUNT_FILE"
if [ "$calls" -le "$FAIL_TIMES" ]; then
  echo "gh: HTTP 502" >&2
  exit 1
fi
echo '{"data":{"repository":{"pullRequest":{"closingIssuesReferences":{"nodes":[]}},"pullRequests":{"totalCount":0,"nodes":[]}}}}'
STUB
  chmod +x "$dir/bin/gh"

  PATH="$dir/bin:$PATH" STUB_COUNT_FILE="$dir/count" FAIL_TIMES="$CASE_FAILURES" \
    GITHUB_REPOSITORY=owner/repo PR_NUMBER=604 \
    bash "$script" >/dev/null 2>&1 || actual=$?
  calls="$(cat "$dir/count" 2>/dev/null || echo 0)"
  rm -rf "$dir"

  if [ "$actual" = "$expected" ] && [ "$calls" = "$expected_calls" ]; then
    printf 'ok   exit=%s 呼び出し=%s  %s\n' "$actual" "$calls" "$label"
    return
  fi
  printf 'NG   exit=%s 呼び出し=%s (期待 exit=%s 呼び出し=%s)  %s\n' \
    "$actual" "$calls" "$expected" "$expected_calls" "$label"
  failed=1
}

CASE_FAILURES=0 run_fetch_case 0 1 '問い合わせが通れば再試行しない'
CASE_FAILURES=1 run_fetch_case 0 2 '一時的な 5xx は再試行して通る'
CASE_FAILURES=9 run_fetch_case 1 3 '3 回とも失敗したら赤にする（握りつぶさない）'

exit "$failed"
