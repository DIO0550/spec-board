#!/usr/bin/env bash
#
# `count.sh` の判定表。合成した記録と合成した常時ロードを置いた一時ツリーへ `count.sh` を
# 当て、`count.sh` の全モードの判定が期待どおりかを 1 コマンドで確かめる。見ている観点は
# 下の各節の見出しが持つ。
#
# 使い方: bash harness/records/count-cases.sh
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# **表をファイルに置くのは、窓の取り方(綴りごとに持ち、そのうちいちばん古い窓から数える)が
# この集計の中心で、増え続ける本物の記録を目で数えても退行を検知できないため。** 同じ形の
# 前例は `.github/scripts/check-pr-closing-issue-cases.sh`。終了コードで見る理由も、そこと
# `.claude/hooks/lib/cases-report.sh` の冒頭にある。
#
# 合成側が語彙表(`.claude/skills/harness-record/templates/record.md`)に載っている綴りを使うのは、
# `count.sh` の畳み方と読み分けがその綴りで固定されていて、架空の分類・出どころ・採否では亜種が
# 畳まれず、読み分けも踏めないため。
set -uo pipefail

records_dir="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)" || exit 1
trap 'rm -rf "${work:?}"' EXIT

source "$records_dir/../../.claude/hooks/lib/cases-report.sh"

# 一時ツリーを作り直す。常時ロードとスキルの行数は count.sh が持つ予算ちょうどに合わせ、
# ずれを作るケースだけが引数で増減させる。
# 記録は追記で育てるので、**どのケースもここから始める**(作り直さないと前のケースの記録が残る)。
# 引数: <常時ロードの増減> <スキルの増減>
build_tree() {
  local loaded_delta="$1" skill_delta="$2" loaded_budget skill_budget
  find "${work:?}" -mindepth 1 -delete
  mkdir -p "$work/rules" "$work/.claude/skills/harness-growth" "$work/.claude/agents" "$work/harness/records"
  cp "$records_dir/count.sh" "$work/harness/records/count.sh"

  loaded_budget="$(sed -n 's/^always_loaded_cap=\([0-9]*\).*/\1/p' "$records_dir/count.sh")"
  skill_budget="$(sed -n 's/^growth_skill_cap=\([0-9]*\).*/\1/p' "$records_dir/count.sh")"

  # 常時ロードは AGENTS.md + rules/*.md の合計。rules/ に 1 行置き、残りを AGENTS.md に置く
  printf 'rule\n' > "$work/rules/sample.md"
  seq "$((loaded_budget - 1 + loaded_delta))" > "$work/AGENTS.md"
  seq "$((skill_budget + skill_delta))" > "$work/.claude/skills/harness-growth/SKILL.md"
}

# 記録を見出しだけで作る。既にあれば何もしない。
# 引数: <番号>
open_record() {
  local path="$work/harness/records/pr-$1.md"
  [ -f "$path" ] || printf '### pr-%s の記録\n\n' "$1" > "$path"
}

# 記録へ 1 行足す。記録が無ければ見出しから作る。
# 行をそのまま受けるのは、バッククォートの無い出どころ・分類の行を伴わない出どころなど、
# 下の 2 つの形に収まらない記録を作るため。
# 引数: <番号> <行>
append_line() {
  open_record "$1"
  printf -- '%s\n' "$2" >> "$work/harness/records/pr-$1.md"
}

# 記録へ指摘を 1 件足す。
# 引数: <番号> <綴り> <出どころ>
write_finding() {
  append_line "$1" "- 分類: \`$2\`"
  append_line "$1" "- 出どころ: \`$3\`"
}

# 記録へ対策済を 1 件足す(その綴りの窓を閉じる)。
# 引数: <番号> <綴り> <層>
write_intervention() {
  append_line "$1" "- 対策済: \`$2\` 層=$3 at pr-$1"
}

# 合成したツリーの count.sh を走らせる。
# 引数: count.sh へそのまま渡す引数
run_count() {
  bash "$work/harness/records/count.sh" "$@"
}

# `.claude/agents/` に装置の定義を置く(count.sh は名前しか見ないので中身は空)。
# 引数: <名前>
write_agent() {
  : > "$work/.claude/agents/$1.md"
}

# 記録を pr-1 .. pr-<本数> まで見出しだけで開く(--shrink 節 3 段 1 の門「記録 10 本」を越えるため)。
# 引数: <本数>
open_records() {
  local number
  for number in $(seq "$1"); do open_record "$number"; done
}

# --shrink 節 3 のケースの土台。ツリーを作り直し、alpha-reviewer の定義を置き、記録を <本数> 本開く。
# 引数: <記録の本数>
build_reviewer_tree() {
  build_tree 0 0
  write_agent alpha-reviewer
  open_records "$1"
}

# --shrink の出力から、見出しの直下に並ぶ行(空白 5 個で始まる行)を、字下げを外して返す。
# 見出しが無ければ空。節 3 段 1 の表は「退役候補」の行の直下に並ぶ。
# 引数: <見出しの正規表現>
under_heading() {
  run_count --shrink | awk -v heading="$1" '
    $0 ~ heading { under = 1; next }
    under && !/^     / { exit }
    under { sub(/^     /, ""); print }
  '
}

# 節 3 段 1 の表から、その名前の行の名前より後ろを 1 行で返す。名前が表に無ければ空。
# 引数: <名前>
reviewer_row() {
  under_heading '^   退役候補' | awk -v name="$1" '$1 == name { $1 = ""; sub(/^ +/, ""); print }'
}

# 「退役候補」の行の `: ` より後ろを返す。
retire_candidates() {
  run_count --shrink | sed -n 's/^   退役候補[^:]*: //p'
}

# 既定の表の comment の行を 1 行にして返す。
# 通算・以降まで返すのは、窓の外の件数と窓の長さを壊しても気づけるようにするため。
comment_row() {
  run_count | awk '$5 == "comment" {
    printf "再発=%s 内部=%s 通算=%s 以降=%s 起点=%s", $1, $2, $3, $4, $6
  }'
}

# comment の指摘が再発と内部のどちらに数えられたかを返す。
# `comment_row` と同じ行を読むが、返すのは行き先だけにする。件数まで返すと、出どころ 1 件を
# 差し替えるだけのケースが窓の長さや通算まで固定してしまうため。
comment_counted_as() {
  run_count | awk '$5 == "comment" {
    print ($1 == 1) ? "再発" : (($2 == 1) ? "内部" : "どちらでもない")
  }'
}

