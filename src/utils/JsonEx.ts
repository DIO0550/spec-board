/** デコード済みの JSON オブジェクト。各フィールドの型は読み取り側で確認する。 */
export type JsonObject = Record<string, unknown>;

/** デコード済みの JSON 値を型変換せずに判定する。 */
export const JsonEx = {
  /**
   * @param value デコード後の値
   * @returns 配列でも null でもないオブジェクトなら true
   */
  isObject: (value: unknown): value is JsonObject => {
    if (value === null) {
      return false;
    }
    return typeof value === "object" && !Array.isArray(value);
  },

  /**
   * @param value デコード後の値
   * @returns 空文字列を含む文字列なら true
   */
  isString: (value: unknown): value is string => typeof value === "string",

  /**
   * @param value デコード後の値
   * @returns true または false の場合だけ true
   */
  isBoolean: (value: unknown): value is boolean => typeof value === "boolean",

  /**
   * @param value デコード後の値
   * @returns NaN と正負の無限大を除く数値なら true
   */
  isFiniteNumber: (value: unknown): value is number =>
    typeof value === "number" && Number.isFinite(value),
} as const;
