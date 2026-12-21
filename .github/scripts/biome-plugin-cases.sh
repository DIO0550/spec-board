#!/usr/bin/env bash
#
# Biome の GritQL プラグイン（`biome-plugins/`）の判定表。ケースごとに 1 ファイルを置いて実物の Biome で
# lint し、deny / pass / miss が期待どおりかを 1 コマンドで確かめる。
#
# 使い方: bash .github/scripts/biome-plugin-cases.sh
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# **表を置くのは、プラグインの誤りが「黙って何も止めない」形で現れるから。** パターンの綴りの誤りでも
# Biome はエラーを出さず、`src` に違反が無い限り `pnpm exec biome check` は緑のまま残る。
#
# ケースごとに `$work` へ実物の `biome.json` と `biome-plugins/` を写し、`src/` の下にファイルを 1 つ置いて
# `biome lint` を走らせる。判定は終了コードと見出し `plugin` の突き合わせ（`cases-report.sh` の `decide`）。
# 置くファイルの中身は `printf '%b'` で書く（`\n` が改行になる）。
#
# 表は `期待|ケース名|置くパス|中身` の 1 行 1 ケース。
#
# | 期待 | 意味 |
# | --- | --- |
# | `deny` | プラグインの診断として報告してほしい |
# | `pass` | 報告してはいけない（誤検知したら信用を失う側） |
# | `miss` | **意図した取りこぼし。** プラグインが見ない書き方 |
#
# 表の後で、プラグインごとの `src` 全体の lint 時間も基準と比べる（末尾の `lint_millis` の節）。
set -uo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$scripts_dir/../.." && pwd)"
biome_bin="$repo_root/node_modules/.bin/biome"
work="$(mktemp -d)" || exit 1
trap 'rm -rf "$work"' EXIT

source "$repo_root/.claude/hooks/lib/cases-report.sh"

# 1 ケース分のファイルを置いて Biome を走らせ、`decide` で pass / deny / broken を決める。
#
# $1 置くパス（`$work` からの相対）
# $2 中身（`printf '%b'` で書く）
verdict() {
  local path="$1" body="$2" output status
  rm -rf "${work:?}/src"
  mkdir -p "$work/$(dirname "$path")"
  printf '%b' "$body" >"$work/$path"
  output="$(cd "$work" && "$biome_bin" lint --max-diagnostics=none "$path" 2>&1)" && status=0 || status=$?
  decide "$output" "$status" "^${path}:[0-9]+:[0-9]+ plugin "
}

cp "$repo_root/biome.harness.json" "$work/biome.json"
cp -r "$repo_root/biome-plugins" "$work/biome-plugins"
# `vcs.useIgnoreFile` が git の作業ツリーと `.gitignore` を探すので、一時フォルダにも両方を置く。
git -C "$work" init -q
: >"$work/.gitignore"

cases_before=$cases_reported
while IFS='|' read -r expected label path body; do
  [ -n "$path" ] || continue
  report "$expected" "$(normalize_miss "$expected" "$(verdict "$path" "$body")")" "$label"
