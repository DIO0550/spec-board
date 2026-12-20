// @vitest-environment node
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { expect, test } from "vitest";

const checker = resolve("scripts/check-tauri-imports.ts");

/** CI と同じ CLI を一時プロジェクトで実行し、診断と終了コードを確認する。 */
const runCheck = (files: Record<string, string>) => {
  const cwd = mkdtempSync(join(tmpdir(), "spec-board-imports-"));
  try {
    for (const [file, source] of Object.entries(files)) {
      const path = join(cwd, "src", file);
      mkdirSync(dirname(path), { recursive: true });
      writeFileSync(path, source);
    }
    return spawnSync(process.execPath, [checker], { cwd, encoding: "utf8" });
  } finally {
    rmSync(cwd, { recursive: true, force: true });
  }
};

test("公開 API、Tauri 内の実装間参照、テスト専用参照を許可する", () => {
  const result = runCheck({
    "features/view.tsx": `
      import type { GetTasksPayload } from "@/lib/tauri";
      export { getTasks } from "../lib/tauri/index";
      const hint = "import '@/lib/tauri/private'";
      // import "@/lib/tauri/private";
    `,
    "lib/tauri/taskCommands/getTasks/index.ts": `
      import type { GetTasksPayload } from "../types";
      import { invokeWrapped } from "@/lib/tauri/invokeWrapped";
    `,
    "lib/tauri/index.ts": 'export { getTasks } from "./taskCommands/getTasks";',
    "domains/task.ts": 'import "@/lib/tauri-utils";',
    "domains/__tests__/fixture.ts": 'import "@/lib/tauri";',
    "lib/tauri/read.test.ts": 'import "./index";',
    "features/demo.stories.tsx": 'import "@/lib/tauri/private";',
  });

  expect(result.stderr).toBe("");
  expect(result.status).toBe(0);
});

test("3方向の違反を一度に報告し、参照元の行と参照先を示して失敗する", () => {
  const result = runCheck({
    "domains/task/index.ts": `
      import type { TauriError } from "@/lib/tauri";
      type Input = import("../../lib/tauri/taskCommands/types").MoveTaskParams;
    `,
    "features/form.tsx": `
      export type { Args } from "../lib/tauri/taskCommands/types";
      const read = () => import("@/lib/tauri/tauriError");
    `,
    "lib/tauri/taskCommands/types.ts": `
      import { getTasks } from "@/lib/tauri/index.ts";
      import type { TauriError } from "..";
      import "@/lib/tauri";
    `,
  });

  expect(result.status).toBe(1);
  expect(result.stderr).toContain('src/domains/task/index.ts:2: "@/lib/tauri"');
  expect(result.stderr).toContain(
    'src/domains/task/index.ts:3: "../../lib/tauri/taskCommands/types"',
  );
  expect(result.stderr).toContain(
    'src/features/form.tsx:2: "../lib/tauri/taskCommands/types"',
  );
  expect(result.stderr).toContain(
    'src/features/form.tsx:3: "@/lib/tauri/tauriError"',
  );
  expect(result.stderr).toContain(
    'src/lib/tauri/taskCommands/types.ts:2: "@/lib/tauri/index.ts"',
  );
  expect(result.stderr).toContain(
    'src/lib/tauri/taskCommands/types.ts:3: ".."',
  );
  expect(result.stderr).toContain(
    'src/lib/tauri/taskCommands/types.ts:4: "@/lib/tauri"',
  );
});
