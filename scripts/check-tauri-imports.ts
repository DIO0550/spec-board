import { readFileSync } from "node:fs";
import { posix } from "node:path";
import ts from "typescript";

const tauri = "src/lib/tauri";
const publicPaths = new Set([
  tauri,
  `${tauri}/index`,
  `${tauri}/index.ts`,
  `${tauri}/index.js`,
]);
const exclude = [
  "**/__tests__/**",
  "**/test-fixtures/**",
  "**/storybook/**",
  "**/*.test.*",
  "**/*.spec.*",
  "**/*.stories.*",
];

/** @/ と相対指定を、TypeScript が返すスラッシュ区切りのプロジェクト内パスに揃える。 */
const targetPath = (file: string, specifier: string): string => {
  const path = specifier.split(/[?#]/, 1)[0];
  const base = path.startsWith(".") ? posix.dirname(file) : ".";
  const projectPath = path.replace(/^@\//, "src/").replace(/^\/src\//, "src/");
  return posix.join(base, projectPath).replace(/\/$/, "");
};

/** 依存方向に違反する場合は、呼び出し側で直すべき内容を返す。 */
const violation = (file: string, target: string): string | undefined => {
  if (target !== tauri && !target.startsWith(`${tauri}/`)) {
    return;
  }
  if (file.startsWith("src/domains/")) {
    return "ドメインから Tauri への依存を外してください";
  }
  const isPublic = publicPaths.has(target);
  const isInternal = file.startsWith(`${tauri}/`);
  if (isInternal && isPublic) {
    return "Tauri 内では公開窓口を経由せず、内部モジュールを指定してください";
  }
  if (!isInternal && !isPublic) {
    return "Tauri の公開 API（@/lib/tauri）を使ってください";
  }
};

/** 直接参照と再公開、型位置の import()、動的 import() の参照先を取得する。 */
const moduleSpecifier = (node: ts.Node): ts.Node | undefined => {
  if (ts.isImportDeclaration(node) || ts.isExportDeclaration(node)) {
    return node.moduleSpecifier;
  }
  if (ts.isImportTypeNode(node) && ts.isLiteralTypeNode(node.argument)) {
    return node.argument.literal;
  }
  if (ts.isExternalModuleReference(node)) {
    return node.expression;
  }
  if (!ts.isCallExpression(node)) {
    return;
  }
  const callee = node.expression;
  const isRequire = ts.isIdentifier(callee) && callee.text === "require";
  if (callee.kind === ts.SyntaxKind.ImportKeyword || isRequire) {
    return node.arguments[0];
  }
};

/** 静的に参照先が分かる箇所だけを診断し、残りのファイルも検査する。 */
const checkReference = (source: ts.SourceFile, node: ts.Node): void => {
  const specifier = moduleSpecifier(node);
  if (!specifier || !ts.isStringLiteralLike(specifier)) {
    return;
  }
  const file = source.fileName;
  const reason = violation(file, targetPath(file, specifier.text));
  if (!reason) {
    return;
  }
  const { line } = source.getLineAndCharacterOfPosition(
    specifier.getStart(source),
  );
  console.error(`${file}:${line + 1}: "${specifier.text}" — ${reason}`);
  process.exitCode = 1;
};

const checkFile = (file: string): void => {
  const source = ts.createSourceFile(
    file,
    readFileSync(file, "utf8"),
    ts.ScriptTarget.Latest,
  );
  const visit = (node: ts.Node): void => {
    checkReference(source, node);
    ts.forEachChild(node, visit);
  };
  visit(source);
};

const files = ts.sys.readDirectory("src", [".ts", ".tsx"], exclude);
if (files.length === 0) {
  throw new Error(
    "検査対象がありません。リポジトリのルートで実行してください。",
  );
}
for (const file of files) {
  checkFile(file);
}
console.log(`Tauri の依存方向を検査しました（${files.length} ファイル）`);
