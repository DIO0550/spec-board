import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import "./check-harness-limits-cases.mjs";

const Checker = fileURLToPath(new URL("./check-max-params.mjs", import.meta.url));
const LintRunner = fileURLToPath(new URL("./run-lint.mjs", import.meta.url));
const CurlyLintConfig = JSON.stringify({ rules: { curly: ["error", "all"] } });
const MissingBraces = "export function run(value) { if (value) return true; return false; }";
const ThreeParams = "a: number, b: number, c: number";
const FourParams = `${ThreeParams}, d: number`;
const ExcessMessage = "仮引数は最大 3 つまでです。";

function checkFixture(files, args = [Checker]) {
  const root = mkdtempSync(join(tmpdir(), "max-params-cases-"));
  try {
    for (const [path, source] of Object.entries(files)) {
      const destination = join(root, path);
      mkdirSync(dirname(destination), { recursive: true });
      writeFileSync(destination, source);
    }
    const result = spawnSync(process.execPath, args, { cwd: root, encoding: "utf8" });
    assert.ifError(result.error);
    assert.equal(result.signal, null);
    return result;
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

function signatureForms(params) {
  return [
    `export function declaration(${params}): void {}`,
    `export function overload(${params}): void;`,
    `export function overload(...args: number[]): void {}`,
    `export const expression = function (${params}) {};`,
    `export const arrow = (${params}) => {};`,
    `export const object = { method(${params}) {} };`,
    `export class ClassMethod { method(${params}) {} }`,
    `export class Constructor { constructor(${params}) {} }`,
    `export type Fn = (${params}) => void;`,
    `export type Maker = new (${params}) => Constructor;`,
    `export interface MethodSig { method(${params}): void }`,
    `export interface CallSig { (${params}): void }`,
    `export interface ConstructSig { new (${params}): Constructor }`,
    `export declare function hasCallback(callback: (${params}) => void): void;`,
  ].join("\n");
}

function assertDenied(path, source) {
  const result = checkFixture({ [path]: source });
  assert.equal(result.status, 1, result.stderr);
  const lines = source.split("\n");
  const expected = lines.flatMap((line, index) => {
    const firstExcess = line.search(/(?:\.\.\.|\{)?excess/);
    if (firstExcess < 0) {
      return [];
    }
    return [`${path}:${index + 1}:${firstExcess + 1}: ${ExcessMessage}`];
  });
  assert.deepEqual(result.stderr.trim().split("\n"), expected);
}

test("宣言・式・型のシグネチャは仮引数が 3 つまでなら通る", () => {
  const result = checkFixture({ "src/utils/shapes.ts": signatureForms(ThreeParams) });
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, "");
});

test("宣言・式・型のシグネチャは 4 つ目の仮引数を指して止まる", () => {
  assertDenied("src/utils/shapes.ts", signatureForms(`${ThreeParams}, excess: number`));
});

test("rest・既定値・分割代入はそれぞれ 1 つで、先頭の this 型注釈は数えない", () => {
  const source = [
    "export function bundled([a, b]: readonly number[], c = 0, ...tail: number[]) {}",
    `export function receiver(this: object, ${ThreeParams}) {}`,
    `export type Callback = (this: object, ${ThreeParams}) => void;`,
    "export type Indexed = { [key: string]: number };",
    "/** @type {function(number, number, number, number): void} */",
    "export const fromDoc = () => {};",
  ].join("\n");
  const result = checkFixture({ "src/utils/special.ts": source });
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, "");
});

test("rest・既定値・分割代入・this があっても 4 つ目の仮引数は止まる", () => {
  const source = [
    `export function rest(${ThreeParams}, ...excess: number[]) {}`,
    `export function defaulted(${ThreeParams}, excess = 0) {}`,
    `export function destructured(${ThreeParams}, {excess}: {excess: number}) {}`,
    `export function receiver(this: object, ${ThreeParams}, excess: number) {}`,
  ].join("\n");
  assertDenied("src/utils/special.ts", source);
});

test("domains・utils・テスト配下で 4 種類の TypeScript 拡張子を走査する", () => {
  const files = {
    "src/domains/unit/probe/index.ts": `export function run(${FourParams}): void {}`,
    "src/features/probe/view.tsx": `export const View = (${FourParams}) => <div />;`,
    "src/utils/probe.mts": `export type Fn = (${FourParams}) => void;`,
    "src/domains/unit/probe/__tests__/probe.normal.test.cts": `export const run = (${FourParams}) => {};`,
    "src/types/probe.d.ts": `export declare function run(${FourParams}): void;`,
  };
  const result = checkFixture(files);
  assert.equal(result.status, 1, result.stderr);
  const filesWithDiagnostic = result.stderr.trim().split("\n").map((line) => line.split(":")[0]);
  assert.deepEqual(filesWithDiagnostic, Object.keys(files).sort());
});

test("src 外と TypeScript 以外は対象にしない", () => {
  const files = {
    "src/utils/probe.ts": `export function run(${ThreeParams}): void {}`,
    "src/utils/outside.js": "export function skipped(a,b,c,d) {}",
    "src/utils/outside.jsx": "export function Skipped(a,b,c,d) { return <div />; }",
    "src/utils/outside.mjs": "export function skipped(a,b,c,d) {}",
    "src/utils/outside.cjs": "function skipped(a,b,c,d) {}",
    "docs/outside.ts": `export function skipped(${FourParams}): void {}`,
  };
  const result = checkFixture(files);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, "");
});