# 既定の表に出た分類を、集合として(並べ替えて) 1 行にして返す。
tag_set() {
  run_count | awk 'NR > 1 {print $5}' | sort | paste -sd' ' -
}

# 既定の表の並べ替えキー(再発と内部)を、出力に現れた並びのまま `<再発>:<内部>` で返す。
row_order_keys() {
  run_count | awk 'NR > 1 {print $1 ":" $2}' | paste -sd' ' -
}

# --list の出力から列を 1 つ取り出し、`/` で繋いで 1 行にして返す。
# 列の区切りを空白 2 個以上で取るのは、出どころの綴り自体が空白を含むため
# (実記録の `フック（`Edit` の外部変更検知）` など)。区切りが `/` なのは、見出しも空白を含むため。
# 引数: <分類> <番号|出どころ|見出し>
listed_column() {
  run_count --list "$1" | awk -v column="$2" '{
    rest = $0; sub(/^[^ ]+ +/, "", rest)
    source = rest; sub(/  +.*$/, "", source)
    heading = substr(rest, length(source) + 1); sub(/^ +/, "", heading)
    if (column == "番号") value = $1
    else if (column == "出どころ") value = source
    else if (column == "見出し") value = heading
    else value = "未知の列:" column
    printf "%s%s", sep, value; sep = "/"
  }'
}

# `/` で繋いだ 1 行を、並べ替えて繋ぎ直す。
# 並びを問わない列で挟むのは、`--list` の並べ替えを落とす変異が全部の列を同時に落とし、
# 1 つの assert が「どの行が出るか」と「どの順で出るか」の 2 仕様を固定してしまうため。
# 並びの固定は番号列のケース 1 つに集約する。
sorted_values() {
  tr '/' '\n' | sort | paste -sd'/' -
}

# 窓の数え方。表は `期待|ケース名|記録の指定` で、記録の指定は
# `<番号>:指摘:<綴り>:<出どころ>` または `<番号>:対策済:<綴り>:<層>` の並び。
window_cases='
再発=1 内部=0 通算=1 以降=3 起点=未介入|亜種への対策済は同じ分類の別の亜種の窓を閉じない|10:指摘:comment-beta:レビュー（人） 20:対策済:comment-alpha:hook 30:空:空:空
再発=0 内部=0 通算=1 以降=1 起点=pr-20（層=hook）|分類名そのものへの対策済は全部の窓を閉じる|10:指摘:comment-beta:レビュー（人） 20:対策済:comment:hook 30:空:空:空
再発=1 内部=0 通算=1 以降=2 起点=pr-10（層=hook）|新しい介入が別の綴りにあっても、起点は古いほうの窓とその層になる|10:対策済:comment-beta:hook 20:指摘:comment-beta:レビュー（人） 30:対策済:comment-alpha:skill
再発=1 内部=0 通算=1 以降=2 起点=pr-10（層=hook）|対策済にしか出ない綴りの窓も起点に数える|10:対策済:comment-gamma:hook 20:対策済:comment-beta:hook 30:指摘:comment-beta:レビュー（人）
再発=2 内部=0 通算=2 以降=3 起点=未介入|介入が無ければ全部の指摘が再発に入る|10:指摘:comment-alpha:レビュー（人） 20:指摘:comment-beta:レビュー（人） 30:空:空:空
再発=2 内部=0 通算=2 以降=3 起点=未介入|窓が食い違う綴りが並ぶと、いちばん古いほうが起点になる|10:対策済:comment-alpha:hook 20:指摘:comment-alpha:レビュー（人） 30:指摘:comment-beta:レビュー（人）
再発=1 内部=1 通算=1 以降=3 起点=未介入|サブエージェントの指摘は内部に入り、再発にも通算にも入らない|10:指摘:comment-alpha:レビュー（人） 20:指摘:comment-beta:レビュー（implementation-reviewer） 30:空:空:空
再発=0 内部=0 通算=1 以降=0 起点=pr-30（層=hook）|窓より前の指摘は通算にだけ残る|10:指摘:comment-alpha:レビュー（人） 20:空:空:空 30:対策済:comment:hook
再発=1 内部=0 通算=1 以降=1 起点=pr-199（層=hook）|PR 番号の桁が増えても窓の前後を取り違えない|199:対策済:comment:hook 1000:指摘:comment-alpha:レビュー（人）
'

printf '%s\n' "窓の数え方"
cases_before=$cases_reported
while IFS='|' read -r expected label spec; do
  [ -n "$expected" ] || continue
  build_tree 0 0
  for entry in $spec; do
    IFS=':' read -r number kind tag source <<< "$entry"
    # `空` の番号は記録だけを 1 本増やす（以降の本数を数える対象にする）
    case "$kind" in
      空) open_record "$number" ;;
      指摘) write_finding "$number" "$tag" "$source" ;;
      対策済) write_intervention "$number" "$tag" "$source" ;;
      *) report "空|指摘|対策済" "$kind" "記録の指定の綴り" ;;
    esac
  done
  report "$expected" "$(comment_row)" "$label"
done <<< "$window_cases"
report_cases_ran window_cases "$cases_before"

# 旧語彙は読むときに現在の分類へ畳む(count.sh の fold_tag)。対応表の 1 行が落ちると
# その綴りが畳まれずに残るので、出た分類の集合で見る。1 本の記録に全綴りを置くのは、
# 1 回読むだけで対応表の全行を踏めるため。
# 対応表が `|` で並べている綴りは、1 つだけ落としても残りの綴りで行が踏めてしまうので、
# 並んでいる綴りをすべて置く。`*` 1 つで受けている 4 行(duplication / naming / comment /
# test)だけは 1 件で足りる。
# 期待値に `over-guard` と `なし` が無いのは、この 2 つが旧語彙を持たず fold_tag に行が
# 無いため(語彙表は 13 行だが、畳み方の対応表は 11 行)。
old_spellings='ownership-attribution domain-knowledge logic-ownership service-placement utils-form
layer-dependency module-api
companion-object immutability result-option signature type-vocabulary illegal-state
duplication-helper
naming-mismatch
comment-why
test-assert
effect state-management ref-guard composition nested-interactive-event-boundary
ui-verification vrt-blind-spot drag-feedback-incomplete
plan-scope version-bump-unverified
rules-consistency docs-consistency subagent-control hook-environment tooling-rule-scope-gap harness-process-drift tool-behavior-unverified'

printf '\n%s\n' "分類の畳み方"
build_tree 0 0
for spelling in $old_spellings; do
  write_finding 10 "$spelling" "レビュー（人）"
