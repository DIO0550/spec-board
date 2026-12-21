#!/usr/bin/env bash
# 使い方: bash .github/scripts/check-visual-approval-cases.sh
# CLI の出力を次の実行で実際に読み直す。画像はバイト列の同一性だけを見るので中身の違う短いファイルで代用する。
set -euo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
source "$scripts_dir/../../.claude/hooks/lib/cases-report.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"

export GITHUB_EVENT_PATH="$work/event.json" GITHUB_REPOSITORY=owner/repo VISUAL_APPROVAL_LABEL=visual-approved
export GITHUB_RUN_ATTEMPT=1 GITHUB_RUN_ID=100
sha_a=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
sha_b=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
head_sha="$sha_a"
marker='<!-- sticky-comment: storybook-visual-regression -->'
mkdir report report/{expected,actual,diff} evidence
printf '[]\n' | tee evidence/comments.json evidence/events.json >evidence/labels.json

# ピクセル差分と寸法差分が混在するレポート。後者の diff 画像は存在しない。
cat >base.json <<'JSON'
[
  {"story":"canvas","status":"changed","reason":"pixel-diff","hasExpected":true,"hasActual":true,"hasDiff":true},
  {"story":"panel","status":"changed","reason":"layout-diff","hasExpected":true,"hasActual":true,"hasDiff":false}
]
JSON
cp base.json stories.json
for part in expected actual diff; do
  printf 'canvas-%s' "$part" >"report/$part/canvas.png"
  cp "report/$part/canvas.png" "report/$part/copy.png"
done
printf 'small' >report/expected/panel.png
printf 'large' >report/actual/panel.png

# $1 期待する判定、$2 イベントの action、$3 ケース名。直近の本文を次に配信するため残す。
check_approval() {
  local status=0
  GITHUB_RUN_ID=$((GITHUB_RUN_ID + 1))
  jq -n --arg action "$2" --arg sha "$head_sha" --argjson number "$pr" '
    {number:$number, action:$action, pull_request:{number:$number, head:{sha:$sha}}}
    + (if $action == "labeled" or $action == "unlabeled" then {label:{name:env.VISUAL_APPROVAL_LABEL}} else {} end)
  ' >"$GITHUB_EVENT_PATH"
  jq --arg sha "$head_sha" --argjson number "$pr" '
    def count($status): map(select(.status == $status)) | length;
    {pr:$number,reportVersion:$sha,runId:env.GITHUB_RUN_ID,runAttempt:env.GITHUB_RUN_ATTEMPT,
     maxDiffRatio:0.002,changed:count("changed"),failed:count("changed"),passed:count("passed"),
     new:count("new"),deleted:count("deleted"),results:.}
  ' stories.json >report/summary.json
  if [ "$summary_filter" != . ]; then
    jq "$summary_filter" report/summary.json >current.json
    mv current.json report/summary.json
  fi
  node "$scripts_dir/check-visual-approval.mjs" report evidence >body.md || status=$?
  report "$1" "$(decide "$(cat body.md)" "$status" '^未承認')" "$3"
}

# $1 で指定した時刻に前回の比較結果とコメントを提示する。
publish_report() {
  cp report/summary.json evidence/published.json
  jq -n --arg time "$1" --arg marker "$marker" --rawfile body body.md '
    [{id:42,user:{login:"github-actions[bot]",type:"Bot"},updated_at:$time,body:($marker+"\n"+$body)}]
  ' >evidence/comments.json
}

# $1 の API 応答だけを $2 で変えて、付与時に承認できないことを確認する。
reject_evidence() {
  local path="evidence/$1.json"
  cp "$path" saved.json
  jq "$2" saved.json >"$path"
  check_approval deny labeled "$3"
  mv saved.json "$path"
}

pr=12
summary_filter=.
check_approval deny opened '承認前の差分 A'
publish_report 2026-01-01T01:00:00Z
echo '[{"name":"visual-approved"}]' >evidence/labels.json
echo '[{"id":11,"event":"labeled","label":{"name":"visual-approved"},"created_at":"2026-01-01T01:01:00Z"}]' >evidence/events.json

