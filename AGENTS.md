# SpecBoard — 実装規約

このリポジトリで実装を行う AI エージェントは、以下の規約に**必ず**従う。
各規約は `rules/` 配下にあり、以下の `@` import でコンテキストへ読み込まれる（`@` import が自動展開されない環境では、作業開始前に `rules/` 配下の全ファイルを明示的に読む）。

## プロジェクト構成

- フレームワーク: React 19 + Vite（Tauri v2 デスクトップアプリ）
- 言語: TypeScript（strict mode） / パスエイリアス: `@/*` → `src/*`（`tsconfig.json` / `vite.config.ts`）
- パッケージマネージャ: **pnpm**
- テスト: Vitest（happy-dom） / 表示確認: Chrome / Chromium / UI カタログ: Storybook
- Lint / Format: oxlint / Biome
- DevContainer 設定あり（`.devcontainer/`。ポート 4000 Vite / 4001 HMR / 6006 Storybook）
- 外部ランタイム依存: **原則禁止**（React / Tauri 本体・Tailwind CSS と devDependencies を除く）

## 規約一覧（常時ロード）

- @rules/architecture.md — フォルダ構造・依存方向・ロジックの帰属先・services / utils の責務
- @rules/consistency.md — 整合性境界・更新の入口・導出・feature の構成とネスト
- @rules/coding.md — コンパニオンオブジェクトパターン・イミュータブル・Result / Option・型による境界・禁止事項
- @rules/naming.md — 命名（名前と実体の一致・汎用語の禁止・ファイル名）
- @rules/testing.md — テスト配置・テストの書き方（ネスト禁止）
- @rules/hooks.md — useEffect / useState / useReducer / カスタムフックの使い方
- @rules/components.md — コンポーネント設計（Composition パターン）
- @rules/ui-verification.md — UI の表示確認手順（実ブラウザ・Storybook）

## 規範と判例を分ける

`rules/` に置くのは**規範**（こうする）だけとする。**判例**（この回こうだった / NG・OK の実例 / このリポジトリ固有のシンボル名 / PR 番号）は `harness/case-law/` に置き、**常時ロードしない**。

- 判断軸は「**別のリポジトリへ持っていって意味が通るか**」。通るなら `rules/`、通らないなら判例
- 判例を読むのは、**その分類で迷ったとき・指摘を受けたとき**と検証エージェントのみ。書き方は `harness/case-law/README.md` を参照

## 常時ロードは増やさない

**`AGENTS.md` + `rules/` の合計行数は、`harness/records/count.sh` の `always_loaded_cap` を超えない。** 足すなら同量を削る。上限は縮めたときに下げるだけで上げない（理由は [`harness/case-law/process.md`](harness/case-law/process.md)）。

- 検査: `bash harness/records/count.sh --ratchet`（pre-push と CI が実行し、実測と上限がずれていれば失敗する）
- 削り先を出せないなら、追加先は `rules/` ではなく判例かフックにする

## 実装の進め方

実装は `implementation-flow` スキル（`.claude/skills/implementation-flow/`）の手順で進める。
ゴールの確定 → タスクの分割 → 計画 → **計画の検証（`plan-reviewer`）** → 実装 → **実装の検証（観点別の `*-reviewer`）** → PR → マージ後の追記、までを 1 セットとする。

- 検証の観点は `.claude/agents/` のサブエージェントが定義する（常時ロードへ入れないため）
- **計画・却下した案・その理由はすべて Issue に追記する**（採用案だけ残すと、同じ案が再浮上した際に前回の却下理由が失われる）
- マージ後は `harness-record` スキル（`.claude/skills/harness-record/`）で評価を記録する

## タスクの分割

**タスクが大きくなりそうな場合は、Issue を分割して新たに登録する（種類は `implementation-flow` フェーズ 1「種類の確定」の手順 4）。**

- 判断軸は「**独立してマージできるか**」。片方だけ入っても壊れない単位が 2 つ以上見えたら分ける
- 分けたら、元の Issue に**分割した理由**とリンクを残し、分けた側にもスコープ外にした内容を明記する
- 分けないと決めた場合も、**その理由を Issue に書く**

## 着手した Issue は、その回で閉じる

**着手した Issue は、PR 本文の `Closes #<番号>` で閉じる。** 手動では閉じない（例外は PR を出さない `flow:investigation` のみ）。閉じる Issue を持たない PR は `.github/workflows/pr-closing-issue.yml` が落とす（例外は `harness-record` の記録 PR）。

