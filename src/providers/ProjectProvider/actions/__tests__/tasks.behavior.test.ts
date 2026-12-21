import { taskFilePathFixture } from "@/domains/__tests__/taskFixtures";
import { WATCHER_SESSION_FIXTURE } from "@/domains/watcher-session/__tests__/fixture";
import { beforeEach, expect, test, vi } from "vitest";
import { TauriError, updateTask as updateTaskInvoke } from "@/lib/tauri";
import { Task, type TaskPayload } from "@/types/task";
import { Result } from "@/utils/result";
import {
  createProjectVersion,
  invalidateProject,
  type ProjectCommandQueue,
} from "../../concurrency";
import type { ProjectAction, ProjectData } from "../../reducer";
import type { ProjectState } from "../../state/projectState";
import { reducer } from "../../reducer";
import { updateTaskAction } from "../tasks";

vi.mock("@/lib/tauri", async () => {
  const actual =
    await vi.importActual<typeof import("@/lib/tauri")>("@/lib/tauri");
  return {
    ...actual,
    updateTask: vi.fn(),
  };
});

const updateTaskMock = vi.mocked(updateTaskInvoke);

/**
 * Task payload を最小限の overrides で生成するテストヘルパ。
 * @param overrides 上書きする TaskPayload フィールド
 * @returns 楽観テストで扱う Task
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
 * 単一 task と Todo / Done カラムから ProjectData を組み立てるヘルパ。
 */
const makeData = (tasks: readonly Task[]): ProjectData => ({
  watcherSession: WATCHER_SESSION_FIXTURE,
  tasks: tasks.map((t) => t),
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
  deps: Parameters<typeof updateTaskAction>[0];
};

/**
 * loaded 状態の updateTaskAction 実行に必要な harness を組み立てる。
 * @param data 初期 ProjectData
 * @returns harness
 */
const setupLoaded = (data: ProjectData): Harness => {
  const state = {
    current: { kind: "loaded", path: "/p", data } as ProjectState,
  };
  const actions: ProjectAction[] = [];
  const queue: ProjectCommandQueue = { current: Promise.resolve() };
  const version = createProjectVersion();
  return {
    state,
    actions,
    deps: {
      projectVersion: version,
      projectCommandQueue: queue,
      getState: () => state.current,
      requestResync: () => {},
      dispatch: (action) => {
        actions.push(action);
        state.current = reducer(state.current, action);
      },
    },
  };
};

const setupIdle = (): Harness => {
  const state = { current: { kind: "idle" } as ProjectState };
  const actions: ProjectAction[] = [];
  const queue: ProjectCommandQueue = { current: Promise.resolve() };
  const version = createProjectVersion();
  return {
    state,
    actions,
    deps: {
      projectVersion: version,
      projectCommandQueue: queue,
      getState: () => state.current,
      requestResync: () => {},
      dispatch: (action) => {
        actions.push(action);
        state.current = reducer(state.current, action);
      },
    },
  };
};

beforeEach(() => {
  updateTaskMock.mockReset();
});

// === 正常系: 楽観 dispatch ===

test("現在と同じステータスを明示した場合も保存開始前に仮反映する", async () => {
  const taskA = makeTask({ status: "Done" });
  const harness = setupLoaded(makeData([taskA]));
  updateTaskMock.mockImplementationOnce(async () => {
    expect(harness.actions).toMatchObject([
      { type: "task-updated", task: { status: "Done" } },
    ]);
    return Result.ok(taskA);
  });

  await updateTaskAction(harness.deps, {
    filePath: taskA.filePath,
    status: "Done",
  });

  expect(updateTaskMock).toHaveBeenCalledOnce();
});

test("status 変更で楽観 dispatch が IPC await 前に発火する", async () => {
  const taskA = makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Todo" });
  const harness = setupLoaded(makeData([taskA]));

  let optimisticSeen: Task | null = null;
  updateTaskMock.mockImplementation(async () => {
    const data = (harness.state.current as { data: ProjectData }).data;
    optimisticSeen =
      data.tasks.find((t) => t.filePath === taskFilePathFixture("tasks/a.md")) ?? null;
    return Result.ok({ ...taskA, status: "Doing" });
  });

  await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    status: "Doing",
  });

  expect(optimisticSeen).not.toBeNull();
  expect((optimisticSeen as unknown as Task).status).toBe("Doing");
});

