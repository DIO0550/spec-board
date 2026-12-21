import ts from "typescript";

const MaxParams = 3;
export const MaxParamsFailureLabel = "仮引数の検査に失敗しました";
export const MaxParamsMessage = `仮引数は最大 ${MaxParams} つまでです。`;

function firstExcessParameter(parameters) {
  const first = parameters[0];
  const startsWithThis = first !== undefined && ts.isIdentifier(first.name) && first.name.text === "this";
  return parameters[MaxParams + Number(startsWithThis)];
}

export function reportMaxParamsViolation(node, report) {
  const isSignature =
    ts.isFunctionLike(node) && !ts.isIndexSignatureDeclaration(node) && !ts.isJSDocFunctionType(node);
  if (!isSignature) {
    return;
  }
  const excess = firstExcessParameter(node.parameters);
  if (excess !== undefined) {
    report(excess, MaxParamsMessage);
  }
}
