#!/usr/bin/env bash
#
# 解説の検査の判定表。一時リポジトリに抜粋の元になるファイルをコミットし、見本の解説
# (`.claude/skills/pr-explain/templates/explain.json`)を 1 か所ずつ崩して `build-pr-explain.py`
# へ流し、落ちる分類と書き出したものが期待どおりかを 1 コマンドで確かめる。
#
# 使い方: bash .github/scripts/build-pr-explain-cases.sh
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# 落ちるケースは、報告の行がすべて期待した分類であることまで見る(`all_in_category`)。検出器の種別が
# docstring の一覧と食い違う・表の分類に 1 度も出ない種別があっても NG。
#
# **地図を指す参照を通すケースが要。** 見ない理由は `build-pr-explain.py` の冒頭。
#
# 表は `期待|分類|基準|ケース名|変形` の 1 行 1 ケース。基準(`sample` = 見本 / `minimal` = 必須の
# キーだけ)を変数 `d` に読み、変形(Python の文)を当てて検査する。変形が `raw` に文字列を入れたら、
# それをそのまま解説のファイルにする。表の下のケースは、書き出したものの中身を見る。
set -uo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$scripts_dir/../.." && pwd)"
builder="$scripts_dir/build-pr-explain.py"
sample="$repo_root/.claude/skills/pr-explain/templates/explain.json"
work="$(mktemp -d)" || exit 1
trap 'rm -rf "$work"' EXIT

# 外側のリポジトリを指す git の環境変数を落とす(立ったまま一時ディレクトリで git を使うと、
# 本物のリポジトリを触る)。
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

source "$repo_root/.claude/hooks/lib/cases-report.sh"

repo="$work/repo"
git init --quiet -b main "$repo"
git -C "$repo" config user.name cases
git -C "$repo" config user.email cases@example.com
printf 'one\ntwo\nthree\nfour\nfive\n' > "$repo/kept.txt"
printf 'a\nb' > "$repo/noeol.txt"
mkdir -p "$repo/sub"
# 埋め込みの中から始まる抜粋のためのファイル。中身は Python の文字列で書く(理由は `pr-explain-core-cases.sh` の冒頭)。
python3 - "$repo" <<'PY'
import sys
files = {
    "page.html": [
        "<p>a</p>",
        "<script>",
        "const a = 1;",
        "</script>",
        "<style>",
        "a { color: red; }",
        "</style>",
        "<p>b</p>",
    ],
    "cases.sh": [
        "cat <<'JS'",
        "const a = 1;",
        "JS",
        "cat <<-'TS'",
        "\tconst b = 1;",
        "\tTS",
        "cat <<'CASES'",
        "const c = 1;",
        "CASES",
        "echo done",
    ],
}
for name, lines in files.items():
    open(f"{sys.argv[1]}/{name}", "w", encoding="utf-8").write("\n".join(lines) + "\n")
PY
git -C "$repo" add -A && git -C "$repo" commit --quiet -m explained
sha="$(git -C "$repo" rev-parse HEAD)"
# 解説を書いた後の編集。抜粋は解説時点の sha から読むので載らない(作業ツリーを読む実装なら載る)。
printf 'ONE\nTWO\nTHREE\nFOUR\nFIVE\nSIX\n' > "$repo/kept.txt"

# 見本の sha をこのリポジトリのコミットにした基準と、必須のキーだけの基準。
python3 - "$sample" "$sha" "$work" <<'PY'
import json, sys
sample, sha, work = sys.argv[1:4]
explain = {**json.load(open(sample, encoding="utf-8")), "sha": sha}
minimal = {"version": 1, "pr": explain["pr"], "sha": sha, "overview": {"title": "題", "lead": "要約", "before": [], "after": [{"text": "後"}]}, "calls": {"boxes": [], "edges": []}}
for name, value in (("sample", explain), ("minimal", minimal)):
    open(f"{work}/{name}.json", "w", encoding="utf-8").write(json.dumps(value, ensure_ascii=False))
PY
pr="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["pr"])' "$sample")"

# 基準に変形を当てて、解説のファイルを作る。
# $1 基準, $2 変形(Python の文。`d` が基準、`raw` に入れた文字列はそのままファイルになる)
make_case() {
  python3 - "$work/$1.json" "$work/case.json" "$2" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
raw = None
exec(sys.argv[3])
open(sys.argv[2], "w", encoding="utf-8").write(raw if raw is not None else json.dumps(d, ensure_ascii=False))
PY
}

# $1 期待する分類(`pass` のケースでは使わない)。pass / deny のほか、食い違いの形を返す。
verdict() {
  local category="$1" output status
  rm -f "$work/out.json"
  output="$(python3 "$builder" "$work/case.json" --pr "$pr" --out "$work/out.json" --repo "$repo" 2>&1)"; status=$?
  case "$status" in
    0) [ -f "$work/out.json" ] && echo pass || echo unwritten ;;
    1)
      if [ -e "$work/out.json" ]; then echo written; return; fi
      if all_in_category "$output" "^\[pr-explain-$category\] "; then
        echo deny
      else
        echo "other-category"
      fi
      ;;
    *) echo "exit-$status" ;;
  esac
}