test("成功時、楽観 dispatch + 確定 dispatch の 2 回 dispatch される", async () => {
  const taskA = makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Todo" });
  const confirmed = makeTask({
    filePath: taskFilePathFixture("tasks/a.md"),
    status: "Doing",
    title: "from-be",
  });
  const harness = setupLoaded(makeData([taskA]));
  updateTaskMock.mockResolvedValue(Result.ok(confirmed));

  await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    status: "Doing",
  });

  const taskUpdates = harness.actions.filter((a) => a.type === "task-updated");
  expect(taskUpdates).toHaveLength(2);
  expect((taskUpdates[0] as { task: Task }).task.status).toBe("Doing");
  expect((taskUpdates[0] as { task: Task }).task.title).toBe("t");
  expect((taskUpdates[1] as { task: Task }).task).toBe(confirmed);
  const finalTasks = (harness.state.current as { data: ProjectData }).data
    .tasks;
  expect(finalTasks[0].title).toBe("from-be");
});

// === 正常系: priority バリエーション ===

test("priority undefined → value への変更が楽観反映される", async () => {
  const taskA = makeTask({ filePath: taskFilePathFixture("tasks/a.md") });
  const harness = setupLoaded(makeData([taskA]));
  updateTaskMock.mockResolvedValue(
    Result.ok({ ...taskA, priority: "High" as const }),
  );

  await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    priority: "High",
  });

  const taskUpdates = harness.actions.filter((a) => a.type === "task-updated");
  expect((taskUpdates[0] as { task: Task }).task.priority).toBe("High");
});

test("priority: undefined を明示的に渡しても楽観 dispatch から除外される", async () => {
  const taskA = makeTask({ filePath: taskFilePathFixture("tasks/a.md"), priority: "High" });
  const harness = setupLoaded(makeData([taskA]));
  // BE は priority クリアをサポートしないため High のまま返ってくる想定
  updateTaskMock.mockResolvedValue(Result.ok(taskA));

  await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    priority: undefined,
    status: "Doing",
  });

  const taskUpdates = harness.actions.filter((a) => a.type === "task-updated");
  // 楽観 dispatch では priority は変更されない（High のまま）。status のみ Doing 反映。
  expect((taskUpdates[0] as { task: Task }).task.priority).toBe("High");
  expect((taskUpdates[0] as { task: Task }).task.status).toBe("Doing");
});

test("priority 以外のフィールドも undefined 明示は楽観対象から除外される (status / title / labels / body)", async () => {
  const taskA = makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Todo", title: "orig" });
  const harness = setupLoaded(makeData([taskA]));
  updateTaskMock.mockResolvedValue(Result.ok(taskA));

  await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    status: undefined,
    title: undefined,
    labels: undefined,
    body: undefined,
  });

  // 全フィールドが undefined → 楽観 dispatch は skip され、確定 dispatch (BE 戻り) のみ
  const taskUpdates = harness.actions.filter((a) => a.type === "task-updated");
  expect(taskUpdates).toHaveLength(1);
  expect((taskUpdates[0] as { task: Task }).task).toBe(taskA);
});

// === 正常系: 共有経路（title / labels） ===

test("title 変更も同じ楽観経路で動く", async () => {
  const taskA = makeTask({ filePath: taskFilePathFixture("tasks/a.md"), title: "old" });
  const harness = setupLoaded(makeData([taskA]));
  updateTaskMock.mockResolvedValue(Result.ok({ ...taskA, title: "new" }));

  await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    title: "new",
  });

  const taskUpdates = harness.actions.filter((a) => a.type === "task-updated");
  expect(taskUpdates).toHaveLength(2);
  expect((taskUpdates[0] as { task: Task }).task.title).toBe("new");
});

