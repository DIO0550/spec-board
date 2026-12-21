#!/usr/bin/env bash
# PR のイベントと GraphQL 応答を差し替え、実際の Git 履歴に対する判定と診断を確かめる。
set -euo pipefail
scripts="$(cd "$(dirname "$0")" && pwd)"
source "$scripts/../../.claude/hooks/lib/cases-report.sh"
source "$scripts/../../.claude/hooks/lib/cases-fixtures.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
cd "$work"
git init -q
git config user.name Test
git config user.email test@example.com

# 各ケースは同じ親から分岐する。作業ツリーにはテストを展開しない。
stage_file() {
  local blob
  blob="$(printf '%s\n' "$2" | git hash-object -w --stdin)"
  git update-index --add --cacheinfo "100644,$blob,$1"
}

snapshot() {
  local tree
  tree="$(git write-tree)"
  git commit-tree "$tree" -p "$1" -m "$2"
}

stage_file src/a.ts 'export const value = 0;'
base="$(git commit-tree "$(git write-tree)" -m base)"
stage_file src/a.ts 'export const value = 1;'
plain="$(snapshot "$base" implementation)"
git read-tree "$base"
spec='src/__tests__/a b.test.ts'
test_body='test("value", () => {
  expect(value).toBe(1);
});'
extra='it("other", () => { expect(other).toBe(2); });'
rust=src-tauri/src/a_test.rs
rust_test='#[test]
fn value() {
    assert_eq!(value_of(), 1);
}'
shell=.github/scripts/a-cases.sh
shell_test='report deny "$actual" "first"'
js=.github/scripts/b-cases.mjs
stage_file "$spec" "$test_body"
stage_file "$rust" "$rust_test"
stage_file src-tauri/src/task/args_tests.rs "$rust_test"
stage_file src-tauri/src/task/args.rs $'#[cfg(test)]\n#[path = "args_tests.rs"]\nmod args_tests;'
stage_file src-tauri/src/task/writer_test_support.rs 'pub const EXPECTED: i32 = 1;'
stage_file src/test-fixtures/index.ts 'export const expected = 1;'
stage_file "$shell" "$shell_test"
stage_file "$js" "$test_body"
stage_file src-tauri/src/mod.rs $'mod a_test;\nmod test_support;'
stage_file harness/githooks/pre-push 'run_check "a" bash .github/scripts/a-cases.sh'
stage_file .github/workflows/frontend.yml 'run: node .github/scripts/b-cases.mjs'
stage_file vite.config.ts 'setupFiles: ["src/test-setup.ts"],'
red="$(snapshot "$base" red)"
stage_file src/a.ts 'export const value = 1;'
head="$(snapshot "$red" implementation)"
stage_file "$spec" "$extra"
outside="$(snapshot "$red" other-branch)"

export GITHUB_EVENT_PATH="$work/event.json"
issue_result() {
  jq -n --args '{data:{repository:{pullRequest:{
    closingIssuesReferences:{
      totalCount:($ARGS.positional | length),
      nodes:[$ARGS.positional[] | {number:1,labels:{totalCount:1,nodes:[{name:.}]}}]
    }
  }}}}' "$@"
}
issue_result >empty.json
issue_result flow:feature >linked.json
issue_result flow:bugfix >bugfix.json
issue_result flow:refactor flow:perf >other.json
issue_result flow:feature flow:bugfix >mixed.json
jq '.data.repository.pullRequest.closingIssuesReferences.totalCount=2' linked.json >partial.json
jq '.data.repository.pullRequest.closingIssuesReferences.nodes[0].labels.totalCount=2' linked.json >labels.json
place_gh_reply_stub "$work" fail
PATH="$work/bin:$PATH" STUB_COUNT_FILE="$work/count" STUB_REPLIES='empty linked' STUB_DIR="$work" \
  PR_CLOSING_ISSUE_LINK_WAIT=0 GITHUB_REPOSITORY=owner/repo PR_NUMBER=1 PR_ACTION=opened \
  PR_CLOSING_ISSUE_RESULT="$work/retried.json" bash "$scripts/check-pr-closing-issue.sh" >/dev/null
cmp linked.json retried.json

record_for() {
  printf '<!-- red-tests: {"sha":"%s"} -->' "$1"
}
record="$(record_for "$red")"

