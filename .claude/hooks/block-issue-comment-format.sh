#!/usr/bin/env bash
# 自リポジトリの Issue コメントの書式を検査する PreToolUse フック。
# 呼び出しの読み方と書式は lib/issue-comment-format-violations.py が持つ。
set -uo pipefail

input="$(cat)"
[[ "$input" == *issue* ]] || exit 0

hook_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
detector_lib_dir="$(cd "$hook_dir/../../.github/scripts/lib" && pwd)"
source "$detector_lib_dir/detector-precondition.sh"
source "$detector_lib_dir/detector-report.sh"
source "$hook_dir/lib/pre-tool-use-deny.sh"
python3_usable || exit 0

# fetch が使う最初の URL を、insteadOf の適用前に読む。
IFS= read -r -d '' origin_url < <(git -C "$hook_dir/../.." config --null --get-all remote.origin.url 2>/dev/null) || true
detector="$hook_dir/lib/issue-comment-format-violations.py"
if ! report="$(printf '%s' "$input" | detector_report '^\[' "$detector" --origin-url "$origin_url" 2>/dev/null)"; then
  print_deny "Issue コメントの書式検査が異常終了しました。${detector} を確認してください。"
  exit 0
fi
[ -n "$report" ] || exit 0
print_deny "$report"