test("labels 変更も楽観反映される", async () => {
  const taskA = makeTask({ filePath: taskFilePathFixture("tasks/a.md"), labels: ["a"] });
  const harness = setupLoaded(makeData([taskA]));
  updateTaskMock.mockResolvedValue(
    Result.ok({ ...taskA, labels: ["a", "b"] }),
  );

  await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    labels: ["a", "b"],
  });

  const taskUpdates = harness.actions.filter((a) => a.type === "task-updated");
  expect((taskUpdates[0] as { task: Task }).task.labels).toEqual(["a", "b"]);
});

// === 境界値 ===

test("プロジェクトを開く前のタスク更新は not-loaded を返す", async () => {
  const harness = setupIdle();
  const result = await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    status: "Done",
  });

  expect(result).toMatchObject({
    ok: false,
    error: { kind: "invalid-state", reason: "not-loaded" },
  });
});

test("currentTask が見つからない場合 invalid-state Err、dispatch なし", async () => {
  const harness = setupLoaded(makeData([makeTask({ filePath: taskFilePathFixture("tasks/a.md") })]));

  const result = await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/missing.md"),
    status: "Doing",
  });

  expect(result.ok).toBe(false);
  expect((result as { error: { kind: string } }).error.kind).toBe(
    "invalid-state",
  );
  expect(harness.actions).toHaveLength(0);
  expect(updateTaskMock).not.toHaveBeenCalled();
});

test("canAcceptDataCommand=false (idle) で invalid-state Err、dispatch なし", async () => {
  const harness = setupIdle();

  const result = await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/x.md"),
    status: "Doing",
  });

  expect(result.ok).toBe(false);
  expect((result as { error: { kind: string } }).error.kind).toBe(
    "invalid-state",
  );
  expect(harness.actions).toHaveLength(0);
  expect(updateTaskMock).not.toHaveBeenCalled();
});

test("params が filePath のみ（楽観対象キーなし）→ 楽観 dispatch skip、IPC 成功時に確定 dispatch のみ", async () => {
  const taskA = makeTask({ filePath: taskFilePathFixture("tasks/a.md") });
  const harness = setupLoaded(makeData([taskA]));
  updateTaskMock.mockResolvedValue(Result.ok(taskA));

  await updateTaskAction(harness.deps, { filePath: taskFilePathFixture("tasks/a.md") });

  const taskUpdates = harness.actions.filter((a) => a.type === "task-updated");
  expect(taskUpdates).toHaveLength(1);
  expect((taskUpdates[0] as { task: Task }).task).toBe(taskA);
});

test("params が { filePath, parent } のみ → 楽観 dispatch skip、確定 dispatch のみ", async () => {
  const taskA = makeTask({ filePath: taskFilePathFixture("tasks/a.md") });
  const harness = setupLoaded(makeData([taskA]));
  updateTaskMock.mockResolvedValue(Result.ok(taskA));

  await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    parent: taskFilePathFixture("tasks/parent.md"),
  });

  const taskUpdates = harness.actions.filter((a) => a.type === "task-updated");
  expect(taskUpdates).toHaveLength(1);
  expect((taskUpdates[0] as { task: Task }).task).toBe(taskA);
});

test("params.parent と status を同時に渡しても、楽観 task の hierarchy.parentFilePath は元のまま（parent は楽観対象外）", async () => {
  const taskA = makeTask({ filePath: taskFilePathFixture("tasks/a.md"), parent: taskFilePathFixture("tasks/old.md") });
  const harness = setupLoaded(makeData([taskA]));
  updateTaskMock.mockResolvedValue(Result.ok(taskA));

  await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    status: "Doing",
    parent: taskFilePathFixture("tasks/new.md"),
  });

  const taskUpdates = harness.actions.filter((a) => a.type === "task-updated");
  expect((taskUpdates[0] as { task: Task }).task.status).toBe("Doing");
  expect(
    (taskUpdates[0] as { task: Task }).task.hierarchy.parentFilePath,
  ).toBe(taskFilePathFixture("tasks/old.md"));
});

// === 異常系: rollback ===

