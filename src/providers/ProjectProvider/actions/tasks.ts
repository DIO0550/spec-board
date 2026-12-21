import { OptimisticTaskUpdate } from "@/domains/optimistic-task-update";
import {
  type ArchiveTaskParams,
  archiveTask as archiveTaskInvoke,
  type CreateTaskParams,
  createTask as createTaskInvoke,
  type DeleteTaskParams,
  deleteTask as deleteTaskInvoke,
  type UpdateTaskParams,
  updateTask as updateTaskInvoke,
} from "@/lib/tauri";
import type { Task } from "@/types/task";
import { Option } from "@/utils/option";
import { Result, type Result as ResultT } from "@/utils/result";
import { enqueueProjectCommand, isProjectCurrent } from "../concurrency";
import { ProjectError } from "../errors";
import { ProjectState } from "../state/projectState";
import type { TaskActionDeps } from "./deps";

/**
 * task command を受け付けられる data state か事前検証する。
 *
 * @param deps 最新 state を読むための依存
 * @returns loaded / loading.previousLoaded なら ok、未 open なら invalid-state
 */
const ensureLoaded = <T>({
  getState,
}: Pick<TaskActionDeps, "getState">): ResultT<T, ProjectError> => {
  if (!ProjectState.canAcceptDataCommand(getState())) {
    return Result.err(ProjectError.invalidState());
  }
  return Result.ok(undefined as T);
};

/**
 * 現在の active project に task を作成し、成功時に reducer へ反映する。
 *
 * @param deps task action に必要な queue / version / state / dispatch 依存
 * @param params create_task に渡す作成パラメータ
 * @returns 作成結果または ProjectError
 */
export const createTaskAction = (
  deps: TaskActionDeps,
  params: CreateTaskParams,
): Promise<ResultT<Task, ProjectError>> => {
  const preflight = ensureLoaded<Task>(deps);
  if (!preflight.ok) {
    return Promise.resolve(preflight);
  }

  const version = deps.projectVersion.current;
  return enqueueProjectCommand(deps.projectCommandQueue, async () => {
    if (
      !ProjectState.canAcceptDataCommand(deps.getState()) ||
      !isProjectCurrent(deps.projectVersion, version)
    ) {
      return Result.err(ProjectError.projectSwitched());
    }

    const result = await createTaskInvoke(params);
    if (!result.ok) {
      return Result.err(ProjectError.tauri(result.error));
    }
    if (!isProjectCurrent(deps.projectVersion, version)) {
      return Result.err(ProjectError.projectSwitched());
    }
    deps.dispatch({ type: "task-created", task: result.value });
    return Result.ok(result.value);
  });
};

/**
 * 現在のプロジェクトのタスクを更新し、保存結果に応じて確定または復元する。
 * title / status / priority / labels / body のうち、undefined 以外の値を明示した項目だけを仮反映する。
 *
 * @param deps task action に必要な queue / version / state / dispatch 依存
 * @param params update_task に渡す更新パラメータ
 * @returns 更新結果または ProjectError
 */
export const updateTaskAction = (
  deps: TaskActionDeps,
  params: UpdateTaskParams,
): Promise<ResultT<Task, ProjectError>> => {
  const preflight = ensureLoaded<Task>(deps);
  if (!Result.isOk(preflight)) {
    return Promise.resolve(preflight);
  }

  const version = deps.projectVersion.current;
  return enqueueProjectCommand(deps.projectCommandQueue, async () => {
    if (
      !ProjectState.canAcceptDataCommand(deps.getState()) ||
      !isProjectCurrent(deps.projectVersion, version)
    ) {
      return Result.err(ProjectError.projectSwitched());
    }

    const findCurrentTask = (): Option<Task> =>
      Option.fromNullable(
        ProjectState.visibleData(deps.getState())?.tasks.find(
          (task) => task.filePath === params.filePath,
        ),
      );
    const dispatchTaskUpdated = (task: Task): void =>
      deps.dispatch({
        type: "task-updated",
        originalFilePath: params.filePath,
        task,
      });

    const snapshot = findCurrentTask();
    if (!Option.isSome(snapshot)) {
      return Result.err(
        ProjectError.invalidState("更新対象のタスクが見つかりません"),
      );
    }

    const update = OptimisticTaskUpdate.create(snapshot.value, params);
    if (Option.isSome(update)) {
      dispatchTaskUpdated(update.value.optimistic);
    }

    const rollback = (): void => {
      if (!Option.isSome(update)) {
        return;
      }

      const current = findCurrentTask();
      if (!Option.isSome(current)) {
        return;
      }

      const restored = OptimisticTaskUpdate.rollback(
        update.value,
        current.value,
      );
      if (Option.isSome(restored)) {
        dispatchTaskUpdated(restored.value);
      }
    };

    const result = await updateTaskInvoke(params);
    if (!isProjectCurrent(deps.projectVersion, version)) {
      return Result.err(ProjectError.projectSwitched());
    }

    if (!Result.isOk(result)) {
      rollback();
      return Result.err(ProjectError.tauri(result.error));
    }

    dispatchTaskUpdated(result.value);
    return Result.ok(result.value);
  });
};

