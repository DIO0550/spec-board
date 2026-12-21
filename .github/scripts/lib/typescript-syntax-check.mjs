import { readdirSync } from "node:fs";
import { extname, join, relative, resolve, sep } from "node:path";
import ts from "typescript";

const TypeScriptExtensions = new Set([".ts", ".tsx", ".mts", ".cts"]);

export function hasTypeScriptExtension(path) {
  return TypeScriptExtensions.has(extname(path));
}

function isTypeScriptFile(entry) {
  return entry.isFile() && hasTypeScriptExtension(entry.name);
}

function sourcePaths() {
  const entries = readdirSync(resolve("src"), { recursive: true, withFileTypes: true });
  return entries
    .filter(isTypeScriptFile)
    .map((entry) => join(entry.parentPath, entry.name))
    .sort();
}

function diagnosticAt(source, position, message) {
  const path = relative(process.cwd(), source.fileName).split(sep).join("/");
  const { line, character } = source.getLineAndCharacterOfPosition(position);
  return `${path}:${line + 1}:${character + 1}: ${message}`;
}

function syntaxError(diagnostic) {
  const details = ts.flattenDiagnosticMessageText(diagnostic.messageText, "\n");
  const message = `構文エラー TS${diagnostic.code}: ${details}`;
  const hasPosition = diagnostic.file !== undefined && diagnostic.start !== undefined;
  return hasPosition ? diagnosticAt(diagnostic.file, diagnostic.start, message) : message;
}

function diagnosticsFor(source, rules) {
  const diagnostics = [];
  const report = (location, message) => {
    diagnostics.push(diagnosticAt(source, location.getStart(source), message));
  };
  const pending = [source];
  const children = [];
  const collectChild = (child) => {
    children.push(child);
  };
  while (pending.length > 0) {
    const node = pending.pop();
    for (const rule of rules) {
      rule(node, report);
    }
    ts.forEachChild(node, collectChild);
    for (let index = children.length - 1; index >= 0; index -= 1) {
      pending.push(children[index]);
    }
    children.length = 0;
  }
  return diagnostics;
}

export function runTypeScriptSyntaxCheck(rules, failureLabel, paths) {
  try {
    const rootNames = paths ?? sourcePaths();
    if (rootNames.length === 0) {
      throw new Error("src に検査対象の TypeScript ファイルがありません。");
    }
    const options = { noResolve: true, noLib: true, types: [], target: ts.ScriptTarget.Latest, jsx: ts.JsxEmit.Preserve };
    // 規則が node.parent から外側の構文を辿るため、型検査を通さずに親の参照を張らせる。
    const program = ts.createProgram({ rootNames, options, host: ts.createCompilerHost(options, true) });
    const sources = rootNames.map((path) => {
      const source = program.getSourceFile(path);
      if (source === undefined) {
        throw new Error(`ソースを読み込めません: ${path}`);
      }
      return source;
    });
    const syntaxErrors = program.getSyntacticDiagnostics().map(syntaxError);
    if (syntaxErrors.length > 0) {
      console.error(syntaxErrors.join("\n"));
      return 2;
    }
    const violations = sources.flatMap((source) => diagnosticsFor(source, rules));
    if (violations.length > 0) {
      console.error(violations.join("\n"));
      return 1;
    }
    return 0;
  } catch (error) {
    console.error(`${failureLabel}: ${error.message}`);
    return 2;
  }
}
