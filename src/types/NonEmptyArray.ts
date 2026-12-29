/** 1 件以上の要素を持つ読み取り専用配列。 */
export type NonEmptyArray<T> = readonly [T, ...T[]];
