# コンポーネント規約

## Composition パターン

props が 5 個を超える、または真偽値 props（`showHeader`, `hasFooter` 等）で内部の出し分けが増えたら、設定 props を増やさず **Composition（子要素での組み立て）** にする。

## 関連する部品は名前空間でまとめる

親が暗黙のコンテキスト（状態・スタイル）を提供し子がそれを利用する複合コンポーネントは、`Parent.Child` 形式で公開してよい。無関係な部品の寄せ集めには使わない。

## Provider / Context の使いどころ

- 3 階層以上のバケツリレー、または複数の兄弟サブツリーで共有する UI 状態・設定は Provider / Context へ移す（1〜2 階層なら props / Composition を優先）
- Provider のスコープは必要最小限にし、feature 固有状態を root provider に置かない
- 更新頻度や責務が異なる値を 1 つの巨大 Context にまとめない

## hooks と UI の分離（headless 原則）

**カスタムフックは UI を認識しない。** JSX・コンポーネント・className・文言・アイコン・レイアウト都合を返さず、state・派生値・ハンドラ・DOM 用 props オブジェクトのみを返す。

- 公開する（再利用される）カスタムフックは必ず headless で書く
- 例外: **同一コンポーネント内の非公開整理**に限り、`features/<x>/` の外へ公開しない hook が JSX を返すことを許容する
- 共有 UI（ダイアログ等）はフックではなく通常のコンポーネントで提供する

## その他

- 1 コンポーネント 1 責務とし、表示と状態管理・データ取得を同居させない
- ドメイン知識を持たない汎用コンポーネントは `src/components/`、feature 固有は `features/<x>/components/` に置く
- 使わない props を「将来のため」に足さない
- 真偽値 props より状態を表す列挙（`variant="primary"` 等）を優先する
