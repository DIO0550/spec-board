import type { LabelDefinition, StoredLabel } from "@/domains/label-definition";

export type {
  LabelCreateArgs as CreateLabelArgs,
  LabelUpdateArgs as UpdateLabelArgs,
  StoredLabel as WireLabelDefinition,
} from "@/domains/label-definition";

/** get_labels の応答。labels.yml の定義順を保持する。 */
export type GetLabelsRawPayload = {
  labels: StoredLabel[];
  usageCounts: Record<string, number>;
};

/** 取得した名前を更新先として利用できるラベル一覧。 */
export type GetLabelsPayload = {
  labels: LabelDefinition[];
  usageCounts: Record<string, number>;
};

/** delete_label 戻り値ペイロード。削除前の使用タスク件数を返す。 */
export type DeleteLabelPayload = {
  /** 削除前に算出した使用タスク件数 */
  usageCount: number;
};

/** export_labels 引数。保存先パス（ユーザーが save ダイアログで選択する）。 */
export type ExportLabelsArgs = {
  /** labels.yml の書き出し先パス */
  path: string;
};