done
report "comment dependency duplication harness naming ownership plan react test type ui" \
  "$(tag_set)" "旧語彙の綴りは現在の分類へ畳まれる"

# 出どころの読み分け(count.sh の reached_outside)。表は `期待|ケース名|出どころ`。
# 分類を 1 つに固定して出どころだけを差し替えるので、見えるのは行き先だけになる。
# 別名・前方一致・バッククォートの有無を 1 件ずつ置くのは、正規表現から綴りを 1 つ落としても
# 残りのケースが通ってしまい、落ちた分だけが NG になるようにするため。
# 綴りはバッククォートの有無まで実記録にある形を採った。出どころの値として実記録に無いのは
# `レビュー（owner）`・`レビュー（Copilot）`・バッククォート付きの `レビュー` の 3 つで、
# 正規表現に載っているので置く(`レビュー（Copilot）` は他の綴りの補足として 1 件だけ本文に出る)。
# 内部側の `レビュー（plan-reviewer）` は、素の `レビュー` の行末アンカーを外す変異も落とす。
source_cases='
再発|バッククォート付きの `レビュー（人）`|`レビュー（人）`
再発|バッククォートの無い レビュー（人）|レビュー（人）
再発|別名「人間」|レビュー（人間）
再発|別名「human」|レビュー（human）
再発|別名「オーナー」|レビュー（オーナー）
再発|別名「owner」|レビュー（owner）
再発|別名「Copilot」|レビュー（Copilot）
再発|別名「bot」|`レビュー（bot）`
再発|括弧の無い レビュー|レビュー
再発|バッククォート付きで括弧の無い `レビュー`|`レビュー`
再発|CI|CI
再発|バッククォート付きの `CI`|`CI`
再発|CI で始まる出どころ|CI（カバレッジ報告）
内部|括弧の中が別名でない レビュー|`レビュー（plan-reviewer）`
内部|CI で始まらない 自己修正|自己修正（CI の結果）
内部|フック|フック
'

printf '\n%s\n' "出どころの読み分け"
cases_before=$cases_reported
while IFS='|' read -r expected label source; do
  [ -n "$expected" ] || continue
  build_tree 0 0
  append_line 10 '- 分類: `comment-alpha`'
  append_line 10 "- 出どころ: $source"
  report "$expected" "$(comment_counted_as)" "$label"
done <<< "$source_cases"
report_cases_ran source_cases "$cases_before"

# 分類の行でブロックが始まり、出どころと採否を揃えて次の境界(見出し・分類・対策済・ファイル末尾)で 1 件として確定する。記録が崩れていても
# 数えすぎないための境界なので、崩れた形を置いて見る。
printf '\n%s\n' "分類と出どころの対応"
build_tree 0 0
append_line 10 '- 分類: `comment-alpha`'
append_line 10 '- 出どころ: `レビュー（人）`'
append_line 10 '- 出どころ: `レビュー（人）`'
report "再発=1 内部=0 通算=1 以降=1 起点=未介入" "$(comment_row)" \
  "1 つの分類に出どころが 2 行あっても指摘は 1 件"
build_tree 0 0
append_line 10 '- 出どころ: `レビュー（人）`'
append_line 10 '- 分類: `comment-alpha`'
append_line 10 '- 出どころ: `レビュー（人）`'
report "comment" "$(tag_set)" "分類の行が無い出どころの行はどの分類にも数えない"

# 対策済を書いた回に、同じ分類の指摘がその回の記録へ載っていることがある。その指摘は
# 窓が開くのと同じ番号なので、窓の外(通算にだけ残る)として扱う。既定の表と --list が
# 窓を別々に計算しているので、境界は両方から見る。
# 次の記録(pr-30)の指摘を対照に置くのは、これが無いと「何も数えない」実装でも通るため。
printf '\n%s\n' "対策済と同じ記録の指摘"
build_tree 0 0
write_intervention 20 comment-alpha hook
write_finding 20 comment-alpha "レビュー（人）"
write_finding 30 comment-alpha "レビュー（人）"
report "再発=1 内部=0 通算=2 以降=1 起点=pr-20（層=hook）" "$(comment_row)" \
  "対策済と同じ記録の指摘は再発に入らず、次の記録の指摘だけが再発に入る"
report "pr-30" "$(listed_column comment 番号)" \
  "対策済と同じ記録の指摘は --list に出ず、次の記録の指摘だけが出る"

# --list は summary_rows と別に窓を計算するので、片方だけ壊れても表からは分からない。
# 内部の指摘を先に、外部の指摘を後に書くのは、記録の並びと出力の並びを食い違わせて
# 「外部を先に出す」を固定するため(同じ並びにすると、並べ替えを落としても通る)。
printf '\n%s\n' "--list"
build_tree 0 0
write_finding 20 comment-alpha "レビュー（implementation-reviewer）"
write_finding 30 comment-beta "レビュー（人）"
write_finding 40 comment-alpha "レビュー（人）"
report "pr-30/pr-40/pr-20" "$(listed_column comment 番号)" \
  "外部の指摘を先に、内部の指摘を後に出す"
report "レビュー（implementation-reviewer）/レビュー（人）/レビュー（人）" \
  "$(listed_column comment 出どころ | sorted_values)" "出どころはバッククォートを外して出す"
report "pr-20 の記録/pr-30 の記録/pr-40 の記録" \
  "$(listed_column comment 見出し | sorted_values)" "記録の見出しを添えて出す"
build_tree 0 0
write_finding 10 comment-alpha "レビュー（人）"
write_intervention 20 comment hook
write_finding 30 comment-alpha "レビュー（人）"
report "pr-30" "$(listed_column comment 番号)" \
  "分類名への対策済で閉じた窓より前の指摘は出さない"
# 対照の綴りを素の `naming` ではなく `naming-a` にするのは、畳んだ後の分類で絞っていることまで
# 固定するため(素の `naming` だと、fold_tag を通さずに綴りを比べる実装でも通る)。
build_tree 0 0
write_finding 10 comment-alpha "レビュー（人）"
write_finding 20 naming-a "レビュー（人）"
report "pr-10" "$(listed_column comment 番号)" \
  "指定した分類へ畳まれない指摘は出さない"

