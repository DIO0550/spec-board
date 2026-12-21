#!/usr/bin/env python3
"""base から足したコンポーネントに、同じフォルダのストーリーか doc の印があるかを探す。

コンポーネントは、名前が `index.tsx` で、`src/` より後ろのどこかに `components` のセグメントを持つ
モジュール（`src/components/<名前>/` も `src/features/<x>/components/<名前>/` も入る）。
コンポーネントを足してもストーリーが無いと、Storybook にも VRT にも出ないまま見た目の変更が通る。
既にあるコンポーネントは見ない（足したものだけを止める）。

報告する違反は次のとおり（並びが報告の順）。

- `component-story-missing` — 足したコンポーネントのフォルダ直下にストーリーが無く、doc に印も無い
- `component-story-dangling` — 足したコンポーネントのうちフォルダ直下にストーリーが無いものの、doc の
  `@story-shown-in` が HEAD の木にあるストーリーを指していない（1 つでも指していなければ、`@story-none` と
  並べても報告する）。フォルダ直下にストーリーがあれば印は読まない

**足したかは、base と HEAD の共通の祖先から HEAD までの差分で決める。** base の先端と比べると、
分岐の後で base が消したコンポーネントを、ブランチに残っているだけで足したと読む。差分は移動を組んで
読み（`-M`。`diff.renames=false` の設定でも組む。`-l0` で `diff.renameLimit` の設定にかかわらず、
中身を変えた移動も組む）、移動元がコンポーネントの移動は、フォルダ名を変えたものも移しただけと読む。
移動元がコンポーネントでないもの（components の外から移したもの・`index.ts` を `index.tsx` に
変えたもの）は、新しくコンポーネントになったので足したと読む。コピーは組まない（既にある
コンポーネントを残したまま写したものは足したと読む）。

**ストーリーと印は作業ツリーではなく HEAD の木で読む。** push に載るのはコミットだけなので、
作業ツリーにだけあるストーリー・印・印の先で通すと、push は通って CI で初めて落ちる。

- ストーリーは、コンポーネントと同じフォルダの直下にあり、`ts_sources.is_story` がストーリーと読む
  ファイル。子フォルダや `__stories__/` のものは数えない
- 印は doc（`/** */`）の中にだけ書ける。`//` と JSDoc でない `/* */` の中は読まない。
  タグの直後は空白か行末に限る（`@story-none-foo` は印ではない）
  - `@story-none <理由>` — ストーリーを置かない。理由は印と同じ行に書く（次の行に書くと、理由が空と
    読んで印と読まない）
  - `@story-shown-in <パス>` — 別のストーリーに写っている。パスは `src/` から書いた完全な綴りで、
    最初の語だけを読む（後ろに説明を続けてよい）。2 つ以上書いてよい

意図した取りこぼしは次のとおり。

- **似た中身への置き換え。** コンポーネントを消して、似た中身の別名のコンポーネントを足すと、git が
  移動と組むので移しただけと読む
- **印の先がそのコンポーネントを写しているかは見ない。** 写しているかは描画を辿らないと決まらない
- **文字列やテンプレートリテラルの中の `/** */` も doc と読む。** 字句を解釈しないため

base と HEAD の共通の祖先が見つからない（base の ref が無い・履歴を共有しない・浅い clone）とき、
ほか git が失敗したときは、違反なしにせず exit 2 で終わる。前者は理由と直し方（`git fetch`）に、
git のエラーがあればその 1 行目を添えて出し、後者は失敗したコマンドと git のエラーの 1 行目を出す。

使い方:
    added-component-story-violations.py [base]   # 既定の base は origin/main

違反があれば標準出力へ報告して終了コード 1、無ければ件数だけ出して 0。
"""

import os
import re
import subprocess
import sys

from ts_sources import COMPONENTS_DIR, DEFAULT_ROOT, is_story, report_violations

# 引数を省いたときに比べる base。
DEFAULT_BASE = "origin/main"

# doc（`/** */`）の塊。`/**/` は空の `/* */` なので doc と読まない。
DOC_BLOCK = re.compile(r"/\*\*(?!/)(.*?)\*/", re.S)

# 印のタグと、後ろに続く綴り。タグの直後を `\b` で区切らないのは、`-` の手前で切れて
# `@story-none-foo` を印と読むため。
STORY_TAG = re.compile(r"@(story-none|story-shown-in)(?=\s|$)(.*)")