cases="$(cat <<'CASES'
pass|-|sample|見本(Target の 9 つの kind をすべて使う)は通る|assert sorted(h["go"]["kind"] for h in d["overview"]["highlights"]) == ["callBox", "callEdge", "feature", "file", "flow", "layer", "message", "module", "stepChange"]
pass|-|minimal|必須のキーだけの解説は通る|
pass|-|sample|地図にしか無いもの(commitStory の sha・Note と FeatureRange のパスと行・Target の layer / file / module・LayerRole・concept・仕様の場所の sha)は落とさない|d["impact"]["changed"]["specs"][0]["shas"] = ["d" * 40]; d["commitStories"][0]["sha"] = "e" * 40; d["tests"][0]["commit"] = "e" * 40; d["commitStories"][0]["notes"][0].update(path="no/such.ts", start=900, end=901); d["commitStories"][0]["featureRanges"][0].update(path="no/such.ts", start=900, end=901); d["overview"]["highlights"][1]["go"]["layer"] = "地図に無い層"; d["overview"]["highlights"][2]["go"]["path"] = "no/such"; d["overview"]["highlights"][7]["go"]["path"] = "no/such"; d["layerRoles"][0]["layer"] = "地図に無い層"; d["concepts"].append({"path": "no/such.ts", "name": "無い", "role": "地図に無い"})
deny|shape|sample|JSON として読めない|raw = "{"
deny|shape|sample|version が 1 でない|d["version"] = 2
deny|shape|sample|必須のキー(overview)が無い|del d["overview"]
deny|shape|sample|トップに知らないキー|d["extra"] = 1
deny|shape|sample|入れ子(Message)に知らないキー|d["messages"][0]["extra"] = "x"
deny|shape|sample|入れ子(Overview)で同じキーを 2 回書く|raw = json.dumps(d, ensure_ascii=False).replace('"lead": ', '"lead": "重複", "lead": ', 1)
deny|shape|sample|before が配列でなく文字列|d["overview"]["before"] = "前"
deny|shape|sample|after の要素が Behavior でなく文字列|d["overview"]["after"] = ["後"]
deny|shape|sample|語彙の外の message の kind|d["messages"][0]["kind"] = "command"
deny|shape|sample|語彙の外の via|d["messages"][0]["via"] = "rpc"
deny|shape|sample|語彙の外の phase|d["commitStories"][0]["phase"] = "polish"
deny|shape|sample|語彙の外の technique|d["tests"][0]["techniques"] = ["fuzz"]
deny|shape|sample|語彙の外の message の status|d["messages"][1]["status"] = "new"
deny|shape|sample|トップの sha が 40 桁でない|d["sha"] = d["sha"][:39]
deny|shape|sample|commitStory の sha が 40 桁でない|d["commitStories"][0]["sha"] = "89abcdef"
deny|shape|sample|id が - で始まる|d["tests"][1]["id"] = "-stale"
deny|shape|sample|messages の id が重複|d["messages"].append(dict(d["messages"][0]))
deny|shape|sample|features の id が重複|d["features"].append(dict(d["features"][0]))
deny|shape|sample|flows の id が重複|d["flows"].append(dict(d["flows"][0]))
deny|shape|sample|suites の id が重複|d["suites"].append(dict(d["suites"][0]))
deny|shape|sample|tests の id が重複|d["tests"].append(dict(d["tests"][1]))
deny|shape|sample|commitStories の sha が重複|d["commitStories"].append(dict(d["commitStories"][0]))
deny|shape|sample|concepts の path が重複|d["concepts"].append(dict(d["concepts"][0]))
deny|shape|sample|layerRoles の layer が重複|d["layerRoles"].append(dict(d["layerRoles"][0]))
deny|shape|sample|values の行のセルが列より少ない|d["tests"][0]["values"]["rows"][1]["cells"] = ["1"]
deny|shape|sample|values の columns が空(rows も空にして、セルの数の規則と切り離す)|d["tests"][0]["values"].update(columns=[], rows=[])
deny|shape|sample|Note の start が end より後|d["commitStories"][0]["notes"][0].update(start=3, end=2)
deny|shape|sample|Note の start が 0|d["commitStories"][0]["notes"][0]["start"] = 0
deny|shape|sample|featureRanges の start が end より後|d["commitStories"][0]["featureRanges"][0].update(start=3, end=2)
deny|shape|sample|featureRanges の side が語彙の外|d["commitStories"][0]["featureRanges"][1]["side"] = "both"
deny|shape|sample|featureRanges の text が空|d["commitStories"][0]["featureRanges"][0]["text"] = ""
deny|shape|sample|features の review に空の文|d["features"][0]["review"] = [""]
deny|shape|sample|excerpt の start が end より後|d["tests"][0]["excerpt"] = {"path": "kept.txt", "start": 3, "end": 2}
deny|shape|sample|excerpt の start が 0|d["tests"][0]["excerpt"] = {"path": "kept.txt", "start": 0, "end": 2}
deny|shape|sample|excerpt が 81 行|d["tests"][0]["excerpt"] = {"path": "kept.txt", "start": 1, "end": 81}
deny|shape|sample|入力の excerpt に text を書く|d["tests"][0]["excerpt"] = {"path": "kept.txt", "start": 1, "end": 2, "text": "one\ntwo"}
deny|shape|sample|入力の excerpt に openingLine を書く|d["tests"][0]["excerpt"] = {"path": "kept.txt", "start": 1, "end": 2, "openingLine": "<script>"}
deny|shape|sample|feature の Target に id が無い|del d["overview"]["highlights"][0]["go"]["id"]
deny|shape|sample|layer の Target に layer が無い|del d["overview"]["highlights"][1]["go"]["layer"]
deny|shape|sample|file の Target に path が無い|del d["overview"]["highlights"][2]["go"]["path"]
deny|shape|sample|message の Target に id が無い|del d["overview"]["highlights"][3]["go"]["id"]
deny|shape|sample|flow の Target に id が無い|del d["overview"]["highlights"][4]["go"]["id"]
deny|shape|sample|feature の Target に file の path が混ざる|d["overview"]["highlights"][0]["go"]["path"] = "x"
deny|shape|sample|layer の Target に feature の id が混ざる|d["overview"]["highlights"][1]["go"]["id"] = "publish"
deny|shape|sample|file の Target に layer の layer が混ざる|d["overview"]["highlights"][2]["go"]["layer"] = "ハーネス"
deny|shape|sample|message の Target に file の path が混ざる|d["overview"]["highlights"][3]["go"]["path"] = "x"
deny|shape|sample|flow の Target に layer の layer が混ざる|d["overview"]["highlights"][4]["go"]["layer"] = "ハーネス"
deny|shape|sample|語彙の外の Target の kind|d["overview"]["highlights"][0]["go"]["kind"] = "nope"
deny|shape|sample|todo が true でない(false)|d["tests"][1]["todo"] = False
deny|shape|sample|techniques に同じ観点を 2 回|d["tests"][0]["techniques"] = ["error", "error"]
deny|shape|sample|techniques が空|d["tests"][0]["techniques"] = []
deny|shape|sample|flow の steps が空|d["flows"][1]["steps"] = []
deny|shape|sample|calls が無い|del d["calls"]
pass|-|sample|calls の boxes と edges が空でも通る(箱と線を指す Target も外す)|d["calls"] = {"boxes": [], "edges": []}; d["overview"]["highlights"] = [h for h in d["overview"]["highlights"] if h["go"]["kind"] not in ("callBox", "callEdge")]; d["quiz"] = [q for q in d["quiz"] if all(g["kind"] not in ("callBox", "callEdge") for g in q["go"])]
pass|-|sample|calls の gist・text・review をどれも書かなくても通る|[d["calls"].pop(key) for key in ("gist", "text", "review")]
deny|shape|sample|増えた箱に was がある|d["calls"]["boxes"][2]["was"] = "前"
deny|shape|sample|増えた箱に now が無い|del d["calls"]["boxes"][2]["now"]
deny|shape|sample|消えた箱に now がある|d["calls"]["boxes"][4]["now"] = "後"
deny|shape|sample|消えた箱に was が無い|del d["calls"]["boxes"][4]["was"]
deny|shape|sample|変えた箱に was が無い|del d["calls"]["boxes"][1]["was"]
deny|shape|sample|変えた箱の was と now が同じ|b = d["calls"]["boxes"][1]; b["was"] = b["now"]
deny|shape|sample|変えていない箱に now が無い|del d["calls"]["boxes"][0]["now"]
deny|shape|sample|変えていない箱の was と now が同じ|b = d["calls"]["boxes"][0]; b["was"] = b["now"]
pass|-|sample|変えていない箱に、now と違う was を書ける|b = d["calls"]["boxes"][0]; assert "status" not in b and b["was"] != b["now"]
deny|shape|sample|増えた線に was がある|d["calls"]["edges"][1]["was"] = "前"
deny|shape|sample|消えた線に now がある|d["calls"]["edges"][2]["now"] = "後"
deny|shape|sample|変えた線に was が無い|d["calls"]["edges"][0]["status"] = "changed"
deny|shape|sample|変えていない線に now が無い|del d["calls"]["edges"][0]["now"]
deny|shape|sample|増えた線の端が消えた箱|d["calls"]["edges"][1]["to"] = "put-pages"
deny|shape|sample|消えた線の端が増えた箱|d["calls"]["edges"][2]["to"] = "check-explain"
deny|shape|sample|変えた線の端が増えた箱(変更前の側で当たる)|d["calls"]["edges"][0].update(status="changed", was="前", to="put-explain")
deny|shape|sample|変えた線の端が消えた箱(変更後の側で当たる)|d["calls"]["edges"][0].update(status="changed", was="前", to="put-pages")
deny|shape|sample|変えていない線の端が増えた箱|d["calls"]["edges"][0]["to"] = "put-explain"
deny|shape|sample|変えていない線の端が消えた箱|d["calls"]["edges"][0]["to"] = "put-pages"
deny|shape|sample|箱と線に同じ id がある|d["calls"]["edges"][0]["id"] = d["calls"]["boxes"][0]["id"]
deny|shape|sample|callBox の Target に id が無い|del d["overview"]["highlights"][5]["go"]["id"]
deny|shape|sample|module の Target に path が無い|del d["overview"]["highlights"][7]["go"]["path"]
deny|shape|sample|module の Target に callBox の id が混ざる|d["overview"]["highlights"][7]["go"]["id"] = "put-explain"
deny|shape|sample|actors の id が重複|d["actors"].append(dict(d["actors"][0]))
deny|shape|sample|actors の id が concepts の path と同じ|d["concepts"].append({"path": d["actors"][0]["id"], "name": "置き場の名前", "role": "役割"})
deny|shape|sample|actors の名前(label)が識別子|d["actors"][0]["label"] = "GitHubPages"
deny|shape|sample|actors の icon が語彙の外|d["actors"][0]["icon"] = "robot"
deny|shape|sample|concepts の icon が語彙の外|d["concepts"][2]["icon"] = "box"
pass|-|sample|actors の status に removed を書ける|d["actors"][0]["status"] = "removed"
deny|shape|sample|actors の status が語彙の外(changed はアクターに書けない)|d["actors"][0]["status"] = "changed"
pass|-|sample|message の from に actors の id を書ける|d["messages"][0]["from"] = d["actors"][0]["id"]
deny|shape|sample|flow に stepChanges が無い|del d["flows"][1]["stepChanges"]
deny|shape|sample|flow に gist が無い|del d["flows"][1]["gist"]
pass|-|sample|flow の text は無くても通る|assert "text" not in d["flows"][0]
deny|shape|sample|対応の無い変更後の手順がある|d["flows"][1]["steps"].append("put-map")
deny|shape|sample|対応の無い変更前の手順がある|d["flows"][1]["beforeSteps"].append("put-map")
deny|shape|sample|同じ変更前の手順を 2 回対応させる|d["flows"][1]["stepChanges"][2]["beforeStep"] = 1
deny|shape|sample|同じ変更後の手順を 2 回対応させる|d["flows"][1]["stepChanges"][1]["afterStep"] = 1
deny|shape|sample|変更後の手順の番号をすべて埋めたうえで、同じ手順を指す対応をもう 1 件足す|c = d["flows"][1]["stepChanges"]; c.insert(2, dict(c[1]))
deny|shape|sample|beforeStep が beforeSteps の数を超える|d["flows"][1]["stepChanges"][2]["beforeStep"] = 3
deny|shape|sample|added の対応に beforeStep がある(番号はちょうど 1 回ずつ埋まる)|c = d["flows"][1]["stepChanges"]; c[1]["beforeStep"] = 2; del c[2]
deny|shape|sample|removed の対応に afterStep がある(番号はちょうど 1 回ずつ埋まる)|c = d["flows"][1]["stepChanges"]; c[2]["afterStep"] = 2; del c[1]
deny|shape|sample|added の対応に afterStep が無い(番号はちょうど 1 回ずつ埋まる)|d["flows"][1].update(steps=["put-map"], beforeSteps=["put-map"], stepChanges=[{"status": "added"}, {"beforeStep": 1, "afterStep": 1}])
deny|shape|sample|removed の対応に beforeStep が無い(番号はちょうど 1 回ずつ埋まる)|d["flows"][1].update(steps=["put-map"], beforeSteps=["put-map"], stepChanges=[{"status": "removed"}, {"beforeStep": 1, "afterStep": 1}])
deny|shape|sample|そのままの対応に afterStep が無い(番号はちょうど 1 回ずつ埋まる)|d["flows"][1].update(steps=["publish"], beforeSteps=["put-map"], stepChanges=[{"beforeStep": 1}, {"status": "added", "afterStep": 1}])
deny|shape|sample|changed の対応に beforeStep が無い(番号はちょうど 1 回ずつ埋まる)|d["flows"][1].update(steps=["publish"], beforeSteps=["put-map"], stepChanges=[{"status": "changed", "afterStep": 1}, {"status": "removed", "beforeStep": 1}])
deny|shape|sample|対応の afterStep が書いた順に戻る(前後の違う対応は changed にして、そのままの規則と切り離す)|c = d["flows"][1]["stepChanges"]; c[0].update(status="changed", afterStep=2); c[1]["afterStep"] = 1
deny|shape|sample|対応の beforeStep が書いた順に戻る|c = d["flows"][1]["stepChanges"]; d["flows"][1]["stepChanges"] = [c[2], c[0], c[1]]
deny|shape|sample|そのままの対応で前後の message が違う|d["flows"][1]["beforeSteps"] = ["put-page", "put-map"]
pass|-|sample|前後が違う message の対応を changed にすれば通る|d["flows"][1]["beforeSteps"] = ["put-page", "put-map"]; d["flows"][1]["stepChanges"][0]["status"] = "changed"
pass|-|sample|前後が同じ message で、そのやりとりが changed なら、対応を changed にして通る|d["messages"][0]["status"] = "changed"; d["flows"][1]["stepChanges"][0]["status"] = "changed"
deny|shape|sample|前後が同じ message で、そのやりとりが changed なのに、対応を省く(そのまま)|d["messages"][0]["status"] = "changed"
deny|shape|sample|前後が同じ message で、そのやりとりが changed でないのに、対応を changed にする|d["flows"][1]["stepChanges"][0]["status"] = "changed"
deny|shape|sample|added の対応に beforeText がある|d["flows"][1]["stepChanges"][1]["beforeText"] = "前"
deny|shape|sample|removed の対応に afterText がある|d["flows"][1]["stepChanges"][2]["afterText"] = "後"
deny|shape|sample|そのままの対応に change がある|d["flows"][1]["stepChanges"][0]["change"] = "変えた"
pass|-|sample|changed の対応に change が無くても通る|d["flows"][1]["beforeSteps"] = ["put-page", "put-map"]; c = d["flows"][1]["stepChanges"][0]; c["status"] = "changed"; assert "change" not in c
pass|-|sample|そのままの対応に、beforeText と違う afterText を書ける|c = d["flows"][1]["stepChanges"][0]; assert "status" not in c and c["beforeText"] != c["afterText"]
deny|shape|sample|afterStep の無い対応(removed)に afterCost がある|d["flows"][1]["stepChanges"][2]["afterCost"] = "heavy"
deny|shape|sample|beforeStep の無い対応(added)に beforeCost がある|d["flows"][1]["stepChanges"][1]["beforeCost"] = "heavy"
deny|shape|sample|beforeCost が語彙の外|d["flows"][1]["stepChanges"][2]["beforeCost"] = "slow"
deny|shape|sample|measure に what が無い|del d["flows"][1]["measure"]["what"]
pass|-|sample|measure の before と after は同じでも通る|m = d["flows"][1]["measure"]; m["before"] = m["after"]
deny|shape|sample|beforeSteps に増えたやりとりがある|f = d["flows"][0]; f["beforeSteps"] = ["publish"]; f["stepChanges"].append({"status": "removed", "beforeStep": 1})
deny|shape|sample|steps に消えたやりとりがある|f = d["flows"][0]; f["steps"].append("put-page"); f["stepChanges"].append({"status": "added", "afterStep": 2})
deny|shape|sample|そのままの対応に増えたやりとりを置く(beforeSteps に増えたやりとりが入る)|f = d["flows"][0]; f["beforeSteps"] = ["put-explain"]; f["stepChanges"] = [{"beforeStep": 1, "afterStep": 1}]
deny|shape|sample|4 択の options が 3 つ|q = d["quiz"][0]; assert q["kind"] == "choice" and q["answer"] <= 3; q["options"] = q["options"][:3]
deny|shape|sample|4 択の options が 5 つ|d["quiz"][0]["options"].append("5 つ目の選択肢")
deny|shape|sample|4 択の options に同じ文がある|o = d["quiz"][0]["options"]; o[3] = o[0]
deny|shape|sample|4 択の answer が options の数を超える|d["quiz"][0]["answer"] = 5
deny|shape|sample|YES / NO の問いに answer を書く|q = d["quiz"][1]; assert q["kind"] == "yesno"; q["answer"] = 1
pass|-|sample|YES / NO の holds が false でも通る|assert d["quiz"][1]["holds"] is False
deny|shape|sample|並べ替えの items が 1 つ|q = d["quiz"][2]; assert q["kind"] == "order"; q["items"] = q["items"][:1]
deny|shape|sample|並べ替えの items に同じ文がある|i = d["quiz"][2]["items"]; i[1] = i[0]
deny|shape|sample|quiz に題(title)が無い|del d["quiz"][0]["title"]
deny|shape|sample|quiz の題(title)が識別子|d["quiz"][0]["title"] = "EditorState に導出が残っているか"
deny|shape|sample|同じ問いの文の YES / NO が 2 問ある(題・why・go・holds を違えても落ちる)|q = dict(d["quiz"][1]); q.update(id="again", title="別の題", why="別の理由", go=[{"kind": "flow", "id": "push"}], holds=True); d["quiz"].append(q)
pass|-|sample|同じ問いの文でも、選択肢が違う 4 択は 2 問書ける|q = dict(d["quiz"][0]); q.update(id="again", options=["一つ目", "二つ目", "三つ目", "四つ目"]); d["quiz"].append(q)
deny|shape|sample|quiz の go が空|d["quiz"][0]["go"] = []
deny|shape|sample|quiz の id が重複(問いの文は違える)|q = dict(d["quiz"][0]); q["prompt"] = "別の問いの文"; d["quiz"].append(q)
deny|shape|sample|Behavior に知らないキー|d["overview"]["after"][0]["k"] = "x"
deny|shape|sample|LayerRole に知らないキー|d["layerRoles"][0]["x"] = "y"
deny|shape|sample|Excerpt に知らないキー|d["tests"][0]["excerpt"] = {"path": "kept.txt", "start": 1, "end": 2, "lang": "py"}
deny|shape|sample|concept の graph が真偽値でない|d["concepts"][3]["graph"] = "false"
deny|shape|sample|箱の名前(concept の name)が識別子|d["concepts"][0]["name"] = "TokenTemplate"
deny|shape|sample|やりとりの名前(message の name)が識別子|d["messages"][0]["name"] = "useTokenActions"
deny|shape|sample|機能の名前(feature の label)が識別子|d["features"][0]["label"] = "PrExplain"
deny|shape|sample|流れの名前(flow の label)が識別子|d["flows"][0]["label"] = "putExplain の流れ"
deny|shape|sample|suite の名前(suite の label)が識別子|d["suites"][0]["label"] = "buildPrExplain"
deny|shape|sample|見てほしい点の題(highlight の title)が識別子|d["overview"]["highlights"][0]["title"] = "addStop の規則"
deny|shape|sample|名前の識別子に日本語が空白なしで続く|d["concepts"][0]["name"] = "TokenTemplateの規則"
deny|shape|sample|名前の識別子をバッククォートで囲む|d["concepts"][0]["name"] = "`TokenTemplate`"
deny|shape|sample|名前に docs の語(cardOrder)と docs に無い識別子が混ざる|d["concepts"][0]["name"] = "cardOrder と TokenTemplate"
pass|-|sample|名前に docs が仕様の語として使う複合語(cardOrder)は書ける|d["concepts"][0]["name"] = "cardOrder 宣言"
pass|-|sample|名前に docs の 仕様書に出る複合語(wipLimit)は書ける|d["concepts"][0]["name"] = "wipLimit の扱い"
pass|-|sample|コード(message の code)の識別子は検査しない|d["messages"][0]["code"] = "putExplain()"
pass|-|sample|名前の 1 語の識別子(Result)は検査しない|d["concepts"][0]["name"] = "Result の扱い"
pass|-|sample|名前に大文字だけの略語(UI 案・VRT)は書ける|d["concepts"][0]["name"] = "UI 案"; d["features"][0]["label"] = "VRT"
pass|-|sample|説明文(concept の role)の識別子は検査しない|d["concepts"][0]["role"] = "TokenTemplate を組み立てる"
pass|-|sample|テスト名(test の name)の識別子は検査しない|d["tests"][0]["name"] = "sortBy で並べ替えたとき順序が保たれる"
pass|-|sample|振る舞い(impact)の見本(任意のキーをすべて使う)は通る|assert set(d["impact"]) == {"title", "lead", "changed", "tables", "added", "kept", "keptSpecs"} and {"specs", "relatedIssues", "primers"} <= set(d["impact"]["changed"]) and "primers" in d["impact"]["added"][0] and "note" in d["impact"]["tables"][0]["rowHeads"][1] and any("situation" in o for o in d["impact"]["tables"][0]["outcomes"])
pass|-|sample|振る舞いが題と要約だけでも通る|d["impact"] = {"title": "題", "lead": "要約"}
pass|-|sample|状況の表の行と列で同じ id を使える(軸ごとに別の名前空間)|ids = {"mapped": "passing", "unmapped": "failing"}; t = d["impact"]["tables"][0]; [h.update(id=ids[h["id"]]) for h in t["columnHeads"]]; [o.update(columnHead=ids[o["columnHead"]]) for o in t["outcomes"]]
pass|-|sample|変わらないことのテストが未実装のものだけでも通る|d["impact"]["kept"][0]["tests"] = ["stale"]
pass|-|sample|変わったことのこれまでが 0 件でも通る|d["impact"]["changed"]["before"] = []
pass|-|sample|増えた状況のこれまでが 0 件でも通る|d["impact"]["added"][0]["before"] = []
pass|-|sample|振る舞いの文に docs が仕様の語として使う複合語(cardOrder)は書ける|d["impact"]["title"] = "cardOrder の宣言が画面に出るようになった"
pass|-|sample|変わったことの前後で一部の行が同じでも通る(変わらない行を文脈として並べる)|d["impact"]["changed"]["before"].append(dict(d["impact"]["changed"]["after"][0]))
pass|-|sample|変わったことの前後で文が同じでも並びが逆なら通る(並びが変わったことを書ける)|c = d["impact"]["changed"]; c["before"] = [dict(line) for line in reversed(c["after"])]
deny|shape|sample|振る舞い(impact)が配列|d["impact"] = []
deny|shape|sample|振る舞いに知らないキー|d["impact"]["extra"] = 1
deny|shape|sample|振る舞いに題(title)が無い|del d["impact"]["title"]
deny|shape|sample|変わったことに before が無い|del d["impact"]["changed"]["before"]
deny|shape|sample|変わったことのこれからが空|d["impact"]["changed"]["after"] = []
deny|shape|sample|状況の表の rowHeads が空(outcomes も空にして、マスの揃いの規則と切り離す)|d["impact"]["tables"][0].update(rowHeads=[], outcomes=[])
deny|shape|sample|状況の表の columnHeads が空(outcomes も空にして、マスの揃いの規則と切り離す)|d["impact"]["tables"][0].update(columnHeads=[], outcomes=[])
deny|shape|sample|状況の表の rowHeads の id が重複|t = d["impact"]["tables"][0]; t["rowHeads"].append(dict(t["rowHeads"][0]))
deny|shape|sample|状況の表の columnHeads の id が重複|t = d["impact"]["tables"][0]; t["columnHeads"].append(dict(t["columnHeads"][1]))
deny|shape|sample|状況の表の組み合わせが欠けている(最後のマスを消す)|d["impact"]["tables"][0]["outcomes"].pop()
deny|shape|sample|状況の表に同じ組み合わせのマスが 2 つ|t = d["impact"]["tables"][0]; t["outcomes"].append(dict(t["outcomes"][3]))
deny|shape|sample|状況の表に rowHeads に無い行のマスを足す|d["impact"]["tables"][0]["outcomes"].append({"rowHead": "nope", "columnHead": "mapped", "result": "結果"})
deny|shape|sample|状況の表に columnHeads に無い列のマスを足す|d["impact"]["tables"][0]["outcomes"].append({"rowHead": "passing", "columnHead": "nope", "result": "結果"})
deny|shape|sample|マスのこれまで(was)が今の結果(result)と同じ|o = d["impact"]["tables"][0]["outcomes"][1]; o["was"] = o["result"]
deny|shape|sample|変わったことの前後がまったく同じ|c = d["impact"]["changed"]; c["before"] = [dict(line) for line in c["after"]]
deny|shape|sample|変わったことの前後で文の並びが同じなら、やりとり(message)だけが違っても落ちる|c = d["impact"]["changed"]; c["before"] = [{"text": line["text"]} for line in c["after"]]
deny|shape|sample|増えた状況の前後がまったく同じ|a = d["impact"]["added"][0]; a["before"] = [dict(line) for line in a["after"]]
deny|shape|sample|マスの tests に同じテストを 2 回|d["impact"]["tables"][0]["outcomes"][1]["tests"] = ["unknown-key", "unknown-key"]
deny|shape|sample|増えた状況の tests に同じテストを 2 回|d["impact"]["added"][0]["tests"] = ["stale", "stale"]
deny|shape|sample|変わらないことの tests に同じテストを 2 回|d["impact"]["kept"][0]["tests"] = ["unknown-key", "unknown-key"]
deny|shape|sample|変わったことの技術の手引きの節に同じ id を 2 回|d["impact"]["changed"]["primers"] = ["shape-table", "shape-table"]
deny|shape|sample|増えた状況の技術の手引きの節に同じ id を 2 回|d["impact"]["added"][0]["primers"] = ["shape-table", "shape-table"]
deny|shape|sample|変わったことの技術の手引きの節が配列でない|d["impact"]["changed"]["primers"] = "shape-table"
deny|shape|sample|増えた状況の技術の手引きの節が配列でない|d["impact"]["added"][0]["primers"] = "shape-table"
deny|shape|sample|変わらないことの行に技術の手引きの節(primers)を書く|d["impact"]["kept"][0]["primers"] = ["shape-table"]
deny|shape|sample|状況の表のマスに技術の手引きの節(primers)を書く|d["impact"]["tables"][0]["outcomes"][0]["primers"] = ["shape-table"]
deny|shape|sample|増えた状況に before が無い|del d["impact"]["added"][0]["before"]
deny|shape|sample|増えた状況のこれからが空|d["impact"]["added"][0]["after"] = []
deny|shape|sample|列の見出しに注(note)を書く(注を持てるのは行の見出しだけ)|d["impact"]["tables"][0]["columnHeads"][0]["note"] = "注"
deny|shape|sample|振る舞いの要約(lead)にバッククォート|d["impact"]["lead"] = "`put-explain` で置くようになった"
deny|shape|sample|状況の表の題(label)が識別子|d["impact"]["tables"][0]["label"] = "putExplain の結果"
deny|shape|sample|マスの結果(result)が識別子|d["impact"]["tables"][0]["outcomes"][0]["result"] = "buildPrExplain が置く"
deny|shape|sample|変わらないことの文が識別子|d["impact"]["kept"][2]["text"] = "removePage で消える"
pass|-|sample|仕様の場所のパスに継ぎ目のある複合語を書ける|d["impact"]["changed"]["specs"][0]["path"] = "src/domains/dcmp/cardOrderX.ts"; d["impact"]["keptSpecs"][0]["path"] = "src/domains/dcmp/cardOrderX.ts"
pass|-|sample|振る舞いの仕様の場所・関連 Issue・変わらないことの仕様の場所がどれも無い解説は通る|del d["impact"]["changed"]["specs"]; del d["impact"]["changed"]["relatedIssues"]; del d["impact"]["keptSpecs"]
pass|-|sample|関連 Issue に材料の Issue と同じ番号を書ける|d["impact"]["changed"]["relatedIssues"][0]["issue"] = d["issue"]
pass|-|sample|同じパスでも位置が違えば仕様の場所を 2 つ書ける|s = d["impact"]["changed"]["specs"]; s.append({**s[0], "locator": "別の節"}); k = d["impact"]["keptSpecs"]; k.append({**k[0], "locator": "別の節"})
pass|-|sample|位置が同じでもパスが違えば仕様の場所を 2 つ書ける|s = d["impact"]["changed"]["specs"]; s.append({**s[0], "path": "docs/06-ui.md"}); k = d["impact"]["keptSpecs"]; k.append({**k[0], "path": "docs/06-ui.md"})
pass|-|sample|変わったことと変わらないことに同じ仕様の場所を書ける|s = d["impact"]["changed"]["specs"][0]; d["impact"]["keptSpecs"][0].update(path=s["path"], locator=s["locator"])
deny|shape|sample|仕様の場所に shas が無い|del d["impact"]["changed"]["specs"][0]["shas"]
deny|shape|sample|仕様の場所の shas が空|d["impact"]["changed"]["specs"][0]["shas"] = []
deny|shape|sample|仕様の場所の sha が 40 桁でない|d["impact"]["changed"]["specs"][0]["shas"] = ["89abcdef"]
deny|shape|sample|仕様の場所の shas に同じ sha を 2 回|s = d["impact"]["changed"]["specs"][0]; s["shas"] = [s["shas"][0], s["shas"][0]]
deny|shape|sample|変わらないことの仕様の場所に shas を書く|d["impact"]["keptSpecs"][0]["shas"] = [d["impact"]["changed"]["specs"][0]["shas"][0]]
deny|shape|sample|仕様の場所に位置(locator)が無い|del d["impact"]["changed"]["specs"][0]["locator"]
deny|shape|sample|仕様の場所にパス(path)が無い|del d["impact"]["changed"]["specs"][0]["path"]
deny|shape|sample|仕様の場所に文(text)が無い|del d["impact"]["changed"]["specs"][0]["text"]
deny|shape|sample|仕様の場所の文にバッククォート|d["impact"]["changed"]["specs"][0]["text"] = "`put-explain` の記述を書き換えた"
deny|shape|sample|仕様の場所の位置が識別子|d["impact"]["changed"]["specs"][0]["locator"] = "buildPrExplain の節"
deny|shape|sample|変わらないことの仕様の場所の位置が識別子|d["impact"]["keptSpecs"][0]["locator"] = "buildPrExplain の節"
deny|shape|sample|関連 Issue の番号が 0|d["impact"]["changed"]["relatedIssues"][0]["issue"] = 0
deny|shape|sample|関連 Issue の番号が文字列|d["impact"]["changed"]["relatedIssues"][0]["issue"] = "#996"
deny|shape|sample|関連 Issue に番号(issue)が無い|del d["impact"]["changed"]["relatedIssues"][0]["issue"]
deny|shape|sample|関連 Issue に文(text)が無い|del d["impact"]["changed"]["relatedIssues"][0]["text"]
deny|shape|sample|関連 Issue の文が識別子|d["impact"]["changed"]["relatedIssues"][0]["text"] = "putExplain で先送りした件"
deny|shape|sample|増えた状況に仕様の場所(specs)を書く|d["impact"]["added"][0]["specs"] = [dict(d["impact"]["changed"]["specs"][0])]
deny|shape|sample|変わったことの仕様の場所で、同じパスと位置を 2 回書く|s = d["impact"]["changed"]["specs"]; s.append({**s[0], "text": "別の文"})
deny|shape|sample|関連 Issue で同じ番号を 2 回書く|r = d["impact"]["changed"]["relatedIssues"]; r.append({**r[0], "text": "別の文"})
deny|shape|sample|変わらないことの仕様の場所で、同じパスと位置を 2 回書く|k = d["impact"]["keptSpecs"]; k.append({**k[0], "text": "別の文"})
deny|shape|sample|変わらないことの行(kept)を書かずに、変わらないことの仕様の場所を書く|del d["impact"]["kept"]
deny|shape|sample|変わらないことの行(kept)が空なのに、変わらないことの仕様の場所を書く|d["impact"]["kept"] = []
deny|meta|sample|pr が公開先と違う|d["pr"] = d["pr"] + 1
deny|ref|sample|message の from が concepts にも actors にも無い|d["messages"][0]["from"] = "no/such"
deny|ref|sample|message の to が concepts にも actors にも無い|d["messages"][0]["to"] = "no/such"
deny|ref|sample|flow の steps が messages に無い|d["flows"][0]["steps"] = ["nope"]
deny|ref|sample|commitStory の flows が flows に無い|d["commitStories"][0]["flows"] = ["nope"]
deny|ref|sample|featureRanges の feature が features に無い|d["commitStories"][0]["featureRanges"][0]["feature"] = "nope"
deny|ref|sample|commitStory の Behavior の message が messages に無い|d["commitStories"][0]["before"][0]["message"] = "nope"
deny|ref|sample|overview の Behavior の message が messages に無い|d["overview"]["after"][0]["message"] = "nope"
deny|ref|sample|test の suite が suites に無い|d["tests"][0]["suite"] = "nope"
deny|ref|sample|test の covers が messages に無い|d["tests"][0]["covers"] = ["nope"]
deny|ref|sample|test の targets が concepts に無い|d["tests"][0]["targets"] = ["no/such"]
deny|ref|sample|concept の feature が features に無い|d["concepts"][0]["feature"] = "nope"
deny|ref|sample|feature の Target が features に無い|d["overview"]["highlights"][0]["go"]["id"] = "nope"
deny|ref|sample|message の Target が messages に無い|d["overview"]["highlights"][3]["go"]["id"] = "nope"
deny|ref|sample|flow の Target が flows に無い|d["overview"]["highlights"][4]["go"]["id"] = "nope"
deny|ref|sample|calls の線の from が calls の箱に無い|d["calls"]["edges"][0]["from"] = "nope"
deny|ref|sample|calls の線の to が calls の箱に無い|d["calls"]["edges"][0]["to"] = "nope"
deny|ref|sample|calls の箱の module が concepts に無い|d["calls"]["boxes"][0]["module"] = "no/such"
deny|ref|sample|callBox の Target が calls の箱に無い|d["overview"]["highlights"][5]["go"]["id"] = "nope"
deny|ref|sample|callBox の Target に線の id を書く|d["overview"]["highlights"][5]["go"]["id"] = d["calls"]["edges"][0]["id"]
deny|ref|sample|callEdge の Target が calls の線に無い|d["overview"]["highlights"][6]["go"]["id"] = "nope"
deny|ref|sample|flow の beforeSteps が messages に無い(消えた手順だけを崩す)|d["flows"][1]["beforeSteps"][1] = "nope"
deny|ref|sample|stepChange の Target の flow が flows に無い|d["overview"]["highlights"][8]["go"]["flow"] = "nope"
deny|ref|sample|stepChange の Target の stepChange が対応の数を超える|d["overview"]["highlights"][8]["go"]["stepChange"] = 4
deny|ref|sample|quiz の go の stepChange の flow が flows に無い(例外ではなく参照の違反)|d["quiz"][1]["go"][0]["flow"] = "nope"
deny|ref|sample|quiz の go の callBox が calls の箱に無い|d["quiz"][0]["go"][0]["id"] = "nope"
deny|ref|sample|todo のテストが commit を持つ|d["tests"][1]["commit"] = d["sha"]
deny|ref|sample|todo のテストが excerpt を持つ|d["tests"][1]["excerpt"] = {"path": "kept.txt", "start": 1, "end": 1}
deny|ref|sample|変わったことのこれまでの message が messages に無い|d["impact"]["changed"]["before"][0]["message"] = "nope"
deny|ref|sample|変わったことのこれからの message が messages に無い|d["impact"]["changed"]["after"][0]["message"] = "nope"
deny|ref|sample|マスの tests が tests に無い|d["impact"]["tables"][0]["outcomes"][1]["tests"] = ["nope"]
deny|ref|sample|増えた状況のこれまでの message が messages に無い|d["impact"]["added"][0]["before"][0]["message"] = "nope"
deny|ref|sample|増えた状況のこれからの message が messages に無い|d["impact"]["added"][0]["after"][0]["message"] = "nope"
deny|ref|sample|増えた状況の tests が tests に無い|d["impact"]["added"][0]["tests"] = ["nope"]
deny|ref|sample|変わらないことの tests が tests に無い|d["impact"]["kept"][1]["tests"] = ["nope"]
deny|ref|sample|変わったことの技術の手引きの節が primers に無い|d["impact"]["changed"]["primers"] = ["nope"]
deny|ref|sample|増えた状況の技術の手引きの節が primers に無い|d["impact"]["added"][0]["primers"] = ["nope"]
deny|code|sample|解説時点の sha がこのリポジトリに無い|d["sha"] = "f" * 40
deny|code|sample|抜粋のパスが解説時点の sha に無い|d["tests"][0]["excerpt"] = {"path": "missing.txt", "start": 1, "end": 1}
deny|code|sample|範囲の終わりがファイルの行数 + 1|d["tests"][0]["excerpt"] = {"path": "kept.txt", "start": 5, "end": 6}
pass|-|sample|技術の手引きの見本は、2 つの kind・excerpt 以外の 8 つの段・印の場所 4 種類(gist・text・引数・注意)・sha 2 つの出てくる場所を使い、どの用語も印から指す|import re; ps = d["primers"]; ss = [x for p in ps for x in p.get("passages", [])]; marked = lambda kinds: any("[[" in x["text"] for x in ss if x["kind"] in kinds); assert sorted({p["kind"] for p in ps}) == ["codebase", "language"] and sorted({x["kind"] for x in ss}) == sorted(["text", "declaration", "parameters", "caution", "memo", "rule", "spec", "history"]) and all("[[" in p["gist"] for p in ps) and marked({"text"}) and any("[[" in a["text"] for x in ss if x["kind"] == "parameters" for a in x["parameters"]) and marked({"caution", "memo", "rule", "spec", "history"}) and "[[`" in json.dumps(ps, ensure_ascii=False) and any(len(o.get("shas", [])) == 2 for p in ps for o in p["occurrences"]) and {t["id"] for t in d["terms"]} == set(re.findall(r"\|([A-Za-z0-9_-]+)\]\]", json.dumps(ps, ensure_ascii=False)))
pass|-|minimal|言語・フレームワークの節は、必須のキーだけでも通る|d["primers"] = [{"kind": "language", "id": "p", "category": "c", "label": "題", "gist": "要するに", "occurrences": [{"path": "a.ts", "text": "ここ"}]}]
pass|-|sample|技術の節の題に識別子とバッククォートを書ける|d["primers"][0]["label"] = "`hasOpenedDocuments` の型の述語"
pass|-|sample|用語の名前に、継ぎ目のある複合語(WebView)を書ける|d["terms"][0]["label"] = "WebView"
pass|-|sample|関連(seeAlso)は、別の kind の節を指せる|d["primers"][0]["seeAlso"] = [d["primers"][1]["id"]]; d["primers"][1]["seeAlso"] = [d["primers"][0]["id"]]
pass|-|sample|出てくる場所の shas が地図に無い sha でも、行がファイルの外でも落とさない|o = d["primers"][0]["occurrences"][0]; o["shas"] = ["e" * 40, "d" * 40]; o["lineRange"] = {"start": 900, "end": 901}
pass|-|sample|この PR の実装の節の status に changed を書ける|d["primers"][1]["status"] = "changed"
pass|-|sample|印の表示をバッククォートで囲んでも通る|d["primers"][0]["gist"] = d["primers"][0]["gist"].replace("[[JSON|json]]", "[[`JSON`|json]]")
pass|-|sample|段は text → excerpt → text → excerpt の順でも書ける|ps = d["primers"][0]["passages"]; ex = lambda start, end: {"kind": "excerpt", "excerpt": {"path": "kept.txt", "start": start, "end": end}}; d["primers"][0]["passages"] = [ps[0], ex(1, 2), {"kind": "text", "text": "次の段"}, ex(3, 4), *ps[1:]]
pass|-|sample|強調が抜粋の最初の行だけ・最後の行だけでも通る|d["primers"][0]["passages"].append({"kind": "excerpt", "excerpt": {"path": "kept.txt", "start": 2, "end": 4, "emphasis": [{"start": 2, "end": 2}, {"start": 4, "end": 4}]}})
pass|-|sample|テストの抜粋にも強調を書ける|d["tests"][0]["excerpt"] = {"path": "kept.txt", "start": 2, "end": 3, "emphasis": [{"start": 3, "end": 3}]}
pass|-|sample|対になったバッククォートの中なら、印でない二重の角括弧を書ける|d["primers"][0]["gist"] += " `[[Prototype]]` と `a[b[0]]`"
pass|-|sample|印より前に対になったバッククォートが 2 つあっても通る|d["primers"][0]["gist"] = d["primers"][0]["gist"].replace("[[JSON|json]]", "`x` [[JSON|json]] `y`")
pass|-|sample|印の直前の角括弧 1 つは印の外の文字で、通る|d["primers"][0]["gist"] = d["primers"][0]["gist"].replace("[[JSON|json]]", "[[[JSON|json]]")
pass|-|sample|印の表示の中の閉じていないバッククォートは数えず、後ろの印はバッククォートの中にならないので通る|d["primers"][0]["gist"] = d["primers"][0]["gist"].replace("[[JSON|json]]", "[[`JSON|json]] と [[JSON|json]]")
deny|shape|sample|primers がオブジェクト|d["primers"] = d["primers"][0]
deny|shape|sample|primers の kind が語彙の外(framework)|d["primers"][0]["kind"] = "framework"
deny|shape|sample|primers の要素に kind が無い|del d["primers"][0]["kind"]
deny|shape|sample|言語・フレームワークの節に status を書く|d["primers"][0]["status"] = "added"
deny|shape|sample|言語・フレームワークの節に tests を書く|d["primers"][0]["tests"] = ["unknown-key"]
deny|shape|sample|言語・フレームワークの節に flows を書く|d["primers"][0]["flows"] = ["explain"]
deny|shape|sample|この PR の実装の節の status に removed を書く|d["primers"][1]["status"] = "removed"
deny|shape|sample|段の kind が語彙の外(figure)|d["primers"][0]["passages"][0]["kind"] = "figure"
deny|shape|sample|出てくる場所が 0 件|d["primers"][0]["occurrences"] = []
deny|shape|sample|出てくる場所が無い|del d["primers"][0]["occurrences"]
deny|shape|sample|節に要するに(gist)が無い|del d["primers"][0]["gist"]
deny|shape|sample|引数に知らないキー(default)|d["primers"][0]["passages"][2]["parameters"][0]["default"] = "x"
deny|shape|sample|出てくる場所の行の start が end より後|d["primers"][0]["occurrences"][0]["lineRange"] = {"start": 5, "end": 4}
deny|shape|sample|出てくる場所の行の start が 0|d["primers"][0]["occurrences"][0]["lineRange"] = {"start": 0, "end": 4}
deny|shape|sample|出てくる場所の行に end が無い|d["primers"][0]["occurrences"][0]["lineRange"] = {"start": 4}
deny|shape|sample|primers の id が kind をまたいで重複|d["primers"][1]["id"] = d["primers"][0]["id"]
deny|shape|sample|terms の id が重複|d["terms"].append({"id": "json", "label": "別の名前", "text": "意味"})
deny|shape|sample|terms の label が、別の id で重複|d["terms"].append({"id": "json-again", "label": "JSON", "text": "意味"})
deny|shape|sample|関連(seeAlso)に同じ id を 2 回|d["primers"][0]["seeAlso"] = ["shape-table", "shape-table"]
deny|shape|sample|primers の tests に同じ id を 2 回|d["primers"][1]["tests"] = ["unknown-key", "unknown-key"]
deny|shape|sample|primers の flows に同じ id を 2 回|d["primers"][1]["flows"] = ["explain", "explain"]
deny|shape|sample|primers の要素に terms を書く(消したキーは書けない)|d["primers"][0]["terms"] = ["json"]
deny|shape|sample|古い形のキー paragraphs を書く|d["primers"][0]["paragraphs"] = ["段"]
deny|shape|sample|passages がオブジェクト|d["primers"][0]["passages"] = d["primers"][0]["passages"][0]
deny|shape|sample|段の抜粋が 81 行|d["primers"][0]["passages"].append({"kind": "excerpt", "excerpt": {"path": "kept.txt", "start": 1, "end": 81}})
deny|shape|sample|出てくる場所の shas の要素が 40 桁でない|d["primers"][0]["occurrences"][0]["shas"] = ["89abcdef"]
deny|shape|sample|出てくる場所の shas に同じ sha を 2 回|o = d["primers"][0]["occurrences"][0]; o["shas"] = [o["shas"][0], o["shas"][0]]
deny|shape|sample|宣言(declaration)の段に code ではなく text を書く|d["primers"][0]["passages"][1] = {"kind": "declaration", "text": "def f(): ..."}
deny|shape|sample|強調の start が、抜粋の start − 1|d["primers"][0]["passages"].append({"kind": "excerpt", "excerpt": {"path": "kept.txt", "start": 2, "end": 4, "emphasis": [{"start": 1, "end": 2}]}})
deny|shape|sample|強調の end が、抜粋の end + 1|d["primers"][0]["passages"].append({"kind": "excerpt", "excerpt": {"path": "kept.txt", "start": 2, "end": 4, "emphasis": [{"start": 3, "end": 5}]}})
deny|shape|sample|強調の start が end より後|d["primers"][0]["passages"].append({"kind": "excerpt", "excerpt": {"path": "kept.txt", "start": 2, "end": 4, "emphasis": [{"start": 4, "end": 3}]}})
deny|shape|sample|テストの抜粋の強調が範囲の外|d["tests"][0]["excerpt"] = {"path": "kept.txt", "start": 2, "end": 3, "emphasis": [{"start": 4, "end": 4}]}
deny|shape|sample|引数の段の引数が 0 件|d["primers"][0]["passages"][2]["parameters"] = []
deny|shape|sample|要するにに、バッククォートの外の印になっていない二重の角括弧|d["primers"][0]["gist"] += " a[[b]]"
deny|shape|sample|注意の段の文に、閉じの二重の角括弧だけ|d["primers"][0]["passages"][3]["text"] += " ]]"
deny|shape|sample|印の id に空白|d["primers"][0]["gist"] += " [[a|b c]]"
deny|shape|sample|バッククォートの中に印の形(id は terms にある)|d["primers"][0]["gist"] += " `[[JSON|json]]`"
deny|shape|sample|印がバッククォートの対の途中にある|d["primers"][0]["gist"] += " `a [[JSON|json]] b`"
deny|shape|sample|閉じていないバッククォートの後ろの、印でない二重の角括弧|d["primers"][0]["gist"] += " x `[[0]]"
deny|shape|sample|バッククォートの外の、印でない二重の角括弧([[Prototype]])|d["primers"][0]["gist"] += " [[Prototype]]"
deny|ref|sample|関連(seeAlso)が primers に無い|d["primers"][0]["seeAlso"] = ["nope"]
deny|ref|sample|要するにの印の id が terms に無い|d["primers"][0]["gist"] = d["primers"][0]["gist"].replace("[[JSON|json]]", "[[JSON|nope]]")
deny|ref|sample|primers の tests が tests に無い|d["primers"][1]["tests"] = ["nope"]
deny|ref|sample|primers の flows が flows に無い|d["primers"][1]["flows"] = ["nope"]
deny|ref|sample|text の段の印の id が terms に無い|d["primers"][0]["passages"][0]["text"] = d["primers"][0]["passages"][0]["text"].replace("|pair]]", "|nope]]")
deny|ref|sample|引数の文の印の id が terms に無い|d["primers"][0]["passages"][2]["parameters"][0]["text"] = "読む [[JSON|nope]] の文字列"
deny|ref|sample|注意の段の印の id が terms に無い(kind をまたいで合わせた道筋でも拾う)|d["primers"][0]["passages"][3]["text"] = d["primers"][0]["passages"][3]["text"].replace("|duplicated]]", "|nope]]"); d["terms"] = [t for t in d["terms"] if t["id"] != "duplicated"]
deny|ref|sample|どの印からも指されない用語がある|d["terms"].append({"id": "unused", "label": "使わない語", "text": "意味"})
deny|code|sample|段の抜粋のパスが解説時点の sha に無い|d["primers"][0]["passages"].append({"kind": "excerpt", "excerpt": {"path": "missing.txt", "start": 1, "end": 1}})
deny|code|sample|段の抜粋の範囲の終わりがファイルの行数 + 1|d["primers"][0]["passages"].append({"kind": "excerpt", "excerpt": {"path": "kept.txt", "start": 5, "end": 6}})
CASES
)"

