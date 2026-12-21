import { MaxParamsFailureLabel, reportMaxParamsViolation } from "./lib/max-params-violations.mjs";
import { runTypeScriptSyntaxCheck } from "./lib/typescript-syntax-check.mjs";

process.exitCode = runTypeScriptSyntaxCheck([reportMaxParamsViolation], MaxParamsFailureLabel);
