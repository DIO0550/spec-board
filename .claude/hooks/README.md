# .claude/hooks — 実装規約の強制フック

`rules/` 配下の実装規約を**強制**するためのフックスクリプト置き場（`.claude/settings.json` から配線）。

## 強制している規約

| スクリプト | イベント | 内容 |
| --- | --- | --- |
| `block-npx.sh` | `PreToolUse`（Bash） | **npx / pnpm dlx 禁止**。パッケージは `pnpm add` で導入して使う |
| `block-lint-suppress.sh` | `PreToolUse`（Edit/Write） | **lint 抑制コメント禁止**。`biome-ignore` / `eslint-disable` / `oxlint-disable` の追加を拒否。検出器異常終了時は止めずに通知 |
| `post-edit-lint.sh` | `PostToolUse`（Edit/Write） | **編集後の自動リント**。oxlint / Biome の自動修正後の診断と、ネスト・仮引数の検査結果を通知する |
| `check-test-rules.sh` | `PostToolUse`（Edit/Write） | **テスト規約検証**（`rules/testing.md`）。`describe` 禁止・テスト内条件分岐禁止・命名・`__tests__/` 配置を検査 |
| `pre-push-typecheck.sh` | `PreToolUse`（Bash） | **push 前の型チェック**（`pnpm run typecheck`） |
| `pre-push-lint.sh` | `PreToolUse`（Bash） | **push 前の全体 lint**（oxlint / Biome） |
| `pre-push-test-rules.sh` | `PreToolUse`（Bash） | **push 前の全体テスト規約検査**（全 `*.test.ts(x)`） |
| `check-test-helper-duplication.sh` | `PostToolUse`（Edit/Write） | **テストヘルパー重複検出**（`rules/testing.md`）。編集ファイルに関わる完全一致ヘルパーを通知 |
| `check-doc-comments.sh` | `PostToolUse`（Edit/Write） | **doc コメント検証**（`rules/coding.md`）。doc 欠落・`@param` / `@returns` / `@throws` 欠落を通知 |
| `pre-push-doc-comments.sh` | `PreToolUse`（Bash） | **push 前の doc コメント検査**（`src/` 全体） |
| `pre-push-import-rules.sh` | `PreToolUse`（Bash） | **push 前の import 規約検査**（`rules/architecture.md`。種別は `.claude/hooks/lib/import-rule-violations.py` docstring） |
| `pre-push-story-titles.sh` | `PreToolUse`（Bash） | **push 前の story の `title` 検査**（種別は `.claude/hooks/lib/story-title-violations.py` docstring） |
| `pre-push-added-component-stories.sh` | `PreToolUse`（Bash） | **push 前の追加されたコンポーネントのストーリー検査**（`origin/main` から足したコンポーネント。種別は `.claude/hooks/lib/added-component-story-violations.py` docstring） |
| `pre-push-named-paths.sh` | `PreToolUse`（Bash） | **push 前の名指ししたパスの検査**（種別は `.claude/hooks/lib/named-path-violations.py` docstring） |
| `pre-push-test-helper-duplication.sh` | `PreToolUse`（Bash） | **push 前のテストヘルパー重複検査**（`src/` の `__tests__/` 全体） |
| `post-merge-review.sh` | `PostToolUse`（Bash/MCP） | **マージ後の振り返り提示**。PR マージを検知し Issue 追記・評価記録を促す |
| `hook-canary.sh` | `PreToolUse`（Bash） | **カナリア**。`echo hook-canary` を必ず deny（通った場合の切り分けは後述） |
| `session-url-notice.sh` | `SessionStart` | **セッション URL 提示**（`AGENTS.md`）。URL と対象 Issue 番号（`claude/issue-<N>-...` 時）を提示し、重複着手を確認させる |
| `record-firings.sh` | `SessionStart` + `PostToolUse`（Skill/Task/Agent） | **スキル・サブエージェントの発火ログ**。tmp のセッション別ログへ追記し、`harness-record` と `block-parent-session-edit.sh` が読む |
| `track-verification-agent-activity.sh` | `PreToolUse` + `PostToolUse`（Task/Agent） | **作業ツリー書換エージェントの実行中フラグ**。`plan-reviewer` / `test-reviewer` / `implementer` のマーカーを管理し、`run_in_background: true` を拒否 |
| `block-git-during-verification-agent.sh` | `PreToolUse`（Bash） | **作業ツリー書換エージェント実行中の git 操作拒否**。マーカー有効期間中の `git add` / `commit` / `push` を deny |
| `block-parent-session-edit.sh` | `PreToolUse`（Edit/Write） | **`implementation-flow` 中の親セッション編集拒否**（`implementation-flow`「役割の分担」） |
| `block-issue-without-flow-kind.sh` | `PreToolUse`（Bash/MCP） | **種類・共通 4 節不足の Issue 作成拒否**（`.claude/hooks/lib/issue-flow-kind-violations.py` docstring 参照） |
| `block-issue-assign.sh` | `PreToolUse`（Bash/MCP） | **自リポジトリの Issue への assignee 付与を拒否**（`AGENTS.md`・`parallel-issue-work`。形は `.claude/hooks/lib/issue-assign-violations.py` docstring 参照） |
| `block-issue-comment-format.sh` | `PreToolUse`（Bash/MCP） | **自リポジトリへの Issue コメントの先頭 2 行を検査**。[書式と対象](../skills/implementation-flow/issue-comment-format.md)を外れたときに拒否 |
| `block-git-add-all.sh` | `PreToolUse`（Bash） | **一括ステージング禁止**（`git add -A` / `--all` / `.` / `-a` を拒否。引用符・ヒアドキュメント内は除外） |
| `block-commit-md-heading.sh` | `PreToolUse`（Bash） | **コミット本文の行頭 `#` 禁止**（`commit` スキル「書式」） |
| `block-protected-branch-edit.sh` | `PreToolUse`（Edit/Write/MultiEdit/NotebookEdit） | **保護ブランチでの編集禁止**（対象ブランチはフック内の `protected_branches`） |