# 表の解説のファイルを 1 回の python でまとめて作る(`$work/case-<行番号>.json`)。ケースごとに
# 起動すると、この判定表の時間の半分が起動に消える。
printf '%s\n' "$cases" > "$work/cases.txt"
python3 - "$work" <<'PY'
import json, sys
work = sys.argv[1]
bases = {name: open(f"{work}/{name}.json", encoding="utf-8").read() for name in ("sample", "minimal")}
for number, line in enumerate(open(f"{work}/cases.txt", encoding="utf-8"), 1):
    fields = line.rstrip("\n").split("|", 4)
    if len(fields) < 5:
        continue
    d = json.loads(bases[fields[2]])
    raw = None
    exec(fields[4])
    open(f"{work}/case-{number}.json", "w", encoding="utf-8").write(raw if raw is not None else json.dumps(d, ensure_ascii=False))
PY

number=0
cases_before=$cases_reported
while IFS='|' read -r expected category base label change; do
  number=$((number + 1))
  [ -n "$label" ] || continue
  cp "$work/case-$number.json" "$work/case.json"
  report "$expected" "$(verdict "$category")" "$label"
done <<<"$cases"
report_cases_ran cases "$cases_before"

# ここから下は書き出したものを見るケース。
# $1 解説のファイルを作る基準, $2 変形。検査を走らせ、終了コードを返す(書き出し先は `$work/out.json`)
# 残りの引数は検査の後ろへ足す
run_build() {
  local base="$1" change="$2"
  shift 2
  make_case "$base" "$change"
  rm -f "$work/out.json"
  python3 "$builder" "$work/case.json" --pr "$pr" --out "$work/out.json" "$@" >/dev/null 2>&1
}