test("src が無ければ検査エラーになる", () => {
  const result = checkFixture({});
  assert.equal(result.status, 2, result.stderr);
  assert.match(result.stderr, /仮引数の検査に失敗しました: .*ENOENT/);
});

test("対象の TypeScript ファイルが無ければ検査エラーになる", () => {
  const result = checkFixture({ "src/.gitkeep": "" });
  assert.equal(result.status, 2, result.stderr);
  assert.match(result.stderr, /src に検査対象の TypeScript ファイルがありません/);
});

test("TypeScript の構文が壊れていれば検査エラーになる", () => {
  const result = checkFixture({ "src/broken.ts": "export function broken(" });
  assert.equal(result.status, 2, result.stderr);
  assert.match(result.stderr, /^src\/broken\.ts:1:\d+: 構文エラー TS\d+:/);
});

test("lint は oxlint に JSON 形式と対象ファイルを渡し、仮引数は src 全体で検査する", () => {
  const selectedPath = "src/selected file.ts";
  const files = {
    ".oxlintrc.json": CurlyLintConfig,
    "src/excess.ts": `export function run(${FourParams}): number { return a + b + c + d; }`,
    "src/unselected.js": MissingBraces,
    [selectedPath]: `export function run(${ThreeParams}): number { return a + b + c; }`,
  };
  const result = checkFixture(files, [LintRunner, "--format", "json", selectedPath]);
  assert.equal(result.status, 1, result.stderr);
  const report = JSON.parse(result.stdout);
  assert.equal(report.number_of_files, 1);
  assert.deepEqual(report.diagnostics, []);
  assert.equal(result.stderr.trim(), `src/excess.ts:1:${files["src/excess.ts"].indexOf("d: number") + 1}: ${ExcessMessage}`);
});

test("lint は oxlint の失敗を返し、仮引数の検査は実行しない", () => {
  const files = {
    ".oxlintrc.json": CurlyLintConfig,
    "outside.js": MissingBraces,
  };
  const result = checkFixture(files, [LintRunner, "--format", "json", "outside.js"]);
  assert.equal(result.status, 1, result.stderr);
  const { diagnostics } = JSON.parse(result.stdout);
  assert.equal(diagnostics.length, 1);
  assert.match(diagnostics[0].code, /curly/);
  assert.equal(result.stderr, "");
});

test("lint は oxlint の JSON 出力を保ち、仮引数の検査エラーを返す", () => {
  const result = checkFixture(
    { "outside.js": "export const outside = 1;" },
    [LintRunner, "--format", "json", "outside.js"],
  );
  assert.equal(result.status, 2, result.stderr);
  assert.deepEqual(JSON.parse(result.stdout).diagnostics, []);
  assert.match(result.stderr, /仮引数の検査に失敗しました: .*ENOENT/);
});