## 配線

[`.claude/settings.json`](../settings.json) の `hooks.SessionStart` / `hooks.PreToolUse` / `hooks.PostToolUse` から参照する（パスは `${CLAUDE_PROJECT_DIR:-.}` 基準）。`.claude/hooks/lib/` はフック本体から読む共有部品と判定表（`*-cases.sh`）の置き場であり、`settings.json` からは直接参照しない。

| ファイル | 使う側 | 内容 |
| --- | --- | --- |
| `.claude/hooks/lib/test-conditionals.awk` | `check-test-rules.sh` / `pre-push-test-rules.sh` | `test()` / `it()` ブロック内の `if` / `else` / `switch` を行番号付きで出力 |
| `.claude/hooks/lib/duplicate-test-helpers.py` | 編集・push 前フック / `harness/githooks/pre-push` / `frontend.yml` / `.github/scripts/check-added-test-helper-duplication.sh` | `__tests__/` 横断で本体が完全一致するヘルパーを検出（`--all` / `--lines` / `--base-root`） |
| `.claude/hooks/lib/missing-doc-comments.py` | 編集・push 前フック / `harness/githooks/pre-push` / `frontend.yml` | `src/` ファイル直下宣言とコンパニオン直下メソッドの doc 欠落・項目欠落を検出 |
| `.claude/hooks/lib/test-rules-scan.sh` | `pre-push-test-rules.sh` / `harness/githooks/pre-push` | 指定ルート配下の全 `*.test.ts(x)` を検査（違反時 exit 1） |
| `.claude/hooks/lib/lint-suppressions.py` | `block-lint-suppress.sh` / `.github/scripts/check-added-lint-suppressions.sh` | 未許可の lint 抑制コメント行を報告（例外判定を共有） |
| `.claude/hooks/lib/import-rule-violations.py` | `pre-push-import-rules.sh` / `harness/githooks/pre-push` / `frontend.yml` | import 規約の違反を報告（種別は docstring 参照） |
| `.claude/hooks/lib/ts_sources.py` | `src/` を見る Python の検出器ほか（読む側と読むものは docstring 参照） | `src/` 走査・報告形式・CLI 引数・`feature_of()`（Python import 名のためアンダースコア区切り） |
| `.claude/hooks/lib/named-path-violations.py` | `pre-push-named-paths.sh` / `harness/githooks/pre-push` / `frontend.yml` | `.ts` / `.tsx` コメントと `.md` 全文の実在しないパス参照を報告（種別は docstring 参照） |
| `.claude/hooks/lib/story-title-violations.py` | `pre-push-story-titles.sh` / `harness/githooks/pre-push` / `frontend.yml` | story の `title` 違反を報告（種別は docstring 参照） |
| `.claude/hooks/lib/added-component-story-violations.py` | `pre-push-added-component-stories.sh` / `harness/githooks/pre-push` / `frontend.yml` | base から足したコンポーネントのストーリーと印の違反を報告（種別は docstring 参照） |
| `.claude/hooks/lib/issue-flow-kind-violations.py` | `block-issue-without-flow-kind.sh` | Issue 作成呼び出しの作業の種類と共通 4 節を検査（種別・書式は docstring と定数参照） |
| `.claude/hooks/lib/issue-assign-violations.py` | `block-issue-assign.sh` | Issue への assignee 付与呼び出しを検出（字句分割は `issue-flow-kind-violations.py` を共有、形は docstring 参照） |
| `.claude/hooks/lib/issue-comment-format-violations.py` | `block-issue-comment-format.sh` | 自リポジトリの Issue コメントの書式を検査。Bash の字句分割は `issue-flow-kind-violations.py` と共有し、書式不正の共有経路だけ Issue と PR を照会して区別 |
| `.claude/hooks/lib/pre-tool-use-deny.sh` | `block-issue-without-flow-kind.sh` / `block-issue-assign.sh` / `block-issue-comment-format.sh` | `jq` を使わずに PreToolUse の拒否理由を JSON にする |
| `.claude/hooks/lib/pre-push-detector.sh` | `pre-push-*.sh`（検出器呼び出し 6 本） | `git push` 時のみ検出器を実行し、違反または異常終了時に deny JSON を返す（`deny_on_violations` / `deny_on_all_src_failure`） |
| `.claude/hooks/lib/edit-detector.sh` | `block-lint-suppress.sh` / `check-doc-comments.sh` / `check-test-helper-duplication.sh` | 編集時フックの共通処理。検出器異常終了時は編集を止めず `additionalContext` で通知 |
| `.claude/hooks/lib/hook-input.sh` | `record-firings.sh` / `track-verification-agent-activity.sh` / `block-git-during-verification-agent.sh` / `block-parent-session-edit.sh` | jq なしで標準入力 JSON から文字列値を取り出す `extract` |
| `.claude/hooks/lib/firings-log.sh` | `record-firings.sh` / `block-parent-session-edit.sh` | 発火ログのパスを組み立てる `firings_log_path <session_id>` |
| `.claude/hooks/lib/command-literals.sh` | `block-git-add-all.sh` / `block-commit-md-heading.sh` | `heredoc_bodies` と `command_line_outside_literals`（POSIX awk / sed 近似） |
| `.claude/hooks/lib/cases-report.sh` | `.claude/hooks/lib/*-cases.sh`・`.github/scripts/*-cases.sh`・`harness/records/count-cases.sh`・`harness/githooks/lib/check-tally-cases.sh`（計 34 本） | 判定表の共通 5 機能（判定読取・`report` / `cases_failed`・検出器種別照合・末尾文照合・実行件数照合） |
| `.claude/hooks/lib/cases-fixtures.sh` | 判定表 12 本 | 判定表共通のスタブ・入力生成・`report_bash_call_cases` |
| `.claude/hooks/lib/issue-flow-kind-fixtures.sh` | `.claude/hooks/lib/issue-flow-kind-cases.sh` / `.claude/hooks/lib/issue-flow-kind-real-gh-cases.sh` | Issue 作成判定表 2 本の共通フィクスチャ |
| `.claude/hooks/lib/*-cases.sh`（19 本） | `harness/githooks/pre-push` / `frontend.yml` の `rules-check`（`issue-flow-kind-real-gh-cases.sh` のみ CI 専用） | 各検出器・フック・共通部品の判定表（詳細は各ファイル冒頭コメントと下の「判定表をどの層へ置くか」を参照） |