- 続きが必要な作業は**新しい Issue を立てて元の Issue からリンクする**。閉じた Issue は再オープンしない（判断の変更は閉じたままコメントで残す → `implementation-flow` フェーズ 8）
- PR を出さずに止まった Issue と、子へ分割した親 Issue は open のままでよい

## 実装を始める前に

実装前・PR 前に以下の観点を重点確認する。

1. `rules/architecture.md`「ロジックの帰属先」「services はドメインを探してから使う」
2. `rules/coding.md`「エラーと不在の表現（Result / Option）」「値の語彙を型で閉じる」「不正な状態を型で表現できなくする（型による境界）」「関数のシグネチャ」
3. `rules/naming.md`「名前と実体を一致させる」「その名前が既に別の意味を持っていないか確認する」

迷ったら各 `rules/` 冒頭の判例リンク（`harness/case-law/`）を開く。

## 規約の更新

レビューで新しい判断基準が示されたら、その場の修正で終わらせない。**ルールに書くより先にフック化を検討する。** 機械的に判定できないものは判例（`harness/case-law/`）に置き、`rules/` は増やさない。

- 材料は `harness/records/` の記録を使い、`harness/records/count.sh` で集計する
- **人・bot・CI に届いた指摘が最後の介入より後に 2 回以上**ある分類にだけ、別の機会に `harness-growth` スキル（`.claude/skills/harness-growth/`）で手を入れる
- **規約を直すときは、同じファイル内の既存の記述・例と突き合わせる**（判定文・例・表の不整合を防ぐため）

## 設計判断の確認

層をまたぐ移動や既存モジュールの再配置など、**他の規約と衝突しうる変更**は、実装前に選択肢と根拠を示して確認する（独断で進めず判断だけを仰ぐ）。

## Issue に紐づいて起動したら、セッションの URL を Issue に残す

Issue に紐づく作業を始めたら、**着手した時点で**その Issue へ着手コメントを残す。実行環境にセッション URL（例: `https://claude.ai/code/session_<id>`）が発行される場合は必ず併記し、判断待ちで止まるときも選択肢と根拠に添える（着手コメントの URL 記載を CI / git hooks へ上げない理由は [`harness/case-law/process.md`](harness/case-law/process.md)）。着手の印はこのコメントが担うので、**自分で進める Issue には assign しない**（assign は自動起動ルーティンへ任せる合図になる → `implementation-flow` フェーズ 1・`.claude/hooks/block-issue-assign.sh`）。

## SpecBoard 固有の規約

### Rust バックエンド構成ルール

`src-tauri/crates/fs/`（サブクレート `spec-board-fs`）は **重い外部 crate に依存する処理を集約**するためのサブクレート。Cargo.toml レベルで依存を分離することで、外部ライブラリ差し替えの影響を 1 箇所に閉じ込めることが目的。本体クレート `spec-board` は `path = "crates/fs"` 経由でのみ参照する。

- **集約する**: 重い I/O / 走査 / OS 依存 / ネットワーク等を伴う crate
  - 例: `walkdir`（再帰走査）、`notify`（ファイル監視）、`reqwest`（HTTP）
- **集約しない**（本体 crate に直接置いてよい）: Rust エコシステムで事実上標準の型変換・派生系
  - 例: `serde` / `serde_json` / `serde_yaml_ng` / `thiserror` / `anyhow`
- **境界の漏出禁止**: `spec-board-fs` の各モジュールは `pub` API の型シグネチャに外部 crate の型を出さない（`std` の型と独自エラー型のみ）
  - 例: `walkdir::DirEntry` を返さず `Vec<PathBuf>` で返す、`walkdir::Error` を `std::io::Error` に詰め直す
- **tauri 非依存**: `spec-board-fs` は `tauri` に依存しない（IPC コマンド層は本体クレート側に置く）

#### モジュール記法（Rust 2018+ 新スタイル）

両クレートとも `mod.rs` を**一切使用しない**。ドメイン親ファイルは `xxx.rs`（`pub mod` 列挙のみ）、子モジュールは同名フォルダ内 `xxx/yyy.rs`（兄弟配置）。