# 書き出したものに対する Python の表明。`out` が書き出したもの、`given` が渡した解説、`line_at(コミット, パス, n)` はそのコミットの
# そのファイルの n 行目(`sha` は解説時点の sha)。
# $1 表明。成り立てば pass
inspect_output() {
  [ -f "$work/out.json" ] || { echo unwritten; return; }
  python3 - "$work/case.json" "$work/out.json" "$1" "$repo" "$sha" <<'PY'
import json, subprocess, sys
given = json.load(open(sys.argv[1], encoding="utf-8"))
out = json.load(open(sys.argv[2], encoding="utf-8"))
sha = sys.argv[5]
# その commit のファイルの n 行目。開いた行の期待値を、この判定表に綴りを写さずフィクスチャから引く。
line_at = lambda rev, path, number: subprocess.run(["git", "-C", sys.argv[4], "show", f"{rev}:{path}"], capture_output=True, text=True, check=True).stdout.split("\n")[number - 1]
print("pass" if eval(sys.argv[3]) else "deny")
PY
}

with_excerpt='d["tests"][0]["excerpt"] = {"path": "kept.txt", "start": 2, "end": 3}'

run_build sample "" --repo "$repo"
report pass "$(inspect_output 'json.dumps(out, ensure_ascii=False) == json.dumps(given, ensure_ascii=False)')" "excerpt が無ければ、書き出すのは渡した解説と同じ JSON(キーの順も同じ)"

