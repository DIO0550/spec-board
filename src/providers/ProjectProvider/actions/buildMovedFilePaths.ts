import type { Task, TaskFilePath } from "@/types/task";

/** 移動対象のタスクと移動元・移動先のカラム、ドロップ時の挿入位置。 */
export type MoveTaskParams = {
  readonly taskFilePath: TaskFilePath;
  readonly fromColumn: string;
  readonly toColumn: string;
  readonly toIndex: number;
};

/** 移動前の両カラムの並びと移動後の移動先カラムの並び。 */
export type MovedFilePaths = {
  readonly fromColumnOrderBefore: readonly TaskFilePath[];
  readonly toColumnOrderBefore: readonly TaskFilePath[];
  readonly toColumnOrderAfter: readonly TaskFilePath[];
};

/**
 * 指定カラムのタスクのファイルパスを表示順に抽出する。
 *
 * @param tasks 表示順に並んだタスク
 * @param columnName 抽出対象のカラム名
 * @returns 指定カラムのファイルパスの並び
 */
const filePathsInColumn = (
  tasks: readonly Task[],
  columnName: string,
): readonly TaskFilePath[] =>
  tasks.filter((t) => t.status === columnName).map((t) => t.filePath);

/**
 * 移動対象を除いた並びに、挿入位置を先頭から末尾の範囲に収めて差し込む。
 *
 * @param tasks キュー内で再検証したタスク一覧
 * @param move 移動対象と移動元・移動先、ドロップ時の挿入位置
 * @returns 移動元と移動先の変更前の並び、および移動先の変更後の並び
 */
export const buildMovedFilePaths = (
  tasks: readonly Task[],
  move: MoveTaskParams,
): MovedFilePaths => {
  const { taskFilePath, fromColumn, toColumn, toIndex } = move;
  const sameColumn = fromColumn === toColumn;
  const toColumnOrderBefore = filePathsInColumn(tasks, toColumn);
  const fromColumnOrderBefore = sameColumn
    ? toColumnOrderBefore
    : filePathsInColumn(tasks, fromColumn);

  // 同じカラムでは移動対象も含む DOM で挿入位置を決めるため、下に動かすときだけ除外した分を引く。
  const originalIndex = toColumnOrderBefore.indexOf(taskFilePath);
  const sameColumnDownward =
    sameColumn && originalIndex !== -1 && originalIndex < toIndex;
  const adjustedIndex = sameColumnDownward ? toIndex - 1 : toIndex;
  const withoutTarget = toColumnOrderBefore.filter((p) => p !== taskFilePath);
  const clamped = Math.max(0, Math.min(adjustedIndex, withoutTarget.length));
  const toColumnOrderAfter = [
    ...withoutTarget.slice(0, clamped),
    taskFilePath,
    ...withoutTarget.slice(clamped),
  ];
  return { fromColumnOrderBefore, toColumnOrderBefore, toColumnOrderAfter };
};
