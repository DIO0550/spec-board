# spec-board

mdファイルベースのプロジェクト管理デスクトップアプリケーションです。  
Tauri + React で構築し、開発者とAIエージェントが同じデータソース（mdファイル）でタスクを管理できます。

## 含まれるツール

| カテゴリ | ツール / バージョン |
| --- | --- |
| OS | Ubuntu 24.04 |
| Node.js | v24 (nodesource) |
| パッケージマネージャー | pnpm |
| Rust | stable (`rustup`) |
| Tauri CLI | v2 (`@tauri-apps/cli` / Node ベース。必要に応じて `pnpm tauri` で利用) |
| バージョン管理 | Git |
| GitHub CLI | gh |
| テスト | Playwright (ブラウザ依存パッケージ込み) |
| ターミナル | tmux |

## VS Code 拡張機能

- [ESLint](https://marketplace.visualstudio.com/items?itemName=dbaeumer.vscode-eslint)
- [Prettier](https://marketplace.visualstudio.com/items?itemName=esbenp.prettier-vscode) — 保存時に自動フォーマット

## 前提条件

- [Docker](https://www.docker.com/)
- [Visual Studio Code](https://code.visualstudio.com/)
- [Dev Containers 拡張機能](https://marketplace.visualstudio.com/items?itemName=ms-vscode-remote.remote-containers)

## 使い方

1. このリポジトリを **Use this template** でコピー、またはクローンします。
2. VS Code でプロジェクトを開きます。
3. コマンドパレット (`F1`) → **Dev Containers: Reopen in Container** を選択します。
4. コンテナのビルドが完了すると、開発環境が利用可能になります。

ポート **4000** と **4001** がホストへ自動転送されます。

## Tauri への依存を検査する

Node.js 24 で `pnpm install --frozen-lockfile` を実行した後、リポジトリ直下で `pnpm check:imports` を実行します。ローカルと frontend CI の `pnpm lint` でも同じ検査を実行します。

| 参照元 | 許可する参照 | 禁止する参照 |
| --- | --- | --- |
| `src/domains/` | ドメイン内の型や関数 | 公開 API を含む `src/lib/tauri/` 全体 |
| それ以外の Tauri 利用側 | `@/lib/tauri` | `@/lib/tauri/taskCommands/types` などの内部ファイル |
| `src/lib/tauri/` 内部 | `../types` や `@/lib/tauri/invokeWrapped` など | 自身の公開窓口 `@/lib/tauri`。相対指定や `index.ts` の明示も同様 |

対象は `src/` 配下の TypeScript と TSX です。`__tests__`、`test-fixtures`、`storybook` の各ディレクトリと `*.test.*`、`*.spec.*`、`*.stories.*` は除外します。型だけの import、再公開、文字列リテラルで参照先が分かる動的 import も検査します。

違反があると、参照元のファイルと行番号、参照先、修正方針をすべて表示し、終了コード 1 を返します。検査自体のテストは `pnpm test:run scripts/__tests__/check-tauri-imports.test.ts` で実行できます。

## プロジェクト構成

```
.devcontainer/
├── devcontainer.json   # Dev Container 設定
├── docker-compose.yml  # Docker Compose 定義
└── node/
    └── Dockerfile      # コンテナイメージ定義
```

## ライセンス

[MIT](LICENSE)