## 強制力の序列 — フックが発火しない実行環境がある

リモート実行環境では `.claude/settings.json` の配線が読み込まれない場合があり、**フェイルオープンかつサイレント**なため通ったのか未検査かを区別できない。したがって強制力の序列は次のとおりとする。

| # | 層 | 効く範囲 | タイミング | 置き場所 |
| --- | --- | --- | --- | --- |
| 1 | CI | 無条件 | push の後 | `.github/workflows/` |
| 2 | git hooks | クライアント非依存 | push の前 | [`harness/githooks/`](../../harness/githooks/README.md) |
| 3 | Claude Code hooks | CLI 起動セッションのみ | 編集・コマンドの直前 | ここ |
| 4 | skill / rules | お願いベース | 読まれたとき | `.claude/skills/` / `rules/` |

**push 前検査の強制は git hooks（層 2）が担う。** ここの `pre-push-*` は同じスクリプト（`.claude/hooks/lib/`）を編集中に走らせる最速フィードバック層とする。`harness-growth` で `hook` 層へ置くときは層 1 または層 2 に置き、必要なら層 3 を共有版として足す。

### カバー範囲と残る穴

git hooks へ移せるのは **push 前に痕跡が残る検査だけ**。下の表で CI 代替が「無し」の行は、層 3 が発火しない環境では効かない。

| 効かなくなるもの | CI / 層 2 の代替 |
| --- | --- |
| `block-lint-suppress.sh` | **あり**。`.github/scripts/check-added-lint-suppressions.sh` が追加行を CI と `pre-push` で検査（`.claude/hooks/lib/lint-suppressions.py` 共有） |
| `post-edit-lint.sh` / `check-test-rules.sh` / `check-doc-comments.sh` / `check-test-helper-duplication.sh` | **あり**。`pre-push` と CI（lint は `check`、ほかは `rules-check`）が全体検査する（即時性のみ失われる） |
| `block-npx.sh` | **無し**（push 時に痕跡が残らない） |
| `block-git-during-verification-agent.sh` | **無し**（実行タイミング起因でコミット後に痕跡が残らない） |
| `session-url-notice.sh` | **無し**（着手時の案内のみ。ガードは破れない） |
| `record-firings.sh` | **無し**（見出しなしログは計測対象外扱い。ただし `block-parent-session-edit.sh` も連動して素通りする） |
| `block-parent-session-edit.sh` | **無し**（誰が編集したかはコミットに残らない） |
| `block-issue-without-flow-kind.sh` | **無し**（Issue 作成は push と独立） |
| `block-issue-assign.sh` | **無し**（Issue 操作は push と独立） |
| `block-issue-comment-format.sh` | **無し**（投稿時の検査。判定表は層 1・2 でも実行するが、実際の投稿は検査しない） |
| `block-git-add-all.sh` | **無し**（ステージ手段はコミットに残らない） |
| `block-commit-md-heading.sh` | **無し**（コミット本文に残るため層 1・2 へ移設可能） |
| `block-protected-branch-edit.sh` | **無し**（層 1・2 には無い。このフックは編集ツールだけを止め、ローカルの main へのコミットはフックが発火していても止めない。GitHub 側は main のルールセットに必須チェックがあり（一覧は `frontend.yml` の `check` ジョブのコメント）、push 時の GitHub 側の拒否は未確認） |