/**
 * 現在の active project の task をアーカイブし、成功時に reducer へ反映する。
 *
 * board / cache から見た効果は削除と同じ（task-deleted）で、rollback も
 * `deleteTaskAction` と同じ ProjectData snapshot 復元方式を使う。
 *
 * @param deps task action に必要な queue / version / state / dispatch 依存
 * @param params archive_task に渡すパラメータ
 * @returns アーカイブ結果または ProjectError
 */
export const archiveTaskAction = (
  deps: TaskActionDeps,
  params: ArchiveTaskParams,
): Promise<ResultT<void, ProjectError>> => {
  const preflight = ensureLoaded<void>(deps);
  if (!preflight.ok) {
    return Promise.resolve(preflight);
  }

  const version = deps.projectVersion.current;
  return enqueueProjectCommand(deps.projectCommandQueue, async () => {
    if (
      !ProjectState.canAcceptDataCommand(deps.getState()) ||
      !isProjectCurrent(deps.projectVersion, version)
    ) {
      return Result.err(ProjectError.projectSwitched());
    }

    // rollback 用 snapshot（削除と同じ理由で ProjectData 単位で採取する）。
    const snapshot = ProjectState.visibleData(deps.getState());
    const hasTarget =
      snapshot !== null &&
      snapshot.tasks.some((t) => t.filePath === params.filePath);

    if (hasTarget) {
      deps.dispatch({ type: "task-deleted", filePath: params.filePath });
    }

    const result = await archiveTaskInvoke(params);

    if (!isProjectCurrent(deps.projectVersion, version)) {
      return Result.err(ProjectError.projectSwitched());
    }

    if (!result.ok) {
      if (hasTarget && snapshot !== null) {
        deps.dispatch({ type: "state-replaced", data: snapshot });
      }
      return Result.err(ProjectError.tauri(result.error));
    }

    // 確定 dispatch は楽観 dispatch を skip した経路のみ。`applyTaskDeleted` は
    // 対象が既に無くても tasks を作り直すため、二重 dispatch すると参照が毎回
    // 変わり、bulk アーカイブで不要な再レンダー・projection 再同期を誘発する。
    if (!hasTarget) {
      deps.dispatch({ type: "task-deleted", filePath: params.filePath });
    }
    return Result.ok(undefined);
  });
};

/**
 * 現在の active project の task を削除し、成功時に reducer へ反映する。
 *
 * @param deps task action に必要な queue / version / state / dispatch 依存
 * @param params delete_task に渡す削除パラメータ
 * @returns 削除結果または ProjectError
 */
export const deleteTaskAction = (
  deps: TaskActionDeps,
  params: DeleteTaskParams,
): Promise<ResultT<void, ProjectError>> => {
  const preflight = ensureLoaded<void>(deps);
  if (!preflight.ok) {
    return Promise.resolve(preflight);
  }

  const version = deps.projectVersion.current;
  return enqueueProjectCommand(deps.projectCommandQueue, async () => {
    if (
      !ProjectState.canAcceptDataCommand(deps.getState()) ||
      !isProjectCurrent(deps.projectVersion, version)
    ) {
      return Result.err(ProjectError.projectSwitched());
    }

    // ProjectData 全体を snapshot として採取する。
    // 削除で掃除される他 task の hierarchy / links / reverseLinks も含めて
    // rollback で完全復元したいので、task 単体ではなく ProjectData 単位で取る。
    // visibleData は loaded / loading.previousLoaded 以外では null を返す契約。
    const snapshot = ProjectState.visibleData(deps.getState());
    const hasTarget =
      snapshot !== null &&
      snapshot.tasks.some((t) => t.filePath === params.filePath);

    if (hasTarget) {
      deps.dispatch({ type: "task-deleted", filePath: params.filePath });
    }

    const result = await deleteTaskInvoke(params);

    if (!isProjectCurrent(deps.projectVersion, version)) {
      // project が切り替わった場合は rollback dispatch も skip する。
      // 通知抑止と rollback skip を分離せず、両方とも skip する方針。
      return Result.err(ProjectError.projectSwitched());
    }

    if (!result.ok) {
      // 失敗 rollback: 楽観 dispatch を行った場合のみ snapshot 全体で復元する。
      if (hasTarget && snapshot !== null) {
        deps.dispatch({ type: "state-replaced", data: snapshot });
      }
      return Result.err(ProjectError.tauri(result.error));
    }

    // 確定 dispatch (冪等)。楽観 dispatch を skip した経路でも常に発火する。
    deps.dispatch({ type: "task-deleted", filePath: params.filePath });
    return Result.ok(undefined);
  });
};