test("IPC 失敗時、楽観 → rollback の 2 段 dispatch、更新キーが snapshot 値に戻る", async () => {
  const taskA = makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Todo" });
  const harness = setupLoaded(makeData([taskA]));
  updateTaskMock.mockResolvedValue(
    Result.err(new TauriError("IO_ERROR", "io")),
  );

  const result = await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    status: "Doing",
  });

  expect(result.ok).toBe(false);
  const taskUpdates = harness.actions.filter((a) => a.type === "task-updated");
  expect(taskUpdates).toHaveLength(2);
  expect((taskUpdates[0] as { task: Task }).task.status).toBe("Doing");
  expect((taskUpdates[1] as { task: Task }).task.status).toBe("Todo");
  const finalTasks = (harness.state.current as { data: ProjectData }).data
    .tasks;
  expect(finalTasks[0].status).toBe("Todo");
});

test("IPC 失敗時 rollback で ProjectError.tauri を返す", async () => {
  const taskA = makeTask({ filePath: taskFilePathFixture("tasks/a.md") });
  const harness = setupLoaded(makeData([taskA]));
  const err = new TauriError("IO_ERROR", "io");
  updateTaskMock.mockResolvedValue(Result.err(err));

  const result = await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    status: "Doing",
  });

  expect(result.ok).toBe(false);
  expect((result as { error: { kind: string; error?: TauriError } }).error).toEqual(
    {
      kind: "tauri",
      error: err,
    },
  );
});

// === エッジ: concurrent 保護 (キー単位) ===

/** 読み込み済みのプロジェクトから現在のタスク一覧を取得する。 */
const currentTasks = (harness: Harness): readonly Task[] => {
  const state = harness.deps.getState();
  if (state.kind !== "loaded") {
    throw new Error("プロジェクトが読み込まれていません");
  }
  return state.data.tasks;
};

/** 更新の応答前に外部の変更を反映し、保存失敗を返す。 */
const failUpdateAfter = (applyExternalChange: () => void): void => {
  updateTaskMock.mockImplementationOnce(async () => {
    applyExternalChange();
    return Result.err(new TauriError("IO_ERROR", "io"));
  });
};

test("タイトル変更と本文の空文字への変更を仮反映し、保存失敗時には両方を戻す", async () => {
  const taskA = makeTask({ title: "元のタイトル", body: "元の本文" });
  const harness = setupLoaded(makeData([taskA]));
  const changes = { title: "新しいタイトル", body: "" };
  failUpdateAfter(() => {
    expect(currentTasks(harness)[0]).toMatchObject(changes);
  });

  const result = await updateTaskAction(harness.deps, {
    filePath: taskA.filePath,
    ...changes,
  });

  expect(result.ok).toBe(false);
  expect(currentTasks(harness)[0]).toMatchObject({
    title: "元のタイトル",
    body: "元の本文",
  });
});

test("継承したステータスと親・マイルストーン・下書きは仮反映せず、保存失敗時も外部のタイトル変更だけを残す", async () => {
  const taskA = makeTask({});
  const harness = setupLoaded(makeData([taskA]));
  const params = {
    __proto__: { status: "Done" },
    filePath: taskA.filePath,
    parent: taskFilePathFixture("tasks/parent.md"),
    milestone: "v1",
    draft: true,
  };
  failUpdateAfter(() => {
    expect(harness.actions).toHaveLength(0);
    harness.deps.dispatch({
      type: "task-updated",
      originalFilePath: taskA.filePath,
      task: { ...taskA, title: "外部のタイトル" },
    });
  });

  const result = await updateTaskAction(harness.deps, params);

  expect(result.ok).toBe(false);
  expect(harness.actions).toHaveLength(1);
  expect(currentTasks(harness)[0].title).toBe("外部のタイトル");
});