# 既定の表は再発の多い順、同数なら内部の多い順に並べる。分類ごとにキーを変えるのは、
# 同じ値が並ぶと並べ替えの有無が出力に出ないため。
# 期待値を `for (tag in tags)` の並びではなくキーの降順に置くのは、`for (in)` の並びが awk の
# 実装依存で、固定すると awk が変わった日に判定表のほうが落ちるため(mawk と nawk はどちらも
# この 4 つを naming → comment → test → ui の順に返すので、並べ替えを落とすと降順から外れる)。
# 表は `<綴り>:<再発の件数>:<内部の件数>`。
tag_counts='naming-a:4:0 comment-a:2:0 test-a:3:0 ui-a:2:1'

printf '\n%s\n' "既定の表の並び"
build_tree 0 0
for entry in $tag_counts; do
  IFS=':' read -r spelling outside inside <<< "$entry"
  for _ in $(seq "$outside"); do write_finding 10 "$spelling" "レビュー（人）"; done
  for _ in $(seq "$inside"); do write_finding 10 "$spelling" "レビュー（implementation-reviewer）"; done
done
report "4:0 3:0 2:1 2:0" "$(row_order_keys)" "分類は再発の多い順、同数なら内部の多い順に並ぶ"

# --ratchet の終了コード。表は `期待|ケース名|常時ロードの増減|スキルの増減`。
ratchet_cases='
0|予算と一致していれば通る|0|0
1|常時ロードが超過していれば落ちる|1|0
1|常時ロードが予算を下回っていれば落ちる|-1|0
1|スキルが超過していれば落ちる|0|1
1|スキルが予算を下回っていれば落ちる|0|-1
'

printf '\n%s\n' "--ratchet の終了コード"
cases_before=$cases_reported
while IFS='|' read -r expected label loaded_delta skill_delta; do
  [ -n "$expected" ] || continue
  build_tree "$loaded_delta" "$skill_delta"
  run_count --ratchet >/dev/null 2>&1 && status=0 || status=$?
  report "$expected" "$status" "$label"
done <<< "$ratchet_cases"
report_cases_ran ratchet_cases "$cases_before"

# --ratchet が出す文言。超過と下回りで直し方が逆なので、終了コードだけでは取り違えを拾えない。
# 下回りは予算を持つ変数名まで見る。変数名は下回りの文言にしか出ないので、2 つの予算を
# 取り違えても終了コードは変わらない。
printf '\n%s\n' "--ratchet の文言"
build_tree 1 0
over="$(run_count --ratchet 2>&1 | grep -c '予算を超えています')"
report 1 "$over" "超過では削るよう促す"
build_tree -1 0
under_loaded="$(run_count --ratchet 2>&1 | grep -c 'always_loaded_cap')"
report 1 "$under_loaded" "常時ロードの下回りでは always_loaded_cap を下げるよう促す"
build_tree 0 -1
under_skill="$(run_count --ratchet 2>&1 | grep -c 'growth_skill_cap')"
report 1 "$under_skill" "スキルの下回りでは growth_skill_cap を下げるよう促す"

# --shrink は予算がずれていても止まらない。ずれている回こそ節 2・3 を読みたい。
printf '\n%s\n' "--shrink"
build_tree 1 0
write_finding 10 comment "レビュー（人）"
sections="$(run_count --shrink 2>&1 | grep -cE '^[0-9]+\. ')"
report 3 "$sections" "予算がずれていても節 1〜3 がすべて出る"

# --shrink 節 3 段 1 は、記録の出どころの行からレビューエージェントごとに「指摘を残した記録の本数」と
# 「指摘の件数」、最後に指摘を残した記録とそれ以降の本数を数える。定義は `.claude/agents/*-reviewer.md`
# から取るので、合成側にも定義を置く。門(記録 10 本)を越えるため、どのケースも記録を 10 本以上開いて
# から指摘を足す(門の境界を見る最初のケースだけ 9 本)。
printf '\n%s\n' "--shrink 節 3"
build_reviewer_tree 9
write_finding 1 comment-alpha "レビュー（alpha-reviewer）"
report "文言=1 行=" \
  "文言=$(run_count --shrink | grep -c '記録 10 本未満のため候補は出さない') 行=$(reviewer_row alpha-reviewer)" \
  "記録が 9 本のときは表を出さず「記録 10 本未満」の文言を出す"
# 段 1 の門で止まっても段 2 は出る(門の中で exit すると 3-2 が消える)。
report 1 "$(run_count --shrink | grep -c '^   3-2\. ')" "記録が 9 本で段 1 の門に掛かっても段 2 の見出しは出る"
build_reviewer_tree 10
write_finding 1 comment-alpha "レビュー（alpha-reviewer）"
report "1 本 1 件 最後=pr-1 以降=9 1.0 件/本" "$(reviewer_row alpha-reviewer)" "記録が 10 本になると表を出す"
build_reviewer_tree 10
write_finding 1 comment-alpha "レビュー（alpha-reviewer）"
write_finding 1 comment-beta "レビュー（alpha-reviewer）"
write_finding 2 comment-alpha "レビュー（alpha-reviewer）"
report "2 本 3 件 最後=pr-2 以降=8 1.5 件/本" "$(reviewer_row alpha-reviewer)" \
  "同じ装置が 1 本の記録に 2 件・別の記録に 1 件残すと 2 本 3 件 1.5 件/本になる"

# 最後は番号の最大で、以降はそれより後の記録の本数。記録を 15 本にするのは、以降の値を
# 記録の総数とも門の 10 本とも違えるため。
build_reviewer_tree 15
write_finding 2 comment-alpha "レビュー（alpha-reviewer）"
write_finding 3 comment-alpha "レビュー（alpha-reviewer）"
report "2 本 2 件 最後=pr-3 以降=12 1.0 件/本" "$(reviewer_row alpha-reviewer)" \
  "最後に指摘を残した記録と、それ以降の記録の本数が出る"

# 出どころの綴りはバッククォートの位置が記録によって違う(全体・無し・括弧の中だけ)。
# どれも同じ 1 本 1 件に数える。表は `ケース名|出どころの行`。
reviewer_source_cases='
バッククォート付きの `レビュー（alpha-reviewer）` は 1 本 1 件に数える|- 出どころ: `レビュー（alpha-reviewer）`
バッククォートの無い レビュー（alpha-reviewer） も 1 本 1 件に数える|- 出どころ: レビュー（alpha-reviewer）
括弧の中だけバッククォートの レビュー（`alpha-reviewer`） も 1 本 1 件に数える|- 出どころ: レビュー（`alpha-reviewer`）
'
cases_before=$cases_reported
while IFS='|' read -r label line; do
  [ -n "$label" ] || continue
  build_reviewer_tree 10
  append_line 1 '- 分類: `comment-alpha`'
  append_line 1 "$line"
  report "1 本 1 件 最後=pr-1 以降=9 1.0 件/本" "$(reviewer_row alpha-reviewer)" "$label"
