import { LabelDefinition } from "@/domains/label-definition";
import { invokeWrapped } from "@/lib/tauri/invokeWrapped";
import { TauriError } from "@/lib/tauri/tauriError";
import { Result } from "@/utils/result";
import type { GetLabelsPayload, GetLabelsRawPayload } from "../types";

/**
 * 現在のプロジェクトのラベルを定義順に復元する。
 * @returns ラベル定義と使用件数。取得・変換に失敗した場合は TauriError。
 */
export const getLabels = async (): Promise<
  Result<GetLabelsPayload, TauriError>
> => {
  const result = await invokeWrapped<GetLabelsRawPayload>("get_labels");
  if (!result.ok) {
    return result;
  }
  try {
    return Result.ok({
      labels: LabelDefinition.listFromWire(result.value.labels),
      usageCounts: result.value.usageCounts,
    });
  } catch (cause) {
    return Result.err(TauriError.from(cause, "get_labels"));
  }
};
