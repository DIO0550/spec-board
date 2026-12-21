import { WatcherDiagnostic } from "@/domains/watcher-diagnostic";
import type { WatcherProjectKey } from "@/domains/watcher-session";
import type { TaskPayload } from "@/types/task";
import { JsonEx, type JsonObject } from "@/utils/JsonEx";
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

/**
 * upsert 系 payload をパースする。
 * @param kind 判別子（created / updated）
 * @param raw 未検証の payload
 * @returns 判別子付き payload。taskまたはidentity fieldsが無ければnull
 */
const parseTaskPayload = (
  kind: "task-created" | "task-updated",
  raw: JsonObject,
): WatcherPayload | null => {
  if (!JsonEx.isObject(raw.task)) {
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
const parseDeletedPayload = (raw: JsonObject): WatcherPayload | null => {
  const { filePath } = raw;
  if (!JsonEx.isString(filePath)) {
    return null;
  }
  return { kind: "task-deleted", filePath };
};

/**
 * 再取得要求 payload をパースする。
 * @param raw 未検証の payload
 * @returns 判別子付き payload。既知の reason でなければ null
 */
const parseResyncPayload = (raw: JsonObject): WatcherPayload | null => {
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
const parseDiagnosticPayload = (raw: JsonObject): WatcherPayload | null => {
  const { code, message } = raw;
  if (!JsonEx.isString(code)) {
    return null;
  }
  if (!JsonEx.isString(message)) {
    return null;
  }
  const paths = Array.isArray(raw.paths)
    ? raw.paths.filter(JsonEx.isString)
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
  (raw: JsonObject) => WatcherPayload | null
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
  const knownName = WATCHER_EVENT_NAMES.find((name) => name === eventName);
  if (knownName === undefined) {
    return null;
  }
  if (!JsonEx.isObject(raw)) {
    return null;
  }
  const {
    projectKey,
    generation,
    revision,
    eventSeq,
    changeId,
    cacheMutating,
  } = raw;
  if (!JsonEx.isString(projectKey)) {
    return null;
  }
  if (!JsonEx.isFiniteNumber(generation)) {
    return null;
  }
  if (!JsonEx.isFiniteNumber(revision)) {
    return null;
  }
  if (!JsonEx.isFiniteNumber(eventSeq)) {
    return null;
  }
  if (!JsonEx.isString(changeId)) {
    return null;
  }
  if (!JsonEx.isBoolean(cacheMutating)) {
    return null;
  }
  if (!JsonEx.isObject(raw.payload)) {
    return null;
  }
  const payload = PAYLOAD_PARSERS[knownName](raw.payload);
  if (payload === null) {
    return null;
  }
  return {
    projectKey: projectKey as WatcherProjectKey,
    generation,
    revision,
    cacheMutating,
    eventSeq,
    changeId,
    payload,
  };
};
