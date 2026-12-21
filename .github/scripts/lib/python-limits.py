"""Python の制御ブロックと仮引数を検査する。違反は 1、読取・解析失敗は 2。"""

import ast
import sys
from pathlib import Path

FUNCTIONS = (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)
BLOCKS = (ast.If, ast.For, ast.AsyncFor, ast.While, ast.Try, ast.With, ast.AsyncWith)
if hasattr(ast, "Match"):
    BLOCKS += (ast.Match,)
if hasattr(ast, "TryStar"):
    BLOCKS += (ast.TryStar,)


def parameters(args):
    yield from args.posonlyargs
    yield from args.args
    if args.vararg:
        yield args.vararg
    yield from args.kwonlyargs
    if args.kwarg:
        yield args.kwarg


def violations(node, depth=0):
    """elif は同じ字下げの If として表現されるため、直前の if と同じ段に置く。"""
    if isinstance(node, FUNCTIONS):
        depth = 0
        args = list(parameters(node.args))
        if len(args) > 3:
            yield args[3].lineno, "仮引数は最大 3 つまでです。"
    if isinstance(node, BLOCKS):
        depth += 1
        if depth > 3:
            yield node.lineno, "ブロックのネストは最大 3 段までです。"
    for child in ast.iter_child_nodes(node):
        is_elif = isinstance(node, ast.If) and isinstance(child, ast.If) and node.col_offset == child.col_offset
        yield from violations(child, depth - 1 if is_elif else depth)


def check(path):
    try:
        tree = ast.parse(Path(path).read_bytes(), filename=path)
    except (SyntaxError, OSError, ValueError) as error:
        print(f"{path}: {error}", file=sys.stderr)
        return 2
    status = 0
    for line, message in violations(tree):
        print(f"{path}:{line}: {message}", file=sys.stderr)
        status = 1
    return status


if __name__ == "__main__":
    sys.exit(max(map(check, sys.argv[1:])))