done <<< "$reviewer_source_cases"
report_cases_ran reviewer_source_cases "$cases_before"

# 退役候補は以降が 10 本以上の装置。境界は記録の総数で作る(pr-1 に残して 11 本なら以降 10、
# 10 本なら以降 9)。「該当なし」の綴りまで比べるのは、候補が無いときに行ごと出さない実装を
# 落とすため。
build_reviewer_tree 11
write_finding 1 comment-alpha "レビュー（alpha-reviewer）"
report "alpha-reviewer" "$(retire_candidates)" "以降が 10 本の装置は退役候補に出る"
build_reviewer_tree 10
write_finding 1 comment-alpha "レビュー（alpha-reviewer）"
report "該当なし" "$(retire_candidates)" "以降が 9 本の装置は退役候補に出ず「該当なし」になる"

# 定義があって出どころに現れない装置は、観測期間が決められないので候補にも表にも出さず、
# 「まだ指摘を残していない」の下に名前だけ出す。alpha-reviewer を以降 10 本で置くのは、
# 候補の行が beta-reviewer を落としたことを「該当なし」ではなく名前で見るため。
build_reviewer_tree 11
write_agent beta-reviewer
write_finding 1 comment-alpha "レビュー（alpha-reviewer）"
report "候補=alpha-reviewer 表= まだ=beta-reviewer" \
  "候補=$(retire_candidates) 表=$(reviewer_row beta-reviewer) まだ=$(under_heading 'まだ指摘を残していない' | paste -sd' ' -)" \
  "定義があって出どころに現れない装置は候補にも表にも出ず「まだ指摘を残していない」に出る"
build_reviewer_tree 10
write_agent planner
report "alpha-reviewer" "$(under_heading 'まだ指摘を残していない' | paste -sd' ' -)" \
  "-reviewer で終わらない定義(planner)は「まだ指摘を残していない」にも出ない"
build_reviewer_tree 10
write_finding 1 comment-alpha "レビュー（implementation-reviewer）"
report "表= 定義の無い名前=1 本 1 件" \
  "表=$(reviewer_row implementation-reviewer) 定義の無い名前=$(under_heading '定義の無い名前' | awk '$1 == "implementation-reviewer" { $1 = ""; sub(/^ +/, ""); print }')" \
  "定義の無い名前(implementation-reviewer)は表に出ず、「定義の無い名前」の下に本数・件数が出る"
build_reviewer_tree 10
write_finding 1 comment-alpha "レビュー（人）"
report "alpha-reviewer= 定義の無い名前=0" \
  "alpha-reviewer=$(reviewer_row alpha-reviewer) 定義の無い名前=$(run_count --shrink | grep -c '定義の無い名前')" \
  "レビュー（人） はどの装置にも「定義の無い名前」にも数えない"
build_reviewer_tree 10
append_line 1 '- 出どころ: `レビュー（alpha-reviewer）`'
report "" "$(reviewer_row alpha-reviewer)" "分類の行が先行しない出どころの行は数えない(既定の表と同じ門)"
# 見出しが出ないことまで見るのは、正規表現を緩めると alpha の行は変わらず「定義の無い名前」に
# `alpha-reviewer の 2 巡目` が入る形で通ってしまうため。
build_reviewer_tree 10
write_finding 1 comment-alpha "レビュー（alpha-reviewer の 2 巡目）"
write_finding 2 comment-alpha "レビュー（alpha-reviewer）"
report "alpha-reviewer=1 本 1 件 最後=pr-2 以降=8 1.0 件/本 定義の無い名前=0" \
  "alpha-reviewer=$(reviewer_row alpha-reviewer) 定義の無い名前=$(run_count --shrink | grep -c '定義の無い名前')" \
  "括弧の中に名前以外の語を持つ レビュー（alpha-reviewer の 2 巡目） はどの装置にも「定義の無い名前」にも数えない"
build_reviewer_tree 10
write_agent a11y-reviewer
write_finding 1 comment-alpha "レビュー（a11y-reviewer）"
report "1 本 1 件 最後=pr-1 以降=9 1.0 件/本" "$(reviewer_row a11y-reviewer)" "数字を含む名前(a11y-reviewer)も数える"

# 並びは本数の昇順。glob 順(a → b)と逆になる本数を置き、本数のキーだけを固定する。
# 同数のときの並びは glob 順で既に成立していて、並べ替えを落としても通るので固定しない。
build_reviewer_tree 10
write_agent beta-reviewer
write_finding 1 comment-alpha "レビュー（alpha-reviewer）"
write_finding 1 comment-alpha "レビュー（beta-reviewer）"
write_finding 2 comment-alpha "レビュー（alpha-reviewer）"
report "beta-reviewer alpha-reviewer" \
  "$(under_heading '^   退役候補' | awk '{print $1}' | paste -sd' ' -)" \
  "記録の本数が少ない装置が上に並ぶ"
# 定義の無い名前も本数の昇順。名前順(delta → gamma)とも記録に現れる順(delta が先)とも
# 逆になる本数を置く。
build_reviewer_tree 10
write_finding 1 comment-alpha "レビュー（delta-reviewer）"
write_finding 2 comment-alpha "レビュー（delta-reviewer）"
write_finding 3 comment-alpha "レビュー（gamma-reviewer）"
report "gamma-reviewer delta-reviewer" \
  "$(under_heading '定義の無い名前' | awk '{print $1}' | paste -sd' ' -)" \
  "定義の無い名前が 2 つあるとき本数の少ないほうが上に並ぶ"

# 番号に隙間と桁の違いがある記録。合成記録が pr-1 .. pr-N の連番だと、以降を「総数 − 最後の番号」で
# 出す実装も、最後の番号を文字列で比べる実装も同じ答えになって落ちない。pr-9 の後ろに 2 桁・3 桁・
# 4 桁を置くと、文字列比較では `10` も `1205` も `9` より小さくなる。
build_tree 0 0
write_agent alpha-reviewer
write_agent beta-reviewer
for number in 7 9 10 11 12 13 14 15 16 17 18 120 1205; do open_record "$number"; done
write_finding 9 comment-alpha "レビュー（alpha-reviewer）"
report "1 本 1 件 最後=pr-9 以降=11 1.0 件/本" "$(reviewer_row alpha-reviewer)" \
  "番号に隙間と桁の違いがあっても、以降は最後より大きい番号の記録の本数になる"
