import fixture from "@fixtures/watcher-event/envelope.json";
import { listen } from "@tauri-apps/api/event";
import { beforeEach, expect, test, vi } from "vitest";
import { registerWatcherListener } from "@/lib/tauri";

vi.mock("@tauri-apps/api/event", () => ({ listen: vi.fn() }));

const listenMock = vi.mocked(listen);

beforeEach(() => {
  listenMock.mockReset();
});

test.each(
  fixture.cases,
)("$eventName を同名で購読し、SDK の payload をそのまま渡す", async ({
  eventName,
  envelope,
}) => {
  const handler = vi.fn();
  const unlisten = vi.fn();
  listenMock.mockResolvedValueOnce(unlisten);

  const stop = await registerWatcherListener(eventName, handler);

  expect(listenMock).toHaveBeenCalledExactlyOnceWith(
    eventName,
    expect.any(Function),
  );
  const [, receive] = listenMock.mock.calls[0];
  receive({ event: eventName, id: 42, payload: envelope });
  expect(handler).toHaveBeenCalledExactlyOnceWith(envelope);
  expect(handler.mock.calls[0][0]).toBe(envelope);
  expect(unlisten).not.toHaveBeenCalled();
  stop();
  expect(unlisten).toHaveBeenCalledTimes(1);
});

test("SDK の登録失敗を呼び出し側へそのまま伝える", async () => {
  const cause = new Error("listen failed");
  listenMock.mockRejectedValueOnce(cause);
  await expect(registerWatcherListener("task-created", vi.fn())).rejects.toBe(
    cause,
  );
});