run_build sample "$with_excerpt" --repo "$repo"
report pass "$(inspect_output '"text" in out["tests"][0]["excerpt"] and json.dumps({**out, "tests": [{**out["tests"][0], "excerpt": {k: v for k, v in out["tests"][0]["excerpt"].items() if k != "text"}}, *out["tests"][1:]]}, ensure_ascii=False) == json.dumps(given, ensure_ascii=False)')" "埋め込みの無いファイルの抜粋に足すのは text だけ"
report pass "$(inspect_output 'out["tests"][0]["excerpt"]["text"] == "two\nthree"')" "text は作業ツリーではなく解説時点の sha の中身になる"

printf '{"before": true}\n' > "$work/out.json"
make_case sample 'd["version"] = 2'
python3 "$builder" "$work/case.json" --pr "$pr" --out "$work/out.json" --repo "$repo" >/dev/null 2>&1; status=$?
kept_out=deny
[ "$status" -eq 1 ] && [ "$(cat "$work/out.json")" = '{"before": true}' ] && kept_out=pass
report pass "$kept_out" "違反があれば終了コード 1 で、書き出し先のファイルを書き換えない"

run_build minimal "" --repo "$repo"; status=$?
written=deny
[ "$status" -eq 0 ] && [ "$(inspect_output 'out["version"] == 1')" = pass ] && written=pass
report pass "$written" "違反が無ければ終了コード 0 で、読める JSON を書き出す"