# `component-story-missing` の行に添える直し方。push 前のフックの deny もこれを指す。
MISSING_GUIDANCE = (
    "同じフォルダにストーリー（*.stories.tsx / *.stories.ts）を足すか、doc に"
    " @story-shown-in <src/ から書いたパス> か @story-none <理由>（理由は印と同じ行に）を書く"
)

# `component-story-dangling` の行に添える直し方。
DANGLING_GUIDANCE = "src/ から書いた、コミット済みのストーリーのパスに直す"

# base と HEAD の共通の祖先が見つからないときに出す、理由と直し方。
NO_MERGE_BASE_GUIDANCE = (
    "{base} と HEAD の共通の祖先が見つからないため検査できません。"
    "origin/main が無いなら `git fetch origin main`、浅い clone なら `git fetch --unshallow origin` で"
    "履歴を取ってから走らせ直してください"
)


def run_git(args: list[str]) -> subprocess.CompletedProcess[str]:
    """git を走らせる。

    @param args git に渡す引数
    @returns 終わった git の終了コードと出力
    """
    return subprocess.run(["git", *args], capture_output=True, text=True)


def first_failure(completed: list[subprocess.CompletedProcess[str]]) -> subprocess.CompletedProcess[str] | None:
    """失敗した git を探す。

    @param completed 走らせ終えた git の並び
    @returns 最初に失敗したもの。どれも成功していれば `None`
    """
    return next((process for process in completed if process.returncode), None)


def first_git_error_line(failed: subprocess.CompletedProcess[str]) -> list[str]:
    """git のエラーの 1 行目を取り出す。

    並びで返すのは、標準エラーが空のとき 1 行目が無いことを空の並びで表すため（呼び元は
    そのまま展開するか、`or` で代わりの理由を置く）。

    @param failed 失敗した git
    @returns 標準エラーの最初の空でない行だけを入れた、長さ 1 の並び。標準エラーが空なら空の並び
    """
    return failed.stderr.strip().splitlines()[:1]


def git_failure_message(failed: subprocess.CompletedProcess[str]) -> str:
    """git の失敗を、検査できない理由として説明する。

    @param failed 失敗した git
    @returns 失敗したコマンドと git のエラーの 1 行目に、使い方（この docstring）を添えたもの
    """
    reason = (first_git_error_line(failed) or [f"終了コード {failed.returncode}"])[0]
    return f"`{' '.join(failed.args)}` が失敗したため検査できません（{reason}）。\n\n{__doc__}"


def no_merge_base_message(base: str, failed: subprocess.CompletedProcess[str]) -> str:
    """共通の祖先が見つからないことを、検査できない理由として説明する。

    @param base 比べた base
    @param failed 失敗した `git merge-base`
    @returns 理由と直し方に、git のエラーがあればその 1 行目を次の行に添えたもの
    """
    lines = [NO_MERGE_BASE_GUIDANCE.format(base=base), *(f"git のエラー: {line}" for line in first_git_error_line(failed))]
    return "\n".join(lines)


def changed_paths(fields: list[str]) -> list[tuple[str | None, str]]:
    """`git diff -z --name-status` の欄を、移動元と移動先の組に並べ直す。

    @param fields NUL で区切った欄の並び
    @returns 移動元（足したものなら `None`）と移動先の組の並び
    """
    pairs: list[tuple[str | None, str]] = []
    rest = iter(fields)
    # 移動（`R<類似度>`）だけが移動元の欄を 1 つ多く持つ。出力の末尾の NUL が空の欄になる。
    for status in rest:
        if not status:
            break
        source = next(rest) if status.startswith("R") else None
        pairs.append((source, next(rest)))
    return pairs


def is_component(path: str) -> bool:
    """コンポーネント（名前が `index.tsx` で、`src/` より後ろに `components` のセグメントを持つ）か。

    @param path リポジトリのルートから書いたパス
    @returns コンポーネントなら True
    """
    parts = path.split("/")
    is_index = parts[-1] == "index.tsx"
    return is_index and parts[0] == DEFAULT_ROOT and COMPONENTS_DIR in parts[1:-1]


def is_added_component(source: str | None, path: str) -> bool:
    """足したコンポーネントと読むか。移動元がコンポーネントの移動は、移しただけと読む。

    @param source 移動元（足したものなら `None`）
    @param path 移動先
    @returns 移動先がコンポーネントで、移動元がコンポーネントでなければ True
    """
    moved_component = source is not None and is_component(source)
    return is_component(path) and not moved_component


