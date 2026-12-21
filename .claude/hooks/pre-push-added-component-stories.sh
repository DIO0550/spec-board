#!/usr/bin/env bash
#
# push 前の追加されたコンポーネントのストーリー検査: git push の実行前に、origin/main から components に
# 足したコンポーネント（`index.tsx` のモジュール）を集め、ストーリーの違反（種別は
# lib/added-component-story-violations.py の docstring）があれば push をブロックする PreToolUse フック。
#
# 対応する規範は rules/ に無い。機械で判定できるのでフックだけが持つ
#   （AGENTS.md「規約の更新」の「ルールに書くより先にフック化を検討する」）。コンポーネントを足しても
#   ストーリーが無いと、Storybook にも VRT にも出ないまま見た目の変更が通る。
#
# 判定は lib/added-component-story-violations.py。deny の組み立ては lib/pre-push-detector.sh。
# 直し方は違反の種別ごとに違うので、検出器が違反の行に添えたものを指す。
set -euo pipefail

hook_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$hook_dir/lib/pre-push-detector.sh"

deny_on_violations \
  "$hook_dir/lib/added-component-story-violations.py" \
  "追加されたコンポーネントのストーリー" \
  "違反の行に添えた直し方で直してから再度 push してください。"
