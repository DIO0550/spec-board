import { beforeEach, expect, test, vi } from "vitest";
import { taskFilePathFixture } from "@/domains/__tests__/taskFixtures";
import { WATCHER_SESSION_FIXTURE } from "@/domains/watcher-session/__tests__/fixture";
import { moveTask as moveTaskInvoke, TauriError } from "@/lib/tauri";
import { Task, type TaskPayload } from "@/types/task";
import { Result } from "@/utils/result";
import {
  createProjectVersion,
  invalidateProject,
  type ProjectCommandQueue,
} from "../../concurrency";
import type { ProjectError } from "../../errors";
import type { ProjectAction, ProjectData } from "../../reducer";
import { reducer } from "../../reducer";
import type { ProjectState } from "../../state/projectState";
import { moveTaskAction } from "../moveTask";

vi.mock("@/lib/tauri", async () => {
  const actual =
    await vi.importActual<typeof import("@/lib/tauri")>("@/lib/tauri");
  return {
    ...actual,
    moveTask: vi.fn(),
  };
});

const moveTaskMock = vi.mocked(moveTaskInvoke);

/**
 * Task payload を最小限の overrides で生成するテストヘルパ。
 * @param overrides 上書きする TaskPayload フィールド
 * @returns ProjectData に格納可能な Task
 */
const makeTask = (overrides: Partial<TaskPayload>): Task =>
  Task.fromPayload({
    id: overrides.filePath ?? "id",
    title: "t",
    status: "Todo",
    labels: [],
    links: [],
    children: [],
    reverseLinks: [],
    body: "",
    filePath: taskFilePathFixture("tasks/x.md"),
    ...overrides,
  });

/**
 * filePath / status の組から ProjectData を生成するテストヘルパ。
 * @param pairs [filePath, status] のタプル配列
 * @returns Todo / Done カラムを持つ ProjectData
 */
const makeData = (
  pairs: ReadonlyArray<readonly [string, string]>,
): ProjectData => ({
  watcherSession: WATCHER_SESSION_FIXTURE,
  tasks: pairs.map(([filePath, status]) => makeTask({ filePath, status })),
  columns: [
    { name: "Todo", order: 0 },
    { name: "Done", order: 1 },
  ],
  projections: new Map(),
  milestoneProjections: new Map(),
  taskTree: [],
  openRequestId: 0,
  loadWarnings: [],
});

type Harness = {
  state: { current: ProjectState };
  actions: ProjectAction[];
  requestResync: ReturnType<typeof vi.fn>;
  deps: Parameters<typeof moveTaskAction>[0];
};

/**
 * loaded 状態の moveTaskAction 実行に必要な harness を組み立てる。
 * @param data 初期 ProjectData
 * @returns moveTaskAction 呼び出しに必要な harness
 */
const setupLoaded = (data: ProjectData): Harness => {
  const state = {
    current: { kind: "loaded", path: "/p", data } as ProjectState,
  };
  const actions: ProjectAction[] = [];
  const queue: ProjectCommandQueue = { current: Promise.resolve() };
  const version = createProjectVersion();
  const requestResync = vi.fn();
  return {
    state,
    actions,
    requestResync,
    deps: {
      projectVersion: version,
      projectCommandQueue: queue,
      getState: () => state.current,
      dispatch: (action) => {
        actions.push(action);
        state.current = reducer(state.current, action);
      },
      requestResync,
    },
  };
};

beforeEach(() => {
  moveTaskMock.mockReset();
});

test("カラム間移動: move_task に filePath / fromColumn / toColumn / 移動後の並びが渡される", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
      [taskFilePathFixture("tasks/c.md"), "Done"],
    ]),
  );
  moveTaskMock.mockResolvedValue(
    Result.ok(
      makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Done" }),
    ),
  );

  await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 1,
  });

  expect(moveTaskMock).toHaveBeenCalledTimes(1);
  expect(moveTaskMock).toHaveBeenCalledWith({
    filePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toColumnFilePaths: [
      taskFilePathFixture("tasks/b.md"),
      taskFilePathFixture("tasks/a.md"),
      taskFilePathFixture("tasks/c.md"),
    ],
    expectedToColumnOrder: [
      taskFilePathFixture("tasks/b.md"),
      taskFilePathFixture("tasks/c.md"),
    ],
  });
});

test("カラム間移動: expectedToColumnOrder に drop 直前の宛先カラムの並びが渡される", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
      [taskFilePathFixture("tasks/c.md"), "Done"],
    ]),
  );
  moveTaskMock.mockResolvedValue(
    Result.ok(
      makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Done" }),
    ),
  );

  await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 1,
  });

  expect(moveTaskMock).toHaveBeenCalledWith(
    expect.objectContaining({
      expectedToColumnOrder: [
        taskFilePathFixture("tasks/b.md"),
        taskFilePathFixture("tasks/c.md"),
      ],
    }),
  );
});

