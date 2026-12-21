import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { copyFileSync, mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const Repo = fileURLToPath(new URL("../../", import.meta.url));
const Checker = join(Repo, ".github/scripts/check-harness-limits.mjs");
const Hook = join(Repo, ".claude/hooks/post-edit-lint.sh");
const Python = ".claude/hooks/lib/limit case.py";
const Shell = ".github/scripts/limits.sh";
const GitHook = "harness/githooks/pre-push";
const FourParameters = "export function f(a: number, b: number, c: number, d: number) {}";
const ExcessPython = "async def f(a, /, b, *args, flag): pass";
const ExcessShell = 'f() { echo "$4"; }';

function fixture(t, files) {
  const root = mkdtempSync(join(tmpdir(), "harness-limits-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  for (const dir of [".claude/hooks", ".github/scripts", "harness/githooks", "src"]) {
    mkdirSync(join(root, dir), { recursive: true });
  }
  for (const [path, source] of Object.entries(files)) {
    const destination = join(root, path);
    mkdirSync(dirname(destination), { recursive: true });
    writeFileSync(destination, source);
  }
  return root;
}

function run(cwd, command, args) {
  const result = spawnSync(command, args.argv, {
    cwd,
    input: args.input,
    env: { ...process.env, CLAUDE_PROJECT_DIR: cwd },
    encoding: "utf8",
    timeout: 15000,
  });
  assert.ifError(result.error);
  assert.equal(result.signal, null);
  return result;
}

function checkAll(t, files, expected) {
  const result = run(fixture(t, files), process.execPath, { argv: [Checker] });
  const actual = ["pass", "deny", "broken"][result.status];
  assert.equal(actual, expected, `NG expected=${expected} got=${actual}\n${result.stderr}`);
  return result.stderr;
}

test("Python と Shell の3段・3個、同段の elif、関数ごとの深さ、CLI と引用内の例は通る", (t) => {
  const output = checkAll(t, {
    [Python]: `if True:
    def f(a, b, c):
        if a:
            pass
        elif b:
            for x in b:
                if c: pass
        elif c:
            pass
`,
    [Shell]: `echo "$4"
if true; then
  f() {
    if true; then echo "$3"; elif false; then
      while false; do if true; then :; fi; done
    fi
    awk '{print $4}'
    cat <<'SAMPLE'
$4
SAMPLE
  }
fi
`,
    "docs/other.py": ExcessPython,
    "docs/other.sh": ExcessShell,
  }, "pass");
  assert.equal(output, "");
});

for (const [title, path, source, line, rule] of [
  ["Python の4段", Python, "if a:\n if b:\n  if c:\n   if d: pass", 4, /ネスト/],
  ["Python の位置専用・可変長・キーワード専用を含む4個", Python, ExcessPython, 1, /仮引数/],
  ["Python の **kwargs を含む4個", Python, "def f(a, b, c, **kwargs): pass", 1, /仮引数/],
  ["Python の self を含む4個", "harness/evals/a.py", "class C:\n def f(self, a, b, c): pass", 2, /仮引数/],
  ["Python の lambda の4個", ".github/scripts/a.py", "f = lambda a, b, c, d: d", 1, /仮引数/],
  ["Shell の4段", Shell, "if true; then\nfor v in a; do\nwhile true; do\ncase $v in a) : ;; esac\ndone; done; fi", 4, /ネスト/],
  ["Shell 関数の $4", Shell, ExcessShell, 1, /仮引数/],
  ["拡張子なしの pre-push での第10位置", GitHook, 'f() {\n echo "${10:-}"\n}', 2, /仮引数/],
]) {
  test(`${title} を全体検査で止める`, (t) => {
    const output = checkAll(t, { [path]: source }, "deny");
    assert.ok(output.includes(`${path}:${line}:`), output);
    assert.match(output, rule);
  });
}

for (const [path, source] of [[Python, "def ("], [Shell, "if true; then"]]) {
  test(`${path} の解析失敗と上限違反を区別する`, (t) => {
    assert.ok(checkAll(t, { [path]: source }, "broken").includes(path));
  });
}

function edit(root, path) {
  const input = JSON.stringify({ cwd: root, tool_input: { file_path: path } });
  const result = run(root, "bash", { argv: [Hook], input });
  assert.equal(result.status, 0, result.stderr);
  if (result.stdout === "") {
    return "";
  }
  const { hookSpecificOutput: feedback } = JSON.parse(result.stdout);
  assert.equal(feedback.hookEventName, "PostToolUse");
  assert.equal(feedback.permissionDecision, undefined);
  return feedback.additionalContext;
}

test("相対パスの編集で同階層の別ファイルの違反を通知しない", (t) => {
  const root = fixture(t, { "src/a.ts": "export const ok = true;", "src/b.ts": FourParameters });
  assert.equal(edit(root, "src/a.ts"), "");
});

for (const [path, source, sibling, violation] of [
  [Python, "def f(a, b, c): pass", "other.py", ExcessPython],
  [Shell, 'f() { echo "$3"; }', "other.sh", ExcessShell],
]) {
  test(`${path} の編集で同階層の別ファイルの違反を通知しない`, (t) => {
    const root = fixture(t, { [path]: source, [join(dirname(path), sibling)]: violation });
    assert.equal(edit(root, path), "");
  });
}

test("TS の4段は編集直後に oxlint から通知する", (t) => {
  const path = "src/deep.ts";
  const root = fixture(t, {
    [path]: "if (a) { if (b) { if (c) { if (d) { work(); } } } }",
    "package.json": JSON.stringify({ devDependencies: { oxlint: "*" } }),
  });
  symlinkSync(join(Repo, "node_modules"), join(root, "node_modules"), "dir");
  copyFileSync(join(Repo, ".oxlintrc.harness.json"), join(root, ".oxlintrc.harness.json"));
  assert.match(edit(root, path), /max-depth/);
});

for (const [path, source] of [
  ["src/f.ts", FourParameters],
  ["src/f.tsx", FourParameters],
  ["src/f.mts", FourParameters],
  ["src/f.cts", FourParameters],
  [Python, ExcessPython],
  [Shell, ExcessShell],
]) {
  test(`${path} の4個目は編集を止めず通知する`, (t) => {
    const root = fixture(t, { [path]: source });
    const output = edit(root, join(root, path));
    assert.match(output, /仮引数/, "NG expected=feedback got=pass");
    assert.ok(output.includes(path), output);
  });
}

test("編集直後に解析できない場合は未検査と通知する", (t) => {
  const root = fixture(t, { [Python]: "def (" });
  assert.match(edit(root, Python), /検査できていません/, "NG expected=unchecked got=pass");
});
