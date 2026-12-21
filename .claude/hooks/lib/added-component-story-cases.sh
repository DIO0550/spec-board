#!/usr/bin/env bash
#
# 足した部品のストーリーの検査の判定表。`added-component-story-violations.py` へ一時リポジトリを流し、
# どの種別で報告されるか・検査できないときに止まるかが期待どおりかを 1 コマンドで確かめる。
#
# 使い方: bash .claude/hooks/lib/added-component-story-cases.sh
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# **一時リポジトリを組むのは、検出器が base と HEAD の差分と HEAD の木で判定するため。** 土台の
# ブランチ `trunk` に既存の部品を置き、そこから分けた `topic` でケースの操作をしてから、`topic` で
# 検出器を走らせる。リポジトリには `diff.renames=false` を設定する。検出器が `-M` を渡し忘れると、
# 移動が消したものと足したものに分かれ、移しただけの部品を足したと読む。
# `diff.renameLimit` は `config:` を置いたケースだけ 1 にする。検出器が `-l0` を渡し忘れると、中身を
# 変えた移動が 2 つ以上あるときに組まれず、移しただけの部品を足したと読む。
#
# 表は `期待|ケース名|base|操作|出力に含む綴り` の 1 行 1 ケース。base は検出器に渡す引数で、`-` なら
# 引数を省く。操作は空白区切りで、上から順に行う（`-` なら何もしない）。
#
# | 操作 | すること |
# | --- | --- |
# | `put:<パス>=<中身>` | 作業ツリーへ書く（コミットはしない） |
# | `cp:<元>=<先>` | ファイルを写す（元は残す） |
# | `mv:<元>=<先>` | `git mv` |
# | `rm:<パス>` | `git rm -r` |
# | `addline:<パス>` | ファイルの末尾へ 1 行足す |
# | `commit` | 作業ツリーをすべてコミットする |
# | `trunk-rm:<パス>` | 分岐の後で、`trunk` 側から消してコミットする |
# | `orphan:<名前>` | 履歴を共有しないブランチを作る |
# | `origin-main` | `refs/remotes/origin/main` を `trunk` に向ける |
# | `config:<キー>=<値>` | 一時リポジトリの git の設定を足す |
# | `corrupt:<ref>:<パス>` | `<ref>` の木にあるそのパスの blob を `.git/objects` から消す（`trunk` なら base 側、`topic` なら HEAD 側） |
#
# 中身の綴りは `render_body` が持つ。期待は次のとおり。
#
# | 期待 | 意味 |
# | --- | --- |
# | `pass` | 報告しない（exit 0） |
# | `missing` / `dangling` | その種別で報告する。2 つ以上の種別は報告順に `+` で繋ぐ |
# | `unchecked` | 報告の行を出さずに exit 2 で終わる |
# | `contains` | 出力に、出力に含む綴りの欄（`;` 区切り）がすべて出る |
# | `miss` | **意図した取りこぼし。** 止めるべきに見えるが通る（検出器の docstring） |
#
# 検出器の終了コードと報告の見出しが食い違ったら `broken`。
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
detector="$lib_dir/added-component-story-violations.py"

# 外側のリポジトリを指す git の環境変数を落とす。立ったまま一時ディレクトリで `git init` すると
# 本物のリポジトリが re-init され、以降の `git add` が本物のインデックスを触る。
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
repo="$work/repo"

# 判定の読み取りと報告は判定表どうしで共有する（`cases_failed` / `decide` / `report`）。
source "$lib_dir/cases-report.sh"

# 一時リポジトリの中で git を呼ぶ。CI のランナーには既定の user.email が無いので `-c` で毎回渡す
# （手元は global の設定で通ってしまい、CI だけが落ちる）。
git_in() {
  git -C "$repo" -c user.email=cases@example.com -c user.name=cases "$@"
}

