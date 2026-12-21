#!/usr/bin/env bash
# PreToolUse の拒否理由を stdout の JSON にする。jq を必要にしない。

print_deny() {
  printf '%s' "$1" | python3 -c '
import json, sys
reason = sys.stdin.read()
print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": reason}}, ensure_ascii=False))
'
}