# パスはルートからなので、サブフォルダで走らせても同じファイルを読む(`--repo` を省くと今のフォルダ)。
make_case sample "$with_excerpt"
rm -f "$work/out.json"
(cd "$repo/sub" && python3 "$builder" "$work/case.json" --pr "$pr" --out "$work/out.json" >/dev/null 2>&1)
report pass "$(inspect_output 'out["tests"][0]["excerpt"]["text"] == "two\nthree"')" "サブフォルダで走らせても、ルートからのパスで同じ中身を読む"

run_build sample 'd["tests"][0]["excerpt"] = {"path": "noeol.txt", "start": 2, "end": 2}' --repo "$repo"
report pass "$(inspect_output 'out["tests"][0]["excerpt"]["text"] == "b"')" "末尾に改行の無いファイルの最終行まで入る"

# 技術の手引き(primers)の段の抜粋も、tests の抜粋と同じく解説時点の sha から中身を足す。
primer_with_excerpt='d["primers"] = [{"kind": "language", "id": "p", "category": "c", "label": "題", "gist": "要するに", "passages": [{"kind": "excerpt", "excerpt": {"path": "kept.txt", "start": 2, "end": 3}}], "occurrences": [{"path": "kept.txt", "text": "ここ"}]}]'
run_build minimal "$primer_with_excerpt" --repo "$repo"
report pass "$(inspect_output '"tests" not in out and out["primers"][0]["passages"][0]["excerpt"]["text"] == "two\nthree"')" "tests の無い解説でも、段の抜粋に作業ツリーではなく解説時点の sha の中身が入る"

