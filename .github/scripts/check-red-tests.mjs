// 引数の GraphQL 応答ファイルと GITHUB_EVENT_PATH から PR の工程記録を検査する。
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";

function deny(reason, remedy) {
  console.error(`RED テストの保護 (red-tests): ${reason}\n対処: ${remedy}`);
  process.exit(1);
}

function completeNodes(connection) {
  const complete = Array.isArray(connection?.nodes) && connection.nodes.length === connection.totalCount;
  if (!complete) {
    deny("閉じる Issue またはラベルの取得が不完全です。", "リンクとラベルを確認し、再実行してください。");
  }
  return connection.nodes;
}

function readRecord(body) {
  const lines = (body ?? "").split(/\r?\n/).filter((line) => line.includes("<!-- red-tests:"));
  const match = lines.length === 1 && lines[0].match(/^\s*<!-- red-tests: (.+) -->\s*$/);
  if (!match) {
    deny("PR 本文の工程記録が欠落・重複または書式不正です。", '第 1 工程を <!-- red-tests: {"sha":"40 桁の SHA"} --> の形式で 1 行だけ記録してください。');
  }
  let record;
  try {
    record = JSON.parse(match[1]);
  } catch {
    deny("工程記録の JSON が不正です。", "PR 本文の red-tests の JSON を修正してください。");
  }
  const keys = Object.keys(record ?? {});
  const recorded = keys.length === 1 && typeof record.sha === "string";
  if (recorded) {
    return record;
  }
  const fields = ["reason", "method", "before", "after"];
  const provided = (key) => typeof record[key] === "string" && record[key].trim() !== "";
  const omitted = keys.length === fields.length && fields.every(provided);
  if (omitted) {
    return record;
  }
  deny("工程記録の項目が不正です。", "sha を記載するか、省略時は reason・method・before・after をすべて記載してください。");
}

const TestPaths = [
  ":(glob)**/__tests__/**",
  ":(glob)**/*_test.rs",
  ":(glob)**/*_tests.rs",
  ":(glob)**/*_test_support.rs",
  ":(glob)src/test-fixtures/**",
  ":(glob)**/test_support.rs",
  ":(glob)**/*-cases.sh",
  ":(glob)**/*-cases.mjs",
  ":(glob)**/cases-fixtures.sh",
  ":(glob)**/cases-report.sh",
  "src/test-setup.ts",
];

function git(...args) {
  return execFileSync("git", args, { encoding: "utf8", maxBuffer: 16 * 1024 * 1024 });
}

function firstStage(pr, sha) {
  const base = pr.base.sha;
  const head = pr.head.sha;
  const fullSha = (value) => typeof value === "string" && /^[a-f0-9]{40}$/.test(value);
  if (![base, head, sha].every(fullSha)) {
    deny("比較元または比較先の SHA が不正です。", "短縮せず 40 桁の SHA を記録してください。");
  }
  // 実装時に書き換えたテストを後から比較元に差し替えられないよう、PR 側の最初の変更を探す。
  const history = git("log", "--first-parent", "--no-merges", "--reverse", "--no-renames",
    "--diff-filter=AM", "--format=%H", `${base}..${head}`, "--", ...TestPaths);
  const [first] = history.split("\n");
  if (first !== sha) {
    deny(`${sha} はこの PR で最初にテストを追加・変更したコミットではありません。`,
      first ? `第 1 工程を確認し、PR 本文の sha を ${first} と照合してください。` : "テストを含む第 1 工程を push し、省略時は理由と代替確認を記録してください。");
  }
  return { sha, head };
}

// 既存の文を同じ順で丸ごと残す。行の削除数だけでは、return の挿入やコメント化が通る。
function onlyNewTests(before, after) {
  let index = 0;
  let tests = 0;
  for (const statement of after) {
    if (statement.text === before[index]?.text) {
      index++;
      continue;
    }
    if (statement.test) {
      tests++;
      continue;
    }
    if (!statement.import) {
      return false;
    }
  }
  return index === before.length && tests > 0;
}

