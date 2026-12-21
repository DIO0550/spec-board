#!/usr/bin/env bash
#
# 分類ごとに「窓が開いてから、人・bot・CI へ届いた指摘（不採用・誤検知を除く）の数」を数える。
# harness-growth スキル(.claude/skills/harness-growth/SKILL.md)の入力。
#
# 読むのは記録の次の 5 種類の行:
#   - 分類: `<分類>`                        … 指摘 1 件
#   - 出どころ: `<出どころ>`                … 同じ指摘ブロックの「分類」を誰が見つけたか
#                                            (--shrink 節 3 はレビューエージェントごとにも数える)
#   - 採否: `<採否>`                        … 指摘の採否(`不採用`・`誤検知` の外部指摘は
#                                            再発・通算・--list および既定の表の行・起点の
#                                            計算対象から除外。省略時は数える)
#   - 対策済: `<分類>` 層=<層> at pr-<番号>  … その回に介入したこと(窓を閉じる)
#   - 発火: `<装置>` N回                     … その回に発火した装置(--shrink 節 3 だけが読む)
#
# 使い方:
#   count.sh                 分類ごとの再発・内部・通算・以降・起点を出す
#   count.sh --shrink        縮める側の数字を出す(行数のラチェット・判例へ落とす候補・装置の退役候補)
#   count.sh --list <分類>   その分類の、窓が開いてからの指摘を 1 件 1 行で出す
#                            (不採用・誤検知の外部指摘を除く)
#   count.sh --ratchet       常時ロードと harness-growth スキルの行数を予算と突き合わせる。
#                            ずれていれば exit 1(git hooks と CI が呼ぶ)
#
# 出力の列:
#   再発  窓が開いてからの記録で、出どころが人・bot・CI だった件数(`不採用`・`誤検知` を
#         除き、`採用`・`申し送り` と省略時は数える)。分岐はこれで決める。
#         サブエージェントの指摘を混ぜないのは、観点を足すほど指摘が増えて再発に見える
#         (数えているのが成果ではなく検証エージェントの饒舌さになる)ため
#   内部  同じ期間で、出どころがサブエージェント・フック・自己修正だった件数
#         (採否で除外しない)。参考値
#   通算  全記録での、再発と同じ種類の件数(不採用・誤検知の外部指摘を除く)
#   以降  その分類でいちばん古い窓が開いてからの記録の本数
#   起点  その分類でいちばん古い、まだ開いている窓(その介入の層と PR 番号)。
#         外部指摘の `不採用`・`誤検知` は計算対象に含めず、
#         未介入の綴りが 1 つでもあれば「未介入」
#
# 旧語彙(細かく割っていた分類)は読むときに現在の語彙へ畳む(fold_tag)。過去の記録は
# 書き換えない規約なので、対応表を記録側ではなくここに持つ。
#
# 窓は畳む前の綴りごとに持つ。1 つの綴りへ介入しても、同じ分類へ畳まれる別の綴りの窓は
# 閉じない(閉じると、いちばん外へ漏れている形が畳んだ瞬間に見えなくなる)。現在の分類名
# そのもので書かれた `対策済` だけが、その分類へ畳まれる綴りすべての窓を閉じる。
set -euo pipefail

cd "$(dirname "$0")"

# 常時ロード(AGENTS.md + rules/)と harness-growth スキルの行数の予算。
# ラチェット: 足すなら同量削り、縮めたら実測に合わせて下げる。上げない。
always_loaded_cap=725
growth_skill_cap=88

