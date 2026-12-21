import { expect, test } from "vitest";
import { isBoolean, isFiniteNumber, isJsonObject, isString } from "..";

test("JSON オブジェクトの中身は個別のパーサーで検証する", () => {
  expect(isJsonObject({ nested: [null, "a"] })).toBe(true);
  expect(isJsonObject({})).toBe(true);
});

test("配列は空でも要素があっても JSON オブジェクトとして扱わない", () => {
  expect(isJsonObject([])).toBe(false);
  expect(isJsonObject([{}])).toBe(false);
});

test.each([
  null,
  undefined,
  "{}",
  1,
  false,
])("%j は JSON オブジェクトとして扱わない", (value) => {
  expect(isJsonObject(value)).toBe(false);
});

test("空文字列は受理し、数値や null は文字列に変換しない", () => {
  expect(isString("")).toBe(true);
  expect(isString("42")).toBe(true);
  expect(isString(42)).toBe(false);
  expect(isString(null)).toBe(false);
});

test("真偽値と文字列や数値を区別する", () => {
  expect(isBoolean(false)).toBe(true);
  expect(isBoolean(true)).toBe(true);
  expect(isBoolean("false")).toBe(false);
  expect(isBoolean(0)).toBe(false);
});

test("有限数は符号や小数部にかかわらず受理する", () => {
  expect(isFiniteNumber(0)).toBe(true);
  expect(isFiniteNumber(-1.5)).toBe(true);
});

test.each([
  Number.NaN,
  Number.POSITIVE_INFINITY,
  Number.NEGATIVE_INFINITY,
  "42",
  null,
])("%s は有限数として扱わない", (value) => {
  expect(isFiniteNumber(value)).toBe(false);
});
