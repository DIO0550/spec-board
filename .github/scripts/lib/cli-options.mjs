import { Result } from "../../../src/utils/result/index.ts";

/** 許可したフラグと値を、重複しないペアとして読む。 */
export function parseOptionPairs(args, allowedFlags) {
  const options = new Map();
  for (let index = 0; index < args.length; index += 2) {
    const flag = args[index];
    const value = args[index + 1];
    const hasOptionValue = typeof value === "string" && value.trim().length > 0 && !value.startsWith("--");
    const isValidOption = allowedFlags.includes(flag) && !options.has(flag) && hasOptionValue;
    if (!isValidOption) {
      return Result.err({ kind: "invalid-input", message: `不正な引数: ${flag}` });
    }
    options.set(flag, value);
  }
  return Result.ok(options);
}
