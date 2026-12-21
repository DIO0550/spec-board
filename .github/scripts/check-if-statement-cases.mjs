import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { CompoundConditionMessage, ElseIfMessage, NestedIfMessage } from "./lib/if-statement-violations.mjs";
import { MaxParamsMessage } from "./lib/max-params-violations.mjs";

const LintRunner = fileURLToPath(new URL("./run-lint.mjs", import.meta.url));
const SelectedPath = "oxlint input.ts";

function logicalChain(operatorCount) {
  return Array.from({ length: operatorCount + 1 }, () => "ready").join(" && ");
}

function lintFixture(context, sources) {
  const root = mkdtempSync(join(tmpdir(), "if-statement-cases-"));
  context.after(() => rmSync(root, { recursive: true, force: true }));
  writeFileSync(join(root, SelectedPath), "export const selected = true;");
  for (const [path, source] of Object.entries(sources)) {
    const destination = join(root, path);
    mkdirSync(dirname(destination), { recursive: true });
    writeFileSync(destination, source);
  }
  const result = spawnSync(process.execPath, [LintRunner, "--format", "json", SelectedPath], { cwd: root, encoding: "utf8" });
  assert.ifError(result.error);
  assert.equal(result.signal, null);
  return result;
}

function assertDiagnostics(result, diagnostics) {
  assert.equal(result.status, 1, result.stderr);
  assert.deepEqual(result.stderr.trim().split("\n"), diagnostics);
}

function assertCompoundLocations(result, locations) {
  assertDiagnostics(result, locations.map((location) => `${location}: ${CompoundConditionMessage}`));
}

function assertPasses(result) {
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, "");
}

test("&& / || が 1 個でも、その演算子を指して止まる", (context) => {
  const source = ["if (a && b) {}", "if (a || b) {}", "if (!(a || b)) {}", "if ((a && b)) {}"].join("\n");
  const result = lintFixture(context, { "src/single-operator.ts": source });
  assertCompoundLocations(result, ["src/single-operator.ts:1:7", "src/single-operator.ts:2:7", "src/single-operator.ts:3:9", "src/single-operator.ts:4:8"]);
});

test("if と else ブロック内の if は、最初の演算子を指して各 1 件で止まる", (context) => {
  const source = ["if (a && b && c) {", "  work();", "} else {", "  prepare();", "  if (", "    g", "    || h", "  ) {", "    fallback();", "  }", "}"].join("\n");
  const result = lintFixture(context, { "src/branches.ts": source });
  assertCompoundLocations(result, ["src/branches.ts:1:7", "src/branches.ts:7:5"]);
});

test("括弧や優先順位にかかわらず、ソース順で最初の演算子を指す", (context) => {
  const source = ["if ((a && b) || c) {}", "if (a && (b || c)) {}", "if (a || b && c) {}", "if ((a && b) || (c && d)) {}"].join("\n");
  const result = lintFixture(context, { "src/grouped.ts": source });
  assertCompoundLocations(result, ["src/grouped.ts:1:8", "src/grouped.ts:2:7", "src/grouped.ts:3:7", "src/grouped.ts:4:8"]);
});

test("括弧・否定・型だけのラッパーで囲んでも止まる", (context) => {
  const source = ["if (!((a || b) as boolean)) {}", "if ((a && b) satisfies boolean) {}", "if (<boolean>(a || b)) {}", "if ((a && b)!) {}", "if ((a || b)<boolean>) {}", "if (a && !(b || c)) {}"].join("\n");
  const result = lintFixture(context, { "src/wrapped.ts": source });
  assertCompoundLocations(result, ["src/wrapped.ts:1:10", "src/wrapped.ts:2:8", "src/wrapped.ts:3:17", "src/wrapped.ts:4:8", "src/wrapped.ts:5:8", "src/wrapped.ts:6:7"]);
});

test("else if の連鎖は条件によらず、各 if の位置で 1 件ずつ止まる", (context) => {
  const source = ["if (a) {} else if (b) {}", "else if (c && d) {}", "else if (e || f || g) {", "  if (h) {}", "  work();", "}"].join("\n");
  const result = lintFixture(context, { "src/chain.ts": source });
  assertDiagnostics(result, [`src/chain.ts:1:16: ${ElseIfMessage}`, `src/chain.ts:2:6: ${ElseIfMessage}`, `src/chain.ts:3:6: ${ElseIfMessage}`]);
});

test("else と if がコメントや改行で離れていても if の位置で止まる", (context) => {
  const source = ["if (active) {}", "else /* 次の候補 */", "  // 別の判定へ", "  if (ready) {}"].join("\n");
  const result = lintFixture(context, { "src/commented.ts": source });
  assertDiagnostics(result, [`src/commented.ts:4:3: ${ElseIfMessage}`]);
});

test("else ブロックの唯一の文が if なら、else if と同じく条件によらず if の位置で止まる", (context) => {
  const source = ["if (a) {} else { if (b) {} }", "if (c) {} else {", "  if (d && e) {}", "}"].join("\n");
  const result = lintFixture(context, { "src/else-block.ts": source });
  assertDiagnostics(result, [`src/else-block.ts:1:18: ${ElseIfMessage}`, `src/else-block.ts:3:3: ${ElseIfMessage}`]);
});