# 拒否時は原因と対処を出し、テストの差分なら対象ファイルを名指す。
check_red() {
  local status=0 output actual
  jq -n --arg base "$base" --arg head "${tip:-$head}" --arg body "$3" \
    '{pull_request:{base:{sha:$base},head:{sha:$head},body:$body}}' >"$GITHUB_EVENT_PATH"
  output="$(node "$scripts/check-red-tests.mjs" "${issues:-linked}.json" 2>&1)" || status=$?
  actual="$(decide "$output" "$status" 'RED')"
  if [ "$actual" = deny ]; then
    grep -Fq '対処' <<<"$output" || actual=broken
    grep -Fq -- "${target:-red-tests}" <<<"$output" || actual=broken
  fi
  report "$1" "$actual" "$2"
  if [ "$actual" = broken ]; then
    printf '%s\n' "$output" >&2
  fi
}

issues=other check_red pass '対象外の作業' ''
issues=empty check_red pass '閉じる Issue のない記録 PR' ''
issues=retried check_red deny '再照会後の対象 Issue に工程記録がない' ''
issues=partial check_red deny '閉じる Issue の取得が不完全' "$record"
issues=labels check_red deny 'ラベルの取得が不完全' "$record"
issues=bugfix check_red deny '再現テストの記録がない' ''
check_red deny '工程記録が重複する' "$record"$'\n'"$record"
check_red deny '工程記録が壊れている' '<!-- red-tests: { -->'
omitted='{"reason":"文書のみ","method":"リンクを開く","before":"旧版","after":"新版"}'
tip="$plain" check_red pass '自動判定できない変更の前後確認' "<!-- red-tests: $omitted -->"
before=$cases_reported
for field in reason method before after; do
  incomplete="$(jq -c --arg key "$field" '.[$key]=" "' <<<"$omitted")"
  tip="$plain" check_red deny "工程省略に $field がない" "<!-- red-tests: $incomplete -->"
done
report_cases_ran field "$before"

check_red deny '存在しない SHA' "$(record_for aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)"
check_red deny '短縮 SHA' "$(record_for "${red:0:7}")"
check_red deny 'base の SHA' "$(record_for "$base")"
check_red deny '別枝のテストの SHA' "$(record_for "$outside")"
tip="$plain" check_red deny 'テストを含まないコミット' "$(record_for "$plain")"
tip="$outside" check_red deny '後から変更したテストを基準に指定' "$(record_for "$outside")"
check_red pass '機能の実装でテストは不変' "$record"
issues=bugfix check_red pass '修正後も再現テストは不変' "$record"

# 1 ファイルだけを変えたレビュー修正を作る。
review_change() {
  local tip target="$1"
  git read-tree "$head"
  stage_file "$target" "$2"
  tip="$(snapshot "$head" review)"
  check_red "${expectation:-deny}" "$3" "$record"
}

