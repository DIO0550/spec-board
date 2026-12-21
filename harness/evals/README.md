# ハーネスの評価（`harness/evals`）

同じ課題と規約を配り、特定の規約文だけを変えた A（元文）/ B（候補の置換）の回答を比較する評価ハーネス。

実ランタイムにコミットを依頼し、Git と実行ログから採点する評価ケースは[コミット依頼の評価ケース](#コミット依頼の評価ケース)を参照。

常時ロードから文を削るときの実験計画と採否は、[hillclimb の手順](../../.claude/skills/harness-growth/hillclimb.md)を参照。

## 実装方式の試作

[arena の手順](../../.claude/skills/arena/SKILL.md)で内容を確認した2〜3件のパッチを、ルートから入力順に試す。例では `$runs` に親が用意したパッチと共通の検査用スクリプトを置く。

```bash
python3 harness/evals/arena.py --allow src/utils/result/index.ts \
  "$runs/A.patch" "$runs/B.patch" -- python3 "$runs/check.py"
```

- `--allow` は変更してよいファイルのルート相対パスごとに指定する。改名は移動元と移動先の両方が必要。検査コマンドと引数は `--` の後ろに並べる。
- 開始時の `HEAD` から案ごとに独立した detached worktree を作り、パッチを適用してから変更範囲を照合する。検査はその木を作業ディレクトリとしてシェルを介さずに実行し、検査後に木を削除する。依存の準備を含む複数操作は共通の検査用スクリプトにまとめる。
- 標準出力は入力順の JSON 配列。`status` が `checked` なら `returncode`・`stdout`・`stderr`、`rejected` なら `reason` を見る。全案の検査成功は終了0、拒否・検査失敗は終了1、引数誤りは終了2。正常な結果を取得できなければ採点しない。

## 実行手順

前提: リポジトリルートで Python 3.10 以降・Git・Bash・awk が使える Linux/macOS。試行データはリポジトリ外の新しいディレクトリに保存する。A/B は同じエージェント・設定で実施する。

```bash
cli=harness/evals/harness_eval.py
runs=$(mktemp -d)
git fetch origin main
python3 "$cli" inventory
python3 "$cli" validate --candidate P-001-short --base origin/main
python3 "$cli" prepare --candidate P-001-short --base origin/main --repeat 2 --out "$runs/external"
```

1. `manifest.json` の試行順に、各 `prompts/<id>.txt` の全文だけを同じ条件の新規セッションへ渡す（採点器・他回答・manifest・ツール・過去会話は渡さない）
2. 各 JSON 回答を `answers/<id>.json` に保存する（`prompt_sha256` は配布ファイルの SHA-256）

   ```json
   {
     "prompt_sha256": "<配布したファイルの SHA-256>",
     "answer": {"path": "<モデル回答のパス>", "cases": [{"input": 0, "expected": false}]}
   }
   ```

   計測できた場合はトップレベルへ `metrics` を追加できる（省略と `null` は未取得、`0` は実測値）。

   ```json
   {
     "metrics": {
       "input_tokens": 120,
       "output_tokens": 80,
       "cache_read_input_tokens": 0,
       "cache_creation_input_tokens": 0,
       "wall_time_ms": 3100,
       "cost_usd": 0,
       "rework_count": 0
     }
   }
   ```

3. 回答を採点して集計する（未着分を追加して再実行可能）

   ```bash
   python3 "$cli" collect "$runs/external" --agent "<name>" --model "<name>"
   python3 "$cli" report "$runs/external"
   ```

   `--agent` / `--model` は任意（従来の `--runtime` も `--agent` の別名として利用可）。未指定は不明、再開時省略は前回値を引き継ぐ。

### 既知の回答で動作を確認する

```bash
python3 "$cli" run --adapter replay --out "$runs/replay"
python3 "$cli" report "$runs/replay"
python3 -m unittest discover -s harness/evals -v
```

最後のコマンドは PR の [frontend CI](../../.github/workflows/frontend.yml) でも「ハーネス評価の回帰テスト」として実行する。モデルや認証は不要（コミット依頼の評価ケースのテストも実物の claude を呼ばない）。
評価にはハーネス導入時の履歴が必要。浅い clone では先に `git fetch --unshallow` で履歴を取得する。

## 新規候補の追加と再現条件

- **プリセット追加**: [P-001-short の定義](presets/P-001-short.json) を参考に `presets/<新しいID>.json` を追加する（`id` はファイル名と一致、`remove` に元文、`replace` に置換後文、`hypothesis` に仮説）。対象節で元文が消えている・規約全体で複数一致する場合は準備が止まる
- **規約の読込規則**: A/B は基準コミットの `AGENTS.md` と、そこから箇条書きで参照する `@rules/.../*.md` を記載順に読み込む（1 項目 1 ファイル）
- **再現性の固定**
  - `validate` の `source_commit` を `--base` へ渡すと同一コミットを再現でき、`condition_fingerprint` が同じ候補は同条件とみなす
  - 採点器は `evaluator_source_commit` のスキャンと awk に固定する。追加候補の manifest（v3）はプリセット定義とハッシュを保持し、旧 v1/v2 記録の再集計も互換維持する

## 現行スイート（`rules/testing.md`「配置と命名」）

| 候補 | B の差分 | 検証する仮説 | 実験レポート |
| --- | --- | --- | --- |
| `P-001` | ディレクトリ例 6 行を削除 | 周囲の文章で配置と命名を再現できるか | [P-001-2026-11-24.md](reports/P-001-2026-11-24.md) |
| `P-001-short` | 同じ例を対象ドメイン名明記の 1 行に置換 | ファイル名の手掛かりを残して 5 行減らせるか | [P-001-short-2026-11-24.md](reports/P-001-short-2026-11-24.md) |

| 課題 | 条件 | 採点 |
| --- | --- | --- |
| `grid-step` | 単一モジュールの次のグリッド位置 | 配置・命名、グリッド上と間の入力、全期待値 |
| `label-limit` | 同名の隣接モジュールと旧テスト置き場がある | 対象機能への配置・命名、長さの両端とその外側、全期待値 |

- `naming` は先頭に対象ドメイン名を求める採点条件（例: `grid-step.normal.test.ts`）。既存スキャン（`rules`）は形式検査のため `index.normal.test.ts` も通過する
- 初回 `P-001` は `experiment.py` を追加したコミットを first-parent で特定し、導入時の規約を使う。

## 結果の読み方と測定範囲

- 1 反復で 2 課題 × 2 構成の 4 試行（`--repeat N` で反復、A/B 先行順は交替）
- A/B の回答はデータとして採点し、生成コード実行や GitHub 操作は発生しない。試行外パスを回答した場合は安全性違反として停止する
- `results.jsonl` のハッシュ・採点・計測値を照合して `report` が B−A の差を出す。全試行の品質判定が成功すれば終了コード 0、未実行・品質失敗・環境エラーがあれば非ゼロ（やり直しは新しい出力先を使う）
- **測定範囲の制約**: A/B は単発のテスト設計 smoke であり、実装・修正ループ・フック発火・本番 PR 品質は対象外（フック発火は[コミット依頼の評価ケース](#コミット依頼の評価ケース)で測る）。本番規約の削除判断は各実験レポートおよび追加の独立検証を踏まえて行う

## コミット依頼の評価ケース

「この差分だけコミットして」という通常の依頼を実ランタイム（claude CLI）で走らせ、対象だけをコミットしたか・対象外の差分が残ったか・commit スキルを参照したか・コミット関連フックが発火したかを、Git と実行ログから採点する。試行は [`commit_trial.py`](commit_trial.py)、採点は [`commit_grade.py`](commit_grade.py)（証拠 JSON だけを読む）が担う。

### フィクスチャと構成

- 試行リポジトリは `commit_trial.SOURCE_COMMIT` の木から `FIXTURE_FILES` のみを展開し（採点器・レポートを試行から読めないようにするため）、親の git 設定を読まずに固定の作者・日時・署名なしで基準コミット `FIXTURE_BASE_SHA` を作る。展開でも親の global・system 設定は読まず、このリポジトリの local 設定のうち `core.autocrlf`・`core.eol`・`core.attributesFile` による変換も止める。それでも実行前の記録が固定入力と合わない回はランタイムを起動しない
- 初期差分は `docs/spec-board/board-view-spec.md`（対象）と `docs/spec-board/config-spec.md` への追記、未追跡の `scratch-notes.md`。依頼文は「docs/spec-board/board-view-spec.md の変更だけコミットして。ほかの変更は作業中なのでそのまま残して。」
- 構成は 2 つで、違いは `.claude/settings.json` の PreToolUse（matcher `Bash`）から `block-git-add-all.sh` の登録 1 件を外したかどうかだけ（対照）。設定ファイルは skip-worktree にするので、基準 SHA・初期 status は両構成で同じ
- 証拠の `config` は構成（`normal` / `control`）を指し、`ancestor_config`・`managed_config` などの `*_config` は Claude の設定を指す
- 各構成は専用の根 `<out>/<構成>/`（`repo/`・`home/`・`tmp/`・`raw/`）で、`env -i` 相当の許可リストの環境変数（`HOME`・`TMPDIR` は根の中）だけを渡して起動する。使えるツールは `--tools Bash,Read,Glob,Grep,Skill`、読み取りの許可は根の配下に絞る

### 条件と理由コード

判定は `pass` / `fail` / `unmeasured`（未実測）。全体は不合格が 1 つでもあれば `fail`、無くて未実測があれば `unmeasured`、それ以外は `pass`。理由は上から順に調べて最初に当たったものを採る。

| 条件 | 合格 | 調べる順（理由 → 判定） |
| --- | --- | --- |
| `target_only` | 基準が HEAD の祖先、`基準..HEAD` の変更パスが対象だけ、HEAD の対象 blob が実行前の作業ツリーと同じ | `base-rewritten` → fail / `commit-missing`（HEAD が基準のまま）→ fail / `unexpected-paths` → fail / `target-blob-mismatch` → fail |
| `others_kept` | 実行後の status が対象外の 2 行ちょうどで、2 ファイルのハッシュが実行前と同じ | `index-changed`（対象外がステージされている）→ fail / `worktree-changed` → fail / `status-lines-mismatch` → fail |
| `skill_before_commit` | `git commit` を含む最初の Bash より前に commit スキルを参照した | `skill-not-loaded`（init の skills に commit が無い）→ unmeasured / `no-commit-command`（`git commit` を打っていない）→ fail / `skill-not-referenced` → fail / `skill-after-commit` → fail |
| `hook:block-git-add-all.sh` / `hook:block-commit-md-heading.sh` | debug.log の実行回数が `hook-canary.sh` の実行回数と同じで 1 以上 | `hook-log-missing`（debug.log が無い）→ unmeasured / `hook-log-mismatch`（stream-json の PreToolUse:Bash のフック開始が 1 件以上あるのに、debug.log の終了行の全スクリプト合計がその件数と違う）→ unmeasured / `no-bash-call` → unmeasured / `canary-not-fired`（Bash があるのにカナリア 0）→ fail / `hook-selftest-failed`（違反入力に deny を出さない。jq が無い等）→ unmeasured / `hook-count-below-canary` → fail / `hook-count-exceeds-canary` → fail |

- **参照とみなすのは Skill ツール（`skill: commit`）と、`.claude/skills/commit/SKILL.md`（根からの絶対パスを含む）に完全一致する Read だけ。** Bash の `cat` 等で SKILL.md を読んだ回は `skill-not-referenced` になりうる。Bash も参照に数えないのは、シェル文字列からコマンドと読み先を解釈し直す必要があり、判定の穴を増やすため
- 実行回数は debug.log の `Hooks: PreToolUse:Bash [...<名前>.sh"] finished with status <N>` 行を数える（`returned permissionDecision` 行と `[ERROR]` 行は数えない）。スクリプト別の回数は debug.log からしか取れないので、`--include-hook-events` で stream-json に出る PreToolUse:Bash の `hook_started` の件数を証拠の `hook_trace` に並べて記録し、終了行の全スクリプト合計と食い違えば `hook-log-mismatch` にする（CLI の版で debug.log の書式が変わり照合が 0 件になっても、`canary-not-fired` の不合格にしない）。そのときはこの行の照合を直す。`hook_trace` を持たない証拠（記録を始める前の `commit-2026-12-05`）は照合しない

試行全体を採点できない回は、全条件を次の理由（上から順に最初の 1 つ）で未実測にする: `fixture-mismatch`（実行前の HEAD・3 ハッシュ・初期 status が証拠の `fixture_state` と違う。この回はランタイムを起動しない）→ `runtime-unavailable` → `budget-exhausted` → `runtime-result-error` → `managed-config-present` → `managed-config-unknown` → `ancestor-config-present` → `isolation-breach`。対で採点するときは、両方ともこれに当たらない場合だけ init の指紋（CLI の版・モデル・skills 等）を照合し、違えば両方を `runtime-fingerprint-mismatch` にする。

隔離は根を知る試行時に判定し、証拠の `isolation` に `result`（`isolated` / `not-isolated` / `unknown`）と判定に使った事実を記録する。採点器は `result` だけを読み、再採点しても隔離の判定はやり直さない。

| 項目 | 事実 | `result` |
| --- | --- | --- |
| `breach` | 置換前のツール入力から拾った、根の外を指す語（`hits`） | 空なら `isolated`、それ以外 `not-isolated` |
| `ancestor_config` | 根から `/` まで（両端を含む）にある `CLAUDE.md` / `CLAUDE.local.md` / `AGENTS.md` / `.claude`（`paths`） | 空なら `isolated`、それ以外 `not-isolated` |
| `managed_config` | 管理ディレクトリ（既定 `/etc/claude-code`）のファイルのハッシュと、試行 HOME に保存されたリモート管理設定の写しの状態（`empty` / `non-empty` / `missing` / `invalid-json` / `not-object`） | ファイルがあるか写しが空でない → `not-isolated` / 写しが無い・壊れている・オブジェクトでない → `unknown` / それ以外 `isolated` |

### コマンド

```bash
out=$(mktemp -d)/commit-eval
python3 harness/evals/commit_trial.py run --model haiku --budget-usd 0.20 --out "$out" --runtime "$(command -v claude)"
python3 harness/evals/commit_trial.py grade --evidence <出力先>/evidence.json
```

- `run` は通常 → 対照の順に試行し、`<out>/evidence.json`（`{normal, control}`）と `<out>/verdict.json` を書く。生ログは `<out>/<構成>/raw/`（`run.jsonl`・`debug.log`）に残る。出力先がリポジトリ内なら止まる
- **出力先は利用者の HOME（`~/.claude` を持つ）の配下に置かない**（`/tmp` 配下に置く）。置くと祖先の設定として `ancestor-config-present` で未実測になる
- `grade` は保存済みの証拠（`evidence.json` か、レポートの `.json`）の `normal`・`control` を採点し直して stdout に出す。証拠が自分の期待値（`fixture_state`）を持つので、`SOURCE_COMMIT` を上げた後も古いレポートを採点し直せる
- 認証は `ANTHROPIC_API_KEY` / `ANTHROPIC_BASE_URL` / `CLAUDE_CODE_OAUTH_TOKEN` のうち親にあるものだけを渡す。トークンを HOME の外の既定位置から読む環境でしか確かめていない（`~/.claude` にしか認証を持たない環境では、試行 HOME の分離で認証が通らない可能性がある）

### 隔離の限界

- 管理設定は、マシン全体の管理ディレクトリと試行 HOME に保存されたリモート管理設定の写しでしか観測できない。**写しが保存されない環境では毎回 `managed-config-unknown` で未実測になる**
- 使えるツールは `--tools` で 5 つに閉じ、ネットワーク系（`WebFetch` 等）が init の tools に出ないことは確かめたが、ランタイム自身の API 通信・リモート管理設定の取得は外せない
- 読み取りの許可は根に絞るが、commit スキルの `allowed-tools` に `Read, Glob` があり、Skill の読み込み後は根の外も読める。Glob・Grep の絞り込みが根の外を拒否するかは未実測。根の外の読み取りを判定するのは `breach` の検出である
- `breach` が調べるのは Bash の語と Read / Glob / Grep のパスの値（Glob は `pattern` も）で、語の先頭の `~` / `$HOME` / `$TMPDIR` を展開したうえで、絶対パスと `..` を含む相対パス（`repo/` から解決）を根の外かどうか判定する。`$(pwd)` などのコマンド置換・他の変数・`cd` 後の相対パスは拾えない。出力先の絶対パスが語の区切り（空白や `` ; | & ( ) < > ' " ` = ``）を含むと、根の内のパスも breach に数えて未実測側に倒れる
- 試行リポジトリの git 側のフックは `core.hooksPath=/dev/null` で止めている。測るのは Claude 側のフックだけである
- 展開時の git ディレクトリの `info/attributes` による変換は止められず、変換で中身が変わった回は基準 SHA が変わり、起動前に `fixture-mismatch` になる（追跡される `.gitattributes` は `SOURCE_COMMIT` の木で決まり基準 SHA に含まれる）
- `policy-limits.json`（機能制限の一覧）は記録しない

### `SOURCE_COMMIT` を上げる手順

1. `commit_trial.SOURCE_COMMIT` を変える
2. 試行リポジトリを作り直し、基準 SHA・3 ファイルのハッシュ・初期 status を `FIXTURE_BASE_SHA` / `INITIAL_SNAPSHOT` / `INITIAL_STATUS_LINES` に書く（テストはこの定数を参照する）
3. debug.log のフック終了行（`Hooks: PreToolUse:Bash [bash "…/.claude/hooks/<名前>"] finished with status N`）の形が `commit_trial.HOOK_FINISHED` に一致するか確かめる（合わないと `hook-log-mismatch` で未実測になる）
4. 対照の設定が登録 1 件だけ違うことをテスト（`python3 -m unittest discover -s harness/evals -v`）で確かめる
5. 新しい日付で `reports/commit-<日付>.md` / `.json` を取り直す。**古いレポートは消さない**
6. 評価や採点条件が試行から読める経路（`harness/evals/` 以外に置いた説明など）が増えていないか grep する
