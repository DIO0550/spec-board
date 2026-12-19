import { invoke } from "@tauri-apps/api/core";
import { assert, expect, test, vi } from "vitest";
import { LabelDefinition } from "@/domains/label-definition";
import { registerToastSink, TauriError, updateLabel } from "@/lib/tauri";
import { ProjectError } from "../../errors";
import { wasNotifiedByInvokeWrapped } from "..";

vi.mock("@tauri-apps/api/core", () => ({ invoke: vi.fn() }));

test("ラベル更新失敗は1回だけ通知され、Providerでも通知済みと判定される", async ({
  onTestFinished,
}) => {
  const sink = vi.fn();
  onTestFinished(registerToastSink(sink));
  vi.mocked(invoke).mockRejectedValueOnce(new Error("保存不可"));
  const { name } = LabelDefinition.fromWire({ name: "bug" });

  const result = await updateLabel({ name });

  assert(!result.ok);
  expect(wasNotifiedByInvokeWrapped(ProjectError.tauri(result.error))).toBe(
    true,
  );
  expect(sink).toHaveBeenCalledExactlyOnceWith(
    "ラベルの更新に失敗しました: 保存不可",
    "error",
  );
});

const tauriErrWithCommand = (command?: string): ProjectError =>
  ProjectError.tauri(new TauriError("IO_ERROR", "失敗", undefined, command));

test.for([
  "update_task",
  "move_task",
] as const)("allowlist 由来 tauri（command=%s）は true", (command) => {
  expect(wasNotifiedByInvokeWrapped(tauriErrWithCommand(command))).toBe(true);
});

test.for([
  "get_tasks",
  "get_columns",
  "open_project",
] as const)("allowlist 外 tauri（command=%s）は false", (command) => {
  expect(wasNotifiedByInvokeWrapped(tauriErrWithCommand(command))).toBe(false);
});

test("command 未設定の tauri は false", () => {
  expect(wasNotifiedByInvokeWrapped(tauriErrWithCommand(undefined))).toBe(
    false,
  );
});

test("invalid-state（非 tauri）は false", () => {
  expect(wasNotifiedByInvokeWrapped(ProjectError.invalidState())).toBe(false);
});
