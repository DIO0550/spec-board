---
name: visual-parity
description: "SpecBoard の UI 案と対応する Storybook の画面を同じビューポートで撮影し、3枚の PNG と差の画素数を残す。実装を UI 案に揃えるとき、差の場所を調べるときに使う。main を基準にした Storybook VRT の確認や、操作途中の見え方の検証（verify-storybook）には使わない。"
---

# UI 案と Storybook を比べる

[UI 表示確認規約](../../../rules/ui-verification.md) に従い、[UI 案](../../../docs/spec-board/spec-board.html) の画面・状態に対応する story（編集画面全体を表示し同じ状態にできるもの。操作後なら `play` で再現するもの）を選んで比較する。操作途中の見え方は [verify-storybook](../verify-storybook/SKILL.md) で確かめる。

## 撮る

リポジトリルートで実行する。前提は Node 24・`pnpm install --frozen-lockfile` 済みの依存関係・Chrome または Chromium（PATH にない場合は `CHROME_BIN` で指定）。Linux で再現するときは CI と同じ `fonts-noto-cjk` を入れ、再撮影も同一 OS・ブラウザ・フォント環境で行う。

```bash
node .github/scripts/visual-parity.mjs \
  --design Dark \
  --story app--shell-board-composition
```

- **`--design`** は `Dark` または `Light` を指定する。
- **`--storybook-dir DIR`**: 同一コミットの静的 Storybook があれば再利用できる（省略時は一時領域へビルド）
- **`--out NEW_DIR`**: 親ディレクトリが存在する未使用パスを指定する。明示時は途中失敗でも撮影済み画像を残し既存出力を上書きしない（省略時は成功時のみ一時領域へ残し、失敗時は削除）
- **撮影条件**: UI 案は説明を除き上帯を含むモック枠全体を原寸で切り出し、Storybook は同寸・DPR 1 で描画する。どちらもフォントと描画完了を待ち、UI 案ファイル自体は書き換えない

## 比べて直す

1. **画像と終了結果を確認する。** 標準出力の `reportPath` にある `report.json` と同じ場所の `design.png`・`story.png`・`diff.png` を開く
   - `diff.png` は差分箇所だけをピンクで強調する（一致時は強調なしの基準画像）
   - `status: different` は比較成功で差がある状態（終了コード 0）。撮影不能や寸法不一致は非ゼロで止まる
2. **原因を切り分ける。** 差分と元画像 2 枚を突き合わせ、サンプルデータや状態のズレがあれば入力を揃え、フォント差が疑わしければ環境を合わせて撮り直す（閾値変更や色・領域の無視で差を隠さない）
3. **差が解消するまで繰り返す。** 寄せるべき差を実装側で直し、同じ画面・story・撮影条件で未使用の出力先へ撮り直す。差が 0、または個別に承認を得た意図的な差だけになるまで続ける
4. **証拠と承認を残す。** PR 本文に再現コマンド・元画像 2 枚と差分画像・差の画素数・確認結果を残す。UI 案と異なる形を残す場合は実装前に承認を得て、**対象画面・差の内容・残す理由**を PR 本文と対応 Issue の両方へ書く（差が出た結果だけでは承認済みと扱わない）

これは UI 案との比較であり、`main` を基準とする Storybook の VRT とは別に確認する。
比較 CLI 自体を変えたときは `node .github/scripts/visual-parity-cases.mjs` と `node --test .github/scripts/visual-parity-browser-cases.mjs` で判定表と実ブラウザの挙動を再確認する。
