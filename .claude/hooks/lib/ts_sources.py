#!/usr/bin/env python3
"""`src/` の TypeScript を走査する検査スクリプトの共通部分。

走査の対象の集め方・報告の形・コマンドラインの受け方は、どの検査でも同じものが要る。
`import-rule-violations.py` と `story-title-violations.py` がこれを読む。import の解決
(`IMPORT_SPECIFIER` / `resolve_import`)は、PR の解説ページの変更の地図
(`.github/scripts/build-pr-change-map.py`)も同じものを使う。`named-path-violations.py` は
走査の範囲が `src/` に収まらないので、報告の形（`report_violations`）と `src/` の綴り
（`DEFAULT_ROOT`）だけを読む。`added-component-story-violations.py` は作業ツリーではなく git の
木を見るので、報告の形・綴り（`DEFAULT_ROOT` / `COMPONENTS_DIR`）・ストーリーかの判定（`is_story`）
だけを、`missing-doc-comments.py` はストーリーかの判定（`is_story`）だけを読む。

**ファイル名だけアンダースコア。** `lib/` の綴りはケバブケースだが、ハイフンを含む名前は
Python のモジュールとして import できない。直接実行されるスクリプトの隣に置いてあるので、
`sys.path` を触らずに `import ts_sources` で読める。
"""

import os
import re
import sys
from pathlib import Path

# ソースの置き場。走査ルートを省いたときの既定でもあり、`src/` から始まる固定パス
# （`FEATURES_ROOT` / `DOMAINS_ROOT` / `ALIAS_ROOT`）の出どころでもある。
DEFAULT_ROOT = "src"

SOURCE_SUFFIXES = (".ts", ".tsx")

# feature 層の位置。この下で `features/` が続く限り、子 feature として辿る。
FEATURES_ROOT = f"{DEFAULT_ROOT}/features"

# ドメイン層の位置。直下に共有モジュールを置く。
DOMAINS_ROOT = f"{DEFAULT_ROOT}/domains"

# `.storybook/main.ts` の glob（`../src/**/*.stories.@(ts|tsx)`）が拾う綴り。読む検査は `is_story` を通して
# 読み、その一覧はモジュールの docstring にある。
#
# `main.ts` を Python から読んで導出はしない。TS の設定を解釈する処理そのものが、
# どの検査も当たっていない推測になるため。代わりに `main.ts` 側へこのファイルを指す
# コメントを置いて、glob を増やすときにここも増やす形にしてある。
STORY_MARKER = ".stories."

# コンポーネントを入れるフォルダの名前。`src/components/` と `features/<x>/components/` の両方に現れる。
COMPONENTS_DIR = "components"

# コメント行の始まり。doc に綴りを書く箇所があるので、実コードと数えない。
COMMENT_LINE = re.compile(r"^\s*(?://|\*|/\*)")

# tsconfig.json / vite.config.ts のパスエイリアス（`@/*` → `src/*`）。
ALIAS = "@/"
ALIAS_ROOT = DEFAULT_ROOT

# `import ... from "X"` / `export ... from "X"` / `import("X")` の X を拾う。
#
# 型だけの import も一緒に拾う。循環で困るのは実行時のロード順ではなく設計の向きで、
# 型だけの import でもその向きは逆転するため。
IMPORT_SPECIFIER = re.compile(r'(?:from|import)\s*\(?\s*"([^"]+)"')

# フォルダを指す import の解決先。
INDEX_NAMES = ("index.ts", "index.tsx")

# 報告が長くなると読まれないので、種別ごとに先頭からこの件数までを出す。
MAX_REPORTED = sys.maxsize if os.getenv("HARNESS_ALL") else 10


