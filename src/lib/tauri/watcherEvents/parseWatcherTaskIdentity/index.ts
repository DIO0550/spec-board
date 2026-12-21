import type { TaskFilePath } from "@/types/task";
import { JsonEx } from "@/utils/JsonEx";

type WatcherTaskIdentity = {
  readonly id: string;
  readonly filePath: TaskFilePath;
};

/**
 * 受信時と action への変換時に同じ条件でタスクの識別子と照合キーを確認する。
 * @param task watcher が送信したタスク
 * @returns id と filePath が文字列ならその組、どちらかが不正なら null
 */
export const parseWatcherTaskIdentity = (task: {
  readonly id?: unknown;
  readonly filePath?: unknown;
}): WatcherTaskIdentity | null => {
  const { id, filePath } = task;
  if (!JsonEx.isString(id)) {
    return null;
  }
  if (!JsonEx.isString(filePath)) {
    return null;
  }
  return { id, filePath: filePath as TaskFilePath };
};