reject_evidence comments '[]' 'ラベルがあっても証跡がない'
reject_evidence comments '.[0].user = {login:"visitor",type:"User"}' '他者が書いた証跡'
reject_evidence comments '.[0].body |= .[0:60]' '壊れた証跡'
reject_evidence comments '. + [ (.[0] | .id = 43) ]' 'bot の候補が複数'
reject_evidence comments '. + [ (.[0] | .id = 43 | .body |= split("\n")[0]) ]' 'marker だけの bot 投稿も更新先に数える'
reject_evidence events '.[0].actor = {id:999,type:"Bot"}' '付与者と異なる Bot が後から付けたラベル'
reject_evidence comments '.[0].updated_at = "2026-01-01T01:01:00Z"' '付与と同秒の候補'
reject_evidence comments '.[0].updated_at = "2026-01-01T01:02:00Z"' '付与より後の候補'
reject_evidence published '.pr = 99' '配信済み PR 不一致'
reject_evidence published '.reportVersion = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"' '配信済み head 不一致'
reject_evidence published '.runId = "999"' '公開だけ B でコメント A'
reject_evidence published '.runAttempt = "2"' '配信済み attempt 不一致'
mv evidence/published.json saved.json
check_approval deny labeled '配信済み summary 取得失敗'
mv saved.json evidence/published.json
head_sha="$sha_b" check_approval deny labeled '付与時の head と異なる候補'
GITHUB_RUN_ATTEMPT=2 check_approval deny labeled '付与の再実行では候補を承認しない'

before=$cases_reported
for part in actual expected diff; do
  mv "report/$part/canvas.png" saved.png
  printf 'different' >"report/$part/canvas.png"
  check_approval deny labeled "付与時の再撮影で $part だけが変わった"
  mv saved.png "report/$part/canvas.png"
done
report_cases_ran part "$before"

check_approval pass labeled '提示済みの A を承認（寸法差分は diff なし）'
publish_report 2026-01-01T01:02:00Z
check_approval pass synchronize '承認した A の再撮影'
head_sha="$sha_b"
check_approval pass synchronize '別 SHA でも同じ差分を維持'
pr=99 check_approval deny synchronize '別 PR の承認を流用しない'
mv evidence/labels.json saved.json
echo '[]' >evidence/labels.json
check_approval deny synchronize '承認時と画像が同じでも現在のラベルがない'
mv saved.json evidence/labels.json
mv evidence/events.json saved.json
check_approval deny synchronize 'イベントの照会失敗'
mv saved.json evidence/events.json
jq '.[0].id = 12' evidence/events.json >next.json
mv evidence/events.json original.json
mv next.json evidence/events.json
check_approval deny synchronize '別の付与イベントでは承認を継続しない'
mv original.json evidence/events.json

jq 'reverse' base.json >stories.json
check_approval pass synchronize 'story の順序だけが変わった'
jq '. + [(.[0] | .story = "copy")]' base.json >stories.json
check_approval deny synchronize 'changed story が増えた'
jq '.[0:1]' base.json >stories.json
check_approval deny synchronize 'changed story が減った'
jq '.[0].story = "copy"' base.json >stories.json
check_approval deny synchronize '同じ画像の story が改名された'
jq '.[0] |= (.reason = "layout-diff" | .hasDiff = false)' base.json >stories.json
mv report/diff/canvas.png saved.png
check_approval deny synchronize 'ピクセル差分が寸法差分に変わった'
cp base.json stories.json
check_approval deny synchronize 'ピクセル差分の必須画像が欠けた'
mv saved.png report/diff/canvas.png
summary_filter='.changed = 0' check_approval deny synchronize 'changed の集計不整合'

printf 'B' >report/actual/canvas.png
check_approval deny synchronize '承認済みラベルを残したまま差分 B に変わった'
publish_report 2026-01-01T01:03:00Z
GITHUB_RUN_ATTEMPT=2 check_approval deny labeled '古い付与の再実行で B を承認しない'
echo '[]' >evidence/labels.json
echo '[{"id":12,"event":"unlabeled","label":{"name":"visual-approved"},"created_at":"2026-01-01T01:04:00Z"}]' >evidence/events.json
check_approval deny unlabeled 'ラベルを解除した'
publish_report 2026-01-01T01:05:00Z
echo '[{"name":"visual-approved"}]' >evidence/labels.json
echo '[{"id":13,"event":"labeled","label":{"name":"visual-approved"},"created_at":"2026-01-01T01:06:00Z"}]' >evidence/events.json
check_approval pass labeled 'B の提示後にラベルを付け直した'

echo '[]' >evidence/labels.json
echo '[{"story":"canvas","status":"new","reason":"no-baseline","hasActual":true,"hasExpected":false,"hasDiff":false}]' >stories.json
check_approval pass opened '初回で新規のみ'
echo '[{"story":"panel","status":"deleted","reason":"no-current","hasActual":false,"hasExpected":true,"hasDiff":false}]' >stories.json
check_approval pass synchronize '削除のみ'
echo '[{"story":"canvas","status":"passed","reason":"match","hasActual":true,"hasExpected":true,"hasDiff":false}]' >stories.json
check_approval pass synchronize '差分なし'

