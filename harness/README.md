# SpecBoard の開発ハーネス

[design-composer の 81ef6b7](https://github.com/DIO0550/design-composer/tree/81ef6b7ab9a061dcff938ca6bb9c0fba51996175) を基に移植した。規約は [AGENTS.md](../AGENTS.md) と [rules](../rules)、運用の入口は [implementation-flow](../.claude/skills/implementation-flow/SKILL.md) にある。他プロジェクトの過去のレビュー記録や実験結果は持ち込まない。

## 開発環境

Node 24、pnpm 10.33、Git、Bash、Python 3.10 以上、jq を用意し、リポジトリのルートで `pnpm install --frozen-lockfile` を実行する。prepare はこの clone の `core.hooksPath` を `harness/githooks` に設定する。独自の Git フックを利用している場合は導入前に設定を確認する。

- `pnpm check:harness` で push と同じ検査を実行する。比較先は `origin/main`。別の基点を使う場合は `BASE_SHA` を指定する。浅い clone で共通祖先を取得できない場合は履歴を取得して再実行する。
- `pnpm lint` は既存の Tauri 境界と oxlint、ハーネスの引数・ネスト、追加した TS の規約違反を検査する。`pnpm exec biome check` は既存の検査を全件に適用する。
- `python3 -m unittest discover -s harness/evals` はハーネス自体の評価器を検証する。ブラウザの検証には Chrome または Chromium とフォントが必要。実行ファイルは `CHROME_BIN` でも指定できる。

## 既存コードと新規コード

`check-added.py` は分岐点のファイルと現在のファイルを同じ検出器で検査する。ファイル名、診断、該当行の内容と出現数で比較するため、行の移動や空行の追加だけでは違反にしない。対象は新しい oxlint 設定、Biome プラグイン、引数と if 文、doc コメント、import、テストヘルパー、文書内のパス。検査に失敗した場合も停止する。既存違反の削減は次のマージから比較に反映される。

SpecBoard では共有ドメインを一段で配置し、外部 I/O は `src/lib/` に置く。Storybook では title の自動生成を許可し、明示した場合はフォルダと照合する。画像比較の UI 案は [SpecBoard](../docs/spec-board/spec-board.html) の Dark と Light を使う。

## GitHub での運用

1. 手動マージ後に Issue labels が不足する `flow:*` と `epic` を作成する。Issue テンプレートから作業種別を選び、通常 PR は `Closes #番号` で紐付ける。機能追加とバグ修正はテストの先行コミットまたは省略理由と代替検証を PR 本文に記録する。
2. 通常 PR は手動でマージする。Storybook の画像差分は確認した差分に対する `visual-approved` ラベルで承認する。未承認の差分や比較元の取得エラーは CI で失敗する。
3. マージ後の振り返りは [records](records/README.md) に 1 PR ずつ記録する。記録専用 PR も既定では手動マージ。自動化する場合は GitHub の auto-merge と main の必須チェックを設定してから、リポジトリ変数 `ENABLE_RECORD_AUTO_MERGE` を `true` にする。通常 PR は対象外。
4. PR 解説の公開はリポジトリ変数 `ENABLE_PR_EXPLAIN` が `true` のときだけ行う。CI は gh-pages に変更の地図と枠を配置する。個別の解説は [執筆手順](../.claude/skills/pr-explain/SKILL.md) に従う。既存の Storybook プレビューと画像比較レポートはこの設定に依存しない。