test("同一カラム並び替え: expectedToColumnOrder に移動前の並びが渡される", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Todo"],
      [taskFilePathFixture("tasks/c.md"), "Todo"],
    ]),
  );
  moveTaskMock.mockResolvedValue(
    Result.ok(
      makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Todo" }),
    ),
  );

  await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Todo",
    toIndex: 2,
  });

  expect(moveTaskMock).toHaveBeenCalledWith(
    expect.objectContaining({
      expectedToColumnOrder: [
        taskFilePathFixture("tasks/a.md"),
        taskFilePathFixture("tasks/b.md"),
        taskFilePathFixture("tasks/c.md"),
      ],
    }),
  );
});

test("カラム間移動: 楽観 2 段の後、確定は BE 応答の task-updated 1 段のみ", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  moveTaskMock.mockResolvedValue(
    Result.ok(
      makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Done" }),
    ),
  );

  await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 0,
  });

  expect(harness.actions.map((a) => a.type)).toEqual([
    "task-updated",
    "card-order-updated",
    "task-updated",
  ]);
});

test("カラム間移動: 楽観 dispatch が IPC 完了前に getState() に反映される", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  const movedA = makeTask({
    filePath: taskFilePathFixture("tasks/a.md"),
    status: "Done",
  });

  let snapshotDuringIpc: ProjectData | null = null;
  moveTaskMock.mockImplementation(async () => {
    snapshotDuringIpc =
      (harness.state.current as { data?: ProjectData }).data ?? null;
    return Result.ok(movedA);
  });

  await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 0,
  });

  expect(snapshotDuringIpc).not.toBeNull();
  const inDone = (snapshotDuringIpc as unknown as ProjectData).tasks
    .filter((t) => t.status === "Done")
    .map((t) => t.filePath);
  expect(inDone).toEqual([
    taskFilePathFixture("tasks/a.md"),
    taskFilePathFixture("tasks/b.md"),
  ]);
});

test("カラム間移動成功後、ProjectData.tasks に target が toIndex 位置で含まれる", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
      [taskFilePathFixture("tasks/c.md"), "Done"],
    ]),
  );
  moveTaskMock.mockResolvedValue(
    Result.ok(
      makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Done" }),
    ),
  );

  await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 1,
  });

  const next = harness.state.current as { data: ProjectData };
  const inDone = next.data.tasks
    .filter((t) => t.status === "Done")
    .map((t) => t.filePath);
  expect(inDone).toEqual([
    taskFilePathFixture("tasks/b.md"),
    taskFilePathFixture("tasks/a.md"),
    taskFilePathFixture("tasks/c.md"),
  ]);
});

test.each([
  {
    name: "先頭挿入",
    toIndex: 0,
    expected: [
      taskFilePathFixture("tasks/a.md"),
      taskFilePathFixture("tasks/b.md"),
    ],
  },
  {
    name: "末尾挿入",
    toIndex: 1,
    expected: [
      taskFilePathFixture("tasks/b.md"),
      taskFilePathFixture("tasks/a.md"),
    ],
  },
])("カラム間移動の境界値: toIndex=$toIndex（$name）の並びが IPC に渡る", async ({
  toIndex,
  expected,
}) => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  moveTaskMock.mockResolvedValue(
    Result.ok(
      makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Done" }),
    ),
  );

  await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex,
  });

  expect(moveTaskMock).toHaveBeenCalledWith({
    filePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toColumnFilePaths: expected,
    expectedToColumnOrder: [taskFilePathFixture("tasks/b.md")],
  });
});

test("同一カラム並び替え: 楽観 card-order-updated 1 段のみで確定 dispatch は増えない", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Todo"],
      [taskFilePathFixture("tasks/c.md"), "Todo"],
    ]),
  );
  moveTaskMock.mockResolvedValue(
    Result.ok(
      makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Todo" }),
    ),
  );

  const result = await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Todo",
    toIndex: 2,
  });

  expect(result.ok).toBe(true);
  expect(moveTaskMock).toHaveBeenCalledWith({
    filePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Todo",
    toColumnFilePaths: [
      taskFilePathFixture("tasks/b.md"),
      taskFilePathFixture("tasks/a.md"),
      taskFilePathFixture("tasks/c.md"),
    ],
    expectedToColumnOrder: [
      taskFilePathFixture("tasks/a.md"),
      taskFilePathFixture("tasks/b.md"),
      taskFilePathFixture("tasks/c.md"),
    ],
  });
  expect(harness.actions).toEqual([
    {
      type: "card-order-updated",
      columnName: "Todo",
      filePaths: [
        taskFilePathFixture("tasks/b.md"),
        taskFilePathFixture("tasks/a.md"),
        taskFilePathFixture("tasks/c.md"),
      ],
    },
  ]);
});

