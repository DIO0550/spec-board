# harness/records — マージ後の評価記録

マージされた PR 1 本につき `pr-<番号>.md` を 1 ファイル置く。書くのは `harness-record` スキル（`.claude/skills/harness-record/`）、数えて手を入れるのは `harness-growth` スキル（`.claude/skills/harness-growth/`）。

**`.claude/` の下には置かない。** ツール固有設定と評価データを分離し、マージごとに増える記録ファイルへ余計な編集承認が掛からないようにするため。

## 何のためにあるか

**人・bot・CI へ届いた指摘を、分類ごとに数えるための材料。** 指摘がレビューコメントに散っている限り横断集計できないため、分類タグを付けた形でマージのたびに 1 ファイル残す。

## 数え方

```bash
bash harness/records/count.sh               # 分類ごとの再発（人・bot・CI、不採用・誤検知を除く）・内部・通算・以降・起点
bash harness/records/count.sh --shrink      # 縮める側（行数のラチェット・判例へ落とす候補・装置の退役候補）
bash harness/records/count.sh --list <分類> # 窓が開いてからの指摘を 1 件 1 行で表示（不採用・誤検知の外部指摘を除く）
bash harness/records/count.sh --ratchet     # 常時ロードと harness-growth スキルの行数を予算と突き合わせる（pre-push と CI が呼ぶ）
bash harness/records/count-cases.sh         # 上の数え方・--list・--ratchet・--shrink の判定表（pre-push と CI が呼ぶ）
```

**通算ではなく「窓が開いてから」で数える**（通算は単調増加するため、介入が効いたかを表せない）。窓を閉じるのは、介入した回の記録に `harness-growth` が書く次の行である。窓は統合前の旧分類名ごとにも持ち、現行の分類名で書かれた行だけがその分類の窓をすべて閉じる（1 つの亜種への介入で、別の亜種に届いた指摘まで隠さないため）。

```markdown
- 対策済: `naming` 層=hook at pr-168
```

**サブエージェントの指摘は再発に数えない。** 観点を足すほど指摘が増えて再発に見えるため、数えると検証エージェントの饒舌さを最適化することになる。

**外部指摘の `不採用`・`誤検知` は `再発`・`通算`・`--list` および既定の表の行・`起点` の計算対象から除外する。** `採用`・`申し送り` と旧記録（`- 採否:` 行なし）は数え、内部指摘（`内部`・`--list` の内部行）と `--shrink` 節 3-1 は採否で除外しない。

## 書き方

形式と各語彙（層・出どころ・採否・すり抜け・分類）は `.claude/skills/harness-record/templates/record.md` を参照。

- 指摘 1 件 = 1 ブロック（まとめない）
- 指摘 0 件の回も記録を残す（「順調だった」もデータ）
- **過去の記録は書き換えない。** 判断が変わったら新しい記録に書く。旧語彙の分類は `count.sh` が集計時に現行の分類へ統合し、`- 採否:` 行の無い旧記録もそのまま数える

過去の記録から人のレビュー指摘を横断分析して計画レビュー観点を補った調査結果は [`harness/owner-review-findings.md`](../owner-review-findings.md) に残している。