test("5 項目の保存失敗時、外部で変更されたタイトルを残し、同じ並びの別配列になったラベルを含む残りの 4 項目を戻す", async () => {
  const taskA = makeTask({ labels: ["a"], body: "元の本文" });
  const harness = setupLoaded(makeData([taskA]));
  const changes = {
    title: "編集中",
    status: "Done",
    priority: "High" as const,
    labels: ["a", "b"],
    body: "変更後の本文",
  };
  failUpdateAfter(() => {
    const [optimisticTask] = currentTasks(harness);
    expect(optimisticTask).toMatchObject(changes);
    harness.deps.dispatch({
      type: "task-updated",
      originalFilePath: taskA.filePath,
      task: {
        ...optimisticTask,
        title: "外部のタイトル",
        labels: [...optimisticTask.labels],
      },
    });
  });

  const result = await updateTaskAction(harness.deps, {
    filePath: taskA.filePath,
    ...changes,
  });

  expect(result.ok).toBe(false);
  const [rolledBack] = currentTasks(harness);
  expect(rolledBack).toMatchObject({
    title: "外部のタイトル",
    status: "Todo",
    labels: ["a"],
    body: "元の本文",
  });
  expect(rolledBack.priority).toBeUndefined();
});

test("保存中に外部でラベルの順序だけが変わった場合、失敗しても新しい順序を保つ", async () => {
  const taskA = makeTask({ labels: ["a"] });
  const harness = setupLoaded(makeData([taskA]));
  failUpdateAfter(() => {
    const [optimisticTask] = currentTasks(harness);
    expect(optimisticTask.labels).toEqual(["a", "b"]);
    harness.deps.dispatch({
      type: "task-updated",
      originalFilePath: taskA.filePath,
      task: { ...optimisticTask, labels: ["b", "a"] },
    });
  });

  const result = await updateTaskAction(harness.deps, {
    filePath: taskA.filePath,
    labels: ["a", "b"],
  });

  expect(result.ok).toBe(false);
  expect(currentTasks(harness)[0].labels).toEqual(["b", "a"]);
});

test("保存中に外部でタスクが削除された場合、失敗しても復元の dispatch を行わない", async () => {
  const taskA = makeTask({});
  const harness = setupLoaded(makeData([taskA]));
  failUpdateAfter(() => {
    expect(currentTasks(harness)[0].status).toBe("Done");
    harness.deps.dispatch({ type: "task-deleted", filePath: taskA.filePath });
  });

  const result = await updateTaskAction(harness.deps, {
    filePath: taskA.filePath,
    status: "Done",
  });

  expect(result.ok).toBe(false);
  expect(currentTasks(harness)).toEqual([]);
  expect(harness.actions.map((action) => action.type)).toEqual([
    "task-updated",
    "task-deleted",
  ]);
});

test("rollback 時、外部 listener が同じキー (status) を別値に上書き済みなら rollback を skip し外部値を保護", async () => {
  const taskA = makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Todo" });
  const harness = setupLoaded(makeData([taskA]));
  updateTaskMock.mockImplementation(async () => {
    // IPC 中に外部 listener が status を Done に上書きしたシナリオ
    harness.deps.dispatch({
      type: "task-updated",
      originalFilePath: taskFilePathFixture("tasks/a.md"),
      task: { ...taskA, status: "Done" },
    });
    return Result.err(new TauriError("IO_ERROR", "io"));
  });

  await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    status: "Doing",
  });

  // 楽観 (status: Doing) → 外部 (status: Done) → rollback skip
  const finalTasks = (harness.state.current as { data: ProjectData }).data
    .tasks;
  expect(finalTasks[0].status).toBe("Done");
  const taskUpdates = harness.actions.filter((a) => a.type === "task-updated");
  // dispatch: 楽観 + 外部 listener の 2 件。rollback は skip。
  expect(taskUpdates).toHaveLength(2);
});

test("rollback 時、外部 listener が別キー (title) だけ更新済みなら、更新キー (status) は snapshot に戻し外部キーは保護", async () => {
  const taskA = makeTask({
    filePath: taskFilePathFixture("tasks/a.md"),
    status: "Todo",
    title: "orig-title",
  });
  const harness = setupLoaded(makeData([taskA]));
  updateTaskMock.mockImplementation(async () => {
    harness.deps.dispatch({
      type: "task-updated",
      originalFilePath: taskFilePathFixture("tasks/a.md"),
      task: { ...taskA, status: "Doing", title: "external-title" },
    });
    return Result.err(new TauriError("IO_ERROR", "io"));
  });

  await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    status: "Doing",
  });

  const finalTasks = (harness.state.current as { data: ProjectData }).data
    .tasks;
  // status は snapshot (Todo) に戻り、title は外部値 (external-title) を保護
  expect(finalTasks[0].status).toBe("Todo");
  expect(finalTasks[0].title).toBe("external-title");
});