test("カラム内並び替え後の ProjectData.tasks 表示順が filePaths と一致", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Todo"],
      [taskFilePathFixture("tasks/c.md"), "Todo"],
    ]),
  );
  moveTaskMock.mockResolvedValue(
    Result.ok(
      makeTask({ filePath: taskFilePathFixture("tasks/c.md"), status: "Todo" }),
    ),
  );

  await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/c.md"),
    fromColumn: "Todo",
    toColumn: "Todo",
    toIndex: 0,
  });

  const next = harness.state.current as { data: ProjectData };
  expect(next.data.tasks.map((t) => t.filePath)).toEqual([
    taskFilePathFixture("tasks/c.md"),
    taskFilePathFixture("tasks/a.md"),
    taskFilePathFixture("tasks/b.md"),
  ]);
});

test("並び順変化なし → IPC を呼ばず Result.ok / 楽観 dispatch も走らない", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Todo"],
    ]),
  );

  const result = await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Todo",
    toIndex: 0,
  });

  expect(result.ok).toBe(true);
  expect(moveTaskMock).toHaveBeenCalledTimes(0);
  expect(harness.actions).toEqual([]);
});

test("同一カラム並び替え: IPC 失敗 → 楽観 dispatch が rollback され state 原状", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Todo"],
      [taskFilePathFixture("tasks/c.md"), "Todo"],
    ]),
  );
  moveTaskMock.mockResolvedValue(
    Result.err(new TauriError("IO_ERROR", "io fail")),
  );

  const result = await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Todo",
    toIndex: 2,
  });

  expect(result.ok).toBe(false);
  expect((result as { error: ProjectError }).error.kind).toBe("tauri");
  expect(moveTaskMock).toHaveBeenCalledTimes(1);
  const next = harness.state.current as { data: ProjectData };
  expect(
    next.data.tasks.filter((t) => t.status === "Todo").map((t) => t.filePath),
  ).toEqual([
    taskFilePathFixture("tasks/a.md"),
    taskFilePathFixture("tasks/b.md"),
    taskFilePathFixture("tasks/c.md"),
  ]);
});

test("同一カラム並び替え失敗時: rollback dispatch の filePaths が toColumnOrderBefore に正確に戻る", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Todo"],
      [taskFilePathFixture("tasks/c.md"), "Todo"],
    ]),
  );
  moveTaskMock.mockResolvedValue(
    Result.err(new TauriError("IO_ERROR", "io fail")),
  );

  await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Todo",
    toIndex: 2,
  });

  expect(harness.actions).toEqual([
    {
      type: "card-order-updated",
      columnName: "Todo",
      filePaths: [
        taskFilePathFixture("tasks/b.md"),
        taskFilePathFixture("tasks/a.md"),
        taskFilePathFixture("tasks/c.md"),
      ],
    },
    {
      type: "card-order-updated",
      columnName: "Todo",
      filePaths: [
        taskFilePathFixture("tasks/a.md"),
        taskFilePathFixture("tasks/b.md"),
        taskFilePathFixture("tasks/c.md"),
      ],
    },
  ]);
});

test("カラム間移動: IPC 失敗なら ProjectError.tauri を返しカラムは原状", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  moveTaskMock.mockResolvedValue(Result.err(new TauriError("UNKNOWN", "x")));

  const result = await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 0,
  });

  expect(moveTaskMock).toHaveBeenCalledTimes(1);
  expect(result.ok).toBe(false);
  expect((result as { error: ProjectError }).error.kind).toBe("tauri");
  const next = harness.state.current as { data: ProjectData };
  const todoPaths = next.data.tasks
    .filter((t) => t.status === "Todo")
    .map((t) => t.filePath);
  const donePaths = next.data.tasks
    .filter((t) => t.status === "Done")
    .map((t) => t.filePath);
  expect(todoPaths).toEqual([taskFilePathFixture("tasks/a.md")]);
  expect(donePaths).toEqual([taskFilePathFixture("tasks/b.md")]);
});

test("カラム間移動: IPC 失敗時の rollback dispatch 順序が固定される", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  moveTaskMock.mockResolvedValue(Result.err(new TauriError("UNKNOWN", "x")));

  await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 0,
  });

  expect(harness.actions.map((a) => a.type)).toEqual([
    "task-updated",
    "card-order-updated",
    "card-order-updated",
    "task-updated",
    "card-order-updated",
  ]);
});

