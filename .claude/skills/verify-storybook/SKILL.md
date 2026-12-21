---
name: verify-storybook
description: "Storybook の実ブラウザで UI の操作と表示を検証し、PNG と確認結果を残す。編集画面の確認、Issue に指定された UI の再現、ドラッグ中の撮影、操作の前後を比較するときに使う。"
---

# Storybook で動作を検証する

対象の story・操作・期待する見え方を先に確認する。操作による状態変化を確かめる場合は、固定 props の単体 story ではなく編集画面全体を組む story（`OpenedDocumentEditor` 等）を選ぶ（編集画面を開く導線は Tauri の IPC・ダイアログに依存するため、開発サーバーではなく Storybook を使う）。

## 一度で実行する

リポジトリルートで実行する。前提は Node 24・`pnpm install --frozen-lockfile` 済みの依存関係・Chrome または Chromium（PATH にない場合は `CHROME_BIN` で指定）。

```bash
node .github/scripts/verify-storybook.mjs \
  --story features-editor-openeddocumenteditor--absolute-node \
  --steps .claude/skills/verify-storybook/examples/add-edit-drag.json
```

- **`--story ID` の代替指定**: `--title 'features/editor/OpenedDocumentEditor' --name '絶対配置のノードがある編集画面'` も使える（完全一致で一意に決まらないと失敗する）
- **`--storybook-dir DIR`**: 対象コミットの静的 Storybook ビルドがあれば再利用できる（省略時は毎回一時ディレクトリへビルド。再利用時は対象コミット一致を確かめる）
- **`--out DIR`**: 出力先（標準出力・`report.json`・画像）を未使用ディレクトリで明示できる（省略時は新規一時ディレクトリに出力し、場所は `reportPath` へ出る）

## 操作を指定する

`--steps FILE` に JSON 配列を渡す。操作は配列順に実行される。要素は一意な CSS セレクター（可能なら `aria-label` 等）で指定する。

| `kind` | フィールド |
| --- | --- |
| `click` / `double-click` | `selector` |
| `fill` | `selector`、テキスト入力欄に入れる `value` |
| `press` | `key`（Enter / Escape / Tab / Backspace） |
| `pointer-down` | `selector` または画面内の `x` と `y` |
| `pointer-move` | `x` と `y`、または現在位置からの `dx` と `dy` |
| `pointer-up` | 省略すると現在位置。位置を指定するなら `x` と `y` |
| `expect-visible` | `selector` と、何を確かめるかを書く `description` |
| `expect-text` | `selector`、前後の空白を除いた表示文言との完全一致値 `expected`、`description` |
| `capture` | 拡張子のない一意な画像名 `name`（英数字で始め、英数字・ハイフン・アンダースコアを使用）と `description` |

ドラッグ中の撮影は `pointer-down` → `pointer-move` → `capture` → `pointer-up` の順に並べ、押下中の画面を撮る。`capture` 省略時は成功時の最終画面を撮り、静止画だけなら `--steps` を省略してよい。

## 何を確かめたか残す

1. **レポートを確認する。** `report.json` で選ばれた story と各チェックの期待値・観測値を見る（不成立時は非ゼロ終了。撮影済み画像と停止理由を確認する）
2. **PNG を目視確認する。** 崩れ・重なり・はみ出しがなく意図した見え方か（ドラッグ中は操作対象が映っているかも）を確かめる。自動チェック通過だけでは目視の代わりにならない
3. **証拠を残す。** 作業ログや PR に取得コマンド・確認対象・結果と画像を添える（VRT のベースライン比較や撮影範囲検査の代わりにはしない）

手動で story を調べる場合は `pnpm storybook`（ポート 6006）を起動し、`http://localhost:6006/index.json` で ID を引いて `http://localhost:6006/iframe.html?id=<storyId>&viewMode=story` を開く。
検証 CLI 自体を変えたときは `node .github/scripts/verify-storybook-browser-cases.mjs` で、入力先・押下先・クリップ境界を実ブラウザで再確認する。