done <<'CASES'
deny|`typeof v === "object" && v !== null` を書き写した(#1256 の再発形)|src/lib/ipc/index.ts|export const f = (v: unknown) => typeof v === "object" && v !== null;\n
deny|否定の形(`!==` と `=== null` を論理和でつなぐ)を書き写した|src/lib/ipc/index.ts|export const f = (v: unknown) => {\n  if (typeof v !== "object" || v === null) {\n    return 0;\n  }\n  return 1;\n};\n
deny|.tsx の中で書き写した|src/features/x/components/y/index.tsx|export const f = (v: unknown) => typeof v === "object" && v !== null;\n
deny|配列を外す判定が別の値に掛かっている|src/lib/ipc/index.ts|export const f = (v: unknown, w: unknown) => typeof v === "object" && v !== null && !Array.isArray(w);\n
pass|`ObjectEx.isObject` の定義そのもの|src/utils/ObjectEx.ts|export const isObject = (v: unknown) => typeof v === "object" && v !== null;\n
pass|`ObjectEx.isObject` を通している|src/lib/ipc/index.ts|import { ObjectEx } from "@/utils/ObjectEx";\nexport const f = (v: unknown) => ObjectEx.isObject(v);\n
pass|配列まで外す判定は別の述語なので見ない|src/lib/ipc/index.ts|export const f = (v: unknown) => typeof v === "object" && v !== null && !Array.isArray(v);\n
pass|配列まで外す否定の判定は別の述語なので見ない|src/lib/ipc/index.ts|export const f = (v: unknown) => typeof v !== "object" || v === null || Array.isArray(v);\n
pass|配列まで外す判定の間に別の条件が挟まる|src/lib/ipc/index.ts|export const f = (v: unknown) => typeof v === "object" && v !== null && "key" in v && !Array.isArray(v);\n
pass|配列まで外す否定の判定の間に別の条件が挟まる|src/lib/ipc/index.ts|export const f = (v: unknown) => typeof v !== "object" || v === null || !("key" in v) || Array.isArray(v);\n
pass|括弧でくくった論理式の外で配列まで外す|src/lib/ipc/index.ts|export const f = (v: unknown) => (typeof v === "object" && v !== null && "key" in v) && !Array.isArray(v);\n
deny|間に条件を挟んだ配列判定が別の値に掛かっている|src/lib/ipc/index.ts|export const f = (v: unknown, w: unknown) => typeof v === "object" && v !== null && "key" in v && !Array.isArray(w);\n
deny|関数呼び出しの中で閉じた判定の外で配列を外す|src/lib/ipc/index.ts|declare function g(x: boolean, y: number): boolean;\nexport const f = (v: unknown) => g(typeof v === "object" && v !== null, 1) && !Array.isArray(v);\n
deny|配列判定が論理和でつながっている(配列を外していない)|src/lib/ipc/index.ts|export const f = (v: unknown) => (typeof v === "object" && v !== null) || !Array.isArray(v);\n
pass|`typeof` と `null` の比較が別の値に掛かっている|src/lib/ipc/index.ts|export const f = (v: unknown, w: unknown) => typeof v === "object" && w !== null;\n
miss|順序を入れ替えた `v !== null && typeof v === "object"`(意図した取りこぼし)|src/lib/ipc/index.ts|export const f = (v: unknown) => v !== null && typeof v === "object";\n
deny|空でない並びを書き写した(#1091 の再発形)|src/features/x/domains/y/index.ts|type C = { a: number };\nexport const f = (xs: readonly [C, ...C[]]) => xs;\n
deny|2 件以上の並びを書き写した|src/domains/dcmp/x/index.ts|type C = { a: number };\nexport const f = (xs: readonly [C, C, ...C[]]) => xs;\n
deny|型引数を持つ要素型の空でない並び|src/lib/ipc/index.ts|type C = { a: number };\nexport const f = (xs: readonly [Map<string, C>, ...Map<string, C>[]]) => xs;\n
pass|`NonEmptyArray` の定義そのもの|src/types/NonEmptyArray.ts|export type NonEmptyArray<T> = readonly [T, ...T[]];\n
pass|`NonEmptyArray` を通している|src/lib/ipc/index.ts|import type { NonEmptyArray } from "@/types/NonEmptyArray";\ntype C = { a: number };\nexport const f = (xs: NonEmptyArray<C>) => xs;\n
pass|先頭と残りの要素型が違う並びは別の型なので見ない|src/lib/ipc/index.ts|type C = { a: number };\nexport const f = (xs: readonly [C, ...number[]]) => xs;\n
pass|2 件目の型が違う並びは別の型なので見ない|src/lib/ipc/index.ts|type C = { a: number };\nexport const f = (xs: readonly [C, number, ...C[]]) => xs;\n
miss|`readonly` を付けない可変の並び(意図した取りこぼし)|src/lib/ipc/index.ts|type C = { a: number };\nexport const f = (xs: [C, ...C[]]) => xs;\n
miss|残りを `readonly C[]` で書いた並び(意図した取りこぼし)|src/lib/ipc/index.ts|type C = { a: number };\nexport const f = (xs: readonly [C, ...readonly C[]]) => xs;\n
deny|コンポーネントの戻り値を `ReactNode` と書いた(#1549 の RecentFileList の形)|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport function Y(): ReactNode {\n  return <div />;\n}\n
deny|アロー関数のコンポーネント|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport const Y = (): ReactNode => <div />;\n
deny|`null` との合併で `ReactNode` を返すと書いた|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport function Y(): ReactNode | null {\n  return <div />;\n}\n
deny|テストの setup の中のコンポーネント(lint は __tests__ にも掛ける)|src/features/x/components/y/__tests__/setup.tsx|import type { ReactNode } from "react";\nexport function Y(): ReactNode {\n  return <div />;\n}\n
deny|JSX を返さないコンポーネント(名前が大文字で始まる)|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport function Y(): ReactNode {\n  return "text";\n}\n
deny|JSX を返さないアロー関数のコンポーネント|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport const Y = (): ReactNode => "text";\n
deny|子要素を受け取るコンポーネントの戻り値を `ReactNode` と書いた|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport function Y({ children }: Readonly<{ children: ReactNode }>): ReactNode {\n  return <div>{children}</div>;\n}\n
deny|子要素を受け取り JSX を返さないコンポーネントの戻り値を `ReactNode` と書いた|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport function Y({ children }: Readonly<{ children: ReactNode }>): ReactNode {\n  return children;\n}\n
deny|`ReactNode` を取る関数を引数に受け取り JSX を返さないコンポーネント|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport function Y(wrap: (n: ReactNode) => void): ReactNode {\n  void wrap;\n  return "text";\n}\n
deny|分割代入の既定値に `ReactNode` を取るアロー関数を置いた大文字のコンポーネント|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\ntype P = Readonly<{ wrap?: (n: ReactNode) => ReactNode; label: string }>;\nexport function Card({ wrap = (n: ReactNode) => n, label }: P): ReactNode {\n  return <div>{wrap(label)}</div>;\n}\n
deny|union の左に `JSX.Element` を置いた|src/features/x/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nexport function Y(): JSX.Element | ReactNode {\n  return <div />;\n}\n
deny|union の左に型引数付きの `ReactElement` を置いた|src/features/x/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nexport function Y(): ReactElement<{ a: 1 }> | ReactNode {\n  return <div />;\n}\n
deny|名前空間付きの `React.ReactNode`|src/features/x/components/y/index.tsx|import type * as React from "react";\nexport function Y(): React.ReactNode {\n  return <div />;\n}\n
deny|`FC` で注釈して定義したコンポーネント|src/features/x/components/y/index.tsx|import type { FC } from "react";\nexport const Y: FC = () => <div />;\n
deny|型引数付きの `React.FC` で注釈して定義したコンポーネント|src/features/x/components/y/index.tsx|import type * as React from "react";\nexport const Y: React.FC<{ a: 1 }> = () => <div />;\n
deny|`React.FunctionComponent` で注釈して関数式で定義したコンポーネント|src/features/x/components/y/index.tsx|import type * as React from "react";\nexport const Y: React.FunctionComponent = function () {\n  return <div />;\n};\n
deny|`ComponentType` で注釈して定義したコンポーネント|src/features/x/components/y/index.tsx|import type { ComponentType } from "react";\nexport const Y: ComponentType = () => <div />;\n
deny|注釈 `FC<{ a: 1 }>` または `Array<number>` に関数を代入した定義|src/features/x/components/y/index.tsx|import type { FC } from "react";\nexport const Y: FC<{ a: 1 }> | Array<number> = () => <div />;\n
deny|注釈 `FC<{ a: 1 }> & Partial<{ b: 1 }>` に関数を代入した定義|src/features/x/components/y/index.tsx|import type { FC } from "react";\nexport const Y: FC<{ a: 1 }> & Partial<{ b: 1 }> = () => <div />;\n
deny|宣言だけの大文字の関数|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport declare function Y(): ReactNode;\n
deny|export default の無名関数のコンポーネント|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport default function (): ReactNode {\n  return <div />;\n}\n
deny|オブジェクトのメソッド|src/features/x/components/y/__tests__/setup.tsx|import type { ReactNode } from "react";\nexport const rows = {\n  row(): ReactNode {\n    return <p />;\n  },\n};\n
deny|JSX を返す小文字の描画関数|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport const renderRow = (n: number): ReactNode => <p>{n}</p>;\n
deny|Fragment だけを返す小文字の描画関数|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport const renderText = (): ReactNode => <>text</>;\n
deny|関数式|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport const row = function (): ReactNode {\n  return <p />;\n};\n
deny|`ReactNode` を受け取るコールバックを引数に取る小文字の描画関数|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport const decorate = (wrap: (node: ReactNode) => void): ReactNode => <div />;\n
deny|引数のオブジェクト型のメソッドだけが `ReactNode` を受け取る小文字の描画関数|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport const decorate = (slots: { wrap(node: ReactNode): void }): ReactNode => <div />;\n
deny|入れ子の関数だけが `ReactNode` を引数に取る小文字の描画関数|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport function renderRow(): ReactNode {\n  const pass = (node: ReactNode) => node;\n  void pass;\n  return <p />;\n}\n
deny|子要素を受け取る props の小文字の描画関数|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport const pane = ({ children }: Readonly<{ children: ReactNode }>): ReactNode => <div>{children}</div>;\n
deny|`ReactNode` の配列を引数に取り、自分で組んだ JSX を返す小文字の関数|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport function wrapAll(nodes: readonly ReactNode[]): ReactNode {\n  return <ul>{nodes}</ul>;\n}\n
deny|描画コールバックの型(#1549 の RenderDocumentErrors の形)|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport type Render = (\n  errors: readonly string[],\n) => ReactNode;\n
deny|props の型に置いた描画コールバック|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport type Props = Readonly<{ renderRow: (row: number) => ReactNode }>;\n
deny|対応表の satisfies に書いた描画関数の型(#1549 の ViewGlyphs の形)|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nconst A = () => <span />;\nexport const Glyphs = { a: A } as const satisfies Readonly<Record<"a", () => ReactNode>>;\n
deny|型のメソッドとして書いた描画コールバック|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport type Props = Readonly<{ renderRow(row: number): ReactNode }>;\n
deny|呼び出しシグネチャ|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport type Render = { (n: number): ReactNode };\n
pass|`ReactElement` と書いた|src/features/x/components/y/index.tsx|import type { ReactElement } from "react";\nexport function Y(): ReactElement {\n  return <div />;\n}\n
pass|何も出さない分岐を `null` との合併で書いた|src/features/x/components/y/index.tsx|import type { ReactElement } from "react";\nexport function Y(): ReactElement | null {\n  return null;\n}\n
pass|子要素を受け取る props の型|src/features/x/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nexport function Y({ children }: Readonly<{ children: ReactNode }>): ReactElement {\n  return <div>{children}</div>;\n}\n
pass|子要素を取り出すヘルパー(#1549 の childrenOf の形)|src/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nexport function childrenOf(element: ReactElement): ReactNode {\n  return (element as ReactElement<{ children?: ReactNode }>).props.children;\n}\n
pass|子要素を取り出すヘルパーが、入れ子の関数の中で JSX を使う|src/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\ndeclare function register(render: () => ReactElement): void;\nexport function slotOf(element: ReactElement): ReactNode {\n  register(() => <div />);\n  return (element as ReactElement<{ children?: ReactNode }>).props.children;\n}\n
pass|子要素を取り出すヘルパーが、入れ子にコンポーネントを持つ|src/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nexport function childrenOf(element: ReactElement): ReactNode {\n  const Probe = (): ReactElement => <span />;\n  void Probe;\n  return (element as ReactElement<{ children?: ReactNode }>).props.children;\n}\n
pass|子要素を加工するヘルパーが、本体で JSX を返す|src/components/y/index.tsx|import { Children, isValidElement, type ReactNode } from "react";\nexport function firstChild(children: ReactNode): ReactNode {\n  return Children.toArray(children).find((c) => isValidElement(c)) ?? <></>;\n}\n
pass|子要素が無いときに JSX で埋めるヘルパー|src/components/y/index.tsx|import type { ReactNode } from "react";\nexport function orPlaceholder(node: ReactNode): ReactNode {\n  return node ?? <span />;\n}\n
pass|大文字のアロー関数のコンポーネントの中にある、子要素を取り出す小文字のヘルパー|src/features/x/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nexport const Y = (): ReactElement => {\n  const childrenOf = (e: ReactElement): ReactNode =>\n    (e as ReactElement<{ children?: ReactNode }>).props.children;\n  return <div>{childrenOf(<p />)}</div>;\n};\n
pass|名前空間オブジェクト(Parent.Child)の中の、子要素を取り出すヘルパー|src/features/x/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nexport const ContextMenu = {\n  childrenOf: (e: ReactElement): ReactNode =>\n    (e as ReactElement<{ children?: ReactNode }>).props.children,\n};\n
pass|関数型で注釈した変数に入れた、子要素を取り出すヘルパー|src/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nexport const childrenOf: (e: ReactElement) => ReactNode = (e) =>\n  (e as ReactElement<{ children?: ReactNode }>).props.children;\n
pass|型のメソッドとして書いた、子要素を取り出すヘルパー|src/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nexport type Traversal = Readonly<{ childrenOf(e: ReactElement): ReactNode }>;\n
pass|型のメソッドとして書いた、型引数付きの `ReactElement` から子要素を取り出すヘルパー|src/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nexport type T = Readonly<{ childrenOf(e: ReactElement<{ a: 1 }>): ReactNode }>;\n
pass|型のメソッドとして書いた、名前空間付きの `React.ReactElement` から子要素を取り出すヘルパー|src/components/y/index.tsx|import type * as React from "react";\nexport type T = Readonly<{ childrenOf(e: React.ReactElement): React.ReactNode }>;\n
pass|子要素を取り出すメソッドを持つオブジェクト型を引数に取るコンポーネント|src/features/x/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nexport function Y(traversal: { childrenOf(e: ReactElement): ReactNode }): ReactElement {\n  void traversal;\n  return <div />;\n}\n
pass|子要素を取り出すメソッドを持つオブジェクト型を引数に取る、型のメソッド|src/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nexport type T = Readonly<{ render(slots: { childrenOf(e: ReactElement): ReactNode }): ReactElement }>;\n
pass|子要素を取り出すメソッドを持つオブジェクト型を引数に取る呼び出しシグネチャ|src/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nexport type T = { (slots: { childrenOf(e: ReactElement): ReactNode }): ReactElement };\n
pass|`ReactNode` を引数の最上位に取る関数型(子要素を 1 つずつ加工するコールバック)|src/components/y/index.tsx|import type { ReactNode } from "react";\nexport type MapChild = (child: ReactNode, index: number) => ReactNode;\n
pass|子要素を取り出す関数型を返す関数型|src/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nexport type GetChildrenOf = () => (element: ReactElement) => ReactNode;\n
pass|子要素を取り出すメソッドを持つオブジェクト型を返す、型のメソッド|src/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nexport type T = Readonly<{ traversal(): { childrenOf(e: ReactElement): ReactNode } }>;\n
pass|子要素を取り出すメソッドを持つオブジェクト型を返す、大文字の関数|src/features/x/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nexport function Traversal(): { childrenOf(e: ReactElement): ReactNode } {\n  return { childrenOf: (e: ReactElement) => e };\n}\n
pass|呼び出しに包んで大文字の定数に入れた、子要素を受け渡すヘルパー|src/components/y/index.tsx|import type { ReactNode } from "react";\ndeclare function freeze<T>(value: T): T;\nexport const ChildPassThrough = freeze((child: ReactNode): ReactNode => child);\n
pass|大文字の定数の配列に入れた、子要素を受け渡すヘルパー|src/components/y/index.tsx|import type { ReactNode } from "react";\nexport const ChildFilters = [(child: ReactNode): ReactNode => child] as const;\n
pass|大文字の定数の配列に入れた、props の `ReactNode` を取り出す関数|src/components/y/index.tsx|import type { ReactNode } from "react";\nexport const TitlePickers = [(props: Readonly<{ title: ReactNode }>): ReactNode => props.title];\n
pass|戻り値のオブジェクトのプロパティに置いた `ReactNode`(#1549 の document-error-list の形)|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport function ops(): Readonly<{ headingExtra: ReactNode }> {\n  return { headingExtra: <span /> };\n}\n
pass|JSX を包んだ `Option` を返す関数の `Option<ReactNode>`|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\ntype Option<T> = { some: T } | { none: true };\nexport function note(): Option<ReactNode> {\n  return { some: <p /> };\n}\n
pass|JSX の配列を返す関数の `ReactNode` の配列|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport function rows(): readonly ReactNode[] {\n  return [<p key="a" />];\n}\n
pass|JSX を含むタプルを返す関数の `ReactNode` のタプル|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport function pair(): readonly [ReactNode, number] {\n  return [<p key="a" />, 1];\n}\n
pass|`ReactNode` を引数に取るコールバックの型|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport type Wrap = (node: ReactNode) => void;\n
pass|型引数の制約に置いた `ReactNode`|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport type Wrap = <T extends ReactNode>(node: T) => void;\n
pass|`ReactNode` を引数に取るコールバックを返す関数型|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport type Wrap = () => (node: ReactNode) => void;\n
pass|関数型が返すオブジェクトのプロパティの `ReactNode`|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport type Slots = () => { title: ReactNode };\n
pass|関数型が返す `Option` の中の `ReactNode`|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\ntype Option<T> = { some: T } | { none: true };\nexport type Note = () => Option<ReactNode>;\n
pass|関数型が返す配列の中の `ReactNode`|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport type Rows = () => readonly ReactNode[];\n
pass|関数型が返すタプルの中の `ReactNode`|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport type Pair = () => readonly [ReactNode, number];\n
pass|`null` との合併の `ReactElement` を返す描画コールバックの型|src/features/x/components/y/index.tsx|import type { ReactElement } from "react";\nexport type Render = (n: number) => ReactElement | null;\n
pass|`null` との合併の `ReactElement` を返す型のメソッド|src/features/x/components/y/index.tsx|import type { ReactElement } from "react";\nexport type Props = Readonly<{ renderRow(n: number): ReactElement | null }>;\n
pass|コンポーネントを受け取る props の型の `ComponentType`|src/features/x/components/y/index.tsx|import type { ComponentType } from "react";\nexport type Props = Readonly<{ icon: ComponentType<{ size: number }> }>;\n
pass|コンポーネントを受け取る props の型の `FC`|src/features/x/components/y/index.tsx|import type { FC } from "react";\nexport type Props = Readonly<{ icon: FC<{ size: number }> }>;\n
pass|型引数の中の `ComponentType`|src/features/x/components/y/index.tsx|import type { ComponentType } from "react";\nexport const icons = new Map<string, ComponentType>();\n
pass|変数の型注釈の型引数の中の `FC`|src/features/x/components/y/index.tsx|import type { FC } from "react";\nexport const icons: Readonly<Record<string, FC>> = {};\n
pass|宣言だけの `ComponentType` の変数|src/features/x/components/y/index.tsx|import type { ComponentType } from "react";\nexport declare const DefaultIcon: ComponentType;\n
pass|受け取ったコンポーネントを `ComponentType` の変数に入れて描く|src/features/x/components/y/index.tsx|import type { ComponentType, ReactElement } from "react";\ndeclare const DefaultIcon: ComponentType;\nexport function Y(props: Readonly<{ icon?: ComponentType }>): ReactElement {\n  const Icon: ComponentType = props.icon ?? DefaultIcon;\n  return <Icon />;\n}\n
pass|初期化子の無い `FC` の変数|src/features/x/components/y/index.tsx|import type { FC } from "react";\nexport let Current: FC;\n
pass|`FC` を引数に取るアロー関数のコンポーネント|src/features/x/components/y/index.tsx|import type { FC, ReactElement } from "react";\nexport const Wrap = (Icon: FC): ReactElement => <Icon />;\n
pass|`FC` を引数に取る関数式|src/features/x/components/y/index.tsx|import type { FC, ReactElement } from "react";\nexport const wrap = function (Icon: FC): ReactElement {\n  return <Icon />;\n};\n
miss|JSX を持たない関数の `ReactNode`(`null` だけを返すスタブ。意図した取りこぼし)|src/features/x/components/y/__tests__/setup.tsx|import type { ReactNode } from "react";\nexport function renderNothing(): ReactNode {\n  return null;\n}\n
miss|JSX を入れ子の関数の中にだけ持つ小文字の描画関数(アロー関数。意図した取りこぼし)|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport const renderList = (xs: readonly number[]): ReactNode =>\n  xs.map((x) => <li key={x} />);\n
miss|JSX を入れ子の関数の中にだけ持つ小文字の描画関数(関数宣言。意図した取りこぼし)|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport function renderList(xs: readonly number[]): ReactNode {\n  return xs.map((x) => <li key={x} />);\n}\n
miss|`ReactNode` を引数に取り JSX を返す小文字の描画関数(意図した取りこぼし)|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport const framed = (node: ReactNode): ReactNode => <div>{node}</div>;\n
miss|`ReactElement` を引数に取り JSX を返す大文字の関数(意図した取りこぼし)|src/features/x/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nexport function Wrap(child: ReactElement): ReactNode {\n  return <div>{child}</div>;\n}\n
miss|JSX の属性に直接書いた、JSX を持たない無名の描画コールバック(意図した取りこぼし)|src/features/x/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nimport { X } from "@/components/x";\nexport const Y = (): ReactElement => <X render={(): ReactNode => null} />;\n
miss|大文字の `Parent.Child` に直接書いた、JSX を持たない関数(意図した取りこぼし)|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport const Parts = { Empty: (): ReactNode => null };\n
miss|`Object.assign` で足した `Parent.Child` の、JSX を持たない関数(意図した取りこぼし)|src/features/x/components/y/index.tsx|import type { ReactElement, ReactNode } from "react";\nconst Root = (): ReactElement => <div />;\nexport const Menu = Object.assign(Root, { Empty: (): ReactNode => null });\n
miss|呼び出しに包んで `FC` で注釈した定義(意図した取りこぼし)|src/features/x/components/y/index.tsx|import type { FC } from "react";\ndeclare function memo<T>(component: T): T;\nexport const Y: FC = memo(() => {\n  const body = () => <div />;\n  return body();\n});\n
miss|大文字の `Parent.Child` に置いた、`ReactNode` を引数に取り JSX を返す関数(意図した取りこぼし)|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport const Parts = { Row: (n: ReactNode): ReactNode => <div>{n}</div> };\n
miss|既定値のアロー関数の引数に `ReactNode` を書いた描画関数(意図した取りこぼし)|src/features/x/components/y/index.tsx|import type { ReactNode } from "react";\nexport function renderRow(wrap = (n: ReactNode) => n): ReactNode {\n  void wrap;\n  return <p />;\n}\n
miss|括弧で包んだ初期化子を `FC` で注釈した定義(意図した取りこぼし)|src/features/x/components/y/index.tsx|import type { FC } from "react";\nexport const Y: FC = (() => <div />);\n
miss|注釈 `FC` または `undefined` に関数を代入した定義(意図した取りこぼし)|src/features/x/components/y/index.tsx|import type { FC } from "react";\nexport const Y: FC | undefined = () => <div />;\n
miss|注釈 `FC<{ a: 1 }>` または `undefined` に関数を代入した定義(意図した取りこぼし)|src/features/x/components/y/index.tsx|import type { FC } from "react";\nexport const Y: FC<{ a: 1 }> | undefined = () => <div />;\n
miss|注釈 `FC` または `Array<number>` に関数を代入した定義(意図した取りこぼし)|src/features/x/components/y/index.tsx|import type { FC } from "react";\nexport const Y: FC | Array<number> = () => <div />;\n
miss|`ReactNode` を別名で import した注釈(意図した取りこぼし)|src/features/x/components/y/index.tsx|import type { ReactNode as N } from "react";\nexport function Y(): N {\n  return "text";\n}\n
CASES
report_cases_ran CASES "$cases_before"

# プラグインを 1 本だけ登録して `src` 全体を lint した時間が、何にも当たらない基準プラグインの何倍かを見る。
#
# **時間を見るのは、走査の組み方の誤りも「黙って」現れるから。** 判定表の deny / pass はそろったまま、
# 全関数に子孫探索を掛けた `react-node-return.grit` が `src` 全体の lint を 1 秒台から 16 秒台へ延ばした
# （#1549 の PR に bot が性能の指摘を残した形）。
# 秒数ではなく基準との比で決めるのは、Biome が GritQL を読み込む固定費（1 本で約 1.2 秒）が機械ごとに
# 違うため。誤った形は基準の 13 倍、直した形は 1.1 倍以内だったので、上限は 3 倍に置く。
# 揺れを拾わないよう、各計測は 2 回走らせた短いほうを使う。
cost_limit=3
cost_reference="$work/biome-plugins/cost-reference.grit"
printf '%s\n' 'language js' '' '`__biome_plugin_cost_reference__` as $hit where {' \
  '  register_diagnostic(span=$hit, message="基準")' '}' >"$cost_reference"
rm -rf "${work:?}/src"
(cd "$repo_root" && git ls-files -z src | xargs -0 cp --parents -t "$work")

# 指定したプラグイン 1 本だけを登録して `src` 全体を lint し、2 回のうち短いほうのミリ秒を出す。
#
# $1 プラグインのパス（`biome.json` の `plugins` の綴り）
lint_millis() {
  local plugin="$1" run start elapsed best=999999999
  jq --arg plugin "$plugin" '.plugins = [$plugin]' "$repo_root/biome.harness.json" >"$work/biome.json"
  for run in 1 2; do
    start="$(date +%s%N)"
    (cd "$work" && "$biome_bin" lint --max-diagnostics=none src >/dev/null 2>&1)
    elapsed=$((($(date +%s%N) - start) / 1000000))
    if [ "$elapsed" -lt "$best" ]; then best="$elapsed"; fi
  done
  echo "$best"
}

reference_millis="$(lint_millis ./biome-plugins/cost-reference.grit)"
cases_before=$cases_reported
for plugin in $(jq -r '.plugins[]' "$repo_root/biome.harness.json"); do
  plugin_millis="$(lint_millis "$plugin")"
  cost_verdict="deny"
  if [ "$plugin_millis" -le $((reference_millis * cost_limit)) ]; then cost_verdict="pass"; fi
  report pass "$cost_verdict" "$plugin 単独の src 全体の lint が基準の ${cost_limit} 倍以内（${plugin_millis} ms / 基準 ${reference_millis} ms）"
done
report_cases_ran plugin "$cases_before"

exit "$cases_failed"
