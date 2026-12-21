/** デコード後の JSON オブジェクト。各フィールドの型は読み取り側で確認する。 */
export type JsonObject = Record<string, unknown>;

/** オブジェクトの外形だけを判定し、配列と null を除外する。 */
export const isJsonObject = (value: unknown): value is JsonObject => {
  if (value === null || typeof value !== "object") {
    return false;
  }
  return !Array.isArray(value);
};

export const isString = (value: unknown): value is string =>
  typeof value === "string";

export const isBoolean = (value: unknown): value is boolean =>
  typeof value === "boolean";

/** JSON の数値として表現できない NaN と正負の無限大を除外する。 */
export const isFiniteNumber = (value: unknown): value is number =>
  typeof value === "number" && Number.isFinite(value);
