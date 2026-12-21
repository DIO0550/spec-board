import { expect, test } from "vitest";
import { JsonEx } from "@/utils/JsonEx";

test("JSON オブジェクトの中身は個別のパーサーで検証する", () => {
  expect(JsonEx.isObject({ nested: [null, "a"] })).toBe(true);
  expect(JsonEx.isObject({})).toBe(true);
});

test("配列は空でも要素があっても JSON オブジェクトとして扱わない", () => {
  expect(JsonEx.isObject([])).toBe(false);
  expect(JsonEx.isObject([{}])).toBe(false);
});

test.each([
  null,
  undefined,
  "{}",
  1,
  false,
])("%j は JSON オブジェクトとして扱わない", (value) => {
  expect(JsonEx.isObject(value)).toBe(false);
});

test("空文字列は受理し、数値や null は文字列に変換しない", () => {
  expect(JsonEx.isString("")).toBe(true);
  expect(JsonEx.isString("42")).toBe(true);
  expect(JsonEx.isString(42)).toBe(false);
  expect(JsonEx.isString(null)).toBe(false);
});

test("真偽値と文字列や数値を区別する", () => {
  expect(JsonEx.isBoolean(false)).toBe(true);
  expect(JsonEx.isBoolean(true)).toBe(true);
  expect(JsonEx.isBoolean("false")).toBe(false);
  expect(JsonEx.isBoolean(0)).toBe(false);
});

test("有限数は符号や小数部にかかわらず受理する", () => {
  expect(JsonEx.isFiniteNumber(0)).toBe(true);
  expect(JsonEx.isFiniteNumber(-1.5)).toBe(true);
});

test.each([
  Number.NaN,
  Number.POSITIVE_INFINITY,
  Number.NEGATIVE_INFINITY,
  "42",
  null,
])("%s は有限数として扱わない", (value) => {
  expect(JsonEx.isFiniteNumber(value)).toBe(false);
});
