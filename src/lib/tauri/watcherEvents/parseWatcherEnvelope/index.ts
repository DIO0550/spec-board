import { WatcherDiagnostic } from "@/domains/watcher-diagnostic";
import type { WatcherProjectKey } from "@/domains/watcher-session";
import type { TaskPayload } from "@/types/task";
import { parseWatcherTaskIdentity } from "../parseWatcherTaskIdentity";
import type { WatcherEnvelope, WatcherPayload } from "../types";

/** BE と共有する watcher event 名。単一 effect でまとめて購読する。 */
export const WATCHER_EVENT_NAMES = [
  "task-created",
  "task-updated",
  "task-deleted",
  "watcher-resync-required",
  "watcher-diagnostic",
] as const;

type RawRecord = Record<string, unknown>;

/**
 * 素の JSON オブジェクトかを判定する。配列と null を除外する。
 * @param value 判定対象
 * @returns プレーンなレコードなら true
 */
const isRecord = (value: unknown): value is RawRecord =>
  typeof value === "object" && value !== null && !Array.isArray(value);

/**
 * 文字列フィールドを取り出す。
 * @param value 判定対象
 * @returns 文字列ならその値、そうでなければ undefined
 */
const asString = (value: unknown): string | undefined =>
  typeof value === "string" ? value : undefined;

/**
 * 有限数フィールドを取り出す。NaN / Infinity は順序判定に使えないため弾く。
 * @param value 判定対象
 * @returns 有限数ならその値、そうでなければ undefined
 */
const asNumber = (value: unknown): number | undefined =>
  typeof value === "number" && Number.isFinite(value) ? value : undefined;

/**
 * upsert 系 payload をパースする。
 * @param kind 判別子（created / updated）
 * @param raw 未検証の payload
 * @returns 判別子付き payload。taskまたはidentity fieldsが無ければnull
 */
const parseTaskPayload = (
  kind: "task-created" | "task-updated",
  raw: RawRecord,
): WatcherPayload | null => {
  if (!isRecord(raw.task)) {
    return null;
  }
  if (parseWatcherTaskIdentity(raw.task) === null) {
    return null;
  }
  return { kind, task: raw.task as TaskPayload };
};

/**
 * 削除 payload をパースする。
 * @param raw 未検証の payload
 * @returns 判別子付き payload。filePath が無ければ null
 */
const parseDeletedPayload = (raw: RawRecord): WatcherPayload | null => {
  const filePath = asString(raw.filePath);
  if (filePath === undefined) {
    return null;
  }
  return { kind: "task-deleted", filePath };
};

/**
 * 再取得要求 payload をパースする。
 * @param raw 未検証の payload
 * @returns 判別子付き payload。既知の reason でなければ null
 */
const parseResyncPayload = (raw: RawRecord): WatcherPayload | null => {
  if (raw.reason !== "rescan") {
    return null;
  }
  return { kind: "resync-required", reason: "rescan" };
};

/**
 * 診断 payload をパースする。未知の code は unknown に丸めて通知自体は残す。
 * @param raw 未検証の payload
 * @returns 判別子付き payload。code / message が無ければ null
 */
const parseDiagnosticPayload = (raw: RawRecord): WatcherPayload | null => {
  const code = asString(raw.code);
  const message = asString(raw.message);
  if (code === undefined || message === undefined) {
    return null;
  }
  const paths = Array.isArray(raw.paths)
    ? raw.paths.filter((path): path is string => typeof path === "string")
    : [];
  return {
    kind: "diagnostic",
    code: WatcherDiagnostic.normalizeCode(code),
    message,
    paths,
  };
};

const PAYLOAD_PARSERS: Record<
  (typeof WATCHER_EVENT_NAMES)[number],
  (raw: RawRecord) => WatcherPayload | null
> = {
  "task-created": (raw) => parseTaskPayload("task-created", raw),
  "task-updated": (raw) => parseTaskPayload("task-updated", raw),
  "task-deleted": parseDeletedPayload,
  "watcher-resync-required": parseResyncPayload,
  "watcher-diagnostic": parseDiagnosticPayload,
};

/**
 * 受信したイベントの外枠と、イベント名に対応する必須項目を検証する。
 * task は識別子と照合キーだけを検証し、残りのフィールドは invoke と同様に
 * バックエンドの契約を信頼してそのまま渡す。
 *
 * @param eventName 受信した Tauri event 名
 * @param raw listen が渡した未検証の payload
 * @returns 検証を通った envelope。形が違えば null
 */
export const parseWatcherEnvelope = (
  eventName: string,
  raw: unknown,
): WatcherEnvelope | null => {
  const parsePayload =
    PAYLOAD_PARSERS[eventName as (typeof WATCHER_EVENT_NAMES)[number]];
  if (parsePayload === undefined) {
    return null;
  }
  if (!isRecord(raw)) {
    return null;
  }
  const projectKey = asString(raw.projectKey);
  const generation = asNumber(raw.generation);
  const revision = asNumber(raw.revision);
  const eventSeq = asNumber(raw.eventSeq);
  const changeId = asString(raw.changeId);
  if (
    projectKey === undefined ||
    generation === undefined ||
    revision === undefined ||
    eventSeq === undefined ||
    changeId === undefined ||
    typeof raw.cacheMutating !== "boolean" ||
    !isRecord(raw.payload)
  ) {
    return null;
  }
  const payload = parsePayload(raw.payload);
  if (payload === null) {
    return null;
  }
  return {
    projectKey: projectKey as WatcherProjectKey,
    generation,
    revision,
    cacheMutating: raw.cacheMutating,
    eventSeq,
    changeId,
    payload,
  };
};