def story_tags(text: str) -> list[tuple[str, str]]:
    """doc に書いた印を集める。

    @param text コンポーネントのソース
    @returns 印のタグと、後ろに続く綴りの組の並び。綴りが空の印は含めない
    """
    lines = (line.strip().removeprefix("*") for block in DOC_BLOCK.findall(text) for line in block.splitlines())
    tags = (match.groups() for match in map(STORY_TAG.search, lines) if match)
    return [(tag, rest.strip()) for tag, rest in tags if rest.strip()]


def is_story_in(path: str, tree: frozenset[str]) -> bool:
    """そのパスが、HEAD の木にあるストーリーか。

    @param path 印に書かれたパス
    @param tree HEAD の木にあるファイルのパスの集合
    @returns その綴りのまま木にあり、名前にストーリーの綴りを含めば True
    """
    return is_story(path) and path in tree


def dangling_targets(tags: list[tuple[str, str]], tree: frozenset[str]) -> list[str]:
    """`@story-shown-in` のうち、HEAD の木にあるストーリーを指していないパスを集める。

    @param tags コンポーネントの doc に書いた印
    @param tree HEAD の木にあるファイルのパスの集合
    @returns 先の無いパスの並び（印の最初の語）
    """
    targets = [rest.split()[0] for tag, rest in tags if tag == "story-shown-in"]
    return [target for target in targets if not is_story_in(target, tree)]


def dangling_line(path: str, targets: list[str]) -> str:
    """`component-story-dangling` の 1 件を説明する。

    @param path コンポーネントの `index.tsx` のパス
    @param targets 先の無い `@story-shown-in` のパス
    @returns コンポーネントのパスと、先の無いパスと、直し方を並べた 1 行
    """
    return f"{path}（@story-shown-in の先が HEAD の木にあるストーリーではない: {', '.join(targets)}。{DANGLING_GUIDANCE}）"


def collect_violations(tags_by_path: dict[str, list[tuple[str, str]]], tree: frozenset[str]) -> dict[str, list[str]]:
    """ストーリーの無い足したコンポーネントを、印で種別に分ける。

    @param tags_by_path ストーリーの無い足したコンポーネントごとの、doc に書いた印
    @param tree HEAD の木にあるファイルのパスの集合
    @returns 種別ごとの、違反 1 件ごとの説明
    """
    dangling = {path: dangling_targets(tags, tree) for path, tags in tags_by_path.items()}
    found: dict[str, list[str]] = {
        "component-story-missing": [f"{path}（{MISSING_GUIDANCE}）" for path, tags in tags_by_path.items() if not tags],
        "component-story-dangling": [dangling_line(path, targets) for path, targets in dangling.items() if targets],
    }
    return found


def scan(base: str) -> int:
    """base から足したコンポーネントのストーリーの違反を報告する。

    @param base 比べる base
    @returns 違反があれば 1、無ければ 0。git が失敗して検査できなければ 2
    """
    merged = run_git(["merge-base", base, "HEAD"])
    if merged.returncode:
        print(no_merge_base_message(base, merged))
        return 2
    listed = run_git(["diff", "-z", "--name-status", "-M", "-l0", "--diff-filter=AR", f"{base}...HEAD", "--", DEFAULT_ROOT])
    tree_listed = run_git(["ls-tree", "-r", "-z", "--name-only", "HEAD", "--", DEFAULT_ROOT])
    failed = first_failure([listed, tree_listed])
    if failed:
        print(git_failure_message(failed))
        return 2
    tree = frozenset(path for path in tree_listed.stdout.split("\0") if path)
    story_dirs = {os.path.dirname(path) for path in tree if is_story(path)}
    pairs = changed_paths(listed.stdout.split("\0"))
    components = [path for source, path in pairs if is_added_component(source, path)]
    sources = {path: run_git(["show", f"HEAD:{path}"]) for path in components if os.path.dirname(path) not in story_dirs}
    failed = first_failure(list(sources.values()))
    if failed:
        print(git_failure_message(failed))
        return 2
    found = collect_violations({path: story_tags(shown.stdout) for path, shown in sources.items()}, tree)
    total = report_violations(found)
    print(f"足したコンポーネントのストーリーの違反 {total} 件 / {len(components)} コンポーネント")
    return 1 if total else 0


if __name__ == "__main__":
    sys.exit(scan(sys.argv[1] if len(sys.argv) > 1 else DEFAULT_BASE))
