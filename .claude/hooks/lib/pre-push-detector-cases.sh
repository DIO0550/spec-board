#!/usr/bin/env bash
#
# push 前の検査フックの共通部分(`pre-push-detector.sh`)の判定表。
# `deny_on_all_src_failure` は `pre-push-test-helper-duplication.sh` へ JSON を流し、
# `deny_on_violations` はスタブの検出器を渡して直接呼び、deny / pass が期待どおりかを
# 1 コマンドで確かめる。
#
# 使い方: bash .claude/hooks/lib/pre-push-detector-cases.sh
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# **表をファイルに置くのは、この関数が壊れても層 3 が黙って素通りするだけで、どの検出器の
# 判定表も落ちないから。** git hooks と CI は検出器を直接呼ぶので、`git push` の判定・
# 終了コードの向き・`--all src` の引数が崩れても緑のまま残る。同じ関数に乗っている
# `pre-push-doc-comments.sh` も同時に止まるが、1 本で関数の経路は通るのでフックは 1 本に絞る。
#
# 1 ケースは `check <期待> <ケース名> <コマンド> <重複を置くか> [python3]`。`CLAUDE_PROJECT_DIR` を
# 一時ディレクトリへ向けるので、検出器が見る `src` はそこに置いたものだけになる。
#
# `deny_on_violations` のケースは `check_violations <期待> <ケース名> <コマンド> <スタブ> [python3]`。
# 期待は deny を理由の文面で 2 つに分ける(`violation` / `unchecked`)。deny か pass かだけを
# 見ると、0 以外ならすべて deny にする実装も表を通る。
#
# `[python3]` に `broken` を渡すと、起動できない python3 を PATH 先頭に置く。道具が無い環境では
# 止めないので pass になる(スタブと起動できない python3 の作り方は `cases-fixtures.sh`)。
#
# JSON の取り出しに jq、検出器に python3 を使う。どちらかが無いと deny 側が NG になるので、
# `harness/githooks/pre-push` は両方が揃う環境でだけ走らせる(カナリアの判定表と同じ)。
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
hook="$lib_dir/../pre-push-test-helper-duplication.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

source "$lib_dir/cases-report.sh"
source "$lib_dir/cases-fixtures.sh"

# 1 ケースを判定して報告し、置いたものを消す(後ろのケースへ残さない)。
#
# $1 期待
# $2 ケース名
# $3 フックへ渡すコマンド
# CASE_FIXTURE は重複を置くなら `duplicate`、置かないなら `clean`
# CASE_PYTHON が `broken` なら起動できない python3 を PATH 先頭に置く(省略可)
check() {
  local expected="$1" label="$2" command="$3" fixture="$CASE_FIXTURE" python3_state="$CASE_PYTHON"
  local output decision prefix
  rm -rf "$work/src"
  mkdir -p "$work/src"
  [ "$fixture" = "duplicate" ] && place_duplicate_helpers "$work/src"
  prefix="$(broken_command_path_prefix python3 "$python3_state" "$work")"
  output="$(bash_call_input "$command" | CLAUDE_PROJECT_DIR="$work" PATH="${prefix}${PATH}" bash "$hook")"
  decision="pass"
  if printf '%s' "$output" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
    decision="deny"
  fi
  rm -rf "$work/broken-bin"
  report "$expected" "$decision" "$label"
}

# `deny_on_violations` のスタブの検出器を置く。名前ごとに終了コードと出力の組が違う。
place_stub_detectors() {
  local failure
  mkdir -p "$work/stubs"
  printf 'import sys\nprint("[kind] src/a.ts: 違反")\nsys.exit(1)\n' >"$work/stubs/reports.py"
  printf 'print("違反は 0 件")\n' >"$work/stubs/clean.py"
  printf 'import sys\nprint("[kind] src/a.ts: 違反")\nprint("x" * 200000)\nsys.exit(1)\n' >"$work/stubs/large-report.py"
  for failure in crash summary-exit1 usage; do
    place_failing_detector "$failure" "$work/stubs/$failure.py"
  done
  printf 'import sys\nprint("[kind] src/a.ts: 違反")\nsys.exit(2)\n' >"$work/stubs/reports-exit2.py"
}

# `deny_on_violations` の 1 ケースを判定して報告する。
#
# $1 期待(`violation` / `unchecked` / `pass`)
# $2 ケース名
# $3 フックへ渡すコマンド
# CASE_FIXTURE はスタブの検出器の名前(`place_stub_detectors` が置いたもの)
# CASE_PYTHON が `broken` なら起動できない python3 を PATH 先頭に置く(省略可)
check_violations() {
  local expected="$1" label="$2" command="$3" stub="$CASE_FIXTURE" python3_state="$CASE_PYTHON"
  local output reason decision prefix
  prefix="$(broken_command_path_prefix python3 "$python3_state" "$work")"
  output="$(bash_call_input "$command" | CLAUDE_PROJECT_DIR="$work" PATH="${prefix}${PATH}" \
    bash -c 'set -euo pipefail; source "$1"; deny_on_violations "$2" "判定表" "直してください"' _ \
    "$lib_dir/pre-push-detector.sh" "$work/stubs/$stub.py" 2>/dev/null)"
  reason="$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)"
  case "$reason" in
    "") decision="pass" ;;
    *違反が見つかった*) decision="violation" ;;
    *検査できませんでした*) decision="unchecked" ;;
    *) decision="deny-unknown" ;;
  esac
  rm -rf "$work/broken-bin"
  report "$expected" "$decision" "$label"
}

CASE_PYTHON=ok
CASE_FIXTURE=duplicate check deny "重複があるときの git push を止める" "git push -u origin HEAD"
CASE_FIXTURE=duplicate check deny "連ねたコマンドの途中にある git push も止める" "cd sub && git push"
CASE_FIXTURE=clean check pass "重複が無ければ git push を止めない" "git push"
CASE_FIXTURE=duplicate check pass "git push 以外のコマンドは、重複があっても止めない" "git status"
CASE_PYTHON=broken CASE_FIXTURE=duplicate check pass "起動できない python3 しか無ければ、重複があっても git push を止めない" "git push"

place_stub_detectors
CASE_FIXTURE=reports check_violations violation "報告の行を出して exit 1 で終わる検出器なら、違反として git push を止める" "git push"
CASE_FIXTURE=large-report check_violations violation "報告の行のあとに大きな出力を続けて exit 1 で終わる検出器でも、違反として git push を止める" "git push"
CASE_FIXTURE=clean check_violations pass "要約の行だけを出して exit 0 で終わる検出器なら、git push を止めない" "git push"
CASE_FIXTURE=crash check_violations unchecked "報告を出さずに traceback で落ちる検出器なら、検査できなかったとして git push を止める" "git push"
CASE_FIXTURE=summary-exit1 check_violations unchecked "要約の行だけを出して exit 1 で終わる検出器なら、検査できなかったとして git push を止める" "git push"
CASE_FIXTURE=usage check_violations unchecked "使い方を出して exit 2 で終わる検出器なら、検査できなかったとして git push を止める" "git push"
CASE_FIXTURE=reports-exit2 check_violations unchecked "報告の行を出して exit 2 で終わる検出器なら、検査できなかったとして git push を止める" "git push"
CASE_FIXTURE=crash check_violations pass "git push 以外のコマンドは、検出器が落ちても止めない" "git status"
CASE_PYTHON=broken CASE_FIXTURE=reports check_violations pass "起動できない python3 しか無ければ、git push を止めない" "git push"

exit "$cases_failed"
