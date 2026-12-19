import { invoke } from "@tauri-apps/api/core";
import { assert, expect, expectTypeOf, test, vi } from "vitest";
import { LabelDraft, type LabelName } from "@/domains/label-definition";
import { createLabel, getLabels, updateLabel } from "@/lib/tauri";
import { Result } from "@/utils/result";

vi.mock("@tauri-apps/api/core", () => ({ invoke: vi.fn() }));

test("作成では名前を保ち、説明・グループ・色の前後の空白を取り除いて送る", async () => {
  vi.mocked(invoke).mockResolvedValueOnce(undefined);
  const draft = {
    name: "  Bug  ",
    description: "  説明  ",
    group: "   ",
    color: " #123456 ",
  };
  await createLabel(LabelDraft.toCreateArgs(draft));
  expect(invoke).toHaveBeenLastCalledWith("create_label", {
    args: {
      name: "  Bug  ",
      description: "説明",
      group: undefined,
      color: "#123456",
    },
  });
});

test("更新では取得した識別子と空白だけの説明を維持し、空のグループをクリアする", async () => {
  vi.mocked(invoke).mockResolvedValueOnce({
    labels: [{ name: "  Bug  ", group: "type" }],
    usageCounts: { "  Bug  ": 1 },
  });
  const result = await getLabels();
  assert(Result.isOk(result));
  const saved = result.value.labels[0];
  expectTypeOf(saved.name).toEqualTypeOf<LabelName>();
  expectTypeOf<
    Parameters<typeof updateLabel>[0]["name"]
  >().toEqualTypeOf<LabelName>();

  vi.mocked(invoke).mockResolvedValueOnce(undefined);
  const draft = {
    name: "別名",
    description: "   ",
    group: "",
    color: " #abcdef ",
  };
  await updateLabel(LabelDraft.toUpdateArgs(saved.name, draft));
  expect(invoke).toHaveBeenLastCalledWith("update_label", {
    args: {
      name: "  Bug  ",
      description: "   ",
      group: undefined,
      color: "#abcdef",
    },
  });
});