# 部品の doc の中身を出す。
#
# $1 中身の綴り（`render_body` の部品の綴りから `story` を除いたもの）
doc_lines() {
  local reason=" 画面に出ない部品のため"
  case "$1" in
    plain) printf ' * 判定表の部品。\n' ;;
    none) printf ' * 判定表の部品。\n *\n * @story-none%s\n' "$reason" ;;
    none-empty) printf ' * 判定表の部品。\n *\n * @story-none\n' ;;
    none-foo) printf ' * 判定表の部品。\n *\n * @story-none-foo%s\n' "$reason" ;;
    shown:*) printf ' * 判定表の部品。\n *\n * @story-shown-in %s\n' "${1#shown:}" ;;
    shown-desc:*) printf ' * 判定表の部品。\n *\n * @story-shown-in %s の画面の中で描かれる\n' "${1#shown-desc:}" ;;
    shown2:*)
      printf ' * 判定表の部品。\n *\n * @story-shown-in %s\n * @story-shown-in %s\n' \
        "$(cut -d , -f 1 <<<"${1#shown2:}")" "$(cut -d , -f 2 <<<"${1#shown2:}")" ;;
    none-shown:*)
      printf ' * 判定表の部品。\n *\n * @story-none%s\n * @story-shown-in %s\n' "$reason" "${1#none-shown:}" ;;
  esac
}

# 中身の綴りから、ファイルの中身を出す。
#
# `story` はストーリー、`similar-old` / `similar-new` は 40 行の部品（後者は前者の 15 行を書き換えたもの。
# 消して足すと git が移動と組む近さ）。`none-inline-empty` / `shown-inline:<パス>` は 1 行の doc、
# `none-after-empty` は空の `/**/` の後ろの `/* */` に、
# `none-line` / `none-block` は doc の手前の `//` と `/* */` に印を書いた部品。他は `doc_lines` の doc を
# 持つ部品。
#
# $1 中身の綴り
render_body() {
  local body="$1" doc
  case "$body" in
    story) printf 'export default {};\n'; return 0 ;;
    similar-old) similar_body 0; return 0 ;;
    similar-new) similar_body 15; return 0 ;;
    none-inline-empty) doc='/** @story-none */' ;;
    shown-inline:*) doc="/** @story-shown-in ${body#shown-inline:} */" ;;
    none-line) doc="$(printf '// @story-none 画面に出ない部品のため\n/**\n%s\n */' "$(doc_lines plain)")" ;;
    none-block) doc="$(printf '/* @story-none 画面に出ない部品のため */\n/**\n%s\n */' "$(doc_lines plain)")" ;;
    none-after-empty) doc="$(printf '/**/\n/* @story-none 画面に出ない部品のため */')" ;;
    *) doc="$(printf '/**\n%s\n */' "$(doc_lines "$body")")" ;;
  esac
  printf '%s\nexport function Probe() {\n  return null;\n}\n' "$doc"
}

# 40 行の部品を出す。
#
# $1 書き換える行の数（先頭の値の行から数える）
similar_body() {
  local changed="$1" index
  printf '/**\n * 判定表の部品。\n */\nexport function Similar() {\n'
  for index in $(seq 1 34); do
    if [ "$index" -le "$changed" ]; then
      printf '  const replaced%s = "%s";\n' "$index" "$index"
      continue
    fi
    printf '  const value%s = %s;\n' "$index" "$index"
  done
  printf '  return null;\n}\n'
}

# 作業ツリーへファイルを書く。
#
# $1 `<パス>=<中身の綴り>`
put_file() {
  local path="${1%%=*}"
  mkdir -p "$repo/$(dirname "$path")"
  render_body "${1#*=}" >"$repo/$path"
}

# 作業ツリーをすべてコミットする。
#
# $1 コミットのメッセージ
commit_all() {
  git_in add -A
  git_in commit -q --allow-empty -m "$1"
}

