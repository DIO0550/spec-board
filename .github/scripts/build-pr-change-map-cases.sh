#!/usr/bin/env bash
#
# 変更の地図の判定表。一時リポジトリに PR の形の履歴を組んで `build-pr-change-map.py` を走らせ、
# 出てきた JSON が期待どおりかを 1 コマンドで確かめる。
#
# 使い方: bash .github/scripts/build-pr-change-map-cases.sh
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# **テスト名の増減は、同じテストが「削除 + 追加」に化けないことを見るケースが要。**
# テストファイルの rename と、名前を変えずに中身だけ変えたテストがそれに当たる。差分の行から
# テスト名を拾う実装へ戻すと、この 2 つが落ちる。
#
# base 側にも PR の分岐後のコミットを置く。地図の起点が merge-base でなく base の先端になると、
# base 側で変わったファイルが PR の変更として出てくる。
#
# 表は `ケース名|JSON(変数 m)に対する Python の表明` の 1 行 1 ケース。表明が成り立てば ok。表明では
# `line_at(コミット, パス, n)`(そのコミットのファイルの n 行目)が使える。
set -uo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
builder="$scripts_dir/build-pr-change-map.py"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# 外側のリポジトリを指す git の環境変数を落とす(立ったまま一時ディレクトリで git を使うと、
# 本物のリポジトリを触る)。
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

source "$scripts_dir/../../.claude/hooks/lib/cases-report.sh"

repo="$work/repo"
git init --quiet -b main "$repo"
cd "$repo" || exit 1
git config user.name cases
git config user.email cases@example.com

put() {
  mkdir -p "$(dirname "$1")"
  printf '%s\n' "$2" > "$1"
}

# 埋め込みの開いた行(hunkOpeningLines)を見るファイル(docs/embedded/)を書く。中身は Python の文字列で書く(理由は
# `pr-explain-core-cases.sh` の冒頭)。
# $1 base(分岐前に置く中身)か second(second のコミットで変えた後の中身)
put_embedded() {
  python3 - "$1" <<'PY'
import os, sys
stage = sys.argv[1]
os.makedirs("docs/embedded", exist_ok=True)
js_lines = [f"const v{n} = {n};" for n in range(1, 27)]
paragraphs = [f"<p>{n}</p>" for n in range(1, 21)]
page = ["<p>top</p>", "<script>", *js_lines, "</script>", *paragraphs]
mid = [f"<p>{n}</p>" for n in range(1, 31)]
sh = ["cat <<'JS'", *[f"const v{n} = {n};" for n in range(1, 21)], "JS"]
# second で .txt から .sh へ rename するファイル。
txt = ["cat <<'JS'", *[f"const w{n} = {n};" for n in range(1, 21)], "JS"]
def group(n, changed):
    bumped = 3 if changed else None  # 値を変える行
    return ["cat <<'PY'", *[f"x{n}_{k} = {k + 100 if k == bumped else k}" for k in range(1, 7)], "PY"]
many = lambda changed: [line for n in range(1, 401) for line in group(n, changed)]
if stage == "base":
    files = {"page.html": page, "mid.html": mid, "old.sh": sh, "script.txt": txt, "many.sh": many(False)}
else:
    files = {
        "page.html": [line + " // changed" if index in (9, 44) else line for index, line in enumerate(page)],
        "mid.html": [mid[0], '<script type="module">', *[line.replace("<p>20</p>", "<p>twenty</p>") for line in mid[1:]]],
        "new.sh": [line.replace("= 14;", "= 140;") for line in sh],
        "script.sh": [line.replace("= 10;", "= 100;") for line in txt],
        "many.sh": many(True),
        "added.html": ["<script>", "const a = 1;", "</script>"],
    }
for name, lines in files.items():
    open(f"docs/embedded/{name}", "w", encoding="utf-8").write("\n".join(lines) + "\n")
PY
}

# 作者と commit の日時を揃えて commit する。コミットの並びを日時で決めるため。
# $1 日時(ISO 8601)、残りは git commit へ渡す
commit_at() {
  local when="$1"
  shift
  GIT_AUTHOR_DATE="$when" GIT_COMMITTER_DATE="$when" git commit --quiet "$@"
}

