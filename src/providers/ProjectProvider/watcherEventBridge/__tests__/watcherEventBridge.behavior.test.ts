import { expect, test, vi } from "vitest";
import { WATCHER_SESSION_FIXTURE } from "@/domains/watcher-session/__tests__/fixture";
import type {
  WatcherListenerCleanup,
  WatcherListenerRegistration,
} from "@/lib/tauri";
import {
  resetWatcherEnvelopeCounters,
  watcherEnvelope,
} from "../../__tests__/watcherEnvelopeHarness";
import { WATCHER_BUFFER_LIMIT, WatcherGate } from "../../watcherEnvelopeGate";
import { createWatcherEventBridge } from "..";

type Deferred<T> = {
  readonly promise: Promise<T>;
  readonly resolve: (value: T) => void;
  readonly reject: (reason?: unknown) => void;
};

const deferred = <T>(): Deferred<T> => {
  let resolvePromise: (value: T) => void = () => {};
  let rejectPromise: (reason?: unknown) => void = () => {};
  const promise = new Promise<T>((resolve, reject) => {
    resolvePromise = resolve;
    rejectPromise = reject;
  });
  return {
    promise,
    resolve: resolvePromise,
    reject: rejectPromise,
  };
};

const flushPromises = async (): Promise<void> => {
  await Promise.resolve();
  await Promise.resolve();
};

const createIdleBridge = (register: WatcherListenerRegistration) =>
  createWatcherEventBridge({
    register,
    gate: { current: WatcherGate.initial },
    getState: () => ({ kind: "idle" }),
    dispatch: vi.fn(),
    requestResync: vi.fn(),
    notifyDiagnostic: vi.fn(),
  });

test("5つのlistener登録がすべて完了するまでreadyにならない", async () => {
  const registrations = Array.from({ length: 5 }, () =>
    deferred<WatcherListenerCleanup>(),
  );
  let registrationIndex = 0;
  const register: WatcherListenerRegistration = vi.fn(() => {
    const registration = registrations[registrationIndex];
    registrationIndex += 1;
    return registration?.promise ?? Promise.reject(new Error("unexpected"));
  });
  const bridge = createIdleBridge(register);
  const stop = bridge.start();
  const ready = vi.fn();
  void bridge.ensureReady().then(ready);

  expect(register).toHaveBeenCalledTimes(5);

  for (const registration of registrations.slice(0, 4)) {
    registration.resolve(vi.fn());
  }
  await flushPromises();

  expect(ready).not.toHaveBeenCalled();

  registrations[4]?.resolve(vi.fn());
  await flushPromises();

  expect(ready).toHaveBeenCalledWith({ kind: "ready" });
  stop();
});

test("一部の登録に失敗したら成功分を解除し、次の ensureReady で全件再試行する", async () => {
  const cause = new Error("listen failed");
  const first = Array.from({ length: 4 }, () => vi.fn());
  const retry = vi.fn();
  const register = vi
    .fn<WatcherListenerRegistration>()
    .mockRejectedValueOnce(cause);
  for (const cleanup of first) {
    register.mockResolvedValueOnce(cleanup);
  }
  register.mockResolvedValue(retry);
  const bridge = createIdleBridge(register);
  const stop = bridge.start();

  await expect(bridge.ensureReady()).resolves.toEqual({
    kind: "failed",
    cause,
  });
  for (const cleanup of first) {
    expect(cleanup).toHaveBeenCalledTimes(1);
  }
  await expect(bridge.ensureReady()).resolves.toEqual({ kind: "ready" });
  expect(register).toHaveBeenCalledTimes(10);
  expect(retry).not.toHaveBeenCalled();
  stop();
  expect(retry).toHaveBeenCalledTimes(5);
});

test("再マウント後に旧世代の登録が完了しても新しい購読を解除しない", async () => {
  const pending = deferred<WatcherListenerCleanup>();
  const stale = vi.fn();
  const current = vi.fn();
  const register = vi
    .fn<WatcherListenerRegistration>()
    .mockReturnValueOnce(pending.promise);
  for (let index = 0; index < 4; index += 1) {
    register.mockResolvedValueOnce(stale);
  }
  register.mockResolvedValue(current);
  const bridge = createIdleBridge(register);
  const stopFirst = bridge.start();
  const firstReady = bridge.ensureReady();
  stopFirst();

  const stopCurrent = bridge.start();
  await expect(bridge.ensureReady()).resolves.toEqual({ kind: "ready" });
  const late = vi.fn();
  pending.resolve(late);
  await expect(firstReady).resolves.toMatchObject({ kind: "failed" });
  expect(late).toHaveBeenCalledTimes(1);
  expect(stale).toHaveBeenCalledTimes(4);
  expect(current).not.toHaveBeenCalled();
  stopCurrent();
  expect(current).toHaveBeenCalledTimes(5);
});

type CapturedPayloadHandler = (payload: unknown) => void;

const queueEvents = async (
  count: number,
  extraPayload?: unknown,
): Promise<ReturnType<typeof vi.fn>> => {
  resetWatcherEnvelopeCounters();
  const handlers: Record<string, CapturedPayloadHandler> = {};
  const requestResync = vi.fn();
  const bridge = createWatcherEventBridge({
    register: async (eventName, handler) => {
      handlers[eventName] = handler;
      return vi.fn<WatcherListenerCleanup>();
    },
    gate: { current: WatcherGate.initial },
    getState: () => ({ kind: "idle" }),
    dispatch: vi.fn(),
    requestResync,
    notifyDiagnostic: vi.fn(),
  });
  const stop = bridge.start();
  await bridge.ensureReady();
  bridge.beginOpen(1);

  Array.from({ length: count }).forEach(() => {
    handlers["task-created"]?.(
      watcherEnvelope({
        task: { id: "tasks/queued.md", filePath: "tasks/queued.md" },
      }),
    );
  });
  if (extraPayload !== undefined) {
    handlers["task-updated"](watcherEnvelope(extraPayload));
  }
  bridge.commitOpen(1, WATCHER_SESSION_FIXTURE, vi.fn());
  stop();
  return requestResync;
};

test("queueは200件を保持し201件目でfull resyncを1回だけ要求する", async () => {
  const atLimit = await queueEvents(WATCHER_BUFFER_LIMIT);
  const overflow = await queueEvents(WATCHER_BUFFER_LIMIT + 1);

  expect(atLimit).not.toHaveBeenCalled();
  expect(overflow).toHaveBeenCalledTimes(1);
  expect(overflow).toHaveBeenCalledWith("event-gap");
});

test("open 中に filePath が不正な更新が届いてもキューの枠を消費しない", async () => {
  const requestResync = await queueEvents(WATCHER_BUFFER_LIMIT, {
    task: { id: "tasks/queued.md", filePath: 42 },
  });

  expect(requestResync).not.toHaveBeenCalled();
});