test("成功確定時: IPC 待機中に外部 listener が title を更新していたら、status のみ確定して title は外部更新を保持する", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  // 楽観 dispatch 後、IPC 待機中に外部 listener が title と status を書き換える。
  moveTaskMock.mockImplementation(async () => {
    harness.deps.dispatch({
      type: "task-updated",
      originalFilePath: taskFilePathFixture("tasks/a.md"),
      task: makeTask({
        filePath: taskFilePathFixture("tasks/a.md"),
        status: "InProgress",
        title: "外部更新後タイトル",
      }),
    });
    return Result.ok(
      makeTask({
        filePath: taskFilePathFixture("tasks/a.md"),
        status: "Done",
        title: "t",
      }),
    );
  });

  const result = await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 0,
  });

  expect(result.ok).toBe(true);
  const next = harness.state.current as { data: ProjectData };
  const target = next.data.tasks.find(
    (t) => t.filePath === taskFilePathFixture("tasks/a.md"),
  );
  expect(target?.status).toBe("Done");
  expect(target?.title).toBe("外部更新後タイトル");
});

test("成功確定時: status は移動先のまま title だけ外部更新されていても、外部更新を巻き戻さない", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  // status は楽観反映と同じ Done のまま、title だけが外部 listener に書き換えられる。
  // status の一致だけで「誰も触っていない」と判定すると、このケースを取りこぼす。
  moveTaskMock.mockImplementation(async () => {
    harness.deps.dispatch({
      type: "task-updated",
      originalFilePath: taskFilePathFixture("tasks/a.md"),
      task: makeTask({
        filePath: taskFilePathFixture("tasks/a.md"),
        status: "Done",
        title: "外部更新後タイトル",
      }),
    });
    return Result.ok(
      makeTask({
        filePath: taskFilePathFixture("tasks/a.md"),
        status: "Done",
        title: "t",
      }),
    );
  });

  await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 0,
  });

  const next = harness.state.current as { data: ProjectData };
  const target = next.data.tasks.find(
    (t) => t.filePath === taskFilePathFixture("tasks/a.md"),
  );
  expect(target?.title).toBe("外部更新後タイトル");
  expect(target?.status).toBe("Done");
});

test("成功確定時: 楽観状態のままなら BE 応答の Task をそのまま確定する", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  moveTaskMock.mockResolvedValue(
    Result.ok(
      makeTask({
        filePath: taskFilePathFixture("tasks/a.md"),
        status: "Done",
        title: "BE が返したタイトル",
      }),
    ),
  );

  await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 0,
  });

  const next = harness.state.current as { data: ProjectData };
  const target = next.data.tasks.find(
    (t) => t.filePath === taskFilePathFixture("tasks/a.md"),
  );
  expect(target?.title).toBe("BE が返したタイトル");
  expect(target?.status).toBe("Done");
});

test("成功確定時: IPC 待機中に対象が state から消えていたら確定 dispatch を行わない", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  moveTaskMock.mockImplementation(async () => {
    harness.deps.dispatch({
      type: "task-deleted",
      filePath: taskFilePathFixture("tasks/a.md"),
    });
    return Result.ok(
      makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Done" }),
    );
  });

  const result = await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 0,
  });

  expect(result.ok).toBe(true);
  const next = harness.state.current as { data: ProjectData };
  expect(
    next.data.tasks.some(
      (t) => t.filePath === taskFilePathFixture("tasks/a.md"),
    ),
  ).toBe(false);
});

test("rollback 中に外部 listener が task-updated を dispatch していたら、snapshot で上書きせず外部更新を保護する", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  // IPC 待機中に外部 listener が task-updated を発火させた状況を再現する。
  // tasks/a.md は楽観 dispatch によって status=Done に切り替わった後、
  // 外部の file watcher 由来 listener が title を書き換えつつ status を
  // "InProgress" に更新したと仮定する。
  moveTaskMock.mockImplementation(async () => {
    harness.deps.dispatch({
      type: "task-updated",
      originalFilePath: taskFilePathFixture("tasks/a.md"),
      task: makeTask({
        filePath: taskFilePathFixture("tasks/a.md"),
        status: "InProgress",
        title: "外部更新後タイトル",
      }),
    });
    return Result.err(new TauriError("UNKNOWN", "x"));
  });

  await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 0,
  });

  // 楽観 dispatch x2 + 外部 listener の task-updated x1 = 3 件が先行する。
  // rollback では snapshot による task 上書きが省略され、cardOrder の
  // rollback 2 件のみ流れる（全体で 5 件）。
  expect(harness.actions.map((a) => a.type)).toEqual([
    "task-updated",
    "card-order-updated",
    "task-updated",
    "card-order-updated",
    "card-order-updated",
  ]);
  const next = harness.state.current as { data: ProjectData };
  const target = next.data.tasks.find(
    (t) => t.filePath === taskFilePathFixture("tasks/a.md"),
  );
  expect(target?.title).toBe("外部更新後タイトル");
  expect(target?.status).toBe("InProgress");
});