# 土台のブランチ `trunk` を組み、そこから分けた `topic` へ移る。
#
# 置くのは、ストーリーの無い部品 `old-bare`・ストーリーを 2 本持つ部品 `old-shown`・40 行の部品
# `old-similar`・feature の中のストーリーの無い部品 `old-pane`・components の中の部品でないモジュール
# `old-util`（`index.ts`）・components の外のモジュール `src/app/old-module`。
build_trunk() {
  rm -rf "$repo"
  git init -q -b trunk "$repo"
  git_in config diff.renames false
  put_file src/components/old-bare/index.tsx=plain
  put_file src/components/old-shown/index.tsx=plain
  put_file src/components/old-shown/index.stories.tsx=story
  put_file src/components/old-shown/variants.stories.tsx=story
  put_file src/components/old-similar/index.tsx=similar-old
  put_file src/features/editor/components/old-pane/index.tsx=plain
  put_file src/components/old-util/index.ts=plain
  put_file src/app/old-module/index.tsx=plain
  commit_all trunk
  git_in checkout -q -b topic
}

# 分岐の後で `trunk` 側を進め、`topic` へ戻る。
#
# $1 `trunk` から消すパス
remove_on_trunk() {
  git_in checkout -q trunk
  git_in rm -rq "$1"
  commit_all trunk-advanced
  git_in checkout -q topic
}

# 履歴を共有しないブランチを作り、`topic` へ戻る。orphan からは `checkout -` で戻れないので名前で戻る。
#
# $1 ブランチの名前
create_orphan() {
  git_in checkout -q --orphan "$1"
  git_in rm -rqf .
  commit_all "$1"
  git_in checkout -q topic
}

# `.git/objects` から blob を 1 つ消す。判定表のリポジトリは gc しないので、blob は loose のまま置かれている。
#
# $1 `<ref>:<パス>`（`git rev-parse` に渡す綴り）
remove_blob() {
  local oid
  oid="$(git_in rev-parse "$1")"
  rm "$repo/.git/objects/${oid:0:2}/${oid:2}"
}

# 操作を 1 つ行う。
#
# $1 操作（`verb:引数`）
apply_operation() {
  local verb="${1%%:*}" arg="${1#*:}"
  case "$verb" in
    put) put_file "$arg" ;;
    cp) mkdir -p "$repo/$(dirname "${arg#*=}")"
        cp "$repo/${arg%%=*}" "$repo/${arg#*=}" ;;
    mv) mkdir -p "$repo/$(dirname "${arg#*=}")"
        git_in mv "${arg%%=*}" "${arg#*=}" ;;
    rm) git_in rm -rq "$arg" ;;
    addline) printf 'export const extra = 1;\n' >>"$repo/$arg" ;;
    commit) commit_all topic ;;
    trunk-rm) remove_on_trunk "$arg" ;;
    orphan) create_orphan "$arg" ;;
    origin-main) git_in update-ref refs/remotes/origin/main trunk ;;
    config) git_in config "${arg%%=*}" "${arg#*=}" ;;
    corrupt) remove_blob "$arg" ;;
    *) echo "判定表: 知らない操作 $1" >&2; return 1 ;;
  esac
}

# 検出器を 1 度走らせ、`decide` が deny と読んだときだけ、報告された種別を報告順に `+` で繋いで返す。
# 種別は接頭辞 `component-story-` を落とし、2 件以上なら `*件数` を付ける。
#
# 見出しを出さずに exit 2 で終わったら `unchecked`。`broken` になるのは、それ以外で `decide` が broken と
# 読んだときと、種別として読めない見出しがあるとき。
#
# $1 検出器に渡す base（`-` なら引数を省く）
verdict() {
  local base="$1" output status decision kinds headings heading='^\['
  local args=()
  [ "$base" = "-" ] || args=("$base")
  output="$(cd "$repo" && python3 "$detector" "${args[@]}")" && status=0 || status=$?
  if [ "$status" = 2 ] && ! grep -qE "$heading" <<<"$output"; then
    echo "unchecked"
    return 0
  fi
  decision="$(decide "$output" "$status" "$heading")"
  [ "$decision" = "deny" ] || { echo "$decision"; return 0; }
  headings="$(printf '%s\n' "$output" | grep -cE "$heading")"
  kinds="$(printf '%s\n' "$output" \
    | sed -nE 's/^\[component-story-([a-z]+)\] ([0-9]+) 件$/\1*\2/p' \
    | sed 's/\*1$//')"
  if [ "$headings" != "$(printf '%s' "$kinds" | grep -c .)" ]; then
    echo "broken"
    return 0
  fi
  printf '%s\n' "$kinds" | paste -sd '+' -
}