# 最後の決め方も同じ入力で見る。pr-9 と pr-10 の両方に残すと、文字列比較では pr-9 が最後になる。
write_finding 9 comment-alpha "レビュー（beta-reviewer）"
write_finding 10 comment-alpha "レビュー（beta-reviewer）"
report "2 本 2 件 最後=pr-10 以降=10 1.0 件/本" "$(reviewer_row beta-reviewer)" \
  "pr-9 と pr-10 に残した装置の最後は pr-10 になる(番号は数値で比べる)"

# 本数の並びも数値で比べる。1 桁と 2 桁を並べると、文字列の昇順では `12` が `7` より上に来る。
build_reviewer_tree 12
write_agent beta-reviewer
for number in $(seq 12); do write_finding "$number" comment-alpha "レビュー（alpha-reviewer）"; done
for number in $(seq 7); do write_finding "$number" comment-alpha "レビュー（beta-reviewer）"; done
report "beta-reviewer alpha-reviewer" \
  "$(under_heading '^   退役候補' | awk '{print $1}' | paste -sd' ' -)" \
  "本数が 7 本の装置は 12 本の装置より上に並ぶ(本数は数値で比べる)"

# 定義のある装置・定義の無い名前・0 本の定義が同時にあるツリー。3 つが別々のケースにしかないと、
# 混ぜ方(定義の有無で先に分ける並び、「まだ」の名前を出す位置、候補を定義のある名前に限ること)を
# 壊しても落ちない。old-reviewer は以降 13 本で閾値を越えているが、定義が無いので候補にしない。
build_reviewer_tree 15
write_agent beta-reviewer
for number in $(seq 15); do write_finding "$number" comment-alpha "レビュー（alpha-reviewer）"; done
write_finding 1 comment-alpha "レビュー（old-reviewer）"
write_finding 2 comment-alpha "レビュー（old-reviewer）"
report "候補=該当なし 表=15 本 15 件 最後=pr-15 以降=0 1.0 件/本 まだ=beta-reviewer 定義の無い名前=old-reviewer" \
  "候補=$(retire_candidates) 表=$(reviewer_row alpha-reviewer) まだ=$(under_heading 'まだ指摘を残していない' | paste -sd' ' -) 定義の無い名前=$(under_heading '定義の無い名前' | awk '{print $1}' | paste -sd' ' -)" \
  "定義のある装置・定義の無い名前・0 本の定義が同時にあっても、候補は定義のある装置だけで、残りはそれぞれの置き場に出る"

# 定義が 1 つも無いツリー。不一致の glob が文字列のまま残ると `*-reviewer` が 0 本の定義として
# 「まだ指摘を残していない」に出る。
build_tree 0 0
open_records 10
report 0 "$(run_count --shrink | grep -c 'まだ指摘を残していない')" \
  "定義が 1 つも無ければ「まだ指摘を残していない」の見出しも出ない"

# 段 2 の「発火 0 のスキル」にはスキルだけが出て、エージェントは出ない(エージェントは段 1 が数える)。
# 段 2 の門(発火を計測できた記録 10 本)を越えるため、記録 10 本に `- 発火:` の行を置く。
# pr-1 だけ名前付きにするのは、全部 `無し` だと発火回数の grep が不一致で段 2 が exit 1 になるため
# (変更前からの挙動。#1284)。
build_reviewer_tree 10
append_line 1 '- 発火: `implementation-flow` 1回'
for number in $(seq 2 10); do append_line "$number" '- 発火: 無し'; done
report "harness-growth" \
  "$(under_heading '発火 0 のスキル' | paste -sd' ' -)" \
  "発火 0 のスキルにはスキルだけが出て、定義のあるエージェント(alpha-reviewer)は出ない"

# 対照の naming が再発 1 件として表に残ることを確認したうえで、comment の扱いを返す。
# comment の行が無いことを「除外」と読むため、対照が無いと「何も数えない」実装でも通る。
comment_counted_with_control() {
  run_count | awk '
    $5 == "naming" && $1 == 1 { has_control = 1 }
    $5 == "comment" {
      counted = ($1 == 1) ? "再発" : (($2 == 1) ? "内部" : "どちらでもない")
    }
    END {
      if (!has_control) { print "対照欠落"; exit }
      print (counted != "") ? counted : "除外"
    }
  '
}

# 採否の読み分け(count.sh の is_excluded_disposition)。表は末尾番兵付きの `期待|ケース名|採否の行|`。
# 既存の `source_cases` 等と違い末尾に `|` を置くのは、末尾空白を含むケースの空白がエディタや整形で欠落するのを防ぐため。
disposition_cases='
再発|採否 `採用` は再発に数える|- 採否: `採用`|
再発|バッククォート無しの 採否 採用 は再発に数える|- 採否: 採用|
再発|採否 `申し送り` は再発に数える|- 採否: `申し送り`|
再発|バッククォート無しの 採否 申し送り は再発に数える|- 採否: 申し送り|
除外|採否 `不採用` の外部指摘は除外する|- 採否: `不採用`|
除外|バッククォート無しの 採否 不採用 の外部指摘は除外する|- 採否: 不採用|
除外|採否 `誤検知` の外部指摘は除外する|- 採否: `誤検知`|
除外|バッククォート無しの 採否 誤検知 の外部指摘は除外する|- 採否: 誤検知|
除外|コロン後の複数空白と末尾空白を含む `不採用` は除外する|- 採否:   `不採用`   |
除外|コロン直後に空白が無く末尾空白を含む 誤検知 は除外する|- 採否:誤検知  |
再発|右バッククォート欠けの `不採用 は除外せず再発に数える|- 採否: `不採用|
再発|左バッククォート欠けの 不採用` は除外せず再発に数える|- 採否: 不採用`|
再発|括弧補足が続く `不採用`（オーナー判断） は除外せず再発に数える|- 採否: `不採用`（オーナー判断）|
再発|未知の採否値 `保留` は除外せず再発に数える|- 採否: `保留`|
再発|空の採否行は除外せず再発に数える|- 採否: |
'

printf '\n%s\n' "採否の読み分け"
cases_before=$cases_reported
while IFS='|' read -r expected label line _; do
  [ -n "$expected" ] || continue
  build_tree 0 0
  write_finding 10 naming-a "レビュー（人）"
  write_finding 10 comment-alpha "レビュー（人）"
  append_line 10 "$line"
  report "$expected" "$(comment_counted_with_control)" "$label"
done <<< "$disposition_cases"
report_cases_ran disposition_cases "$cases_before"