test("rollback: status=toColumn のまま title 等が concurrent 更新された場合、rollback task は current のタイトルを保持し status のみ fromColumn に戻る", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  // 楽観 dispatch 後、IPC 待機中に外部 listener が title だけを書き換える
  // （status は optimistic と同じ Done のまま）。
  moveTaskMock.mockImplementation(async () => {
    harness.deps.dispatch({
      type: "task-updated",
      originalFilePath: taskFilePathFixture("tasks/a.md"),
      task: makeTask({
        filePath: taskFilePathFixture("tasks/a.md"),
        status: "Done",
        title: "外部更新後タイトル",
      }),
    });
    return Result.err(new TauriError("UNKNOWN", "x"));
  });

  await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 0,
  });

  const next = harness.state.current as { data: ProjectData };
  const target = next.data.tasks.find(
    (t) => t.filePath === taskFilePathFixture("tasks/a.md"),
  );
  // status は fromColumn=Todo に戻る一方、title は外部更新の値を保持する。
  expect(target?.status).toBe("Todo");
  expect(target?.title).toBe("外部更新後タイトル");
});

test("カラム間移動: IPC 失敗時に onRollback callback が呼ばれ、onOptimisticApplied は事前に 1 度呼ばれている", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  moveTaskMock.mockResolvedValue(Result.err(new TauriError("UNKNOWN", "x")));

  const optimistic = vi.fn();
  const rollback = vi.fn();
  await moveTaskAction(
    harness.deps,
    {
      taskFilePath: taskFilePathFixture("tasks/a.md"),
      fromColumn: "Todo",
      toColumn: "Done",
      toIndex: 0,
    },
    { onOptimisticApplied: optimistic, onRollback: rollback },
  );

  expect(optimistic).toHaveBeenCalledTimes(1);
  expect(optimistic).toHaveBeenCalledWith({
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
  });
  expect(rollback).toHaveBeenCalledTimes(1);
  expect(rollback).toHaveBeenCalledWith({
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
  });
});

test("callbacks 未指定でも例外なく動作する（カラム間成功）", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  moveTaskMock.mockResolvedValue(
    Result.ok(
      makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Done" }),
    ),
  );

  const result = await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 0,
  });

  expect(result.ok).toBe(true);
});

test("onOptimisticApplied が throw しても queue 進行は止まらず IPC が呼ばれる", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  moveTaskMock.mockResolvedValue(
    Result.ok(
      makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Done" }),
    ),
  );

  const result = await moveTaskAction(
    harness.deps,
    {
      taskFilePath: taskFilePathFixture("tasks/a.md"),
      fromColumn: "Todo",
      toColumn: "Done",
      toIndex: 0,
    },
    {
      onOptimisticApplied: () => {
        throw new Error("boom");
      },
    },
  );

  expect(result.ok).toBe(true);
  expect(moveTaskMock).toHaveBeenCalledTimes(1);
});

test("同一カラム並び替えでは onOptimisticApplied / onRollback は呼ばれない", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Todo"],
      [taskFilePathFixture("tasks/c.md"), "Todo"],
    ]),
  );
  moveTaskMock.mockResolvedValue(
    Result.err(new TauriError("IO_ERROR", "io fail")),
  );

  const optimistic = vi.fn();
  const rollback = vi.fn();
  await moveTaskAction(
    harness.deps,
    {
      taskFilePath: taskFilePathFixture("tasks/a.md"),
      fromColumn: "Todo",
      toColumn: "Todo",
      toIndex: 2,
    },
    { onOptimisticApplied: optimistic, onRollback: rollback },
  );

  expect(optimistic).not.toHaveBeenCalled();
  expect(rollback).not.toHaveBeenCalled();
});

test("session が loaded でない時 invalidState で抜ける", async () => {
  const state = { current: { kind: "idle" } as ProjectState };
  const queue: ProjectCommandQueue = { current: Promise.resolve() };
  const version = createProjectVersion();
  const result = await moveTaskAction(
    {
      projectVersion: version,
      projectCommandQueue: queue,
      getState: () => state.current,
      dispatch: () => {},
      requestResync: () => {},
    },
    {
      taskFilePath: taskFilePathFixture("tasks/a.md"),
      fromColumn: "Todo",
      toColumn: "Done",
      toIndex: 0,
    },
  );

  expect(result.ok).toBe(false);
  expect((result as { error: ProjectError }).error).toMatchObject({
    kind: "invalid-state",
    reason: "not-loaded",
  });
  expect(moveTaskMock).not.toHaveBeenCalled();
});