- 例: `src-tauri/src/task.rs`（親、`pub mod create; pub mod frontmatter; ...`）+ `src-tauri/src/task/create.rs`（子）
- 単一ファイルドメイン（`src-tauri/src/state.rs` / `src-tauri/src/config.rs`）は親フォルダを作らずフラット配置のまま。テスト切り出しが必要な場合のみ `src-tauri/src/state/state_tests.rs` のように兄弟フォルダを併設する

#### 中粒度ドメイン構成

- **本体クレート `src-tauri/src/`**: `task` / `project` / `watcher_event` / `config` / `state` の 5 ドメイン
- **サブクレート `src-tauri/crates/fs/src/`**: `task` / `watcher` / `config` の 3 ドメイン
  - `watcher` 配下は `core` / `handle` / `write_ignore` の 3 子モジュール（旧 `watcher.rs` → `watcher/core.rs`、旧 `watcher_handle.rs` → `watcher/handle.rs` にリネーム済み。`watcher::watcher` のような冗長表現を避けるため）

#### テスト配置

- `#[cfg(test)] mod tests { ... }` インラインは**禁止**。同階層に `{basename}_tests.rs` を切り出して `mod` 宣言で読み込む
- 親ファイルが `xxx.rs` で子テストが同階層 `xxx_tests.rs` の場合（兄弟配置）は `#[cfg(test)] #[path = "xxx_tests.rs"] mod xxx_tests;` のように **`#[path]` 属性が必須**
- 親ファイルが上位 `xxx.rs` で子テストが `xxx/xxx_tests.rs` の場合（親+子フォルダ）は `#[cfg(test)] mod xxx_tests;` のみで OK（標準解決）

## コンポーネント・フック・ライブラリ規約

### 宣言

- 宣言はアロー関数 + named export を基本とする。`export default` は禁止。
  - 例外: `src/App.tsx`（ルートコンポーネント）は named export だがフォルダ化対象外。
- Props は `type XxxProps = {...}` を定義し、`const Xxx = ({ ... }: XxxProps) => {...}` で分割代入して受けることを基本とする（引数を `props` でまとめて受けてもよい）。
- `React.FC` / `FunctionComponent` は使用しない。

### フォルダ構造

- コンポーネント / カスタムフック / `src/lib/` 配下のモジュールは `{Name}/index.{ts,tsx}` に配置する。
- テストは同階層の `__tests__/` 配下に置く。
- テスト命名:
  - 単一カテゴリのみ: `index.test.ts` または `index.test.tsx`
  - カテゴリ別複数: `__tests__/{対象名}.{カテゴリ}.test.{ts,tsx}`（例: `Board.rendering.test.tsx`, `Column.interaction.test.tsx`）
- invoke ラッパ (`src/lib/tauri/`) は **1 関数 = 1 フォルダ + `index.ts`** 構成に統一する。
  - 配置: `src/lib/tauri/{feature}/{functionName}/index.ts`（フォルダ名は camelCase で関数名と一致）。
  - 共通型: feature 内で公開する型は原則 `src/lib/tauri/{feature}/types.ts` に集約する。関数 1 本のみの feature では `types.ts` を作らず関数ファイルへの同居も可。
  - feature 単位の barrel (`{feature}/index.ts`) は作成せず、`src/lib/tauri/index.ts` を唯一の公開 API とする。
  - 関数ファイル / `types.ts` から root barrel `@/lib/tauri` を import してはならない（循環参照防止）。`invokeWrapped` / `tauriError` への参照は個別 alias (`@/lib/tauri/invokeWrapped`, `@/lib/tauri/tauriError`) を使い、同 feature 内 `types.ts` は隣接相対 (`../types`) で参照する。
- 例外:
  - `src/App.tsx` はルートコンポーネントとしてフラット配置を維持する。
  - `src/types/*.ts` は型定義ファイルのためフォルダ化対象外。

### import パス

- `@/` alias を使用する（`tsconfig.json` / `vite.config.ts` に設定済み）。
  - 深い相対パス（`../../../foo`）は `@/lib/tauri` に統一する。
  - 同一ディレクトリ内や隣接フォルダ（`./Name` / `../Name`）は相対のまま可。
- import 先はフォルダ名までを推奨（`@/components/ConfirmDialog` 等。末尾の `/index` は書かない）。

## TypeScript 開発ルール

TypeScript コードを変更するすべての作業で、以下のスキルを **Skill ツールで実行**すること。
`.Codex/projects/**/memory/` のメモリに過去の内容があっても省略せず、必ず Skill ツールで最新版を読み込むこと。

