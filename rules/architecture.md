# アーキテクチャ規約

実例（NG/OK・過去に踏んだ形）は [`harness/case-law/architecture.md`](../harness/case-law/architecture.md) を参照。

## フォルダ構造（ドメイン + Feature ベース）

トップレベルおよび feature 内の構成は以下の通り。**各フォルダの内部をどうモジュール分割するかは実装者の設計判断に委ねる。**

```
src/
  main.tsx / App.tsx  # エントリ層
  providers/   # 共有状態の組み立て
  features/    # Feature 層: ユースケース単位（内部構成は後述）
  domains/     # ドメイン層: 複数 feature から使われるドメインオブジェクト
  services/    # ドメインサービス層: 複数ドメインを組み合わせるロジック（置く前に帰属先のドメインを探す）
  components/  # 汎用 UI コンポーネント（ドメイン知識を持たない）
  hooks/       # 汎用カスタムフック（ドメイン知識を持たない）
  lib/        # 外部世界との境界: 外部ライブラリのラップ、I/O、外部フォーマット（JSON 等）の解釈を閉じる
  utils/       # 汎用純粋関数（ドメイン知識を持たない）
  types/       # ロジックを持たない純粋な型定義のみ（コンパニオンオブジェクトを置いたら違反）
```

```
features/<feature-name>/
  features/    # この feature からしか使われない子 feature（深さは 2 段まで）
  domains/     # この feature 固有のドメインオブジェクト
  components/  # この feature 固有の UI
  hooks/       # この feature 固有のフック
  utils/       # この feature 固有のユーティリティ
  types/       # この feature 固有の型
```

## 配置の判断基準

- ドメインオブジェクトはまず `features/<x>/domains/` に置き、**2 つ以上の feature が必要としたら `src/domains/` に昇格**させる（重複実装は禁止）
- ロジックを持たない純粋な型定義は `types/`（汎用は `src/types/`、feature 固有は `features/<x>/types/`）に置く。`domains/` に置いてよいのは型 + 同名コンパニオンオブジェクトが揃ったものだけ（→ `rules/coding.md`「実装の基本ルール」）
- I/O（Tauri API・localStorage・fetch・外部ライブラリ）と外部フォーマットの解釈は必ず `src/lib/` を経由する
- ストーリー専用の共有物（ラッパー・サンプルデータ）は、**使う範囲がいちばん狭いフォルダの `__stories__/`** に置く（1 モジュール内なら `<モジュール>/__stories__/`、1 feature 内なら `features/<x>/__stories__/`、2 つ以上の feature が使うなら `src/components/<名前>/`）
- 複数ドメインを組み合わせるロジックで UI にも I/O にも依存しないものは `services/` に置く（置く前に帰属先のドメインオブジェクトを探す）

## ロジックの帰属先

**判断の起点は「その規則は誰の性質か」。** 値を組み立てる・判定する・変換するコードは、その値を表す型のコンパニオンオブジェクトに置く。迷ったら第 1 引数の型を見る。

- 型 `T` を受け取って `T` の性質を答える関数や `T` から別の表現を作る関数は、`T` のコンパニオンオブジェクトのメソッドにする（`services/` や呼び出し側のヘルパーに置かない）
- 2 つの値が**常に対で意味を持つ**なら、対を表す型を作ってそちらに帰属させる
- **汎用の型に個別ドメインの知識を集めない。** 「A が空のときは出力しない」のような規則は A 側に置く
- 帰属先の型がまだないなら型を新設する。引数を 4〜5 個取る中間ヘルパーや `readonly [string, string]` のようなタプルは型不足のサイン
- **入力欄・表示の都合をドメインへ持ち込まない。** 「空欄なら未設定へ戻す」等の解釈はコントロール側で行い、ドメインには解釈済みの値（不在なら `Option`）を渡す。人間向けの 1 行整形は表示側の責務であり、ドメインは値の種別（直和・列挙）までを持つ（判例 `ownership-reasoning`）

## services はドメインを探してから使う

**「複数ドメインに跨る」という感触だけで `services/` に置かない。** 先に次の順で置き場所を探す。

1. **第 1 引数に取っている型は何か** → その型のコンパニオンオブジェクトのメソッドにする
2. **2 つ以上の値が常に対で渡っていないか** → 対を表す型を作り、そこへ帰属させる
3. **走査・再帰・`Result` の取り回しだけではないか** → 走査対象の型（ツリーならノード型）にメソッドを持てる
4. **ドメイン知識を持たない汎用操作ではないか** → `src/utils/`（`<型名>Ex`）
5. **外部フォーマットの解釈・I/O ではないか** → `src/lib/`
6. **特定のユースケースでしか意味を持たない手順ではないか** → `features/<x>/`（feature 固有のドメインオブジェクトを含む）

