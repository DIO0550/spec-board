#!/usr/bin/env bash
#
# 編集後の自動リントチェック。自動修正後の診断とネスト・仮引数の検査結果を通知する。
# 由来: d-market-typescript / typescript-rules-plugin の post-edit-lint.sh
set -euo pipefail

# --- stdin から編集されたファイルパスを取得 ---
input="$(cat)"
file="$(jq -r '.tool_input.file_path // .tool_input.path // empty' <<< "$input")"

# 対象拡張子のみ処理
case "$file" in
  *.ts|*.tsx|*.mts|*.cts|*.js|*.jsx|*.json|*.py|*.sh|*harness/githooks/pre-push) ;;
  *) exit 0 ;;
esac

if [[ "$file" != /* ]]; then
  cwd="$(jq -r '.cwd // empty' <<< "$input")"
  [[ "$cwd" == /* ]] || cwd="$PWD"
  file="$cwd/$file"
fi

# ファイルが存在しなければスキップ（削除の場合など）
[ -f "$file" ] || exit 0

# --- 指定した dep を持つ最寄りの package.json を探索 ---
# monorepo でサブパッケージに dep が無い場合、ルートまで遡る
find_dep_root() {
  local dep="$1" dir="$2"
  while [ "$dir" != "/" ]; do
    if [ -f "$dir/package.json" ] && \
       jq -e --arg name "$dep" '(.dependencies[$name] // .devDependencies[$name]) != null' "$dir/package.json" >/dev/null 2>&1; then
      echo "$dir"
      return 0
    fi
    dir="$(dirname "$dir")"
  done
  return 1
}

# dep のあるルートから pnpm exec を実行
run_lint() {
  local root="$1"; shift
  (cd "$root" && pnpm exec "$@")
}

# ツールが実行可能か確認（node_modules 未インストール時は黙ってスキップ）
tool_available() {
  local root="$1" tool="$2"
  [ -d "$root/node_modules" ] || return 1
  (cd "$root" && pnpm exec "$tool" --version >/dev/null 2>&1)
}

# 判定器はフックと同じ作業ツリーから読み、対象ファイルはプロジェクトルートを基準に判定する。
check_limits() {
  local root checker status result
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
  checker="$root/.github/scripts/check-harness-limits.mjs"
  status=0
  result="$(cd "${CLAUDE_PROJECT_DIR:-$root}" && node "$checker" --file "$file" 2>&1)" || status=$?
  case "$status" in
    0) ;;
    1) diag="${diag}${result}" ;;
    *) diag="${diag}ネスト・仮引数を検査できていません。$result" ;;
  esac
}

report_lint() {
  if [ -n "$diag" ]; then
    jq -Rn --arg msg "$diag" '{
      hookSpecificOutput: {
        hookEventName: "PostToolUse",
        additionalContext: ("Lint diagnostics:\n" + $msg + "\nFix the remaining issues above.")
      }
    }'
  fi
}

diag=""
case "$file" in
  *.py|*.sh|*/harness/githooks/pre-push)
    check_limits
    report_lint
    exit 0
    ;;
esac

ran_lint=false
start_dir="$(dirname "$file")"

# --- oxlint (ESLint より高速な代替。両方あれば oxlint を優先) ---
if oxlint_root="$(find_dep_root "oxlint" "$start_dir")" && tool_available "$oxlint_root" oxlint; then
  # prefer-const の自動修正は typeof で参照する型をリテラル型へ狭めうるため除外し、
  # 直後の診断パスで error として報告する。
  run_lint "$oxlint_root" oxlint --fix -A prefer-const "$file" >/dev/null 2>&1 || true
  options=()
  if [ -f "$oxlint_root/.oxlintrc.harness.json" ]; then
    options=(-c "$oxlint_root/.oxlintrc.harness.json")
  fi
  result="$(run_lint "$oxlint_root" oxlint "${options[@]}" "$file" 2>&1 | head -30)" || true
  if [ -n "$result" ]; then
    diag="${diag}[oxlint]
${result}

"
  fi
  ran_lint=true
fi

# --- ESLint (oxlint が無い場合のフォールバック) ---
if [ "$ran_lint" = false ]; then
  if eslint_root="$(find_dep_root "eslint" "$start_dir")" && tool_available "$eslint_root" eslint; then
    run_lint "$eslint_root" eslint --fix "$file" >/dev/null 2>&1 || true
    result="$(run_lint "$eslint_root" eslint "$file" 2>&1 | head -30)" || true
    if [ -n "$result" ]; then
      diag="${diag}[eslint]
${result}

"
    fi
  fi
fi

# --- Biome (フォーマッター + リンター) ---
if biome_root="$(find_dep_root "@biomejs/biome" "$start_dir")" && tool_available "$biome_root" biome; then
  run_lint "$biome_root" biome check --fix "$file" >/dev/null 2>&1 || true
  result="$(run_lint "$biome_root" biome check "$file" 2>&1 | head -30)" || true
  if [ -n "$result" ]; then
    diag="${diag}[biome]
${result}

"
  fi
fi

case "$file" in
  *.ts|*.tsx|*.mts|*.cts) check_limits ;;
esac

report_lint