test("else を持たない if の then に else を持たない if だけを置いた入れ子は、条件によらず内側の if の位置で止まる", (context) => {
  const source = ["if (a) { if (b) {} }", "if (c) if (d) {}", "if (e) {", "  if (f || g) {}", "}"].join("\n");
  const result = lintFixture(context, { "src/nested.ts": source });
  assertDiagnostics(result, [`src/nested.ts:1:10: ${NestedIfMessage}`, `src/nested.ts:2:8: ${NestedIfMessage}`, `src/nested.ts:4:3: ${NestedIfMessage}`]);
});

test("外側か内側が else を持つ入れ子・文が 2 つある then と else ブロック・同じ階層にある独立した if は通る", (context) => {
  const source = ["if (a) { if (b) {} } else { work(); }", "if (c) { if (d) {} else { work(); } }", "if (e) if (f) {} else {}", "if (g) { if (h) {} work(); }", "if (i) {} else { if (j) {} work(); }", "if (k) {}", "if (l) {} else { work(); }"].join("\n");
  assertPasses(lintFixture(context, { "src/independent.ts": source }));
});

test("単独条件・関数呼び出し・名前を付けた条件・?? 単独は通る", (context) => {
  const source = ["if (ready) {}", "if (!!ready) {}", "if (isReady(value)) {}", "const canSave = a && b;", "if (canSave) {}", "if (value ?? fallback) {}"].join("\n");
  assertPasses(lintFixture(context, { "src/named.ts": source }));
});

test("最上位の三項式は && / || と同じく、ソース順で最初の演算子を指して止まる", (context) => {
  const source = ["if (a ? b : false) {}", "if (!(a ? b : c)) {}", "if ((a && b) ? c : d) {}", "if (a ? b && c : d) {}"].join("\n");
  const result = lintFixture(context, { "src/conditional.ts": source });
  assertCompoundLocations(result, ["src/conditional.ts:1:7", "src/conditional.ts:2:9", "src/conditional.ts:3:8", "src/conditional.ts:4:7"]);
});

test("比較・呼び出し・??・添字の内側にある組んだ条件は数えない", (context) => {
  const source = ["if ((a || b) === expected) {}", "if (predicate(a && b)) {}", "if (value ?? (a || b)) {}", "if (choices[a || b]) {}", "if ((pickFirst ? (a && b) : d) === expected) {}"].join("\n");
  assertPasses(lintFixture(context, { "src/value-selection.ts": source }));
});

test("if 外の JSX・ループ・三項式・return は対象にしない", (context) => {
  const source = ["export const view = <div>{a && b && c}</div>;", "while (a && b) { work(); }", "for (; a || b;) { work(); }", "export const selected = a || b ? 1 : 0;", "export function read() { return a && b; }"].join("\n");
  assertPasses(lintFixture(context, { "src/not-if.tsx": source }));
});

test("&& が 1800 個ある変数の初期化式は検査エラーにならない", (context) => {
  assertPasses(lintFixture(context, { "src/deep-initializer.ts": `const selected = ${logicalChain(1800)};` }));
});

test("&& が 12500 個ある if も最初の演算子だけを指す", (context) => {
  const result = lintFixture(context, { "src/deep-if.ts": `if (${logicalChain(12500)}) {}` });
  assertCompoundLocations(result, ["src/deep-if.ts:1:11"]);
});

test("非 null アサーションが 12500 個重なる if も最初の演算子だけを指す", (context) => {
  const result = lintFixture(context, { "src/deep-wrapper.ts": `if ((a && b)${"!".repeat(12500)}) {}` });
  assertCompoundLocations(result, ["src/deep-wrapper.ts:1:8"]);
});

test("run-lint.mjs の配線でも、4 種類の拡張子とテスト配下を調べ、src 外と TypeScript 以外は対象にしない", (context) => {
  const paths = ["src/__tests__/fixture.normal.test.cts", "src/logic.mts", "src/syntax.ts", "src/view.tsx"];
  const source = "if (a && b) {} else if (ready) {}";
  const sources = Object.fromEntries(paths.map((path) => [path, source]));
  const result = lintFixture(context, { ...sources, "docs/outside.ts": source, "src/outside.js": source, "src/outside.jsx": source, "src/outside.mjs": source, "src/outside.cjs": source });
  assertDiagnostics(result, paths.flatMap((path) => [`${path}:1:7: ${CompoundConditionMessage}`, `${path}:1:21: ${ElseIfMessage}`]));
});

test("run-lint.mjs の配線でも、不正な TypeScript は if 文の違反とは別の終了コードになる", (context) => {
  const result = lintFixture(context, { "src/broken.ts": "export function broken(" });
  assert.equal(result.status, 2, result.stderr);
  assert.match(result.stderr, /^src\/broken\.ts:1:\d+: 構文エラー TS\d+:/);
});

test("lint は oxlint に指定ファイルと JSON 指定を渡し、仮引数と if 文の違反を報告する", (context) => {
  const result = lintFixture(context, { ".oxlintrc.json": JSON.stringify({ rules: { curly: ["error", "all"] } }), "unselected.js": "if (ready) work();", "src/mixed.ts": "function use(a, b, c, d) { if (a || c) {} else if (ready) {} }" });
  assert.equal(result.status, 1, result.stderr);
  const report = JSON.parse(result.stdout);
  assert.equal(report.number_of_files, 1);
  assert.deepEqual(report.diagnostics, []);
  assert.deepEqual(result.stderr.trim().split("\n"), [`src/mixed.ts:1:23: ${MaxParamsMessage}`, `src/mixed.ts:1:34: ${CompoundConditionMessage}`, `src/mixed.ts:1:48: ${ElseIfMessage}`]);
});