# 検出器を 1 度走らせ、出力に綴りがすべて出れば `contains`、1 つでも欠ければ `absent` を返す。
#
# $1 検出器に渡す base（`-` なら引数を省く）
# $2 出力に含む綴り（`;` 区切り）
contains_verdict() {
  local base="$1" texts="$2" output text
  local args=()
  [ "$base" = "-" ] || args=("$base")
  output="$(cd "$repo" && python3 "$detector" "${args[@]}")"
  while IFS= read -r text; do
    grep -qF -- "$text" <<<"$output" || { echo "absent"; return 0; }
  done <<<"$(tr ';' '\n' <<<"$texts")"
  echo "contains"
}

# 期待の欄に出てくる種別を、検出器の綴りで 1 行ずつ並べる（件数の綴りと、種別でない期待は落とす）。
#
# $1 表の期待の欄を改行で並べたもの
kinds_in() {
  printf '%s\n' "$1" | tr '+' '\n' | sed 's/\*[0-9]*$//' | grep -xE 'missing|dangling' \
    | sed 's/^/component-story-/' | sort -u
}

cases="$(cat <<'CASES'
pass|ブランチで何も足さなければ、ストーリーの無い既存のコンポーネントがあっても通す|trunk|-|
missing|新しく足したコンポーネントのフォルダに、ストーリーも印も無ければ止める|trunk|put:src/components/new-pane/index.tsx=plain commit|
pass|新しく足したコンポーネントのフォルダに index.stories.tsx があれば通す|trunk|put:src/components/new-pane/index.tsx=plain put:src/components/new-pane/index.stories.tsx=story commit|
pass|ストーリーの名前が `<名前>.stories.tsx` でも通す|trunk|put:src/components/new-pane/index.tsx=plain put:src/components/new-pane/new-pane.stories.tsx=story commit|
pass|ストーリーが .stories.ts でも通す|trunk|put:src/components/new-pane/index.tsx=plain put:src/components/new-pane/index.stories.ts=story commit|
pass|components の外に足した index.tsx は見ない|trunk|put:src/app/new-module/index.tsx=plain commit|
pass|components の中でも index.ts は見ない|trunk|put:src/components/new-util/index.ts=plain commit|
pass|既存のコンポーネントを書き換えても、ストーリーの有無を問わない|trunk|addline:src/components/old-bare/index.tsx commit|
missing|子 feature の components に足したコンポーネントも見る|trunk|put:src/features/editor/features/canvas/components/new-pane/index.tsx=plain commit|
missing|既存のコンポーネントの中に入れ子で足したモジュールは、親のフォルダのストーリーでは通さない|trunk|put:src/components/old-shown/inner/index.tsx=plain commit|
missing|新しいコンポーネントの子フォルダにあるストーリーでは通さない|trunk|put:src/components/new-pane/index.tsx=plain put:src/components/new-pane/parts/index.stories.tsx=story commit|
missing|新しいコンポーネントの `__stories__/` にあるストーリーでは通さない|trunk|put:src/components/new-pane/index.tsx=plain put:src/components/new-pane/__stories__/index.stories.tsx=story commit|
missing|ストーリーを作業ツリーに置いただけでコミットしていなければ止める|trunk|put:src/components/new-pane/index.tsx=plain commit put:src/components/new-pane/index.stories.tsx=story|
missing|既存のコンポーネントを残したまま、中身を写して別名で足すと、足したと読む|trunk|cp:src/components/old-bare/index.tsx=src/components/copied-bare/index.tsx commit|
pass|doc に @story-none と理由があれば通す|trunk|put:src/components/new-pane/index.tsx=none commit|
missing|複数行の doc の @story-none に理由が無ければ、印と読まずに止める|trunk|put:src/components/new-pane/index.tsx=none-empty commit|
missing|1 行の doc の `/** @story-none */` は理由が無いので印と読まない|trunk|put:src/components/new-pane/index.tsx=none-inline-empty commit|
missing|行コメント（//）に書いた印は読まない|trunk|put:src/components/new-pane/index.tsx=none-line commit|
missing|JSDoc でない `/* */` の中に書いた印は読まない|trunk|put:src/components/new-pane/index.tsx=none-block commit|
missing|印を作業ツリーで書いただけでコミットしていなければ止める|trunk|put:src/components/new-pane/index.tsx=plain commit put:src/components/new-pane/index.tsx=none|
pass|@story-shown-in が HEAD にあるストーリーのファイルを指せば通す|trunk|put:src/components/new-pane/index.tsx=shown:src/components/old-shown/index.stories.tsx commit|
pass|1 行の doc に書いた @story-shown-in も読む|trunk|put:src/components/new-pane/index.tsx=shown-inline:src/components/old-shown/index.stories.tsx commit|
pass|@story-shown-in のパスの後ろに説明を続けても、パスだけを読む|trunk|put:src/components/new-pane/index.tsx=shown-desc:src/components/old-shown/index.stories.tsx commit|
pass|@story-shown-in を 2 つ書き、両方の先があれば通す|trunk|put:src/components/new-pane/index.tsx=shown2:src/components/old-shown/index.stories.tsx,src/components/old-shown/variants.stories.tsx commit|
pass|@story-none と、先のある @story-shown-in を両方書けば通す|trunk|put:src/components/new-pane/index.tsx=none-shown:src/components/old-shown/index.stories.tsx commit|
dangling|@story-shown-in が実在しないファイルを指せば止める|trunk|put:src/components/new-pane/index.tsx=shown:src/components/old-shown/absent.stories.tsx commit|
dangling|@story-shown-in がストーリーでないファイルを指せば止める|trunk|put:src/components/new-pane/index.tsx=shown:src/components/old-shown/index.tsx commit|
dangling|@story-shown-in のパスを src/ から書かなければ止める|trunk|put:src/components/new-pane/index.tsx=shown:components/old-shown/index.stories.tsx commit|
dangling|@story-shown-in の先が作業ツリーにしか無ければ止める|trunk|put:src/components/new-pane/index.tsx=shown:src/components/host/index.stories.tsx commit put:src/components/host/index.stories.tsx=story|
dangling|@story-none と、先の無い @story-shown-in を両方書けば止める|trunk|put:src/components/new-pane/index.tsx=none-shown:src/components/old-shown/absent.stories.tsx commit|
dangling|@story-shown-in を 2 つ書き、片方の先が無ければ止める|trunk|put:src/components/new-pane/index.tsx=shown2:src/components/old-shown/index.stories.tsx,src/components/old-shown/absent.stories.tsx commit|
miss|@story-shown-in の先がコンポーネントを写していなくても通る（意図した取りこぼし）|trunk|put:src/components/new-pane/index.tsx=shown:src/components/old-shown/variants.stories.tsx commit|
pass|ストーリーの無い既存のコンポーネントを、フォルダ名を変えずに別の components へ移しただけなら通す（中身を 1 行足しても）|trunk|mv:src/components/old-bare=src/features/editor/components/old-bare addline:src/features/editor/components/old-bare/index.tsx commit|
pass|ストーリーの無い既存のコンポーネントのフォルダ名を変えても、移動と読んで通す|trunk|mv:src/components/old-bare=src/components/renamed-bare commit|
miss|ストーリーの無い既存のコンポーネントを消し、似た中身の別名の部品を足すと、移動と読んで通る（意図した取りこぼし）|trunk|rm:src/components/old-similar put:src/components/new-similar/index.tsx=similar-new commit|
missing|components の外の既存モジュールを components へ移すと、足したと読む|trunk|mv:src/app/old-module=src/components/old-module commit|
pass|分岐の後で base が消した既存のコンポーネントは、ブランチに残っていても足したと読まない|trunk|trunk-rm:src/components/old-bare|
missing+dangling|印の無いものと印の先が無いものを同時に足すと、missing、dangling の順で報告する|trunk|put:src/components/new-pane/index.tsx=plain put:src/components/a-card/index.tsx=shown:src/components/old-shown/absent.stories.tsx commit|
missing|引数を省くと origin/main を base に比べる|-|origin-main put:src/components/new-pane/index.tsx=plain commit|
unchecked|共通の祖先が無い base なら、違反なしにせず「検査できない」で止める|unrelated|orphan:unrelated put:src/components/new-pane/index.tsx=plain commit|
unchecked|引数を省き、origin/main が無ければ「検査できない」で止める|-|put:src/components/new-pane/index.tsx=plain commit|
contains|検査できないときは、理由（共通の祖先）と直し方（git fetch）を出す|unrelated|orphan:unrelated put:src/components/new-pane/index.tsx=plain commit|共通の祖先;git fetch
contains|違反の行に、コンポーネントのパスと直し方（@story-none）が出る|trunk|put:src/components/new-pane/index.tsx=plain commit|src/components/new-pane;@story-none
missing|components の中の index.ts を index.tsx に変えると、足したと読む|trunk|mv:src/components/old-util/index.ts=src/components/old-util/index.tsx commit|
missing|`@story-none-foo` のような綴りは印と読まない|trunk|put:src/components/new-pane/index.tsx=none-foo commit|
pass|diff.renameLimit=1 でも、ストーリーの無い既存のコンポーネント 2 つを移して 1 行ずつ足せば、移動と読んで通す|trunk|config:diff.renameLimit=1 mv:src/components/old-bare=src/features/editor/components/old-bare addline:src/features/editor/components/old-bare/index.tsx mv:src/features/editor/components/old-pane=src/components/old-pane addline:src/components/old-pane/index.tsx commit|
unchecked|git diff が失敗したら、違反なしにせず「検査できない」で止める|trunk|mv:src/components/old-similar=src/components/renamed-similar addline:src/components/renamed-similar/index.tsx put:src/components/new-pane/index.tsx=plain commit corrupt:trunk:src/components/old-similar/index.tsx|
unchecked|足したコンポーネントの git show が失敗したら、違反なしにせず「検査できない」で止める|trunk|put:src/components/new-pane/index.tsx=none-empty commit corrupt:topic:src/components/new-pane/index.tsx|
missing|既存のコンポーネントを書き換えつつ中身を写して別名で足しても、足したと読む|trunk|cp:src/components/old-bare/index.tsx=src/components/copied-bare/index.tsx addline:src/components/old-bare/index.tsx commit|
pass|src/ の外の components に足した index.tsx は見ない|trunk|put:docs/components/x/index.tsx=plain commit|
pass|フォルダ直下にストーリーがあれば、先の無い @story-shown-in は読まない|trunk|put:src/components/new-pane/index.tsx=shown:src/components/old-shown/absent.stories.tsx put:src/components/new-pane/index.stories.tsx=story commit|
contains|dangling の行に、先の無いパスが出る|trunk|put:src/components/new-pane/index.tsx=shown:src/components/old-shown/absent.stories.tsx commit|src/components/new-pane;src/components/old-shown/absent.stories.tsx
contains|base の ref が無くて検査できないときは、git のエラーの 1 行目を添える|-|put:src/components/new-pane/index.tsx=plain commit|git のエラー: fatal
missing|空の `/**/` は doc と読まず、後ろの `/* */` に書いた印も読まない|trunk|put:src/components/new-pane/index.tsx=none-after-empty commit|
CASES
)"

cases_before=$cases_reported
while IFS='|' read -r expected label base operations texts; do
  # here-string は変数が空でも空行を 1 行渡す。読み飛ばさないと表が空でも report_cases_ran は ok を出す。
  [ -n "$label" ] || continue
  build_trunk
  if [ "$operations" != "-" ]; then
    for operation in $operations; do
      apply_operation "$operation"
    done
  fi
  if [ "$expected" = "contains" ]; then
    report "$expected" "$(contains_verdict "$base" "$texts")" "$label"
    continue
  fi
  report "$expected" "$(normalize_miss "$expected" "$(verdict "$base")")" "$label"
done <<<"$cases"
report_cases_ran cases "$cases_before"

covered_kinds="$(kinds_in "$(printf '%s\n' "$cases" | cut -d '|' -f 1)")"
report_documented_kinds "$detector"
report_covered_kinds "$detector" "$covered_kinds"

exit "$cases_failed"