1〜6 のどれにも当てはまらなければ `services/` に置き、**どのドメインにも帰属しない理由を PR に一言書く**。判断が割れそうなら実装前に相談する。

### services の責務

- 責務は**オーケストレーション**（ドメインを呼ぶ順序、ツリーの走査、`Result` の取り回し）に限る
- 値の組み立て・判定・変換や単一ドメインの検証は帰属先のドメインオブジェクトへ置く（`-validator` / `-manager` 等は `services/` に置かない）
- 既存の service を触るときは、先にドメインへ移せないか確認してから変更する

### ドメインが出力形式を必要とする場合

ドメイン外の知識（CSS 出力等）が要ってもサービスにせず、**変換手段（変換関数・対応表）を引数で受け取る**ことで依存方向を保ったままドメインに置く。

## utils の形式

`src/utils/` はドメイン知識を持たない汎用純粋関数の置き場。**フラットな 1 ファイル + PascalCase** とし、ファイル名と同名の名前空間オブジェクトを export する。フォルダ + `index.ts` の形にはせず、テストは `src/utils/<名前>/__tests__/` に集約する。

- 組み込み型への汎用操作は `<型名>Ex` に集約し、ローカル関数として重複実装しない
- その値に生成・判定・変換の規則が付いてきた時点でドメイン概念とみなし、`domains/` へ移す
- **用途ではなく操作で名付ける。** 用途を外すと名前が付けられないなら呼び出し側の関心事なのでそちらに置く
- 汎用操作が 1 つだけでも `<型名>Ex` に押し込めずまとまりを表すモジュールを立てる（呼び出しのない操作は先回りで足さない）。型で閉じた対応表を汎用変換に置き換えない（判例 `utils-form`）

## SpecBoard の境界

共有ドメインは `src/domains/<モジュール>/index.ts` に置く。カテゴリの中間層は作らない。
Tauri の公開口は `src/lib/tauri/index.ts` に限定する。内部では公開口を逆参照しない。検査は `pnpm check:imports` で行う。
feature 間は公開 API を通し、共有状態を組み立てる Provider は `src/providers/` に置く。

## モジュールの公開API

- モジュールフォルダ（`domains/` の直下、`services/`・`features/` の各サブフォルダ、およびその中で分割したサブフォルダ）は `index.ts` を公開 API とする
- モジュールフォルダの基本形は「`index.ts` + `__tests__/`」。**実装は `index.ts` に直接書く。** 複数ファイルへの分割が必要になったら**サブフォルダに分割**し、各サブフォルダでも同じ形を保つ
- `.tsx` は **600 行まで**（lint の `max-lines` で強制。空行とコメントを除く）
- フォルダ外部からの import は必ず `index.ts` 経由とし、**内部ファイルへの deep import は禁止**
- `index.ts` からの export は外部公開が必要なものだけに絞る

## 依存方向のルール（必須要件）

```
app → features → services → domains
```

- `src/domains/<x>/` はカテゴリの向きに従い一方向で他 domain を import 可（循環禁止）。`services/` `features/` React・Tauri API への依存は禁止
- **domains から lib への import は `__tests__/` 内のみ許可**（プロダクションコードは 0 件。外部の語彙は境界 `lib/` でドメインの語彙へ詰め替える）
- `services/` は `src/domains/`・`src/types/`・`src/utils/` のみ import 可。React・Tauri API への依存は禁止
- `features/<x>/` は自 feature 内部、`services/`、`src/domains/`、横断層（`components/` `hooks/` `lib/` `utils/` `types/`）を import 可。他 feature は**公開 API（`index.ts`）経由で親から直下の子のみ**（→ `rules/consistency.md`「feature の構成とネスト」）
- `features/<x>/domains/` は `src/domains/` を import 可、他 feature の `domains/` への直接 import は禁止
- `app/` はロジックを持たず、`features/` の呼び出しとルーティング・Provider の組み立てのみを行う
- `components/` `hooks/` `utils/` `types/` は `domains/` `services/` `features/` を import 禁止（ドメイン知識の流入禁止）
- `lib/` は外部ライブラリ・`src/types/`・`src/utils/`・`src/domains/` を import 可。`services/` `features/` `components/` `hooks/` への依存と複数ドメインのオーケストレーションは禁止
- 循環依存は全面禁止