review_change "$spec" "${test_body/toBe(1)/toBe(2)}" '期待値の変更'
review_change "$spec" "${test_body/test(/test.skip(}" 'skip に変更'
review_change "$spec" $'/*\n'"$test_body"$'\n*/' '追加行だけでコメント化'
review_change "$spec" "${test_body/  expect/  return;$'\n'  expect}" '本文の先頭に return'
review_change "$spec" $'beforeEach(() => reset());\n'"$test_body" 'セットアップの追加'
review_change "$spec" "$test_body"$'\n'"${extra/it(/it.only(}" '追補で既存テストを無効化'
review_change "$spec" "$test_body"$'\nit("other", { only: true }, () => {});' 'Vitest の only オプションで実行対象を限定'
review_change "$spec" "$test_body"$'\nit("other", ({ only: true }), () => {});' '括弧で囲んだ only'
review_change "$spec" "$test_body"$'\nit("other", { only: true } as const, () => {});' '型アサーション付きの only'
review_change "$spec" "$test_body"$'\nit("other", ({ only: true } satisfies Options)!, () => {});' 'satisfies と非 null アサーション付きの only'
review_change "$spec" "$test_body"$'\nit("other", { ...options }, () => {});' 'スプレッドによる実行対象の限定を否定できない'
review_change "$spec" "$test_body"$'\nit("other", { [key]: true }, () => {});' '動的なキーによる実行対象の限定を否定できない'
expectation=pass review_change "$spec" "$test_body"$'\nit("other", { only: (false as const) }, () => {});' '型アサーションを除くと実行対象を絞らない'
review_change "$js" "$test_body"$'\ntest({ "only": true }, () => {});' 'Node の only オプションで実行対象を限定'
expectation=pass review_change "$spec" "$test_body"$'\nit("other", { only: false }, () => {});' '実行対象を絞らないオプション'
git read-tree "$head"
git update-index --force-remove "$spec"
target="$spec" tip="$(snapshot "$head" delete)" check_red deny 'ファイルの削除' "$record"
stage_file src/__tests__/moved.test.ts "$test_body"
target="$spec" tip="$(snapshot "$head" rename)" check_red deny 'ファイルの改名' "$record"
addition="$test_body"$'\n'"$extra"
expectation=pass review_change "$spec" $'import { other } from "../b";\n'"$addition" '独立したテストと import の追補'
review_change "$spec" $'import { other } from "../b";\n'"$test_body" 'テストを伴わない import の追加'
expectation=pass review_change "$spec" "$test_body"$'\ntest.each([1, 2])("positive %i", n => expect(n).toBeGreaterThan(0));' '独立したパラメータ化テストの追補'
issues=bugfix expectation=pass review_change src/__tests__/other.test.ts "$extra" '再現ファイル以外へのテスト追加'
issues=bugfix review_change "$spec" "$addition" '再現ファイルへの追補'
issues=mixed review_change "$spec" "$addition" '複数の Issue で再現テストも保護'
review_change src-tauri/src/task/args_tests.rs $'#[ignore]\n'"$rust_test" 'SpecBoard の複数形の Rust テストの無効化'
expectation=pass review_change src-tauri/src/task/args_tests.rs "$rust_test"$'\n#[test]\nfn other() { assert!(ok()); }' '複数形の Rust テストの独立した追補'
review_change src-tauri/src/task/args.rs $'#[cfg(test)]\n#[path = "empty.rs"]\nmod args_tests;' 'Rust のテスト登録の参照先を変更'
review_change src-tauri/src/task/args.rs $'#[cfg(not(test))]\n#[path = "args_tests.rs"]\nmod args_tests;' '複数形の Rust テストの登録条件を変更'
review_change src-tauri/src/task/writer_test_support.rs 'pub const EXPECTED: i32 = 2;' 'SpecBoard の Rust 共有物の変更'
review_change src/test-fixtures/index.ts 'export const expected = 2;' 'SpecBoard の frontend 共有物の変更'
review_change "$rust" $'#[ignore]\n'"$rust_test" 'Rust の無効化'
head="$(
  git read-tree "$red"
  stage_file src-tauri/src/test_support.rs 'pub const EXPECTED: i32 = 1;'
  snapshot "$base" red
)" record="$(record_for "$head")" review_change src-tauri/src/test_support.rs 'pub const EXPECTED: i32 = 2;' '第 1 工程で固定した Rust の共有物の変更'
expectation=pass review_change "$rust" "$rust_test"$'\n#[test]\nfn other() { assert!(ok()); }' 'Rust の独立テスト追補'
review_change "$shell" $'exit 0\n'"$shell_test" '判定表の途中終了'
expectation=pass review_change "$shell" "$shell_test"$'\nreport pass "$another" "second"' '独立した判定行の追補'
expectation=pass review_change "$shell" "$shell_test"$'\nrun_case pass second' 'run_case の追補'
expectation=pass review_change "$shell" "$shell_test"$'\ncheck deny second' 'check の追補'
expectation=pass review_change "$shell" "$shell_test"$'\nissues=bugfix check_red deny second ""' '環境変数付きの check_red の追補'
expectation=pass review_change "$shell" "$shell_test"$'\nPR_ACTION=opened run_fetch_case pass 1 second' '環境変数付きの run_fetch_case の追補'
review_change "$js" "${test_body/test(/test.skip(}" 'Node 判定表の無効化'
expectation=pass review_change "$js" "$test_body"$'\ntest("other", () => {});' 'Node 判定表の追補'
review_change src-tauri/src/mod.rs 'mod test_support;' 'Rust テストの登録を削除'
review_change src-tauri/src/mod.rs 'mod a_test;' 'Rust テスト共有部の登録を削除'
review_change src-tauri/src/mod.rs $'#[cfg(not(test))]\nmod a_test;\nmod test_support;' '既存テストの登録を cfg で無効化'
review_change src-tauri/src/mod.rs $'mod a_test;\n#[cfg_attr(test, cfg(not(test)))]\n// 条件付き\nmod test_support;' '共有部の登録を cfg_attr で無効化'
expectation=pass review_change src-tauri/src/mod.rs $'#[cfg(test)]\nmod other_test;\nmod a_test;\nmod test_support;' '新しいテストの登録にだけ cfg を追加'
expectation=pass review_change src-tauri/src/mod.rs $'#[cfg(unix)]\nfn unix_only() {}\nmod a_test;\nmod test_support;' '登録と無関係な cfg を追加'
review_change harness/githooks/pre-push '' 'pre-push から判定表を削除'
review_change .github/workflows/frontend.yml '' 'CI から判定表を削除'
review_change vite.config.ts '' 'テストセットアップの配線を削除'
issues=bugfix expectation=pass review_change vite.config.ts '' '再現ファイルの検査には機能追加専用の配線検査を適用しない'
expectation=pass review_change vite.config.ts $'setupFiles: ["src/test-setup.ts"],\nother: true,' '配線以外の設定を追記'

exit "$cases_failed"