| タイミング | スキル | 呼び出し方 |
|:--|:--|:--|
| 実装開始時 | `implementation-workflow` | `/implementation-workflow` |
| コーディング中 | `coding-standards` | `/coding-standards` |
| テスト作成時 | `tdd` | `/tdd` |
| テスト作成時 | `testing` | `/testing` |
| コードレビュー時 | `typescript-code-review-skill` | `/typescript-code-review-skill` |
| パフォーマンス確認時 | `typescript-performance-review-skill` | `/typescript-performance-review-skill` |

## Rust 開発ルール

### スキルの呼び出し方法（必須）

スキルを「参照」する際は、必ず Skill ツール（`/スキル名` コマンド）を使用してスキルの内容をロードすること。
スキルの名前を知っているだけでは不十分であり、実際に Skill ツールを呼び出してスキル定義を読み込むこと。

> **禁止**: スキル名を記憶だけで参照し、Skill ツールを呼び出さずに作業を進めること
>
> **必須**: 該当スキルを Skill ツールで呼び出し、ロードされた内容に従って作業すること

### メモリの読み込み（必須）

作業開始時に `.Codex/projects/` 配下の `memory/` ディレクトリを必ず確認し、メモリファイルが存在する場合はすべて読み込むこと。
メモリが存在するかどうかに関わらず、必ず確認を行うこと。メモリが存在する場合は、関連性の有無を問わずすべて読み込む。

> **禁止**: メモリが無いと仮定して確認をスキップすること
>
> **禁止**: 「関連がなさそう」と判断してメモリの読み込みをスキップすること
>
> **必須**: 毎回メモリディレクトリを確認し、存在するファイルはすべて読み込むこと

### スキル参照ガイド

Rust コードを変更するすべての作業で、以下のスキルを Skill ツールで呼び出すこと。

| タイミング | スキル | 呼び出し方 |
|:--|:--|:--|
| 実装開始時 | `implementation-workflow` | `/implementation-workflow` |
| コーディング中 | `coding-standards` | `/coding-standards` |
| テスト作成時 | `tdd` | `/tdd` |
| テスト作成時 | `testing` | `/testing` |

## 仕様変更時のドキュメント更新

- 仕様（公開API、データ形式、画面挙動、設定項目など）が変わった場合は、`docs/spec-board/` 配下の該当 spec ドキュメント（`task-format-spec.md` / `board-view-spec.md` / `file-system-spec.md` / `task-card-spec.md` / `config-spec.md` / `index.md` 等）を必ず同じ PR で更新する。
- spec ドキュメントとコードの実装が乖離した場合は、ドキュメント側を信頼の source of truth として扱い、コード変更時に追従させる。
- ドキュメント更新が不要な実装変更（純粋なリファクタリング、内部実装の最適化など）は、その旨を PR 説明や commit メッセージで明記する。

## 実装ガイドの作成（`docs/impl/`）

仕様（何を実現するか）は `docs/spec-board/`、実装方針（なぜそう書いたか）は `docs/impl/{対象名}.md` に書く。

- **読者は Rust 初心者である前提で書く**。所有権・`Option`・`FnOnce`・`Drop` 順序など、初学者が引っかかる概念は都度補足する
- 形式や項目立てに決まったテンプレートは設けない。設計判断の根拠が伝わればよい

## Common Commands

リポジトリルートで実行する。

```bash
pnpm install              # 依存関係のインストール
pnpm run dev              # 開発サーバー起動（Vite / ポート 4000）
pnpm run build            # プロダクションビルド（tsc -b && vite build）
pnpm run typecheck        # TypeScript 型チェック（tsc -b）
pnpm run test             # Vitest（watch モード）
pnpm run test:run         # Vitest 全テスト実行（CI 向け）
pnpm run lint             # Tauri 境界・ハーネス・oxlint
pnpm check:harness        # pre-push と同じ検査
pnpm run lint:fix         # oxlint 自動修正
pnpm exec biome check     # Biome の lint / format 検査（CI と同じ。oxlint とは別ステップ）
pnpm exec biome check --write  # Biome の自動修正（整形はこれで通す）
pnpm run storybook        # Storybook 起動（ポート 6006）
pnpm run tauri dev        # Tauri アプリ起動
```