function maySetOnly(ts, argument) {
  const options = ts.skipOuterExpressions(argument);
  if (!ts.isObjectLiteralExpression(options)) {
    return ts.isSpreadElement(options);
  }
  return options.properties.some((property) => {
    if (ts.isSpreadAssignment(property)) {
      return true;
    }
    const computed = ts.isComputedPropertyName(property.name);
    const key = computed ? ts.skipOuterExpressions(property.name.expression) : property.name;
    const dynamic = computed && !ts.isStringLiteralLike(key);
    if (dynamic) {
      return true;
    }
    const value = property.initializer && ts.skipOuterExpressions(property.initializer);
    return key.text === "only" && value?.kind !== ts.SyntaxKind.FalseKeyword;
  });
}

function isTestCall(ts, node) {
  const isCall = ts.isExpressionStatement(node) && ts.isCallExpression(node.expression);
  if (!isCall) {
    return false;
  }
  if (node.expression.arguments.some((argument) => maySetOnly(ts, argument))) {
    return false;
  }
  const callee = node.expression.expression;
  if (ts.isIdentifier(callee)) {
    return ["test", "it"].includes(callee.text);
  }
  const parameterized = ts.isCallExpression(callee) && ts.isPropertyAccessExpression(callee.expression);
  return parameterized && /^(test|it)\.each$/.test(callee.expression.getText());
}

async function scriptTests(path, before, after) {
  const { default: ts } = await import("typescript");
  const parse = (text) => ts.createSourceFile(path, text, ts.ScriptTarget.Latest, true);
  const original = parse(before);
  const updated = parse(after);
  const invalid = original.parseDiagnostics.length || updated.parseDiagnostics.length;
  if (invalid) {
    return false;
  }
  const statements = (file) => file.statements.map((node) => ({
    text: node.getText(),
    test: isTestCall(ts, node),
    import: ts.isImportDeclaration(node) && !!node.importClause,
  }));
  return onlyNewTests(statements(original), statements(updated));
}

function rustItems(text) {
  // rustfmt のファイル直下のテスト関数と use 宣言を単位にする。
  return text.split(/(?=^#\[test\]|^use )/m).map((item) => ({
    text: item.trim(),
    test: /^#\[test\]\s+fn\s+[^\s(]+\(\)\s*\{(?:[^\n]*|[\s\S]*\n)\}\s*$/.test(item),
    import: /^use [^;]+;\s*$/.test(item),
  }));
}

async function shellCalls(text) {
  const { parse } = await import("sh-syntax");
  const { stmts } = await parse(text);
  const bytes = Buffer.from(text);
  return stmts.map(({ start, end, cmd }) => {
    const source = bytes.subarray(start, end).toString();
    const command = cmd.args?.[0];
    const name = command ? bytes.subarray(command.start, command.end).toString() : "";
    const report = /^(?:report|check(?:_\w+)?|run(?:_\w+)?_case|review_change)$/.test(name);
    return { text: source, test: cmd.type === "CallExpr" && report };
  });
}

async function isIndependentAddition(path, range) {
  const before = git("cat-file", "blob", `${range.sha}:${path}`);
  const after = git("cat-file", "blob", `${range.head}:${path}`);
  if (/_tests?\.rs$/.test(path)) {
    return onlyNewTests(rustItems(before), rustItems(after));
  }
  if (path.endsWith("-cases.sh")) {
    return onlyNewTests(await shellCalls(before), await shellCalls(after));
  }
  if (/\.(?:tsx?|mjs)$/.test(path)) {
    return scriptTests(path, before, after);
  }
  return false;
}

async function checkFiles(range, bugfix) {
  const { sha, head } = range;
  const paths = git("diff", "--no-renames", "--name-only", "-z", "--diff-filter=AM", `${sha}^`, sha, "--", ...TestPaths);
  const fixed = new Set(paths.split("\0").filter(Boolean));
  const changes = git("diff", "--no-renames", "--numstat", "-z", sha, head, "--", ...TestPaths);
  for (const change of changes.split("\0").filter(Boolean)) {
    const [, added, removed, path] = change.match(/^([^\t]+)\t([^\t]+)\t(.*)$/s);
    if (!fixed.has(path)) {
      continue;
    }
    const onlyAdded = removed === "0" && Number(added) > 0;
    const canAppend = !bugfix && onlyAdded;
    const independent = canAppend && await isIndependentAddition(path, range);
    if (independent) {
      continue;
    }
    deny(`${JSON.stringify(path)} は第 1 工程 (${sha}) から変更されています。`,
      "元のテストと共有物を復元し、独立した追補を判別できない場合は別ファイルに置いてください。");
  }
}

