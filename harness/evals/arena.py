"""実装候補を同じ基準コミットから試す CLI。"""

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def read_options():
    """検査コマンドの引数を変換せずに受け取る。"""
    parser = argparse.ArgumentParser(usage="%(prog)s --allow FILE ... A.patch B.patch [C.patch] -- COMMAND ...")
    parser.add_argument("--allow", action="append", required=True)
    parser.add_argument("patches", nargs="+")
    split = sys.argv.index("--") if "--" in sys.argv else len(sys.argv)
    options = parser.parse_args(sys.argv[1:split])
    options.command = sys.argv[split + 1:]
    if not options.command:
        parser.error("検査コマンドが空です")
    if not 2 <= len(options.patches) <= 3:
        parser.error("候補は2件か3件を指定してください")
    return options


def isolated_git(root, *args):
    """試作元または指定した作業ツリーの Git を呼ぶ。"""
    return subprocess.run(["git", *args], cwd=root, capture_output=True, check=True).stdout


def measure_candidate(tree, patch, options):
    """候補を適用して同一条件で検査する。"""
    isolated_git(tree, "apply", "--index", "--", str(Path(patch).resolve()))
    # 改名をまとめると、許可していない移動元が一覧から消える。
    names = isolated_git(tree, "diff", "--cached", "--name-only", "--no-renames", "-z")
    changed = set(map(os.fsdecode, names.split(b"\0")[:-1]))
    if not changed:
        return {"status": "rejected", "reason": "差分が空です"}
    outside = changed.difference(options.allow)
    if outside:
        return {"status": "rejected", "reason": f"対象外の変更: {sorted(outside)}"}
    check = subprocess.run(options.command, cwd=tree, capture_output=True,
                           text=True, errors="replace", check=False)
    return {"status": "checked", "returncode": check.returncode, "stdout": check.stdout, "stderr": check.stderr}


def run_candidate(base, patch, options):
    """今回の試作用に追加した作業ツリーだけを削除する。"""
    with tempfile.TemporaryDirectory(prefix="arena-") as directory:
        tree = Path(directory) / "trial"
        added = False
        try:
            isolated_git(".", "worktree", "add", "--detach", str(tree), base)
            added = True
            return measure_candidate(tree, patch, options)
        except subprocess.CalledProcessError as error:
            return {"status": "rejected", "reason": f"{error}: {error.stderr.decode(errors='replace')}"}
        except OSError as error:
            return {"status": "rejected", "reason": str(error)}
        finally:
            # post-checkout が失敗すると add が非0でも作業ツリーが登録されている。
            registered = added or (tree / ".git").is_file()
            if registered:
                isolated_git(".", "worktree", "remove", "--force", str(tree))


def main():
    """全候補の検査が成功したときだけ終了コードを0にする。"""
    options = read_options()
    # GIT_DIR などを引き継ぐと別の木からも親を編集できてしまう。プロトコル制限の GIT_ALLOW_PROTOCOL は残す。
    for key in isolated_git(".", "rev-parse", "--local-env-vars").decode().splitlines():
        os.environ.pop(key, None)
    base = isolated_git(".", "rev-parse", "--verify", "HEAD").decode().strip()
    results = [run_candidate(base, patch, options) for patch in options.patches]
    print(json.dumps(results, ensure_ascii=False))
    return 0 if all(row.get("returncode") == 0 for row in results) else 1


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except subprocess.CalledProcessError as error:
        sys.stderr.buffer.write(error.stderr)
        raise SystemExit(1) from error
