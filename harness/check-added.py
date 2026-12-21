"""同じ検出器で分岐点と手元を比較する。行移動は許し、同じ違反の追加は落とす。"""
from collections import Counter
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
LIB = ROOT / ".claude/hooks/lib"
TOOLS = ROOT / "node_modules/.bin"
CHECKS = {
    "syntax": ["node", ROOT / ".github/scripts/run-lint.mjs", "-c", ROOT / ".oxlintrc.json", "-f", "unix", "src"],
    "oxlint": [TOOLS / "oxlint", "-c", ".oxlintrc.harness.json", "-f", "unix", "src"],
    "biome": [TOOLS / "biome", "lint", "--config-path=biome.harness.json", "--max-diagnostics=none", "--reporter=json", "src"],
    "docs": [sys.executable, LIB / "missing-doc-comments.py", "--all", "src"],
    "imports": [sys.executable, LIB / "import-rule-violations.py", "src"],
    "helpers": [sys.executable, LIB / "duplicate-test-helpers.py", "--all", "src"],
    "paths": [sys.executable, LIB / "named-path-violations.py"],
}
LINT = ("syntax", "oxlint", "biome")
LOCATION = re.compile(r"^(.+?\.[a-z]+):(\d+)(?::\d+)?(.*)$")


def snapshot(directory):
    base = os.getenv("BASE_SHA") or "origin/main"
    sha = subprocess.check_output(["git", "merge-base", base, "HEAD"], text=True).strip()
    data = subprocess.check_output(["git", "archive", sha])
    subprocess.run(["tar", "-xf", "-", "-C", directory], input=data, check=True)
    # named-path は git ls-files を使う。親リポジトリの index に触れない。
    subprocess.run(["git", "init", "-q"], cwd=directory, check=True)
    subprocess.run(["git", "add", "-f", "--", "."], cwd=directory, check=True)
    for name in [".oxlintrc.harness.json", "biome.harness.json"]:
        shutil.copyfile(ROOT / name, directory / name)
    shutil.copytree(ROOT / "biome-plugins", directory / "biome-plugins", dirs_exist_ok=True)


def biome_lines(output):
    report = json.loads(output)
    for item in report["diagnostics"]:
        if item["severity"] == "error":
            loc = item["location"]
            yield f"{loc['path']}:{loc['start']['line']}: {item['message']}"


def diagnostics(kind, directory):
    result = subprocess.run(CHECKS[kind], cwd=directory, capture_output=True, text=True,
                            env={**os.environ, "HARNESS_ALL": "1"})
    if result.returncode == 0:
        return []
    output = result.stdout + result.stderr
    if result.returncode != 1 or "Traceback (most recent call last)" in output:
        raise ValueError(output)
    if kind == "biome":
        lines = list(biome_lines(result.stdout))
    elif kind in LINT:
        lines = [s for s in output.splitlines() if s.startswith("src/") and "[Warning/" not in s]
    else:
        lines = [s.strip() for s in output.splitlines() if s.startswith("  ") and s.strip()]
    if not lines:
        raise ValueError(output)
    return lines


def identity(line, directory):
    match = LOCATION.match(line)
    if not match:
        return line
    path, number, message = match.groups()
    content = (directory / path).read_text().splitlines()[int(number) - 1].strip()
    return path, message, content


def additions(kind, base):
    previous = Counter(identity(line, base) for line in diagnostics(kind, base))
    for line in diagnostics(kind, ROOT):
        key = identity(line, ROOT)
        if previous[key] == 0:
            yield line
        else:
            previous[key] -= 1


def main(kinds):
    # git hook の GIT_DIR / GIT_INDEX_FILE を比較用の一時リポジトリに引き継がない。
    for key in subprocess.check_output(["git", "rev-parse", "--local-env-vars"], text=True).splitlines():
        os.environ.pop(key, None)
    failed = False
    with tempfile.TemporaryDirectory() as work:
        base = Path(work)
        snapshot(base)
        for kind in kinds:
            changes = list(additions(kind, base))
            if changes:
                failed = True
                print(f"[{kind}] 追加違反 {len(changes)} 件", *changes[:20], sep="\n")
    return int(failed)


if __name__ == "__main__":
    try:
        sys.exit(main(LINT if sys.argv[1:] == ["lint"] else sys.argv[1:] or list(CHECKS)))
    except (OSError, ValueError, subprocess.CalledProcessError, IndexError, KeyError) as error:
        print(f"差分検査を実行できません。比較先の履歴と検出器を確認してください。{error}", file=sys.stderr)
        sys.exit(2)