two_passage_excerpts='ps = d["primers"][0]["passages"]; ex = lambda start, end: {"kind": "excerpt", "excerpt": {"path": "kept.txt", "start": start, "end": end, "emphasis": [{"start": end, "end": end}]}}; d["primers"][0]["passages"] = [ps[0], ex(1, 2), ps[1], ex(4, 5), *ps[2:]]; d["tests"][0]["excerpt"] = {"path": "kept.txt", "start": 2, "end": 3, "emphasis": [{"start": 2, "end": 2}]}'
run_build sample "$two_passage_excerpts" --repo "$repo"
report pass "$(inspect_output '[out["tests"][0]["excerpt"]["text"], out["primers"][0]["passages"][1]["excerpt"]["text"], out["primers"][0]["passages"][3]["excerpt"]["text"]] == ["two\nthree", "one\ntwo", "four\nfive"]')" "テストの抜粋と、1 節の 2 つの段の抜粋の 3 か所すべてに、それぞれの範囲の中身が入る"
report pass "$(inspect_output '[excerpt.pop("text") for excerpt in (out["tests"][0]["excerpt"], out["primers"][0]["passages"][1]["excerpt"], out["primers"][0]["passages"][3]["excerpt"])] and json.dumps(out, ensure_ascii=False) == json.dumps(given, ensure_ascii=False)')" "埋め込みの無いファイルの段の抜粋に足すのも text だけで、強調(emphasis)を含め、ほかは渡したとおり"