test("rollback 時、labels 配列が外部更新で変わっていれば labels は skip", async () => {
  const taskA = makeTask({ filePath: taskFilePathFixture("tasks/a.md"), labels: ["a"] });
  const harness = setupLoaded(makeData([taskA]));
  updateTaskMock.mockImplementation(async () => {
    harness.deps.dispatch({
      type: "task-updated",
      originalFilePath: taskFilePathFixture("tasks/a.md"),
      task: { ...taskA, labels: ["external"] },
    });
    return Result.err(new TauriError("IO_ERROR", "io"));
  });

  await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    labels: ["a", "b"],
  });

  const finalTasks = (harness.state.current as { data: ProjectData }).data
    .tasks;
  // 外部 listener が labels を ["external"] に書き換えたため rollback skip
  expect(finalTasks[0].labels).toEqual(["external"]);
});

// === エッジ: projectVersion 切替 ===

test("IPC await 中に projectVersion 切替 → rollback skip + invalid-state Err", async () => {
  const taskA = makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Todo" });
  const harness = setupLoaded(makeData([taskA]));
  updateTaskMock.mockImplementation(async () => {
    invalidateProject(harness.deps.projectVersion);
    return Result.err(new TauriError("IO_ERROR", "io"));
  });

  const result = await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    status: "Doing",
  });

  expect(result.ok).toBe(false);
  expect((result as { error: { kind: string } }).error.kind).toBe(
    "invalid-state",
  );
  // 楽観 dispatch のみで rollback dispatch は流れない
  const taskUpdates = harness.actions.filter((a) => a.type === "task-updated");
  expect(taskUpdates).toHaveLength(1);
});

// === エッジ: idempotency (二重 dispatch) ===

test("BE 確定 dispatch + 外部 listener 由来の dispatch が二重に流れても最終 state は idempotent", async () => {
  const taskA = makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Todo" });
  const confirmed = makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Doing" });
  const harness = setupLoaded(makeData([taskA]));
  updateTaskMock.mockResolvedValue(Result.ok(confirmed));

  await updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    status: "Doing",
  });
  // 外部 listener 由来の同等 dispatch
  harness.deps.dispatch({
    type: "task-updated",
    originalFilePath: taskFilePathFixture("tasks/a.md"),
    task: confirmed,
  });

  const finalTasks = (harness.state.current as { data: ProjectData }).data
    .tasks;
  expect(finalTasks[0].status).toBe("Doing");
});

// === エッジ: 連続変更 ===

test("ToDo → Doing → Done の連続 invoke が queue で順次処理される", async () => {
  const taskA = makeTask({ filePath: taskFilePathFixture("tasks/a.md"), status: "Todo" });
  const harness = setupLoaded(makeData([taskA]));
  updateTaskMock.mockImplementation(async (params) =>
    Result.ok({ ...taskA, status: params.status ?? taskA.status }),
  );

  const first = updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    status: "Doing",
  });
  const second = updateTaskAction(harness.deps, {
    filePath: taskFilePathFixture("tasks/a.md"),
    status: "Done",
  });
  await Promise.all([first, second]);

  const taskUpdates = harness.actions.filter((a) => a.type === "task-updated");
  // 1 回目 楽観 + 1 回目 確定 + 2 回目 楽観 + 2 回目 確定 = 4 件
  expect(taskUpdates).toHaveLength(4);
  expect((taskUpdates[0] as { task: Task }).task.status).toBe("Doing");
  expect((taskUpdates[1] as { task: Task }).task.status).toBe("Doing");
  expect((taskUpdates[2] as { task: Task }).task.status).toBe("Done");
  expect((taskUpdates[3] as { task: Task }).task.status).toBe("Done");
});
