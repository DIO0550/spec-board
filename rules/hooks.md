# Hooks 規約

## useEffect: 最終手段として扱う

effect（`useEffect` / `useLayoutEffect` / `useInsertionEffect`）は外部システムとの同期専用とし、`src/hooks/` の用途別フックを通してのみ使う（それ以外の import は lint が止める）。同期相手は `lib/` のラッパーで渡す。

- 導出可能な値の state 化、イベント起因処理の Effect 化、state リセット目的の Effect（`key` を使う）、Effect チェーンはすべて禁止する

## useState / useReducer の使い分け

**1 つの処理（ユーザー操作・イベント）が複数の state を更新する・前 state から次を計算する・複数アクションがある場合は `useReducer` を使う**（独立した単一値のみ `useState`）。

- 1 つのイベントハンドラ内で複数の setter を順に呼ぶ実装は禁止（`useReducer` で統合する）
- reducer は副作用・I/O のない純粋関数としてフックの外に定義し、ドメイン計算は `domains/` / `services/` を呼ぶ

## hooks はドメインロジックを持たない

hooks の責務は**状態の保持と UI イベントの仲介のみ**。React がなくても意味を持つ処理（判定・計算・変換）は `domains/` / `services/` に置く。

## document / window へのイベントリスナー

**要素の props で済むイベントを `document` / `window` に張らない。** 本質的にグローバルな関心事（`resize`、全体ショートカット、要素外クリック）のみ 用途別のカスタムフックに切り出す。

## useRef の使い分け

**render で読む値は `useState`、イベントハンドラ／同期処理内だけで使う値は `useRef` を使う。**

- **ref をフラグにした防御は禁止**（StrictMode 二重実行の抑止・ローディング状態保持・ボタン連打防止に ref を使わない。非同期競合はキャンセル／結果破棄、UI 状態と連打防止は `useState` + `disabled` を使う）
- `useRef` を許可するのは、render で読まない可変値（`AbortController` 等）・DOM 参照・`disabled` で受けられないグローバル `keydown` の連打防止のみ

## カスタムフック

- 命名は `useXxx`、1 フック 1 責務、戻り値は必要最小限に絞る
- 1 箇所でしか使わない単純な state / handler を公開カスタムフックへ切り出さない（2 箇所に現れたら抽出する）
- 複数コンポーネント間の状態共有には state lift up + props / Provider を使う
- **UI を認識しない**（`rules/components.md`「hooks と UI の分離（headless 原則）」）
- 配置: 汎用は `src/hooks/`、feature 固有は `features/<x>/hooks/`

## 共通

- 依存配列の意図的な省略や lint 抑制コメントは禁止する