`post-edit-lint.sh` は編集したファイルだけを検査し、違反や解析失敗を `additionalContext` で知らせる。編集自体は拒否しない。ネスト 3 段と仮引数 3 個の上限は、`src/` の TypeScript（.ts / .tsx / .mts / .cts）と[ハーネスの Python・Shell](../../harness/githooks/README.md#ネストと仮引数の上限)に適用する。Claude Code の `pre-push-lint.sh` は仮引数と Python・Shell を検査しない。Git の `pre-push` と CI が全件を検査する。

TypeScript 独自の if 文の判定（`&&` / `||` / 三項演算子の直書き・else を持たない if の then に、else を持たない if だけを置く入れ子・`else if` と `else { if }`）は `pnpm run lint` を呼ぶ層 1・2 のみで検査する。Claude Code の編集後・push 前 lint はこの判定を実行しない。

各フックが発火する環境でも残る主な穴:

- **`block-parent-session-edit.sh`**: Skill ツールを通らない起動（スラッシュコマンド直接入力や手順直読み）は `skill` 行がログに残らない / `NotebookEdit`・`MultiEdit` は matcher 外 / Bash 経由の書き換え（`sed -i` 等）や `..`・symlink を挟む未正規化パスは見ない
- **`block-issue-without-flow-kind.sh`**: `bash -c`・`eval`・スクリプト・`gh alias`・GraphQL・UI 作成は見ない / `export GH_REPO` や変数展開・算術 `((…))` 内 `<<` は安全側で止める / `cd sub && … --body-file rel.md` は `cwd` 基準で読む / 対話中か・人が選んだかは判定しない（詳細は `.claude/hooks/lib/issue-flow-kind-cases.sh` の `miss` / `deny`）
- **`block-issue-comment-format.sh`**: `python3` が使えない場合は素通り。直接の投稿経路以外の範囲や宛先を確認できない場合の扱いは[経過コメントの書式](../skills/implementation-flow/issue-comment-format.md#投稿前の検査)参照
- **`block-git-add-all.sh` / `block-commit-md-heading.sh` / `block-protected-branch-edit.sh`**: 取りこぼしと止めすぎは各判定表（`git-add-all-cases.sh` / `commit-md-heading-cases.sh` / `protected-branch-edit-cases.sh`）で固定。前 2 本は jq 不在時・awk/sed 異常終了時は素通り。`block-protected-branch-edit.sh` は編集先ではなくフックの作業ディレクトリでブランチを判定し、Bash 経由の書き換えは見ない
- **プラグイン無効化**: `.claude/settings.json` で `git-workflow-plugin` / `workflow-automation-plugin` を無効化している（ローカル設定等で有効化するとプラグイン側フックも走る）

### 「代替不能」が実際に不発だったとき、手動で肩代わりする

カナリアで不発が確定したら、記録だけで終わらせず該当操作を手動確認する。

| 不発したフック | 手動で確認すること |
| --- | --- |
| `block-npx.sh` | 実行した `npx` がリポジトリへ書き込んでいないか `git status` で確認 |
| `block-git-during-verification-agent.sh` | 作業ツリー書換エージェント実行中のコミット diff を返却内容と照合 |
| `block-parent-session-edit.sh` | 親セッションの Edit / Write 履歴を見直し、`implementation-flow` 中の直接編集がないか確認 |
| `block-issue-without-flow-kind.sh` | AI が作成した Issue に種類指定と空でない共通 4 節があるか確認 |
| `block-issue-assign.sh` | AI が自リポジトリの Issue へ assignee を付けていないか確認 |
| `block-issue-comment-format.sh` | AI による自リポジトリの Issue コメントの追加・編集前に、先頭 2 行を書式と照合 |
| `block-git-add-all.sh` | `git show --stat <コミット>` で意図しないファイル混入がないか確認 |
| `block-commit-md-heading.sh` | `git log origin/main..HEAD --format=%B \| grep -n '^#'` が空であることを確認 |
| `block-protected-branch-edit.sh` | `git branch --show-current` が保護ブランチでなく `git log origin/main..main` が空であることを確認 |

#### 判定表をどの層へ置くか

取りこぼす向きの退行は検出器本体の実行だけでは検知できないため、判定表（`*-cases.*`）を CI（層 1）と `pre-push`（層 2）で走らせる。層 2 への採否基準は `pre-push` 全体の所要時間への影響とし、層 3（`pre-push-*.sh`）には置かない。

- **層 1・層 2 の両方に置く（計 40 ステップ）**: [`harness/githooks/README.md`](../../harness/githooks/README.md)「`pre-push` が呼ぶ検査一覧」の `*-cases.*` すべて（CI ジョブは原則 `rules-check`、`check-added-cases.sh` は `lint-suppress`、`check-max-params-cases.mjs`・`check-red-tests-cases.sh`・`check-if-statement-cases.mjs`・`oxlint-config-cases.sh`・`biome-plugin-cases.sh`・`visual-parity-cases.mjs` は `check`）
- **層 1（CI）のみに置く（計 3 本）**:
  - `.github/scripts/check-duplicate-issue-pr-cases.sh` — 再試行待ちで約 22 秒かかるため（`rules-check`）。対象変更時は手動実行する
  - `.claude/hooks/lib/issue-flow-kind-real-gh-cases.sh` — 実物の `gh` / `openssl` が必要で約 11.5 秒かかるため（`rules-check`）。対象変更時は手動実行する
  - `.github/scripts/visual-parity-browser-cases.mjs` — 実ブラウザの起動と撮影を伴うため（`check`）。対象変更時は手動実行する
- **層 1・層 2 に置かず手動実行する（1 本）**:
  - `.github/scripts/verify-storybook-browser-cases.mjs` — 実ブラウザで Storybook 操作の境界を確認する検査（[verify-storybook](../skills/verify-storybook/SKILL.md) の検証 CLI 変更時に手動実行する）

#### 撮影範囲の検査は層 1 と層 4 にしかない

`Storybook Visual Regression` の撮影範囲検査は、ビルド + 撮影で 3 分半以上かかるため層 2・層 3 に置かず、CI（層 1）と push 前手順（層 4、`implementation-flow` フェーズ 7）のみに置く。

残る穴: 層 4 の走らせ忘れ / 日本語フォント（CI は `fonts-noto-cjk`）の差による高さズレ / Chrome 不在 / 視覚差分比較（`visual:compare`）は含まない点 / `documentElement` の `scrollWidth`・`scrollHeight` のみを見るためクリップされた中身は目視が必要（`scripts/storybook-visual-regression.mjs` 参照）。

#### Rust の検査は層 1 と層 4 にしかない

`src-tauri/` の `cargo clippy` / `cargo test`（`TAURI_SETUP.md`「Rust 側の検査」）は所要時間（初回 2 分超）と WebKit 依存のため層 2・層 3 には置かず、CI（`src-tauri.yml`）と層 4 のみに置く。

### 発火しているかを確かめる（カナリア）

`hook-canary.sh` は `echo hook-canary` を必ず deny する（`jq` 等の外部コマンドに依存せず bash 組み込みのみで判定し、`jq` / `python3` が欠けていれば deny 文へ併記する）。**通った = 不発ではない**ため、通ったときは痕跡で切り分ける。

| カナリア | 実行中フラグのマーカー | 発火ログの見出し | 読み方 |
| --- | --- | --- | --- |
| deny された | — | — | **発火している** |
| 通った | ある | — | **カナリアの取りこぼし**（Task/Agent フックは発火済み。不発と書かない） |
| 通った | ない | ある | SessionStart は発火。PreToolUse は不明 |
| 通った | ない | ない | **本当に不発**（`分類: hook-environment`） |

```bash
ls -d "${TMPDIR:-/tmp}/spec-board-verification-agents-${CLAUDE_CODE_SESSION_ID:-}"
grep -c $'\tsession\t' "${TMPDIR:-/tmp}/spec-board-firings-${CLAUDE_CODE_SESSION_ID:-}.log"
```

- マーカーは作業ツリー書換エージェント（`plan-reviewer` / `test-reviewer` / `implementer`）を 1 度通した後にのみ現れるため、2 行目の判定が効くのは `implementation-flow` フェーズ 7 以降
- 発火ログは PostToolUse でも作られるため、ファイル有無ではなく `SessionStart` が書く見出し行（`\tsession\t`）を数える。`CLAUDE_CODE_SESSION_ID` がない環境では glob 結果の時刻を見て別セッションの残骸と区別する（起動形態別の実測経緯は `harness/case-law/process.md`「起動の形で発火が割れた対照」を参照）

## 例外（エスケープハッチ）

### セッション制御系フック

- **`block-parent-session-edit.sh`**: `implementation-flow` 外の作業でも拒否された場合は Edit / Write を `implementer` / `general-purpose` に渡す（解除目的だけで `harness-record` / `harness-growth` を起動しない）
- **`block-git-during-verification-agent.sh`**: 該当エージェントが動いていないのに拒否される場合は中断で残ったマーカー（`active.<種類>.*`）。有効期間経過で無視されるが、待たずに消す場合は利用者へ確認してから `rm` する
- **`post-merge-review.sh`**: マージはブロックしない（`additionalContext` 通知のみ）。検知対象は `mcp__github__merge_pull_request` と `gh pr merge` のみ（`git merge` は除外）

### 編集時・push 前検査フック

- **`block-lint-suppress.sh`**: 以下のみ許可
  - `useExhaustiveDependencies` / `react-hooks/exhaustive-deps`（`useEffect` マウント時）
  - `noUnusedVariables` / `no-unused-vars`（ブランド型 `declare const ... unique symbol` 直前行のみ）
  - 対象ファイルに `// @lint-suppress-ok` を記載した場合（本当に必要なときのみ）
- **編集時フック 3 本（`block-lint-suppress.sh` / `check-doc-comments.sh` / `check-test-helper-duplication.sh`）**: 検出器が異常終了しても編集を止めず `additionalContext` で通知する（`.claude/hooks/lib/edit-detector.sh`）。起動不能な `python3` は `python3` 不在とみなす（層 1 は `detector-precondition.sh` で落とす）
- **`check-test-rules.sh` / `pre-push-test-rules.sh`**: 条件分岐禁止の対象は `test()` / `it()` ブロック内のみ（ヘルパー内の分岐は対象外）。無効化はファイル単位 `// @test-rules-disable [no-describe|no-conditional|file-naming|test-location ...]` または最寄り `.test-rules.yml` で行う
- **`check-test-helper-duplication.sh` / `pre-push-test-helper-duplication.sh` / `check-added-test-helper-duplication.sh`**: 判定は本体完全一致に限る。PostToolUse は編集ファイルが絡む重複のみ通知しブロックしない。エスケープハッチは置かない（`--all` と層間で効き方が割れるため）
- **`check-doc-comments.sh` / `pre-push-doc-comments.sh`**: 対象は `src/` の実装ファイル（`__tests__/`・`*.stories.*`・`__stories__/` は除外）のファイル直下宣言とコンパニオン直下メソッドのみ。同名宣言に doc がある場合は共有とみなす。エスケープハッチは置かない
- **`pre-push-typecheck.sh` / `pre-push-lint.sh`**: `node_modules` 未導入時はスキップする
- **`.claude/hooks/lib/import-rule-violations.py`**: feature 間 deep import・循環参照・モジュール内部 deep import を検査（判定根拠は docstring 参照）。エスケープハッチは置かない
- **`.claude/hooks/lib/story-title-violations.py`**: 葉（表示名）は検査外とし、エスケープハッチは置かない。`title` は story id でもあるためフォルダ移動時は VRT ベースラインと `iframe.html?id=` への影響を計画へ織り込む
- **`.claude/hooks/lib/added-component-story-violations.py` / `pre-push-added-component-stories.sh`**: エスケープハッチは足したコンポーネントの doc に書く印（`@story-none` / `@story-shown-in`）。印の書き方と判定根拠（読む木・移動の扱い・取りこぼし）は docstring 参照

### `named-path-violations.py`

リポジトリ全体の `.ts` / `.tsx`（コメント内）と `.md`（全文）が対象。エスケープハッチは置かず、免除条件はスクリプトの docstring で定義する（拡張子なし PascalCase・`-` 終わりプレースホルダ・相対表記・`harness/records/`・未追跡ファイル・このファイルのフェンス内 `probe`）。

- **このファイル（`.claude/hooks/README.md`）も走査対象**であり、免除されるのはフェンス内の `probe` 条件を満たす綴りのみ。レシピを書くときは非実在パスを `probe` 形式に合わせ、層を並べるときは `/` で繋がず 1 語ずつコードにする
- **`harness/records/` は走査しない**（過去記録は当時の綴りとして不変）。一方 **`harness/case-law/` は走査する**（判断は変えず、実体を指さなくなったパス参照だけを直す）

### `.oxlintrc.json` の overrides / rules

- **依存方向（`no-restricted-imports`）**: `domains/` → `.claude/hooks/lib/` は `__tests__/` のみ許可、`services/`・`components/`・`hooks/`・`utils/`・`types/`・`.claude/hooks/lib/` 間の禁止辺は `error`（`features/<x>/domains/` の同等制約は未実装）
- **`.tsx` 行数制限（`max-lines: 600`）**: 空行・コメント除外で `src/**/*.tsx` 全体（テスト・ストーリー含む）に適用。`.ts` は対象外（兄弟 `.ts` への逃がしは `rules/architecture.md` で抑止）
- **生 `<button>` 禁止（`react/forbid-elements`）**: `src/**/*.tsx` で禁止（除外一覧と理由は `.oxlintrc.json` のコメントで管理）。`error` / `off` 双方の override に `"plugins": ["react"]` が必要で、`off` は `error` より後ろに置く
- **effect 禁止（`no-restricted-imports` の `paths`）**: `src/` 全体で `useEffect` / `useLayoutEffect` / `useInsertionEffect` と `react` default import を禁止し、`src/hooks/` の用途別フック 2 本のみ許可。`no-restricted-imports` override を足すときは `paths` を写し、許可 override は hooks を含む override より後ろに置き `patterns` も同期する
- **テスト規約（#1445、jest プラグインの `no-restricted-jest-methods` / `no-hooks`）**: `src/` 全体と `domains/`・`services/` 向けの 2 段の override で構成。4 つの約束（両 override に `"plugins": ["jest"]`、オプションは `{メソッド: メッセージ}` 直渡し、2 つ目にも `mock` / `doMock` を併記、2 つ目を後ろに置く）と `*.{ts,tsx,mts,cts}` glob を守る。`no-restricted-imports` か jest 2 規則の override を変更したら `.github/scripts/oxlint-config-cases.sh` にケースを足す
- **引数再代入・`prefer-const`（トップレベル `rules`）**: `no-param-reassign`（`props: true`）と `prefer-const` を `error` で置く。`post-edit-lint.sh` の `--fix` パスのみ `typeof` の型狭小化を防ぐため `-A prefer-const` で除外し、直後の診断パス・push 前・CI で検出する

### `biome-plugins/` の GritQL プラグイン

- **`object-null-guard.grit`**: `null` でないオブジェクトかの判定（`typeof v === "object" && v !== null` とその否定）を `src/utils/option/index.ts` の外で書き写した箇所を報告する（分類 `ownership`、PR #1256 で人のレビューが 4 か所を寄せた形）。配列まで外す判定は別の述語なので見ない。`biome.json` の `plugins` から読むので、`pnpm exec biome check` の配線（編集後・push 前・CI）にそのまま乗る。プラグインを変更したら `.github/scripts/biome-plugin-cases.sh` にケースを足す
- **`inline-non-empty-tuple.grit`**: 空でない読み取り専用の並び（`readonly [T, ...T[]]` / `readonly [T, T, ...T[]]`）を `src/types/` の外で書き写した箇所を報告する（分類 `duplication`、PR #1091 で人のレビューが `src/types/utility.ts` へ 9 か所を寄せた形）。先頭と残りの要素型が違う並び・`readonly` の無い並びは見ない。配線と判定表は `object-null-guard.grit` と同じ
- **`react-node-return.grit`**: 描画の戻り値に書いた `ReactNode` を報告する（#1549）。規範との関係はプラグイン冒頭のコメント、見る範囲と取りこぼしは `.github/scripts/biome-plugin-cases.sh` の deny / pass / miss 行が持つ
- **lint の時間**: `.github/scripts/biome-plugin-cases.sh` の末尾が、`biome.json` の各プラグインを 1 本だけ登録した `src` 全体の lint 時間を、何にも当たらない基準プラグインの 3 倍以内に収める（分類 `なし`、#1549 の PR で走査の組み方が lint を 1 秒台から 16 秒台へ延ばし、bot の性能の指摘で直した形）。比の理由と上限はスクリプトのコメントが持つ

## 動作確認

**終了コードまで見る。** 層 1（CI）と層 2（`pre-push`）は終了コードだけが配線のため、確認コマンドには `; echo "exit=$?"` を付ける。例外として PreToolUse の deny（カナリア含む）は JSON 出力 + `exit 0` で判定する。カナリアのケースはコマンド直書きだと自身が deny されるためファイル（`.claude/hooks/lib/canary-cases.sh`）に置く。

### 判定表・全体検査（推奨）

まず `pre-push` で層 2 対象の全 53 本（判定表 40 ステップを含む）を一括確認する。

```bash
PRE_PUSH_REQUIRE_ALL=1 bash harness/githooks/pre-push; echo "exit=$?"
```

層 1（CI）専用の判定表 3 本と主要判定表の個別実行:

```bash
# 層 1 専用（対象スクリプト変更時に手動実行）
bash .claude/hooks/lib/issue-flow-kind-real-gh-cases.sh; echo "exit=$?"
bash .github/scripts/check-duplicate-issue-pr-cases.sh; echo "exit=$?"
node --test .github/scripts/visual-parity-browser-cases.mjs; echo "exit=$?"

# 個別の判定表・全体検査の例
bash .claude/hooks/lib/named-path-cases.sh; echo "exit=$?"
node .github/scripts/verify-storybook-cases.mjs; echo "exit=$?"
node .github/scripts/visual-parity-cases.mjs; echo "exit=$?"
python3 .claude/hooks/lib/import-rule-violations.py src; echo "exit=$?"
python3 .claude/hooks/lib/story-title-violations.py src; echo "exit=$?"
python3 .claude/hooks/lib/named-path-violations.py; echo "exit=$?"
python3 .claude/hooks/lib/missing-doc-comments.py --all src; echo "exit=$?"
python3 .claude/hooks/lib/duplicate-test-helpers.py --all src; echo "exit=$?"
bash .claude/hooks/lib/test-rules-scan.sh src; echo "exit=$?"
bash .github/scripts/check-added-lint-suppressions.sh origin/main; echo "exit=$?"
bash .github/scripts/check-added-test-helper-duplication.sh origin/main; echo "exit=$?"
python3 .claude/hooks/lib/added-component-story-violations.py origin/main; echo "exit=$?"
```

### 単体フックの入出力確認（判定表のないもの）

```bash
# block-npx.sh: 拒否 / 許可
echo '{"tool_input":{"command":"npx create-vite"}}' | bash .claude/hooks/block-npx.sh
echo '{"tool_input":{"command":"pnpm run lint"}}' | bash .claude/hooks/block-npx.sh; echo "exit=$?"

# record-firings.sh: 発火ログ書き出し / 対象外ツール
echo '{"hook_event_name":"SessionStart","session_id":"probe"}' | bash .claude/hooks/record-firings.sh
echo '{"session_id":"probe","tool_name":"Skill","tool_input":{"skill":"implementation-flow"}}' | bash .claude/hooks/record-firings.sh
cat "${TMPDIR:-/tmp}/spec-board-firings-probe.log"
rm "${TMPDIR:-/tmp}/spec-board-firings-probe.log"
echo '{"session_id":"probe","tool_name":"Bash","tool_input":{"command":"ls"}}' | bash .claude/hooks/record-firings.sh; echo "exit=$?"

# post-merge-review.sh: 提示あり / 提示なし
echo '{"tool_name":"mcp__github__merge_pull_request","tool_input":{"pullNumber":115},"tool_response":{}}' | bash .claude/hooks/post-merge-review.sh
echo '{"tool_name":"Bash","tool_input":{"command":"git merge origin/main"},"tool_response":{}}' | bash .claude/hooks/post-merge-review.sh; echo "exit=$?"
```

### 層 2（git hooks）・実ファイル probe の確認

```bash
# 層 2（git hooks）が落ちた検査のあとも最後まで走り、結果の行が失敗を言うこと。
# probe は doc 付き・整形済みにして `src/` に置く（他検査の同時失敗を避けるため）
printf '/**\n * 型で落ちる検査の probe。\n *\n * @param count 数\n * @returns 表示\n */\nexport const Probe = (count: number): string => count;\n' \
  > src/features/board/probe.ts
bash harness/githooks/pre-push; echo "exit=$?"   # → 「失敗した検査: typecheck」・exit=1
rm src/features/board/probe.ts
```

```bash
# named-path-violations.py の実ファイル probe（未追跡は無視、git add -N で検知）
printf '// 参照: features/probe-sidebar\nexport const Probe = 1;\n' > src/components/probe.ts
python3 .claude/hooks/lib/named-path-violations.py; echo "exit=$?"   # → 違反 0 件・exit=0
git add -N src/components/probe.ts
python3 .claude/hooks/lib/named-path-violations.py; echo "exit=$?"   # → [named-path-missing] 1 件・exit=1
git rm -q --cached src/components/probe.ts; rm src/components/probe.ts
```

## 関連するスキル

| スキル | 内容 | フックとの関わり |
| --- | --- | --- |
| `.claude/skills/implementation-flow/` | 実装手順（計画・検証・PR・マージ後追記） | `session-url-notice.sh` / `record-firings.sh` / `block-parent-session-edit.sh` / `block-issue-without-flow-kind.sh` / `block-issue-assign.sh` / `block-issue-comment-format.sh` / `track-verification-agent-activity.sh` / `select-reviewers-cases.sh`（`select-reviewers.sh` の判定表） |
| `.claude/skills/commit/` | コミットメッセージと分割 | `block-git-add-all.sh` / `block-commit-md-heading.sh` |
| `.claude/skills/pull-request/` | PR 作成と本文テンプレート | — |
| `.claude/skills/harness-record/` | マージ後の評価記録 | `post-merge-review.sh`（入口）/ `record-firings.sh`（発火ログ） |
| `.claude/skills/harness-growth/` | 記録集計とハーネス改善 | `post-merge-review.sh`（入口）/ `block-parent-session-edit.sh`（区切り） |
| `.claude/skills/grill/` | 起票前の仕様・判断詰め | `block-issue-without-flow-kind.sh` |
| `.claude/skills/claim-verification/` | 事実主張の実物照合 | — |
| `.claude/skills/pr-explain/` | PR 解説ページ生成・公開 | `build-pr-explain-cases.sh` ほか判定表 5 本 |
| `.claude/skills/verify-storybook/` | Storybook 実ブラウザ操作検証 | `verify-storybook-cases.mjs` |
| `.claude/skills/visual-parity/` | UI 案と Storybook の見た目比較 | `visual-parity-cases.mjs` / `visual-parity-browser-cases.mjs` |
| `.claude/skills/arena/` | 実装方式の試作と比較 | 候補担当は読み取り専用。既存の書き込み制限を維持 |
| `.claude/skills/why/` | コードから設計判断と却下案の経緯を調査 | — |