# 採否省略(旧記録)・人以外の外部出どころ・ブロック内の行順と重複・境界の扱い。
printf '\n%s\n' "採否の境界とブロックの扱い"
build_tree 0 0
write_finding 10 naming-a "レビュー（人）"
write_finding 10 comment-alpha "レビュー（人）"
report "再発" "$(comment_counted_with_control)" \
  '採否の行が無い旧記録の外部指摘は再発に数える'

build_tree 0 0
write_finding 10 naming-a "レビュー（人）"
write_finding 10 comment-alpha "レビュー（bot）"
append_line 10 '- 採否: `不採用`'
report "除外" "$(comment_counted_with_control)" \
  'レビュー（bot） の `不採用` は除外する'

build_tree 0 0
write_finding 10 naming-a "レビュー（人）"
write_finding 10 comment-alpha "CI"
append_line 10 '- 採否: `誤検知`'
report "除外" "$(comment_counted_with_control)" \
  'CI の `誤検知` は除外する'

build_tree 0 0
write_finding 10 naming-a "レビュー（人）"
append_line 10 '- 分類: `comment-alpha`'
append_line 10 '- 採否: `不採用`'
append_line 10 '- 出どころ: `レビュー（人）`'
report "除外" "$(comment_counted_with_control)" \
  '採否の行が出どころの行より先にあっても外部 `不採用` は除外する'

build_tree 0 0
write_finding 10 naming-a "レビュー（人）"
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '- 対象: 例'
append_line 10 '- 内容: 確認'
append_line 10 ''
append_line 10 '- 採否: `誤検知`'
report "除外" "$(comment_counted_with_control)" \
  '出どころと採否の間に他の行や空行があっても外部 `誤検知` は除外する'

build_tree 0 0
write_finding 10 naming-a "レビュー（人）"
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '  - 採否: `採用`'
append_line 10 '- 採否: `不採用`'
report "除外" "$(comment_counted_with_control)" \
  '字下げされた採否の行は無視され、後続の行頭の `不採用` が効く'

build_tree 0 0
write_finding 10 naming-a "レビュー（人）"
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '- 採否: `採用`'
append_line 10 '- 採否: `不採用`'
report "再発" "$(comment_counted_with_control)" \
  '同じ指摘に採否が 2 行あり先頭が `採用` なら再発に数える'

build_tree 0 0
write_finding 10 naming-a "レビュー（人）"
append_line 10 '### 2. 孤立採否の後ろの指摘'
append_line 10 '- 採否: `不採用`'
write_finding 10 comment-alpha "レビュー（人）"
report "再発" "$(comment_counted_with_control)" \
  '分類の行より前にある孤立した採否の行は次の指摘を除外しない'

build_tree 0 0
write_finding 10 naming-a "レビュー（人）"
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '- 採否: `不採用`'
append_line 10 '- 採否: `採用`'
report "除外" "$(comment_counted_with_control)" \
  '同じ指摘に採否が 2 行あり先頭が `不採用` なら除外する'

build_tree 0 0
write_finding 10 naming-a "レビュー（人）"
append_line 10 '- 分類: `comment-alpha`'
append_line 10 '- 出どころ: `レビュー（人）`'
append_line 10 '- 出どころ: `レビュー（plan-reviewer）`'
report "再発" "$(comment_counted_with_control)" \
  '同じ指摘に出どころが 2 行あり先頭が外部なら再発に数える'

build_tree 0 0
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '- 分類: `comment-beta`'
report "再発=1 内部=0 通算=1 以降=1 起点=未介入" "$(comment_row)" \
  '正常な指摘の直後に出どころの無い分類の行があっても前の出どころを引き継がない'

build_tree 0 0
write_finding 10 naming-a "レビュー（人）"
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '- 分類: なし'
append_line 10 '- 採否: `不採用`'
report "再発" "$(comment_counted_with_control)" \
  'バッククォート無しの分類行が直前の指摘を閉じ、後続の `不採用` を混ぜない'

build_tree 0 0
write_finding 10 naming-a "レビュー（人）"
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '### 2. 次の見出し'
append_line 10 '- 採否: `不採用`'
report "再発" "$(comment_counted_with_control)" \
  '`### ` 見出しをまたいだ孤立採否は直前の指摘を除外しない'

build_tree 0 0
write_finding 10 naming-a "レビュー（人）"
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '## 手戻り'
append_line 10 '- 採否: `不採用`'
report "再発" "$(comment_counted_with_control)" \
  '`## ` 見出しをまたいだ孤立採否は直前の指摘を除外しない'

build_tree 0 0
write_finding 10 comment-alpha "レビュー（人）"
write_intervention 10 comment hook
append_line 10 '- 採否: `不採用`'
write_finding 20 comment-alpha "レビュー（人）"
report "再発=1 内部=0 通算=2 以降=1 起点=pr-10（層=hook）" "$(comment_row)" \
  '対策済の行をまたいだ孤立採否は直前の指摘を除外しない'

build_tree 0 0
append_line 10 '- 分類: `comment-alpha`'
append_line 20 '- 出どころ: `レビュー（人）`'
write_finding 20 naming-a "レビュー（人）"
report "naming" "$(tag_set)" \
  '前の記録の未完の分類は次の記録の孤立した出どころと結びつけない'

build_tree 0 0
write_intervention 10 comment hook
write_finding 10 comment-alpha "レビュー（人）"
open_record 20
report "再発=0 内部=0 通算=1 以降=1 起点=pr-10（層=hook）" "$(comment_row)" \
  '記録末尾の指摘は対策済のある自身の記録番号で確定し、次の記録番号へずれない'

# 既定の表・--shrink・--list での採否除外と非除外。
printf '\n%s\n' "採否と各モードの集計"
build_tree 0 0
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '- 採否: `不採用`'
write_finding 10 naming-a "レビュー（人）"
report "naming" "$(tag_set)" \
  '外部の `不採用` しか持たない分類は既定の表に出ない'

build_tree 0 0
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '- 採否: `不採用`'
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '- 採否: `誤検知`'
write_intervention 20 comment hook
write_finding 30 comment-alpha "レビュー（人）"
append_line 30 '- 採否: `採用`'
report "再発=1 内部=0 通算=1 以降=1 起点=pr-20（層=hook）" "$(comment_row)" \
  '窓より前の外部 `不採用`・`誤検知` は通算にも数えない'