put src/domains/dcmp/node/index.ts 'export const Node = {};'
put src/features/editor/features/tokens/__tests__/token.normal.test.ts "test(\"既存のテスト\", () => {});
it('消すテスト', () => {});"
put src/utils/__tests__/Moved.normal.test.ts 'test("動かすだけのテスト", () => {});'
put src/utils/__tests__/Body.normal.test.ts 'import { Body } from "../Body";
test("中身だけ変えるテスト", () => { expect(1).toBe(1); });'
put src/utils/__tests__/Gone.normal.test.ts 'import { Body } from "../Body";
test("ファイルごと消えるテスト", () => {});'
put docs/base-only.md 'base'
# PR では変えないファイル。依存の端に出るものだけが文脈ファイルとして層に入る。Body.ts は Body のテストの
# 対象(src/utils は index を置かないフォルダ)、Quiet.ts は変えていない reader からしか使われない。
put src/utils/Body.ts 'export const Body = 1;'
put src/utils/Quiet.ts 'export const Quiet = 1;'
put src/services/reader/index.ts 'import { Node } from "@/domains/dcmp/node";
import { Quiet } from "@/utils/Quiet";'
put docs/guide.md 'guide'
put .github/scripts/before-move.sh 'cat docs/guide.md'
# ハブ。PR で Hub.ts を変えると、import している変えていない 5 本がすべて依存の端に出る。
put src/utils/Hub.ts 'export const Hub = 1;'
for user in 1 2 3 4 5; do
  put "src/services/hub-user-$user/index.ts" 'import { Hub } from "@/utils/Hub";'
done
# PR で rename する Old.ts と、それを使う rename-user(PR で import を新しいパスへ直す)。
put src/utils/Old.ts 'export const Old = 1;'
put src/services/rename-user/index.ts 'import { Old } from "@/utils/Old";'
# PR で依存をやめる dropper と、その依存の端にしか出ない変えていない Dropped.ts。
put src/utils/Dropped.ts 'export const Dropped = 1;'
put src/services/dropper/index.ts 'import { Dropped } from "@/utils/Dropped";'
put_embedded base
git add -A && commit_at 2026-01-01T00:00:00+00:00 -m base
fork="$(git rev-parse HEAD)"