# 記録を読む awk が共有する関数。
awk_common='
  # 旧語彙を現在の語彙へ畳む。対応表は record.md「分類の語彙」の「旧語彙」と同じ
  function fold_tag(tag) {
    if (tag ~ /^(ownership-|domain-|logic-ownership|service-placement|utils-form)/) return "ownership"
    if (tag ~ /^(layer-dependency|module-api)$/) return "dependency"
    if (tag ~ /^(companion-object|immutability|result-option|signature|type-vocabulary|illegal-state)$/) return "type"
    if (tag ~ /^duplication/) return "duplication"
    if (tag ~ /^naming/) return "naming"
    if (tag ~ /^comment/) return "comment"
    if (tag ~ /^test/) return "test"
    if (tag ~ /^(effect|state-management|ref-guard|composition|nested-interactive-event-boundary)$/) return "react"
    if (tag ~ /^(ui-|vrt-blind-spot|drag-feedback-incomplete)/) return "ui"
    if (tag ~ /^(plan|version-bump-unverified)/) return "plan"
    if (tag ~ /^(rules-consistency|docs-consistency|subagent-control|hook-environment|tooling-rule-scope-gap|harness-process-drift|tool-behavior-unverified)/) return "harness"
    return tag
  }
  # 出どころが人・bot・CI か。括弧なしの `レビュー` と `レビュー（人間）` 等は、
  # 語彙を決める前の記録で人のレビューを指していた綴り
  function reached_outside(line) {
    if (line ~ /^- 出どころ: *`?レビュー`? *$/) return 1
    if (line ~ /^- 出どころ: *`?レビュー（(人間|人|human|オーナー|owner|Copilot|bot)）/) return 1
    if (line ~ /^- 出どころ: *`?CI/) return 1
    return 0
  }
  function record_number(path) {
    sub(/^pr-/, "", path); sub(/\.md$/, "", path)
    return path + 0
  }
  # 行に書かれた綴りそのもの(畳まない)
  function spelling_of(line) {
    sub(/^- [^`]*`/, "", line); sub(/`.*/, "", line)
    return line
  }
  function intervention_pr(line) {
    sub(/.* at pr-/, "", line); sub(/[^0-9].*/, "", line)
    return line + 0
  }
  function intervention_layer(line) {
    sub(/.*層=/, "", line); sub(/ .*/, "", line)
    return line
  }
  # 対策済の行を読み、その綴りの窓を閉じた PR 番号と層を記録する
  function close_window(line,    s, at) {
    s = spelling_of(line); at = intervention_pr(line)
    spellings[s] = 1
    if (at > closed_at[s]) { closed_at[s] = at; closed_layer[s] = intervention_layer(line) }
  }
  # その綴りの窓が開いた記録番号。自分への介入と、畳み先の分類名そのものへの介入の新しいほう
  function window_of(s,    t, w) {
    t = fold_tag(s); w = closed_at[s] + 0
    if (closed_at[t] + 0 > w) w = closed_at[t] + 0
    return w
  }
  function window_layer(s,    t) {
    t = fold_tag(s)
    return (closed_at[t] + 0 > closed_at[s] + 0) ? closed_layer[t] : closed_layer[s]
  }
  # 採否の行が除外対象(`不採用` / `誤検知`)か。
  # 先例の reached_outside(`? の左右独立)は計上側へ倒すが、この関数は除外側へ倒すため
  # 左右対称のバッククォートを要求し、片側欠けの誤記で再発を誤除外しないようにする。
  function is_excluded_disposition(line) {
    return (line ~ /^- 採否: *(`(不採用|誤検知)`|不採用|誤検知) *$/)
  }
  # 指摘ブロックを閉じる境界行か。
  function is_finding_boundary(line) {
    return (line ~ /^## / || line ~ /^### / || line ~ /^- 分類:/ || line ~ /^- 対策済: `/)
  }
  function reset_finding() {
    block_spelling = ""
    block_source_line = ""
    block_disposition_line = ""
  }
  # 指摘ブロック内の行を取り込む。同一ブロック内の `- 出どころ:` / `- 採否:` は先頭行を優先する。
  function read_finding_line(line) {
    if (line ~ /^- 分類: `/) { block_spelling = spelling_of(line); return }
    if (line ~ /^- 出どころ:/) {
      if (block_source_line == "") block_source_line = line
      return
    }
    if (line ~ /^- 採否:/) {
      if (block_disposition_line == "") block_disposition_line = line
    }
  }
  # 現在のブロックで分類と出どころの両方が揃い、1 件の指摘として成立しているか。
  function has_complete_finding() {
    return (block_spelling != "" && block_source_line != "")
  }
  # 現在のブロックが、集計から除外する外部指摘(`不採用` / `誤検知`)か。
  function is_excluded_outside_finding() {
    return (reached_outside(block_source_line) && is_excluded_disposition(block_disposition_line))
  }
  # 成立した指摘ブロックを各モードの commit_finding() へ渡し、成否を問わず状態を初期化する。
  function flush_finding() {
    if (has_complete_finding()) commit_finding()
    reset_finding()
  }
  # 出どころの行の値。接頭辞 `- 出どころ: ` とバッククォートを外す
  function source_of(line) {
    sub(/^- 出どころ: */, "", line); gsub(/`/, "", line)
    return line
  }
'

# 記録を 1 パスで読み、分類ごとの集計行を返す(列は「出力の列」のとおり)。
# 既定の表と --shrink の両方が読むので、数え方をここ 1 箇所に持つ。
# 外部指摘の `不採用`・`誤検知` は `outside` だけでなく `spellings` にも登録しない
# (既定の表の行および `起点` の計算対象に含めない)。
summary_rows() {
  awk "$awk_common"'
    function commit_finding() {
      if (is_excluded_outside_finding()) return
      if (reached_outside(block_source_line)) outside[block_spelling, number]++
      else inside[block_spelling, number]++
      spellings[block_spelling] = 1
    }
    FNR == 1 { flush_finding(); number = record_number(FILENAME); records[number] = 1 }
    is_finding_boundary($0) { flush_finding() }
    /^- 対策済: `/ { close_window($0); next }
    { read_finding_line($0) }
    END {
      flush_finding()
      for (s in spellings) tags[fold_tag(s)] = 1
      for (tag in tags) {
        recurrence = internal = total = 0
        oldest = -1
        for (s in spellings) {
          if (fold_tag(s) != tag) continue
          w = window_of(s)
          if (oldest < 0 || w < oldest) { oldest = w; oldest_layer = window_layer(s) }
          for (number in records) {
            total += outside[s, number]
            if (number + 0 <= w) continue
            recurrence += outside[s, number]
            internal += inside[s, number]
          }
        }
        after = 0
        for (number in records) if (number + 0 > oldest) after++
        origin = (oldest > 0) ? "pr-" oldest "（層=" oldest_layer "）" : "未介入"
        printf "%4d  %4d  %4d  %4d  %-12s %s\n", recurrence, internal, total, after, tag, origin
      }
    }
  ' pr-*.md
}

# 指定した分類の、窓が開いてからの指摘を「pr-<番号>  <出どころ>  <見出し>」で返す。
# 人・bot・CI 由来の `不採用`・`誤検知` は除外し、内部指摘は採否で除外しない。
# 人・bot・CI 由来を先に出す。
list_findings() {
  awk -v want="$1" "$awk_common"'
    function commit_finding() {
      if (is_excluded_outside_finding()) return
      if (fold_tag(block_spelling) != want) return
      n++
      finding_spelling[n] = block_spelling
      finding_number[n] = number
      lines[n] = sprintf("%d\tpr-%d  %-36s  %s", !reached_outside(block_source_line), number, source_of(block_source_line), heading)
    }
    FNR == 1 { flush_finding(); number = record_number(FILENAME); heading = "" }
    is_finding_boundary($0) { flush_finding() }
    /^### / { heading = $0; sub(/^### /, "", heading); next }
    /^- 対策済: `/ { close_window($0); next }
    { read_finding_line($0) }
    END {
      flush_finding()
      for (i = 1; i <= n; i++) {
        if (finding_number[i] > window_of(finding_spelling[i])) print lines[i]
      }
    }
  ' pr-*.md | sort -s -k1,1n | cut -f2-
}

# レビューエージェントごとに、指摘を残した記録の本数・指摘の件数・最後に指摘を残した記録を
# 「<本数>\t<定義の有無>\t<名前>\t<件数>\t<件/本>\t<最後>\t<以降>」で返す。最後はその装置が
# 最後に指摘を残した記録の番号、以降はその記録より後の記録の本数。起動しても指摘 0 件の回は
# 本数に入らない。
# 0 本の行の件/本・最後・以降を `-` にするのは、0 除算を避けて列を埋めるためで、守りではない。
# 0 本の装置を候補にしないのは reviewer_table の候補条件 `$1 > 0` が守る。0 本の行は表に出ない
# (名前だけを「まだ指摘を残していない」に出す)ので、`-` は表示には届かない。
# 数えるのはブロック状態機械(flush_finding / has_complete_finding)で確定した出どころの行の
# うち、バッククォートを外して `レビュー（<名前>-reviewer）` だけになる行。
# 内部レビューエージェントの活動量を測るため、採否が `不採用`・`誤検知` の指摘も除外しない。
# 括弧の中に名前以外の語を持つ行
# (`レビュー（implementation-reviewer のミューテーション実測）` 等。バッククォートを外した後の形)
# は、語彙表に反する綴りでどの装置に按分するかを決められないので数えない。
# 定義のある名前は出どころに現れなくても 0 本 0 件で返す。
# 並びは定義の有無(定義のある名前が先)→ 本数の昇順。同数は awk が出した順のまま
# (定義のある名前は glob 順)。
# 引数: <定義のある名前を空白で区切った並び(glob 順)>
reviewer_rows() {
  awk -v defined="$1" "$awk_common"'
    function row(kind, name,    records, findings, per, last, after, number) {
      records = records_of[name] + 0; findings = findings_of[name] + 0
      per = (records > 0) ? sprintf("%.1f 件/本", findings / records) : "-"
      last = (records > 0) ? last_of[name] : "-"
      after = "-"
      if (records > 0) {
        after = 0
        for (number in all_records) if (number + 0 > last_of[name]) after++
      }
      printf "%d\t%s\t%s\t%d\t%s\t%s\t%s\n", records, kind, name, findings, per, last, after
    }
    function commit_finding(    name) {
      name = source_of(block_source_line)
      if (name !~ /^レビュー（[a-z0-9-]+-reviewer） *$/) return
      sub(/^レビュー（/, "", name); sub(/） *$/, "", name)
      findings_of[name]++
      if (!(seen[name, number]++)) records_of[name]++
      if (number > last_of[name] + 0) last_of[name] = number
    }
    BEGIN {
      n = split(defined, names, " ")
      for (i = 1; i <= n; i++) is_defined[names[i]] = 1
    }
    FNR == 1 { flush_finding(); number = record_number(FILENAME); all_records[number] = 1 }
    is_finding_boundary($0) { flush_finding() }
    { read_finding_line($0) }
    END {
      flush_finding()
      for (i = 1; i <= n; i++) row("defined", names[i])
      for (name in findings_of) if (!is_defined[name]) row("undefined", name)
    }
  ' pr-*.md | sort -s -k2,2 -k1,1n
}

# `.claude/agents/*-reviewer.md` の名前を glob 順に空白区切りで返す。
# 不一致の glob は文字列のまま残るので `[ -e ]` で飛ばす
defined_reviewers() {
  for agent in ../../.claude/agents/*-reviewer.md; do
    [ -e "$agent" ] || continue
    printf '%s ' "$(basename "$agent" .md)"
  done
}

# 節 3 段 1 の表。先頭に退役候補(最後に指摘を残した記録から <閾値> 本以上経った装置)を
# 1 行で出し、その下に定義のある装置の行を本数の昇順で並べる。まだ指摘を残していない装置は
# 観測期間が決められない(新設直後と区別できない)ので候補にも表にも出さず、名前だけを後ろに出す。
# 定義の無い名前があればその後ろに本数・件数だけを出す。
# 引数: <候補にする以降の本数>
reviewer_table() {
  local rows candidates
  rows="$(reviewer_rows "$(defined_reviewers)")"
  candidates="$(printf '%s\n' "$rows" | awk -F'\t' -v threshold="$1" '
    $2 == "defined" && $1 > 0 && $7 >= threshold { printf "%s%s", sep, $3; sep = " " }
  ')"
  printf '   退役候補（以降 %s 本以上）: %s\n' "$1" "${candidates:-該当なし}"
  printf '%s\n' "$rows" | awk -F'\t' '
    function end_defined() {
      if (unstarted == "") return
      printf "   %s\n", "まだ指摘を残していない(観測期間が決められないので候補にしない):"
      printf "%s", unstarted
    }
    $2 == "defined" && $1 == 0 { unstarted = unstarted sprintf("     %s\n", $3); next }
    $2 == "defined" { printf "     %-24s %4d 本 %5d 件  最後=pr-%-5d 以降=%-4d %s\n", $3, $1, $4, $6, $7, $5; next }
    !under { end_defined(); under = 1; printf "   %s\n", "定義の無い名前(観点別に分かれる前の名前、`implementation-reviewer` など。上の表へ混ぜない):" }
    { printf "     %-24s %4d 本 %5d 件\n", $3, $1, $4 }
    END { if (!under) end_defined() }
  '
}

# AGENTS.md + rules/ の行数
loaded_lines() {
  (cd ../.. && wc -l AGENTS.md rules/*.md | tail -1 | awk '{print $1}')
}

# 予算と実測を突き合わせて 1 行出し、ずれていれば 1 を返す。
# 引数: <対象名> <実測> <予算を持つ変数名>
check_budget() {
  local budget="${!3}"
  if [ "$2" -gt "$budget" ]; then
    printf '%s が予算を超えています: %s / %s 行 — 足した分と同量を削るか、判例・フックへ移す\n' "$1" "$2" "$budget"
    return 1
  fi
  if [ "$2" -lt "$budget" ]; then
    printf '%s が予算を下回りました: %s / %s 行 — count.sh の %s を %s へ下げる(上げない)\n' "$1" "$2" "$budget" "$3" "$2"
    return 1
  fi
  printf '%s: %s / %s 行\n' "$1" "$2" "$budget"
}

# 行数の予算を 2 つとも突き合わせる。どちらかがずれていれば 1 を返す。
check_budgets() {
  status=0
  check_budget "常時ロード(AGENTS.md + rules/)" "$(loaded_lines)" always_loaded_cap || status=1
  check_budget "harness-growth/SKILL.md" "$(wc -l < ../../.claude/skills/harness-growth/SKILL.md)" \
    growth_skill_cap || status=1
  return "$status"
}

if [ "${1:-}" = "--ratchet" ]; then
  check_budgets
  exit $?
fi

if [ "${1:-}" = "--list" ]; then
  [ -n "${2:-}" ] || { echo "usage: count.sh --list <分類>" >&2; exit 2; }
  list_findings "$2"
  exit 0
fi

if [ "${1:-}" = "--shrink" ]; then
  printf '%s\n\n' "縮める側の数字（harness-growth の SKILL.md「縮める」）"

  printf '%s\n' "1. 行数のラチェット（予算は下げるだけ。ずれていれば pre-push と CI が落とす）"
  check_budgets | sed 's/^/     /' || true
  printf '\n'

  # 人・CI に 10 本以上届いていない分類は、常時ロードに実例まで持ち続ける理由が無い
  # (フックで守れているか、このリポジトリでは起きていないかのどちらか)。判例へ落とす候補
  printf '%s\n' "2. 判例へ落とす候補（以降 10 本以上で再発 0。内部は検証エージェントが拾っている数）"
  candidates="$(summary_rows | awk '$1 == 0 && $4 >= 10 {printf "     %-12s 内部=%-4s 以降=%-4s 起点=%s\n", $5, $2, $4, $6}' | sort)"
  printf '%s\n\n' "${candidates:-     該当なし}"

  # 装置(スキル・エージェント)の退役候補。段 1 はレビューエージェントを記録の「出どころ」の
  # 行から、段 2 はスキルを記録の「## 発火」の行から数える(出どころにスキル名は現れない)
  printf '%s\n' "3. 装置の退役候補"

  # 段 1 で数えるのは指摘を返す装置(`*-reviewer`)だけ。`planner` / `implementer` /
  # `investigator` / `harness-counter` は指摘を返さないので出どころに現れない。
  # `investigation-reviewer` は指摘を返すが、`flow:investigation` は PR を出さず記録が残らないので
  # 出どころに現れず、「まだ指摘を残していない」に出続ける。
  # 候補は最後に指摘を残した記録から retire_after 本以上経った装置。記録の総数がそれ未満なら
  # どの装置も以降が届かないので、表ごと出さない
  retire_after=10
  total="$(ls pr-*.md | wc -l)"
  printf '   %s\n' "3-1. レビューエージェント（記録の出どころから。記録 ${total} 本）"
  if [ "$total" -lt "$retire_after" ]; then
    printf '   %s\n' "(記録 ${retire_after} 本未満のため候補は出さない)"
  else
    reviewer_table "$retire_after"
  fi
  printf '\n'

  # フックは数えない(予防装置は発火 0 が「効いている」でありうる)
  printf '   %s\n' "3-2. スキル（発火を計測できた記録 10 本から判断）"
  measured=0
  for record in pr-*.md; do
    grep -qE '^- 発火: (`|無し)' "$record" && measured=$((measured + 1))
  done
  printf '   %s\n' "発火を計測できた記録: ${measured} 本"
  if [ "$measured" -lt 10 ]; then
    printf '   %s\n' "(10 本未満のため候補は出さない)"
    exit 0
  fi
  printf '%s\n' "   計測した記録での発火回数:"
  grep -hoE '^- 発火: `[^`]+` [0-9]+回' pr-*.md \
    | sed 's/^- 発火: `\([^`]*\)` \([0-9]*\)回/\1 \2/' \
    | awk '{sum[$1] += $2} END {for (name in sum) printf "     %-34s %4d 回\n", name, sum[name]}' \
    | sort -k2 -rn
  printf '%s\n' "   計測した記録で発火 0 のスキル:"
  for device in ../../.claude/skills/*/; do
    name="$(basename "$device")"
    grep -qE "^- 発火: \`$name\`" pr-*.md || printf '     %s\n' "$name"
  done
  exit 0
fi

printf '%s\n' "再発  内部  通算  以降  分類         起点"
# 再発が同数なら内部の多い順(検証エージェントが拾い続けている側が分かる)
summary_rows | sort -k1,1rn -k2,2rn