test("IPC 中に projectVersion が変わると invalidState で抜け、確定も rollback も dispatch されない", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  moveTaskMock.mockImplementation(async () => {
    invalidateProject(harness.deps.projectVersion);
    return Result.ok(
      makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Done" }),
    );
  });

  const rollback = vi.fn();
  const result = await moveTaskAction(
    harness.deps,
    {
      taskFilePath: taskFilePathFixture("tasks/a.md"),
      fromColumn: "Todo",
      toColumn: "Done",
      toIndex: 0,
    },
    { onRollback: rollback },
  );

  expect(result.ok).toBe(false);
  expect((result as { error: ProjectError }).error).toMatchObject({
    kind: "invalid-state",
    reason: "project-switched",
  });
  expect(rollback).not.toHaveBeenCalled();
  expect(harness.actions.map((a) => a.type)).toEqual([
    "task-updated",
    "card-order-updated",
  ]);
});

test("カラム間移動: CONFLICT 拒否は rollback 後に requestResync('move-conflict') を 1 回要求する", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  moveTaskMock.mockResolvedValue(
    Result.err(
      new TauriError(
        "CONFLICT",
        "移動先カラムの並びが変わっています: Done（期待=1件, 実際=2件）",
      ),
    ),
  );

  const result = await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 0,
  });

  expect(result.ok).toBe(false);
  expect(harness.actions.map((a) => a.type)).toEqual([
    "task-updated",
    "card-order-updated",
    "card-order-updated",
    "task-updated",
    "card-order-updated",
  ]);
  expect(harness.requestResync).toHaveBeenCalledTimes(1);
  expect(harness.requestResync).toHaveBeenCalledWith("move-conflict");
});

test("同一カラム並び替え: CONFLICT 拒否でも rollback 後に requestResync を要求する", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Todo"],
      [taskFilePathFixture("tasks/c.md"), "Todo"],
    ]),
  );
  moveTaskMock.mockResolvedValue(
    Result.err(
      new TauriError(
        "CONFLICT",
        "移動先カラムの並びが変わっています: Todo（期待=3件, 実際=4件）",
      ),
    ),
  );

  const result = await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Todo",
    toIndex: 2,
  });

  expect(result.ok).toBe(false);
  expect(harness.actions).toEqual([
    {
      type: "card-order-updated",
      columnName: "Todo",
      filePaths: [
        taskFilePathFixture("tasks/b.md"),
        taskFilePathFixture("tasks/a.md"),
        taskFilePathFixture("tasks/c.md"),
      ],
    },
    {
      type: "card-order-updated",
      columnName: "Todo",
      filePaths: [
        taskFilePathFixture("tasks/a.md"),
        taskFilePathFixture("tasks/b.md"),
        taskFilePathFixture("tasks/c.md"),
      ],
    },
  ]);
  expect(harness.requestResync).toHaveBeenCalledTimes(1);
  expect(harness.requestResync).toHaveBeenCalledWith("move-conflict");
});

test("CONFLICT 以外の失敗（IO_ERROR）では rollback は流れるが requestResync は呼ばれない", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  moveTaskMock.mockResolvedValue(
    Result.err(new TauriError("IO_ERROR", "書き込みに失敗しました")),
  );

  const result = await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 0,
  });

  expect(result.ok).toBe(false);
  expect(harness.actions.map((a) => a.type)).toEqual([
    "task-updated",
    "card-order-updated",
    "card-order-updated",
    "task-updated",
    "card-order-updated",
  ]);
  expect(harness.requestResync).not.toHaveBeenCalled();
});

test("IPC 中に projectVersion が変わった CONFLICT では rollback も resync 要求も行わない", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  moveTaskMock.mockImplementation(async () => {
    invalidateProject(harness.deps.projectVersion);
    return Result.err(
      new TauriError(
        "CONFLICT",
        "移動先カラムの並びが変わっています: Done（期待=1件, 実際=2件）",
      ),
    );
  });

  const result = await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 0,
  });

  expect(result.ok).toBe(false);
  expect((result as { error: ProjectError }).error.kind).toBe("invalid-state");
  expect(harness.actions.map((a) => a.type)).toEqual([
    "task-updated",
    "card-order-updated",
  ]);
  expect(harness.requestResync).not.toHaveBeenCalled();
});

