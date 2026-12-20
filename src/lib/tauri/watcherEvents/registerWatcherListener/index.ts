import { listen } from "@tauri-apps/api/event";

/** 登録した watcher の購読を解除する。 */
export type WatcherListenerCleanup = () => void;

/** watcher の未検証の payload を受け取るハンドラを登録する。 */
export type WatcherListenerRegistration = (
  eventName: string,
  handler: (payload: unknown) => void,
) => Promise<WatcherListenerCleanup>;

/**
 * SDK のイベントから payload だけを取り出す。登録失敗は購読側で再試行できるよう伝播する。
 * @param eventName 購読するイベント名
 * @param handler 未検証の payload の配送先
 * @returns 登録完了後に使える解除関数
 */
export const registerWatcherListener: WatcherListenerRegistration = (
  eventName,
  handler,
) => listen<unknown>(eventName, (event) => handler(event.payload));