def resolve_import(specifier: str, importer: str, files: set[str]) -> str | None:
    """import 先のファイルを求める。

    @param specifier import に書かれている綴り（`@/` エイリアスと相対パスを解く）
    @param importer それを書いているファイルのパス
    @param files 実在するファイルのパスの集合
    @returns 解決できたファイルのパス。外部パッケージや実在しない綴りなら `None`
    """
    if specifier.startswith(ALIAS):
        base = f"{ALIAS_ROOT}/{specifier[len(ALIAS) :]}"
    elif specifier.startswith("."):
        base = os.path.normpath(f"{os.path.dirname(importer)}/{specifier}").replace(os.sep, "/")
    else:
        return None
    candidates = (f"{base}.ts", f"{base}.tsx", *(f"{base}/{name}" for name in INDEX_NAMES))
    return next((c for c in candidates if c in files), None)


def source_files(root: Path) -> list[str]:
    """走査の対象になるファイルを集める。

    @param root 走査を始めるフォルダ
    @returns `/` 区切りに正規化したパスの並び。型宣言（`*.d.ts`）は実装を持たないので除く
    """
    return [
        path.as_posix()
        for path in sorted(root.rglob("*"))
        if path.suffix in SOURCE_SUFFIXES and not path.name.endswith(".d.ts")
    ]


def feature_of(path: str) -> str | None:
    """そのファイルが属する、いちばん深い feature のパスを求める。

    「`index.ts` を持つフォルダだけを feature と数える」形にはしない。公開 API を
    持たないフォルダを feature 層の直下に作ったときに、そこだけ検査から外れるため
    （外れると、そこを踏み台にして他 feature の内部を読めてしまう）。

    辿るのは `src/features/<x>` から続く `features/<y>` のつながりだけで、パス中の
    最後の `features/` は見ない。`components/features/` のような偶然のフォルダ名を
    feature 層と取り違えると、そこから先の検査が丸ごとずれる。

    @param path 対象のファイルのパス
    @returns 属する feature のパス（`editor` / `editor/features/canvas`）。
        feature の外なら `None`
    """
    parts = path.split("/")
    if len(parts) <= 3 or f"{parts[0]}/{parts[1]}" != FEATURES_ROOT:
        return None
    name = parts[2]
    rest = parts[3:]
    # 子 feature は親の直下の `features/` にだけ置ける。
    while len(rest) > 2 and rest[0] == "features":
        name = f"{name}/features/{rest[1]}"
        rest = rest[2:]
    return name


def is_story(path: str) -> bool:
    """ストーリーのファイルか。

    @param path ファイルのパス（名前だけでもよい）
    @returns 名前がストーリーの綴り（`STORY_MARKER`）を含めば True
    """
    return STORY_MARKER in path.rsplit("/", 1)[-1]


def report(kind: str, lines: list[str]) -> None:
    """違反を種別ごとにまとめて出力する。

    @param kind 違反の種別
    @param lines 違反 1 件ごとの説明
    """
    print(f"[{kind}] {len(lines)} 件")
    for line in lines[:MAX_REPORTED]:
        print(f"  {line}")
    if len(lines) > MAX_REPORTED:
        print(f"  ... 他 {len(lines) - MAX_REPORTED} 件")


def report_violations(found: dict[str, list[str]]) -> int:
    """違反のあった種別だけを、並びの順に `report` で出力する。

    @param found 種別ごとの、違反 1 件ごとの説明
    @returns すべての種別を合わせた違反の件数
    """
    for kind, lines in found.items():
        if lines:
            report(kind, lines)
    return sum(len(lines) for lines in found.values())


def run(scan, doc: str | None) -> int:
    """コマンドラインの引数を解いて走査を始める。

    @param scan 走査するフォルダを受け取り、終了コードを返す関数
    @param doc ルートが見つからないときに出す使い方の説明
    @returns 終了コード。ルートが無ければ 2、それ以外は `scan` の戻り値
    """
    args = sys.argv[1:]
    root = Path(args[0]) if args else Path(DEFAULT_ROOT)
    if not root.is_dir():
        print(doc)
        return 2
    return scan(root)