# 埋め込み(script / style の要素・JS などのヒアドキュメント)の中から始まる抜粋には、それを開いた行を足す。
# $1 パス, $2 始まりの行, $3 終わりの行。tests[0] の抜粋をそこへ置いて検査を走らせる
build_excerpt_on() {
  run_build sample "d[\"tests\"][0][\"excerpt\"] = {\"path\": \"$1\", \"start\": $2, \"end\": $3}" --repo "$repo"
}
opening_of='out["tests"][0]["excerpt"].get("openingLine")'
build_excerpt_on page.html 3 3
report pass "$(inspect_output "$opening_of == line_at(sha, 'page.html', 2)")" "script 要素の中から始まる抜粋に、それを開いた行が足される"
build_excerpt_on page.html 6 6
report pass "$(inspect_output "$opening_of == line_at(sha, 'page.html', 5)")" "style 要素の中から始まる抜粋に、それを開いた行が足される"
build_excerpt_on page.html 8 8
report pass "$(inspect_output "$opening_of is None")" "style 要素を閉じた行より後から始まる抜粋には足されない"
build_excerpt_on page.html 2 3
report pass "$(inspect_output "$opening_of is None")" "script 要素を開いた行そのものから始まる抜粋には足されない"
build_excerpt_on cases.sh 2 2
report pass "$(inspect_output "$opening_of == line_at(sha, 'cases.sh', 1)")" "JS のヒアドキュメントの中から始まる抜粋に、それを開いた行が足される"
build_excerpt_on cases.sh 5 5
report pass "$(inspect_output "$opening_of == line_at(sha, 'cases.sh', 4)")" "行頭のタブを除いて閉じる TS のヒアドキュメントの中から始まる抜粋に、それを開いた行が足される"
build_excerpt_on cases.sh 7 7
report pass "$(inspect_output "$opening_of is None")" "行頭のタブを除いて閉じる TS のヒアドキュメントの、タブ付きの区切りの行より後から始まる抜粋には足されない"
build_excerpt_on cases.sh 8 8
report pass "$(inspect_output "$opening_of is None")" "知らない区切り(CASES)のヒアドキュメントの中から始まる抜粋には足されない"
primer_in_script='d["primers"] = [{"kind": "language", "id": "p", "category": "c", "label": "題", "gist": "要するに", "passages": [{"kind": "excerpt", "excerpt": {"path": "page.html", "start": 3, "end": 3}}], "occurrences": [{"path": "page.html", "text": "ここ"}]}]'
run_build minimal "$primer_in_script" --repo "$repo"
report pass "$(inspect_output "out['primers'][0]['passages'][0]['excerpt'].get('openingLine') == line_at(sha, 'page.html', 2)")" "段の抜粋にも、それを開いた行が足される"

make_case sample 'd["primers"][0]["passages"].append({"kind": "excerpt", "excerpt": {"path": "missing.txt", "start": 1, "end": 1}})'
code_report="$(python3 "$builder" "$work/case.json" --pr "$pr" --out "$work/out.json" --repo "$repo" 2>&1)"
code_route=deny
[ "$code_report" = "[pr-explain-code] primers[0].passages[5].excerpt: missing.txt は $sha に無い" ] && code_route=pass
report pass "$code_route" "読めなかった段の抜粋は、primers[0].passages[n].excerpt の道筋で報告する"

make_case minimal ""
python3 "$builder" "$work/case.json" --pr "$pr" >/dev/null 2>&1; status=$?
bad_args=deny
[ "$status" -eq 2 ] && bad_args=pass
report pass "$bad_args" "書き出し先(--out)の無い呼び出しは引数の誤り"

# 検査の表そのものを見るケース。検査を 1 回だけ読み込み、ケースごとに `pass` / `deny` を 1 行ずつ出す。
# - 振る舞い(impact)の型の文字列のキーは、id と決めた 4 本(下の `excepted`)を除いて使う人の言葉(`user_text`)で書く。
#   型を足したときに規則を付け忘れると、コードの名前がそのまま振る舞いの画面に出る。id のキーは文ではないので除く。
#   4 本は仕様の場所のパス(ファイルの場所)・sha・関連 Issue の番号で、使う人の言葉ではない。4 本が実在し、決めた規則を
#   持つことも見る(道筋の名前を変えたときに、除く側だけが黙って空振りしないため)。
# - Variant の kind ごとのキーは、`routes_under` が kind をまたいで合わせて辿る。同じキーに kind ごとに別の規則を付けると、
#   合わせた道筋(印・抜粋を読む道筋と、ページが形を見る道筋)からどちらかの規則が黙って消える。
{ read -r user_text_keys; read -r variant_keys; } < <(python3 - "$builder" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("build_pr_explain", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
verdict = lambda holds: "pass" if holds else "deny"
routes = module.routes_under(module.Shapes["Explain"]["impact"].value, "impact")
excepted = {
    "impact.changed.specs[].path": "text",
    "impact.changed.specs[].shas": "sha",
    "impact.changed.relatedIssues[].issue": "count",
    "impact.keptSpecs[].path": "text",
}
scalars = {route: rule.rule for route, rule, _ in routes if isinstance(rule, module.Scalar) and rule != module.Id}
texts = [rule for route, rule in scalars.items() if route not in excepted]
others_are_user_text = len(texts) > 0 and all(rule == "user_text" for rule in texts)
excepted_hold = all(scalars.get(route) == rule for route, rule in excepted.items())
print(verdict(others_are_user_text and excepted_hold))
rules = [((name, key), field) for name, kinds in module.Variants.items() for fields in kinds.values() for key, field in fields.items()]
print(verdict(all(field == other for at, field in rules for other_at, other in rules if at == other_at)))
PY
)
report pass "$user_text_keys" "振る舞い(impact)の型の文字列のキーは、id と決めた 4 本(仕様の場所のパス 2 本・sha・関連 Issue の番号)を除いてどれも使う人の言葉(user_text)の規則を持ち、4 本は決めた規則(text / sha / count)を持つ"
report pass "$variant_keys" "どの Variant も、kind をまたいで同じキーは同じ規則を持つ"

report_documented_kinds "$builder"
report_covered_kinds "$builder" "$(kinds_in_categories "$cases" pr-explain-)"

exit "$cases_failed"