cp base.json stories.json
head_sha="$sha_a"
printf 'canvas-actual' >report/actual/canvas.png
GITHUB_RUN_ATTEMPT=2 check_approval deny synchronize '再撮影で初めて差分を提示'
reviewed_run="$GITHUB_RUN_ID"
publish_report 2026-01-01T02:00:00Z
echo '[{"name":"visual-approved"}]' >evidence/labels.json
cat >evidence/events.json <<'JSON'
[
  {"id":20,"event":"labeled","label":{"name":"visual-approved"},"created_at":"2026-01-01T01:55:00Z"},
  {"id":21,"event":"unlabeled","label":{"name":"visual-approved"},"created_at":"2026-01-01T01:58:00Z"},
  {"id":22,"event":"labeled","label":{"name":"visual-approved"},"created_at":"2026-01-01T02:01:00Z","actor":{"id":77,"type":"User"}},
  {"id":23,"event":"labeled","label":{"name":"other"},"created_at":"2026-01-01T02:02:00Z"}
]
JSON
reject_evidence events '.[2] |= (.event = "unlabeled" | del(.actor))' 'ラベル一覧に残っていても最終操作が解除なら拒否'
mv evidence/published.json saved-publication.json
reject_evidence events 'del(.[2].actor)' '付与者・送信者とも不明で付与前の公開版を取得できない'
mv saved-publication.json evidence/published.json

approve_as_reviewer() {
  local sender_status=0
  check_approval deny labeled "送信者 ID が欠けた場合は拒否（$1）"
  jq '.sender = {id:77,type:"User"}' "$GITHUB_EVENT_PATH" >sender.json
  GITHUB_EVENT_PATH="$work/sender.json" node "$scripts_dir/check-visual-approval.mjs" report evidence >body.md || sender_status=$?
  report pass "$(decide "$(cat body.md)" "$sender_status" '^未承認')" "$1"
}
approve_as_reviewer '別ラベルを除いた最新の付与者と送信者が一致'
publish_report 2026-01-01T02:03:00Z
head_sha="$sha_b"
summary_filter='.runId = "999"' check_approval deny synchronize '今回の実行と比較結果の実行が不一致'
jq '. + [ (.[0] | .id = 43 | .body = "<!-- sticky-comment: other -->") ]' evidence/comments.json >next.json
mv next.json evidence/comments.json
check_approval pass synchronize '同じ bot の別の固定コメントを除いて承認を継続'
source_link="[$sha_a](https://github.com/$GITHUB_REPOSITORY/actions/runs/$reviewed_run/attempts/2)"
report 1 "$(grep -Fc "$source_link" body.md)" '別 SHA でも付与前に提示した SHA・実行・試行を案内'

publish_report 2026-01-01T02:04:00Z
printf 'B' >report/actual/canvas.png
echo '[]' >evidence/labels.json
jq '. + [ (.[2] | .id = 24 | .event = "unlabeled" | .created_at = "2026-01-01T02:05:00Z") ]' evidence/events.json >next.json
mv next.json evidence/events.json
check_approval deny unlabeled '差分 B の確認のために A の承認を解除'
unlabeled_run="$GITHUB_RUN_ID"
publish_report 2026-01-01T02:06:00Z
echo '[{"name":"visual-approved"}]' >evidence/labels.json
jq '. + [ (.[2] | .id = 25 | .created_at = "2026-01-01T02:07:00Z") ]' evidence/events.json >next.json
mv next.json evidence/events.json
approve_as_reviewer '同じ人が確認した差分 B にラベルを再付与'
publish_report 2026-01-01T02:08:00Z
GITHUB_RUN_ID=$((unlabeled_run - 1)) GITHUB_RUN_ATTEMPT=2 check_approval pass unlabeled '以前の解除を再実行しても B の承認は残る'
publish_report 2026-01-01T02:09:00Z
head_sha="$sha_a"
check_approval pass synchronize '以前の解除を再実行した後の push にも B の承認が続く'

sed -n 's/^<!-- vrt-v1 \(.*\) -->$/\1/p' body.md | jq -er '.approval.digest = "broken" | "<!-- vrt-v1 \(tojson) -->"' >broken.md
mv broken.md body.md
publish_report 2026-01-01T02:10:00Z
check_approval deny synchronize '候補が正しくても承認済みの画像の記録だけが壊れた'
report 1 "$(grep -Ec '^未承認.*visual-approved.*外して.*付け直' body.md)" '既存ラベルを外して付け直す手順を案内'

exit "$cases_failed"