build_tree 0 0
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '- 採否: `採用`'
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '- 採否: `申し送り`'
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '- 採否: `不採用`'
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '- 採否: `誤検知`'
write_finding 10 comment-alpha "レビュー（人）"
report "再発=3 内部=0 通算=3 以降=1 起点=未介入" "$(comment_row)" \
  '同じ記録に全採否と省略が並ぶとき、`採用`・`申し送り`・省略の 3 件だけを数える'

build_tree 0 0
write_intervention 10 comment-alpha hook
write_finding 20 comment-alpha "レビュー（人）"
append_line 20 '- 採否: `採用`'
write_finding 30 comment-beta "レビュー（人）"
append_line 30 '- 採否: `不採用`'
report "再発=1 内部=0 通算=1 以降=2 起点=pr-10（層=hook）" "$(comment_row)" \
  '未介入の別亜種が外部 `不採用` のみのとき、分類の起点は `未介入` に戻らない'

build_tree 0 0
write_finding 10 comment-alpha "レビュー（plan-reviewer）"
append_line 10 '- 採否: `不採用`'
write_finding 10 comment-alpha "フック"
append_line 10 '- 採否: `誤検知`'
report "再発=0 内部=2 通算=0 以降=1 起点=未介入" "$(comment_row)" \
  '内部指摘は `不採用`・`誤検知` でも内部の件数から除外しない'

build_tree 0 0
open_records 11
write_intervention 1 comment hook
write_finding 2 comment-alpha "レビュー（人）"
append_line 2 '- 採否: `不採用`'
write_finding 3 comment-alpha "レビュー（人）"
append_line 3 '- 採否: `誤検知`'
report "comment" "$(under_heading '判例へ落とす候補' | awk '{print $1}' | paste -sd' ' -)" \
  '以降 10 本以上で外部指摘が `不採用`・`誤検知` のみの分類は判例へ落とす候補に出る'

build_tree 0 0
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '- 採否: `採用`'
write_finding 20 comment-alpha "レビュー（人）"
append_line 20 '- 採否: `申し送り`'
write_finding 30 comment-alpha "レビュー（人）"
append_line 30 '- 採否: `不採用`'
write_finding 40 comment-alpha "レビュー（人）"
append_line 40 '- 採否: `誤検知`'
write_finding 50 comment-alpha "レビュー（人）"
report "pr-10/pr-20/pr-50" "$(listed_column comment 番号)" \
  '`--list` は外部の `不採用`・`誤検知` を除き、`採用`・`申し送り`・省略を出す'

build_tree 0 0
write_finding 10 comment-alpha "レビュー（comment-reviewer）"
append_line 10 '- 採否: `不採用`'
write_finding 20 comment-alpha "レビュー（comment-reviewer）"
append_line 20 '- 採否: `誤検知`'
write_finding 30 comment-alpha "レビュー（人）"
append_line 30 '- 採否: `不採用`'
write_finding 40 comment-alpha "レビュー（人）"
append_line 40 '- 採否: `採用`'
report "pr-40/pr-10/pr-20" "$(listed_column comment 番号)" \
  '`--list` は内部指摘の `不採用`・`誤検知` を残して外部 `採用` の後ろに出す'

build_tree 0 0
write_finding 10 comment-alpha "レビュー（人）"
# open_record は見出しを自動挿入するため、空ファイルを先に置いて見出しの無い記録を作る。
: > "$work/harness/records/pr-20.md"
write_finding 20 comment-alpha "レビュー（人）"
report "pr-10 の記録/" "$(listed_column comment 見出し)" \
  '`--list` で前の記録の見出しが見出しの無い次の記録へ漏れない'

build_tree 0 0
append_line 10 '### 1. 最初の指摘'
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '### 2. 次の指摘'
write_finding 10 comment-alpha "レビュー（人）"
report "1. 最初の指摘/2. 次の指摘" "$(listed_column comment 見出し)" \
  '`--list` で同じ記録の複数 `###` に計上指摘が並ぶとき、各指摘が自身の見出しを保持する'

build_reviewer_tree 10
write_finding 1 comment-alpha "レビュー（alpha-reviewer）"
append_line 1 '- 採否: `不採用`'
write_finding 2 comment-alpha "レビュー（alpha-reviewer）"
append_line 2 '- 採否: `誤検知`'
report "2 本 2 件 最後=pr-2 以降=8 1.0 件/本" "$(reviewer_row alpha-reviewer)" \
  '`--shrink` 節 3-1 は `不採用`・`誤検知` のレビューエージェント指摘も除外しない'

build_reviewer_tree 10
append_line 1 '### 1. 未完の分類'
append_line 1 '- 分類: `comment-alpha`'
append_line 1 '### 2. 孤立した出どころ'
append_line 1 '- 出どころ: `レビュー（alpha-reviewer）`'
write_finding 2 comment-alpha "レビュー（alpha-reviewer）"
report "1 本 1 件 最後=pr-2 以降=8 1.0 件/本" "$(reviewer_row alpha-reviewer)" \
  '`--shrink` 節 3-1 は `### ` をまたいだ未完の分類と孤立した出どころを数えない'

build_tree 0 0
write_finding 10 naming-a "レビュー（人）"
append_line 10 '- 分類: なし'
append_line 10 '- 出どころ: `レビュー（人）`'
report "naming" "$(tag_set)" \
  'バッククォート無しの分類行は出どころが続いていても数えない'

build_tree 0 0
write_finding 10 comment-alpha "レビュー（人）"
write_intervention 10 naming hook
append_line 10 '- 採否: `不採用`'
write_finding 20 comment-alpha "レビュー（人）"
report "pr-10/pr-20" "$(listed_column comment 番号)" \
  '`--list` でも別分類の対策済をまたいだ孤立採否は直前の指摘を除外しない'

build_tree 0 0
write_finding 10 naming-a "レビュー（人）"
write_finding 10 comment-alpha "レビュー（人）"
append_line 10 '- 内容: 本文中の ## 見出し と ### 小見出し と - 分類: なし と - 対策済: `comment` を引用'
append_line 10 '- 採否: `不採用`'
report "除外" "$(comment_counted_with_control)" \
  '行中に境界記号を含む本文の後ろにある外部 `不採用` は除外する'

build_tree 0 0
write_finding 10 naming-a "レビュー（人）"
append_line 10 '- 分類: `comment-alpha`'
append_line 10 '- 出どころ: `レビュー（plan-reviewer）`'
append_line 10 '- 出どころ: `レビュー（人）`'
report "内部" "$(comment_counted_with_control)" \
  '同じ指摘に出どころが 2 行あり先頭が内部なら内部に数える'

exit "$cases_failed"