git checkout --quiet -b pr
put src/domains/dcmp/node/index.ts 'export const Node = { changed: true };'
put src/features/editor/features/tokens/__tests__/token.normal.test.ts "test(\"既存のテスト\", () => {});
test(\"足したテスト\", () => {});
test.each([
  [1, 2],
])(
  \"表で回すテスト %i\",
  (a) => {},
);"
seq 1 10 | sed 's/^/line /' > docs/story-before.txt
# 作者と作者の日時を、commit した人と日時から変えておく(どちらを載せたかが分かるように)。
git add -A && GIT_AUTHOR_DATE=2026-01-02T03:04:05+09:00 GIT_COMMITTER_DATE=2026-01-02T12:00:00+00:00 \
  git commit --quiet --author "書いた人 <writer@example.com>" -m first -m "$(printf '本文の 1 行目\n本文の 2 行目')"
first="$(git rev-parse HEAD)"
# PR 側の枝。あとで PR のブランチへマージする。base を取り込むと merge-base が base の先端へ動くので、
# マージは PR 側の枝から作る。
git checkout --quiet -b side
put docs/side.txt 'side'
git add -A && commit_at 2026-01-03T00:00:00+00:00 -m side
side="$(git rev-parse HEAD)"
git checkout --quiet pr
git mv src/utils/__tests__/Moved.normal.test.ts src/utils/__tests__/Renamed.normal.test.ts
git mv .github/scripts/before-move.sh .github/scripts/after-move.sh
git mv docs/story-before.txt docs/story-after.txt
git mv src/utils/Old.ts src/utils/New.ts
put src/services/rename-user/index.ts 'import { Old } from "@/utils/New";'
put src/services/dropper/index.ts 'export const Dropper = 1;'
seq 1 10 | sed 's/^/line /; s/^line 5$/line five/' > docs/story-after.txt
put src/utils/__tests__/Body.normal.test.ts 'test("中身だけ変えるテスト", () => { expect(2).toBe(2); });'
put src/utils/Hub.ts 'export const Hub = 2;'
seq 1 2500 | sed 's/^/line /' > docs/long.txt
: > docs/empty.txt
# テストの共有ヘルパー(テストファイルではない)。
put src/lib/x/__tests__/fake.ts 'export const fake = 1;'
put 'src/features/editor/components/日本語/index.tsx' 'export const A = 1;'
put .github/workflows/x.yml 'name: x'
put harness/case-law/x.md 'x'
put docs/x.md 'x'
put src-tauri/src/lib.rs 'fn main() {}'
put src/services/node-html/index.ts 'export const NodeHtml = {};'
printf '\x89PNG\x00\x01' > docs/x.png
git rm --quiet src/utils/__tests__/Gone.normal.test.ts
# テスト名ではない呼び出し(`split(` `.test(`)と、修飾付き・括弧入りの表を持つ新しいテストファイル。
put src/lib/x/__tests__/x.normal.test.ts "test(\"新しいファイルのテスト\", () => { \"a,b\".split(\",\"); /x/.test(\"y\"); });
test.skip(\"飛ばすテスト\", () => {});
test.each([[\"(\", 1]])(\"括弧入りの表 %s\", () => {});"
# 読む順を確かめるために、各層へ 1 件ずつ置く。components には本体・テスト・story を並べる。
put src/domains/unit/px/index.ts 'export const Px = {};'
put src/domains/session/doc/index.ts 'export const Doc = {};'
put src/lib/x/index.ts 'export const X = {};'
put src/types/T.ts 'export type T = 1;'
put src/components/button/index.tsx 'export const Button = 1;'
put src/components/button/__tests__/button.normal.test.tsx 'test("ボタンのテスト", () => {});'
put src/components/button/index.stories.tsx 'export default {};'
put src/hooks/use-x/index.ts 'export const useX = 1;'
put src/app/App.tsx 'export const App = 1;'
put src/main.tsx 'export {};'
put rules/x.md 'x'
put .claude/skills/x/SKILL.md 'x'
# 依存を確かめるファイル。TS の import(`@/` と相対)、Python の import、ワークフローからの呼び出し、
# 同じフォルダのシェル変数付きの呼び出しは依存。コメント・docstring・Markdown の言及と、同じフォルダの
# ありふれた `index.*` の名前は依存にしない。
put src/services/uses-node/index.ts 'import { Node } from "@/domains/dcmp/node";
import { Px } from "../../domains/unit/px";
import { Body } from "@/utils/Body";'
put .github/scripts/helper_mod.py 'x = 1'
put .github/scripts/tool.py 'from helper_mod import x'
put .github/scripts/doc_only.py '"""helper_mod.py の説明だけ"""
y = 2'
put .github/scripts/run-cases.sh 'python3 "$scripts_dir/tool.py"
# 説明: doc_only.py を見る'
put .github/workflows/y.yml 'run: python3 .github/scripts/tool.py'
put docs/ref.md 'see .github/scripts/tool.py'
put src/hooks/use-x/other.ts 'export const Name = "index.ts";'
# 依存の境目を確かめるファイル。拾うもの: .tsx から index.tsx(フォルダ)への import・動的 import・
# ドット付きの Python の import・`$dir/サブフォルダ/`・`$(dirname "$0")/`・`$dir/../..`・ルートからの
# `$repo_root/`。拾わないもの: 名前の一部だけが一致する別のパス・別のフォルダの同じ名前・自分自身・
# 消したファイル・行末のコメント・`/* */`(JSX の中を含む)。
put src/app/Uses.tsx 'import { Button } from "@/components/button";'
put src/hooks/use-x/lazy.ts 'export const load = () => import("@/lib/x");'
put src/hooks/use-x/jsx.tsx 'export const A = () => <div>{/* docs/x.md */}</div>;
/*
 * src/types/T.ts
 */'
put src/hooks/use-x/comment.ts '// docs/x.md を見る
export const C = 1;'
put .github/scripts/dotted.py 'from lib.helper_mod import x'
put .github/scripts/lib/inner.py 'z = 3'
put .github/scripts/sub-call.sh 'python3 "$scripts_dir/lib/inner.py"'
put .github/scripts/dirname-call.sh 'bash "$(dirname "$0")/run-cases.sh"'
put .github/scripts/up-call.sh 'cat "$scripts_dir/../../harness/case-law/x.md" "$repo_root/docs/x.md"'
put .github/scripts/partial.sh 'python3 "$scripts_dir/xtool.py" tool.pyc'
put harness/other.sh 'python3 tool.py'
put .github/scripts/self.sh 'echo .github/scripts/self.sh'
put .github/scripts/mention-gone.sh 'cat src/utils/__tests__/Gone.normal.test.ts'
put .github/scripts/trailing.py 'w = 1  # see .github/scripts/tool.py'
# UTF-8 として読めないバイトを含むファイル(地図づくりを落とさない)と、長すぎて依存を探しに読まないファイル。
printf 'python3 "$scripts_dir/tool.py" # \x82\xa0\xff\n' > .github/scripts/sjis.sh
python3 -c 'import sys; sys.stdout.write("python3 .github/scripts/tool.py\n" + "x" * 1_000_001 + "\n")' > .github/scripts/huge.sh
git mv docs/embedded/old.sh docs/embedded/new.sh
git mv docs/embedded/script.txt docs/embedded/script.sh
put_embedded second
git add -A && commit_at 2026-01-04T00:00:00+00:00 -m second
second="$(git rev-parse HEAD)"
GIT_AUTHOR_DATE=2026-01-05T00:00:00+00:00 GIT_COMMITTER_DATE=2026-01-05T00:00:00+00:00 \
  git merge --quiet --no-ff --no-edit -m "merge side" side
head="$(git rev-parse HEAD)"

git checkout --quiet main
put docs/base-only.md 'changed on base after the fork'
git add -A && commit_at 2026-01-06T00:00:00+00:00 -m base-moves
base="$(git rev-parse HEAD)"

branches=(--head-branch "feature/地図" --base-branch trunk)
python3 "$builder" --base "$base" --head "$head" --pr 12 "${branches[@]}" > "$work/map.json" || { echo "NG   地図が作れなかった"; exit 1; }
python3 "$builder" --base "$head" --head "$head" --pr 12 "${branches[@]}" > "$work/empty.json" || { echo "NG   差分なしの地図が作れなかった"; exit 1; }
python3 "$builder" --base "$base" --head "$head" --pr 12 --head-branch "feature/地図" > /dev/null 2>&1
without_base_branch=$?
python3 "$builder" --base "$base" --head "$head" --pr 12 --base-branch trunk > /dev/null 2>&1
without_head_branch=$?

# 表明が成り立つかを holds / fails で出す。
# $1 地図の JSON, $2 Python の表明
outcome_of() {
  python3 - "$1" "$2" "$fork" "$first" "$side" "$second" "$head" "$without_base_branch" "$without_head_branch" <<'PY'
import json, subprocess, sys
m = json.load(open(sys.argv[1], encoding="utf-8"))
fork, first, side, second, head = sys.argv[3:8]
# その commit のファイルの n 行目。開いた行の期待値を、表に綴りを写さずフィクスチャから引く。
line_at = lambda rev, path, number: subprocess.run(["git", "show", f"{rev}:{path}"], capture_output=True, text=True, check=True).stdout.split("\n")[number - 1]
without_branch = [int(status) for status in sys.argv[8:10]]
labels = [group["label"] for group in m["groups"]]
deps = {(d["from"], d["to"]) for d in m.get("dependencies", [])}
status = {(d["from"], d["to"]): d["status"] for d in m.get("dependencies", [])}
files = {file["path"]: file for group in m["groups"] for file in group["files"]}
commits = {commit["sha"]: commit for commit in m["commits"]}
in_commit = {(commit["sha"], file["path"]): file for commit in m["commits"] for file in commit["files"]}
patches = [file["patch"] for commit in m["commits"] for file in commit["files"] if file["patch"]]
label_of = {file["path"]: group["label"] for group in m["groups"] for file in group["files"]}
added = {test["name"] for test in m["tests"]["added"]}
removed = {test["name"] for test in m["tests"]["removed"]}
print("holds" if eval(sys.argv[2]) else "fails")
PY
}

cases_before=$cases_reported
while IFS='|' read -r label expression; do
  [ -n "$label" ] || continue
  file="$work/map.json"
  case "$label" in 差分なし*) file="$work/empty.json" ;; esac
  report holds "$(outcome_of "$file" "$expression")" "$label"
done <<'CASES'
起点は merge-base で、base 側で後から変わったファイルは出ない|m["mergeBase"] == fork and "docs/base-only.md" not in files
head は PR の先端|m["head"] == head and m["pr"] == 12
domains のカテゴリで分類される|label_of["src/domains/dcmp/node/index.ts"] == "domains / dcmp"
入れ子の feature は子 feature の単位で分類される|label_of["src/features/editor/features/tokens/__tests__/token.normal.test.ts"] == "features / editor/features/tokens"
src の外は src-tauri / docs / ハーネス に分かれる|label_of["src-tauri/src/lib.rs"] == "src-tauri" and label_of["docs/x.md"] == "docs" and all(label_of[p] == "ハーネス" for p in [".github/workflows/x.yml", "harness/case-law/x.md", "rules/x.md", ".claude/skills/x/SKILL.md"])
読む順は内側の層から外側へ|labels == ["domains / unit", "domains / dcmp", "domains / session", "services", "lib", "utils", "types", "features / editor", "features / editor/features/tokens", "components", "hooks", "app", "src(その他)", "src-tauri", "docs", "ハーネス"]
層の中では本体 → テスト → story の順|[f["path"] for g in m["groups"] if g["label"] == "components" for f in g["files"]] == ["src/components/button/index.tsx", "src/components/button/__tests__/button.normal.test.tsx", "src/components/button/index.stories.tsx"]
バイナリの行数は数えられないので null|files["docs/x.png"]["additions"] is None and files["docs/x.png"]["deletions"] is None and files["docs/x.md"]["additions"] == 1
非 ASCII のパスも欠けない|"src/features/editor/components/日本語/index.tsx" in files
rename は旧パスを持つ 1 件として出る|files["src/utils/__tests__/Renamed.normal.test.ts"]["status"] == "R" and files["src/utils/__tests__/Renamed.normal.test.ts"]["oldPath"] == "src/utils/__tests__/Moved.normal.test.ts" and "src/utils/__tests__/Moved.normal.test.ts" not in files
中身を変えずに rename したファイルの行数は 0 と 0|(files["src/utils/__tests__/Renamed.normal.test.ts"]["additions"], files["src/utils/__tests__/Renamed.normal.test.ts"]["deletions"]) == (0, 0)
rename でないファイルは旧パスを持たない|files["src/utils/__tests__/Body.normal.test.ts"]["status"] == "M" and files["src/utils/__tests__/Body.normal.test.ts"]["oldPath"] is None
足した test("…") は追加として出る|"足したテスト" in added
test.each(…)(…) の名前も拾う|"表で回すテスト %i" in added
消した it('…') とファイルごと消したテストは削除として出る|removed == {"消すテスト", "ファイルごと消えるテスト"}
新しく足したテストファイルのテストは追加として出る|"新しいファイルのテスト" in added and "ボタンのテスト" in added
修飾付きの test.skip と、括弧入りの表の test.each も拾う|"飛ばすテスト" in added and "括弧入りの表 %s" in added
split(",") や /x/.test("y") の引数はテスト名として拾わない|"," not in added and "y" not in added
TS の @/ と相対パスの import は、index を補って変更ファイルへの依存になる|("src/services/uses-node/index.ts", "src/domains/dcmp/node/index.ts") in deps and ("src/services/uses-node/index.ts", "src/domains/unit/px/index.ts") in deps
Python の import は同じ名前の .py への依存になる|(".github/scripts/tool.py", ".github/scripts/helper_mod.py") in deps
ワークフローがフルパスで呼ぶスクリプトは依存になる|(".github/workflows/y.yml", ".github/scripts/tool.py") in deps
同じフォルダを $変数/ファイル名 で呼ぶのは依存になる|(".github/scripts/run-cases.sh", ".github/scripts/tool.py") in deps
コメントだけの行の言及は依存にしない|(".github/scripts/run-cases.sh", ".github/scripts/doc_only.py") not in deps
docstring の言及は依存にしない|(".github/scripts/doc_only.py", ".github/scripts/helper_mod.py") not in deps
Markdown は使う側にしない|not any(source == "docs/ref.md" for source, _ in deps)
同じフォルダのありふれた index.* の名前は依存にしない|("src/hooks/use-x/other.ts", "src/hooks/use-x/index.ts") not in deps
差分なしの地図は依存も空|m["dependencies"] == []
UTF-8 として読めないバイトがあっても地図を作り、そのファイルの依存も拾う|(".github/scripts/sjis.sh", ".github/scripts/tool.py") in deps
長すぎるファイルは依存を探しに読まない|not any(source == ".github/scripts/huge.sh" for source, _ in deps)
.tsx から、フォルダを指す import で index.tsx への依存になる|("src/app/Uses.tsx", "src/components/button/index.tsx") in deps
動的 import(import("…"))も依存になる|("src/hooks/use-x/lazy.ts", "src/lib/x/index.ts") in deps
ドット付きの Python の import も、最後の名前の .py への依存になる|(".github/scripts/dotted.py", ".github/scripts/helper_mod.py") in deps
$dir/サブフォルダ/ で呼ぶのは、使う側のフォルダからの相対で依存になる|(".github/scripts/sub-call.sh", ".github/scripts/lib/inner.py") in deps
$(dirname "$0")/ で呼ぶのは依存になる|(".github/scripts/dirname-call.sh", ".github/scripts/run-cases.sh") in deps
$dir/../.. と、ルートから書いた $repo_root/ も依存になる|(".github/scripts/up-call.sh", "harness/case-law/x.md") in deps and (".github/scripts/up-call.sh", "docs/x.md") in deps
名前の一部だけが一致する別のパスは依存にしない|not any(source == ".github/scripts/partial.sh" for source, _ in deps)
別のフォルダの同じ名前は依存にしない|("harness/other.sh", ".github/scripts/tool.py") not in deps
自分自身は依存にしない|(".github/scripts/self.sh", ".github/scripts/self.sh") not in deps
PR で足したファイルから消したファイルへの言及は、removed を含めたどの status でも依存にしない|not any(source == ".github/scripts/mention-gone.sh" for source, _ in deps)
行末のコメントの言及は依存にしない|(".github/scripts/trailing.py", ".github/scripts/tool.py") not in deps
// の行の言及は依存にしない|("src/hooks/use-x/comment.ts", "docs/x.md") not in deps
/* */ の中(JSX の中を含む)の言及は依存にしない|not any(source == "src/hooks/use-x/jsx.tsx" for source, _ in deps)
テストファイルの rename は増減に出ない|"動かすだけのテスト" not in added and "動かすだけのテスト" not in removed
中身だけ変えたテストは増減に出ない|"中身だけ変えるテスト" not in added and "既存のテスト" not in added
テスト名を調べたファイルは __tests__ のテストファイル(rename の新しいパスと、消したファイルを含む)だけ|sorted(m["tests"]["files"]) == ["src/components/button/__tests__/button.normal.test.tsx", "src/features/editor/features/tokens/__tests__/token.normal.test.ts", "src/lib/x/__tests__/x.normal.test.ts", "src/utils/__tests__/Body.normal.test.ts", "src/utils/__tests__/Gone.normal.test.ts", "src/utils/__tests__/Renamed.normal.test.ts"]
追加はこの 6 件だけ|added == {"足したテスト", "表で回すテスト %i", "新しいファイルのテスト", "飛ばすテスト", "括弧入りの表 %s", "ボタンのテスト"}
コミットは PR 側の枝とマージを含めて古い順に入り、ファイルはパスを持つオブジェクト|[c["sha"] for c in m["commits"]] == [first, side, second, head] and [f["path"] for f in m["commits"][0]["files"]] == ["docs/story-before.txt", "src/domains/dcmp/node/index.ts", "src/features/editor/features/tokens/__tests__/token.normal.test.ts"]
差分なしでは依存も文脈ファイルも無く、head が入って各一覧は空|m["head"] == head and m["groups"] == [] and m["tests"] == {"added": [], "removed": [], "files": []} and m["commits"] == [] and m["dependencies"] == []
地図の version は 2|m["version"] == 2
渡したブランチ名が入る|m["headBranch"] == "feature/地図" and m["baseBranch"] == "trunk"
ブランチ名を欠いた呼び出しは引数の誤り(2)|without_branch == [2, 2]
コミットに件名・複数行の本文・作者・作者の日時(ISO 8601)が入る|(commits[first]["subject"], commits[first]["body"], commits[first]["author"], commits[first]["date"]) == ("first", "本文の 1 行目\n本文の 2 行目", "書いた人", "2026-01-02T03:04:05+09:00")
コミットのファイルは状態・行数と、@@ から始まる patch を持つ|in_commit[(first, "src/domains/dcmp/node/index.ts")]["status"] == "M" and (in_commit[(first, "src/domains/dcmp/node/index.ts")]["additions"], in_commit[(first, "src/domains/dcmp/node/index.ts")]["deletions"]) == (1, 1) and in_commit[(first, "src/domains/dcmp/node/index.ts")]["patch"].split("\n")[0].startswith("@@") and in_commit[(first, "src/domains/dcmp/node/index.ts")]["patch"].split("\n")[1:] == ["-export const Node = {};", "+export const Node = { changed: true };"]
patch は diff --git / index / --- / +++ の見出しを含まない|patches != [] and not any(line.startswith(("diff --git", "index ", "--- ", "+++ ")) for patch in patches for line in patch.split("\n"))
消したファイルの patch は null で、行数は入る|in_commit[(second, "src/utils/__tests__/Gone.normal.test.ts")]["patch"] is None and (in_commit[(second, "src/utils/__tests__/Gone.normal.test.ts")]["additions"], in_commit[(second, "src/utils/__tests__/Gone.normal.test.ts")]["deletions"]) == (0, 2)
バイナリの patch は null|in_commit[(second, "docs/x.png")]["patch"] is None
上限を超える patch は 2000 行で切られ、truncated と切る前の行数を持つ|(in_commit[(second, "docs/long.txt")]["truncated"], in_commit[(second, "docs/long.txt")]["patchLines"], len(in_commit[(second, "docs/long.txt")]["patch"].split("\n"))) == (True, 2501, 2000)
コミットの中で rename したファイルは旧パスを持つ 1 件で、patch は中身の差分だけ|in_commit[(second, "docs/story-after.txt")]["oldPath"] == "docs/story-before.txt" and (second, "docs/story-before.txt") not in in_commit and [line for line in in_commit[(second, "docs/story-after.txt")]["patch"].split("\n") if line[:1] in "+-"] == ["-line 5", "+line five"]
中身を変えない rename の patch は空文字|in_commit[(second, "src/utils/__tests__/Renamed.normal.test.ts")]["patch"] == ""
空ファイルの追加の patch は空文字|in_commit[(second, "docs/empty.txt")]["status"] == "A" and in_commit[(second, "docs/empty.txt")]["patch"] == ""
PR 側の枝のマージは merge が真で、ファイルを持たない|commits[head]["merge"] is True and commits[head]["files"] == [] and commits[second]["merge"] is False
テストの対象は __tests__ の親フォルダの index|files["src/components/button/__tests__/button.normal.test.tsx"]["target"] == "src/components/button/index.tsx"
index を置かないフォルダでは、テストファイル名の先頭と同じ名前の .ts が対象|files["src/utils/__tests__/Body.normal.test.ts"]["target"] == "src/utils/Body.ts"
index も同じ名前のファイルも無ければ、テストの対象は null|files["src/utils/__tests__/Renamed.normal.test.ts"]["target"] is None
テストファイルでなければ対象は null(__tests__ の中の共有ヘルパーを含む)|files["src/lib/x/__tests__/fake.ts"]["target"] is None and files["src/domains/dcmp/node/index.ts"]["target"] is None
変えていないファイルから変更ファイルへの依存も載る|("src/services/reader/index.ts", "src/domains/dcmp/node/index.ts") in deps
変更ファイルから変えていないファイルへの依存は added で載る|status.get(("src/services/uses-node/index.ts", "src/utils/Body.ts")) == "added"
変えていないファイルどうしの依存は載らない|("src/services/reader/index.ts", "src/utils/Quiet.ts") not in deps
head で消えた依存は removed(消したファイルからの依存を含む)|status.get(("src/utils/__tests__/Body.normal.test.ts", "src/utils/Body.ts")) == "removed" and status.get(("src/utils/__tests__/Gone.normal.test.ts", "src/utils/Body.ts")) == "removed"
merge-base と head の両方にある依存は kept|status.get(("src/services/reader/index.ts", "src/domains/dcmp/node/index.ts")) == "kept"
中身を変えずに rename したファイルの依存は、新しいパスの kept|status.get((".github/scripts/after-move.sh", "docs/guide.md")) == "kept" and not any(".github/scripts/before-move.sh" in edge for edge in deps)
依存の端に出る変えていないファイルは、changed が偽で層に入る|files["src/utils/Body.ts"] == {"path": "src/utils/Body.ts", "changed": False} and label_of["src/utils/Body.ts"] == "utils" and files["docs/guide.md"]["changed"] is False
変更ファイルは changed が真|files["src/domains/dcmp/node/index.ts"]["changed"] is True and all(file["changed"] is True for file in files.values() if "status" in file)
依存の端に出ない変えていないファイルは層に入らない|"src/utils/Quiet.ts" not in files
rename したファイルを使われる側に持つ依存は、新しいパスの kept 1 本になる|[(edge, state) for edge, state in status.items() if edge[0] == "src/services/rename-user/index.ts"] == [(("src/services/rename-user/index.ts", "src/utils/New.ts"), "kept")]
消えた依存の端にしか出ない変えていないファイルも、changed が偽で層に入る|status.get(("src/services/dropper/index.ts", "src/utils/Dropped.ts")) == "removed" and files.get("src/utils/Dropped.ts") == {"path": "src/utils/Dropped.ts", "changed": False}
ハブを変えた PR では、import している 5 本がすべて依存と層に入る|all(status.get((f"src/services/hub-user-{n}/index.ts", "src/utils/Hub.ts")) == "kept" and files[f"src/services/hub-user-{n}/index.ts"]["changed"] is False for n in range(1, 6))
script の中の hunk は、変更前と変更後の両方で script 要素を開いた行を持つ|in_commit[(second, "docs/embedded/page.html")]["hunkOpeningLines"][0] == {"old": "<script>", "new": "<script>"}
同じファイルの script 要素を閉じた後の hunk は、どちらも null|in_commit[(second, "docs/embedded/page.html")]["hunkOpeningLines"][1] == {"old": None, "new": None}
上に script 要素の開きタグを足したコミットでは、その下の hunk は変更後の側だけ開いた行を持つ|in_commit[(second, "docs/embedded/mid.html")]["hunkOpeningLines"][1] == {"old": None, "new": '<script type="module">'}
rename した .sh の hunk の変更前の側は、旧パスの中身から読む|in_commit[(second, "docs/embedded/new.sh")]["hunkOpeningLines"] == [{"old": line_at(fork, "docs/embedded/old.sh", 1), "new": line_at(second, "docs/embedded/new.sh", 1)}]
.txt から .sh へ rename したファイルの hunk は、変更前の側も .sh として読み、ヒアドキュメントを開いた行を持つ|in_commit[(second, "docs/embedded/script.sh")]["oldPath"] == "docs/embedded/script.txt" and in_commit[(second, "docs/embedded/script.sh")]["hunkOpeningLines"] == [{"old": line_at(fork, "docs/embedded/script.txt", 1), "new": line_at(second, "docs/embedded/script.sh", 1)}]
足した html の hunk の変更前の側は null で、地図は作れる|in_commit[(second, "docs/embedded/added.html")]["status"] == "A" and in_commit[(second, "docs/embedded/added.html")]["hunkOpeningLines"] == [{"old": None, "new": None}]
html と sh 以外のファイルは hunkOpeningLines を持たない|"hunkOpeningLines" not in in_commit[(second, "docs/x.md")]
patch を切ったファイルは、切った後の patch の hunk と同じ数だけ hunkOpeningLines を持つ|in_commit[(second, "docs/embedded/many.sh")]["truncated"] is True and len(in_commit[(second, "docs/embedded/many.sh")]["hunkOpeningLines"]) == sum(line.startswith("@@ ") for line in in_commit[(second, "docs/embedded/many.sh")]["patch"].split("\n")) > 1
CASES
report_cases_ran CASES "$cases_before"

# blob の中身を読む手順を、この一時リポジトリの blob の名前で直に叩く。読める名前だけなら中身を返す(下の止まるケースが、
# blob を読めないせいで止まったと分かるようにする対照)。
# $@ blob の名前。1 つ目は docs/x.md の blob
read_blobs_outcome() {
  python3 - "$builder" "$@" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("build_pr_change_map", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
print("pass" if module.read_blobs(set(sys.argv[2:])) == {sys.argv[2]: b"x\n"} else "deny")
PY
}
present="$(git rev-parse "$head:docs/x.md")"
report pass "$(read_blobs_outcome "$present")" "読める blob だけを頼めば、read_blobs はその中身を返す"

# 変えていない Quiet.ts の blob を消した写しで地図を作る。読めない blob を除いて続けず、traceback ではなく短い報告を出して 1 で終わる。
broken="$work/broken"
cp -R "$repo" "$broken"
quiet_blob="$(git rev-parse "$head:src/utils/Quiet.ts")"
rm -f "$broken/.git/objects/${quiet_blob:0:2}/${quiet_blob:2}"
missing_report="$(cd "$broken" && python3 "$builder" --base "$base" --head "$head" --pr 12 "${branches[@]}" 2>&1 >/dev/null)"
missing_exit=$?
missing_stops=deny
[ "$missing_exit" -eq 1 ] && [ "$missing_report" = "地図を作れません: blob を読めない: $quiet_blob" ] && missing_stops=pass
report pass "$missing_stops" "読めない blob があると、地図を作らずに読めない名前を 1 行で報告し、1 で終わる"

exit "$cases_failed"