// 登録行そのものが残っていても、直前の条件属性でコンパイル対象から外れる。
function rustRegistrations(source) {
  const code = source.replace(/\/\/[^\n]*|\/\*[\s\S]*?\*\//g, " ");
  const declaration = /((?:#\s*\[[^\]]*\]\s*)*)\bmod\s+(\w+_tests?|(?:\w+_)?test_support)\s*;/g;
  return Array.from(code.matchAll(declaration), ([, attributes, name]) => {
    const conditions = attributes.match(/#\s*\[\s*(?:cfg(?:_attr)?\s*\(|path\s*=)[^\]]*\]/g) ?? [];
    return JSON.stringify([name, conditions]);
  });
}

function changesRustConditions(path, range) {
  const registrations = (sha) => rustRegistrations(git("cat-file", "blob", `${sha}:${path}`));
  const current = new Set(registrations(range.head));
  return registrations(range.sha).some((registration) => !current.has(registration));
}

// feature.md で参照する refactor.md の配線の削除と Rust の登録条件を照合する。
function checkWiring({ sha, head }) {
  const paths = ["src-tauri", ".github/workflows", "vite.config.ts", "harness/githooks/pre-push"];
  const changes = git("diff", "--no-renames", "--name-status", "-z", sha, head, "--", ...paths).split("\0");
  for (let index = 0; index < changes.length - 1; index += 2) {
    const path = changes[index + 1];
    const modifiedRust = changes[index] === "M" && path.endsWith(".rs");
    const conditionsChanged = modifiedRust && changesRustConditions(path, { sha, head });
    if (conditionsChanged) {
      deny(JSON.stringify(path) + " で Rust テストの登録条件が変わりました。", "第 1 工程の mod と path / cfg / cfg_attr を復元してください。");
    }
    const diff = git("--literal-pathspecs", "diff", "--no-renames", "-U0", sha, head, "--", path);
    if (/^-.*(mod [a-z0-9_]+_tests?;|mod (?:\w+_)?test_support;|-cases\.(sh|mjs)|setupFiles)/m.test(diff.replace(/^--- .*$/gm, ""))) {
      deny(`${JSON.stringify(path)} でテストを実行する配線が削除されました。`, "第 1 工程のテスト登録・実行行を復元してください。");
    }
  }
}

async function checkRedTests() {
  const result = JSON.parse(readFileSync(process.argv[2], "utf8"));
  const issues = completeNodes(result.data?.repository?.pullRequest?.closingIssuesReferences);
  const labels = issues.flatMap((issue) => completeNodes(issue.labels)).map((label) => label.name);
  if (labels.some((label) => typeof label !== "string")) {
    deny("Issue のラベル名を取得できません。", "ラベルの取得結果を確認し、再実行してください。");
  }
  const bugfix = labels.includes("flow:bugfix");
  const feature = labels.includes("flow:feature");
  const targeted = bugfix || feature;
  if (!targeted) {
    return;
  }
  const { pull_request: pr } = JSON.parse(readFileSync(process.env.GITHUB_EVENT_PATH, "utf8"));
  const record = readRecord(pr.body);
  if (!Object.hasOwn(record, "sha")) {
    console.log("第 1 工程の省略理由・代替確認の方法と前後の結果が揃っています。妥当性はレビューで確認してください。");
    return;
  }
  const range = firstStage(pr, record.sha);
  await checkFiles(range, bugfix);
  if (feature) {
    checkWiring(range);
  }
  console.log(`第 1 工程 ${range.sha} から PR の ${range.head} までテストを確認しました。`);
}

try {
  await checkRedTests();
} catch (error) {
  console.error("工程記録を検査できません。PR の入力と Git 履歴を確認してください。", error.message);
  process.exitCode = 2;
}