test("楽観 dispatch + 外部 listen の二重 dispatch でも最終 state が同じ（idempotent）", async () => {
  const harness = setupLoaded(
    makeData([
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ]),
  );
  const movedA = makeTask({
    filePath: taskFilePathFixture("tasks/a.md"),
    status: "Done",
  });
  moveTaskMock.mockResolvedValue(Result.ok(movedA));

  await moveTaskAction(harness.deps, {
    taskFilePath: taskFilePathFixture("tasks/a.md"),
    fromColumn: "Todo",
    toColumn: "Done",
    toIndex: 0,
  });
  const beforeReplay = harness.state.current;

  harness.deps.dispatch({
    type: "task-updated",
    originalFilePath: taskFilePathFixture("tasks/a.md"),
    task: movedA,
  });
  harness.deps.dispatch({
    type: "card-order-updated",
    columnName: "Done",
    filePaths: [
      taskFilePathFixture("tasks/a.md"),
      taskFilePathFixture("tasks/b.md"),
    ],
  });
  const afterReplay = harness.state.current;

  expect((afterReplay as { data: ProjectData }).data).toEqual(
    (beforeReplay as { data: ProjectData }).data,
  );
});

test.each([
  {
    name: "target task が存在しない",
    pairs: [
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ] as const,
    params: {
      taskFilePath: taskFilePathFixture("tasks/missing.md"),
      fromColumn: "Todo",
      toColumn: "Done",
      toIndex: 0,
    },
  },
  {
    name: "target.status と fromColumn が異なる",
    pairs: [
      [taskFilePathFixture("tasks/a.md"), "Done"],
      [taskFilePathFixture("tasks/b.md"), "Todo"],
    ] as const,
    params: {
      taskFilePath: taskFilePathFixture("tasks/a.md"),
      fromColumn: "Todo",
      toColumn: "Done",
      toIndex: 0,
    },
  },
  {
    name: "toColumn が columns に存在しない",
    pairs: [
      [taskFilePathFixture("tasks/a.md"), "Todo"],
      [taskFilePathFixture("tasks/b.md"), "Done"],
    ] as const,
    params: {
      taskFilePath: taskFilePathFixture("tasks/a.md"),
      fromColumn: "Todo",
      toColumn: "Unknown",
      toIndex: 0,
    },
  },
])("queue 実行時に $name → invalidState", async ({ pairs, params }) => {
  const harness = setupLoaded(makeData(pairs));
  const result = await moveTaskAction(harness.deps, params);
  expect(result.ok).toBe(false);
  expect((result as { error: ProjectError }).error.kind).toBe("invalid-state");
  expect(harness.actions).toEqual([]);
  expect(moveTaskMock).not.toHaveBeenCalled();
});

const A = taskFilePathFixture("tasks/a.md");
const B = taskFilePathFixture("tasks/b.md");
const C = taskFilePathFixture("tasks/c.md");
const D = taskFilePathFixture("tasks/d.md");
const E = taskFilePathFixture("tasks/e.md");

const setupMoveToDone = (
  data: ProjectData,
  response: Result<Task, TauriError>,
) => {
  const harness = setupLoaded(data);
  let doneOrderAtIpc: ProjectAction | undefined;
  moveTaskMock.mockImplementation(async () => {
    doneOrderAtIpc = harness.actions
      .filter(
        (action) =>
          action.type === "card-order-updated" && action.columnName === "Done",
      )
      .pop();
    return response;
  });

  const moveToDone = (taskFilePath: Task["filePath"], toIndex: number) =>
    moveTaskAction(harness.deps, {
      taskFilePath,
      fromColumn: "Todo",
      toColumn: "Done",
      toIndex,
    });

  const expectOrderAtIpc = ({
    before,
    after,
  }: {
    before: readonly Task["filePath"][];
    after: readonly Task["filePath"][];
  }) => {
    expect(doneOrderAtIpc).toEqual({
      type: "card-order-updated",
      columnName: "Done",
      filePaths: after,
    });
    expect(moveTaskMock).toHaveBeenCalledWith(
      expect.objectContaining({
        expectedToColumnOrder: before,
        toColumnFilePaths: after,
      }),
    );
  };
  return { ...harness, moveToDone, expectOrderAtIpc };
};

const setupMoveOfA = (done: readonly Task["filePath"][]) =>
  setupMoveToDone(
    makeData([[A, "Todo"], ...done.map((path) => [path, "Done"] as const)]),
    Result.ok(makeTask({ filePath: A, status: "Done" })),
  );

test("カラム間移動で挿入位置が負なら先頭に仮反映して保存する", async () => {
  const harness = setupMoveOfA([B, C]);

  await harness.moveToDone(A, -1);

  harness.expectOrderAtIpc({ before: [B, C], after: [A, B, C] });
});

test("空カラムへの移動では移動したカードだけを仮反映して保存する", async () => {
  const harness = setupMoveOfA([]);

  await harness.moveToDone(A, 0);

  harness.expectOrderAtIpc({ before: [], after: [A] });
});

test("キュー待機中に移動先の並びが変わると変更後の並びに挿入して仮反映と保存を行う", async () => {
  const harness = setupMoveOfA([B, C]);

  const pending = harness.moveToDone(A, 1);
  harness.deps.dispatch({
    type: "card-order-updated",
    columnName: "Done",
    filePaths: [C, B],
  });
  await pending;

  harness.expectOrderAtIpc({ before: [C, B], after: [C, A, B] });
});

test("カラムの途中から別カラムの途中への移動に失敗すると両カラムが元の並びに戻る", async () => {
  const harness = setupMoveToDone(
    makeData([
      [A, "Todo"],
      [B, "Todo"],
      [C, "Todo"],
      [D, "Done"],
      [E, "Done"],
    ]),
    Result.err(new TauriError("IO_ERROR", "書き込みに失敗しました")),
  );

  const result = await harness.moveToDone(B, 1);

  harness.expectOrderAtIpc({ before: [D, E], after: [D, B, E] });
  expect(result.ok).toBe(false);
  const state = harness.state.current;
  const tasks = state.kind === "loaded" ? state.data.tasks : [];
  const columnOrder = (column: string) =>
    tasks.filter((task) => task.status === column).map((task) => task.filePath);
  expect(columnOrder("Todo")).toEqual([A, B, C]);
  expect(columnOrder("Done")).toEqual([D, E]);
});

const setupTodoReorder = () => {
  const harness = setupLoaded(
    makeData([
      [A, "Todo"],
      [B, "Todo"],
      [C, "Todo"],
    ]),
  );
  const moveWithinTodo = (taskFilePath: Task["filePath"], toIndex: number) =>
    moveTaskAction(harness.deps, {
      taskFilePath,
      fromColumn: "Todo",
      toColumn: "Todo",
      toIndex,
    });
  return { ...harness, moveWithinTodo };
};

const TodoReordered: ProjectAction = {
  type: "card-order-updated",
  columnName: "Todo",
  filePaths: [A, C, B],
};

test("同じカラムの途中へ上げると、指定位置に仮反映してから移動前後の並びを送る", async () => {
  const harness = setupTodoReorder();
  moveTaskMock.mockImplementation(async () => {
    expect(harness.actions).toEqual([TodoReordered]);
    return Result.ok(makeTask({ filePath: C }));
  });

  await harness.moveWithinTodo(C, 1);

  expect(moveTaskMock).toHaveBeenCalledWith(
    expect.objectContaining({
      expectedToColumnOrder: [A, B, C],
      toColumnFilePaths: TodoReordered.filePaths,
    }),
  );
});

test("自分の直後にドロップしても並びが変わらないため仮反映も保存もしない", async () => {
  const harness = setupTodoReorder();
  moveTaskMock.mockResolvedValue(Result.ok(makeTask({ filePath: B })));

  const result = await harness.moveWithinTodo(B, 2);

  expect(result.ok).toBe(true);
  expect(harness.actions).toEqual([]);
  expect(moveTaskMock).not.toHaveBeenCalled();
});

const ProjectSwitchedResult = {
  ok: false,
  error: { kind: "invalid-state", reason: "project-switched" },
};

test.each([
  [
    "世代変更",
    (harness: Harness) => {
      invalidateProject(harness.deps.projectVersion);
      return harness.state.current;
    },
  ],
  ["idle への遷移", (): ProjectState => ({ kind: "idle" })],
])("キュー待機中に%sがあるとプロジェクト切り替えとして移動を中止する", async (_name, change) => {
  const harness = setupMoveOfA([]);

  const pending = harness.moveToDone(A, 0);
  harness.state.current = change(harness);

  expect(await pending).toMatchObject(ProjectSwitchedResult);
  expect(harness.actions).toEqual([]);
  expect(moveTaskMock).not.toHaveBeenCalled();
  expect(harness.requestResync).not.toHaveBeenCalled();
});

test("同一カラムの保存中に世代が変わると競合が返っても復元も再同期もしない", async () => {
  const harness = setupTodoReorder();
  moveTaskMock.mockImplementation(async () => {
    invalidateProject(harness.deps.projectVersion);
    return Result.err(new TauriError("CONFLICT", "並びが変わりました"));
  });

  const result = await harness.moveWithinTodo(C, 1);

  expect(result).toMatchObject(ProjectSwitchedResult);
  expect(harness.actions).toEqual([TodoReordered]);
  expect(harness.requestResync).not.toHaveBeenCalled();
});

test("同一カラムの並び替えで書き込みに失敗しても再同期は要求しない", async () => {
  const harness = setupTodoReorder();
  moveTaskMock.mockResolvedValue(
    Result.err(new TauriError("IO_ERROR", "書き込みに失敗しました")),
  );

  const result = await harness.moveWithinTodo(C, 1);

  expect(result.ok).toBe(false);
  expect(harness.requestResync).not.toHaveBeenCalled();
});
