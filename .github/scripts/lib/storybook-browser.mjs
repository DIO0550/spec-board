import { spawn, spawnSync } from "node:child_process";
import { mkdtemp, readFile, realpath, rm, stat, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { extname, isAbsolute, join, relative, resolve, sep } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { Result } from "../../../src/utils/result/index.ts";

const ContentTypes = {
  ".html": "text/html",
  ".js": "text/javascript",
  ".css": "text/css",
  ".json": "application/json",
  ".png": "image/png",
  ".svg": "image/svg+xml",
  ".ico": "image/x-icon",
};
const CdpTimeoutMs = 15_000;
const errorMessage = (error) => error instanceof Error ? error.message : String(error);

/** 指定ディレクトリ内の実ファイルだけを loopback の空きポートで配信する。 */
export async function serveStatic(root) {
  const rootPath = await realpath(root);
  const server = createServer(async (request, response) => {
    try {
      const { pathname } = new URL(request.url ?? "/", "http://127.0.0.1");
      const decoded = decodeURIComponent(pathname);
      const target = await realpath(resolve(rootPath, decoded === "/" ? "index.html" : `.${decoded}`));
      const fromRoot = relative(rootPath, target);
      // ディレクトリ名の共通接頭辞や、外へ向くシンボリックリンクは配信の境界にしない。
      const escapesRoot = fromRoot === ".." || fromRoot.startsWith(`..${sep}`) || isAbsolute(fromRoot);
      const isServedAsset = !escapesRoot && (await stat(target)).isFile();
      if (!isServedAsset) {
        response.writeHead(404).end("not found");
        return;
      }
      const contents = await readFile(target);
      response.writeHead(200, { "content-type": ContentTypes[extname(target)] ?? "application/octet-stream" }).end(contents);
    } catch (error) {
      const hasNoMatchingAsset = error instanceof URIError || error.code === "ENOENT" || error.code === "ENOTDIR";
      if (hasNoMatchingAsset) {
        response.writeHead(404).end("not found");
        return;
      }
      response.writeHead(500).end("Could not read static file");
    }
  });
  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", () => {
      server.off("error", reject);
      resolve();
    });
  });
  const { port } = server.address();
  return { server, origin: `http://127.0.0.1:${port}` };
}

/** 配信したファイルを使う処理が終わったら接続を閉じる。 */
export async function withStaticFiles(root, useFiles) {
  const { server, origin } = await serveStatic(root);
  try {
    return await useFiles(origin);
  } finally {
    const closed = new Promise((resolve) => server.close(resolve));
    server.closeAllConnections();
    await closed;
  }
}

/** HTTP の不成立を JSON の読み取りエラーと区別する。 */
export async function requestJson(url, options) {
  const response = await fetch(url, options);
  if (!response.ok) {
    throw new Error(`${options?.method ?? "GET"} ${url} failed: ${response.status}`);
  }
  return response.json();
}

/** CHROME_BIN または PATH から実行できる Chrome / Chromium を探す。 */
export function findChrome() {
  const candidates = [process.env.CHROME_BIN, "google-chrome", "google-chrome-stable", "chromium", "chromium-browser"].filter(Boolean);
  const found = candidates.find((candidate) => spawnSync(candidate, ["--version"], { stdio: "ignore" }).status === 0);
  if (!found) {
    throw new Error("Chrome is required. Install Google Chrome/Chromium or set CHROME_BIN.");
  }
  return found;
}

/** 対象のタブに CDP 接続を開き、各コマンドの応答を対応づける。 */
export async function openCdp(wsUrl) {
  const socket = new WebSocket(wsUrl);
  await new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      socket.close();
      reject(new Error("CDP 接続が時間内に開きませんでした"));
    }, CdpTimeoutMs);
    socket.addEventListener("open", () => {
      clearTimeout(timer);
      resolve();
    }, { once: true });
    socket.addEventListener("error", () => {
      clearTimeout(timer);
      reject(new Error("CDP に接続できませんでした"));
    }, { once: true });
  });

  let id = 0;
  const pending = new Map();
  socket.addEventListener("close", () => {
    for (const { method, timer, reject } of pending.values()) {
      clearTimeout(timer);
      reject(new Error(`CDP 接続が閉じました (${method})`));
    }
    pending.clear();
  });
  socket.addEventListener("message", ({ data }) => {
    const message = JSON.parse(data.toString());
    const callbacks = pending.get(message.id);
    if (!callbacks) {
      return;
    }
    pending.delete(message.id);
    clearTimeout(callbacks.timer);
    if (message.error) {
      callbacks.reject(new Error(message.error.message));
      return;
    }
    callbacks.resolve(message.result ?? {});
  });
  const send = (method, params = {}) => new Promise((resolve, reject) => {
    if (socket.readyState !== WebSocket.OPEN) {
      reject(new Error(`CDP 接続が開いていません (${method})`));
      return;
    }
    const messageId = ++id;
    const timer = setTimeout(() => {
      pending.delete(messageId);
      reject(new Error(`CDP コマンドが時間切れになりました (${method})`));
    }, CdpTimeoutMs);
    pending.set(messageId, { method, timer, resolve, reject });
    socket.send(JSON.stringify({ id: messageId, method, params }));
  });
  return { send, close: () => socket.close() };
}

/** 固定のページ内関数に JSON の引数を渡し、値を読み取る。 */
export async function evaluateInPage(cdp, probe, args = []) {
  const { result, exceptionDetails } = await cdp.send("Runtime.evaluate", {
    expression: `(${probe.toString()})(...${JSON.stringify(args)})`,
    returnByValue: true,
    awaitPromise: true,
  });
  if (exceptionDetails) {
    throw new Error(`${probe.name}: ${exceptionDetails.exception?.description ?? exceptionDetails.text}`);
  }
  return result.value;
}

/** 現在のビューポートの PNG データを取得する。 */
export function captureScreenshot(cdp) {
  return cdp.send("Page.captureScreenshot", { format: "png", captureBeyondViewport: false });
}

/** 専用プロファイルに書かれた CDP ポートを待つ。 */
async function waitForDebugOrigin(profile, browserExited) {
  const deadline = Date.now() + CdpTimeoutMs;
  while (!browserExited() && Date.now() < deadline) {
    const portText = await readFile(join(profile, "DevToolsActivePort"), "utf8").catch((error) => {
      if (error.code === "ENOENT") {
        return "";
      }
      return Promise.reject(error);
    });
    const port = Number(portText.match(/^(\d+)\r?\n/)?.[1]);
    const isValidPort = Number.isInteger(port) && port > 0 && port <= 65535;
    if (isValidPort) {
      return Result.ok(`http://127.0.0.1:${port}`);
    }
    await sleep(50);
  }
  return Result.err({ kind: "browser-start", message: "Chrome の CDP ポートが開きませんでした" });
}

/** 各回で起動した Chrome だけを使い、終了後にそのプロファイルを削除する。 */
export async function withChrome(verify) {
  const binary = findChrome();
  const profile = await mkdtemp(join(tmpdir(), "verify-storybook-chrome-"));
  try {
    const chrome = spawn(binary, [
      "--headless=new", "--disable-gpu", "--remote-debugging-port=0",
      `--user-data-dir=${profile}`, "about:blank",
    ], { stdio: ["ignore", "ignore", "pipe"] });
    let stderr = "";
    chrome.stderr.setEncoding("utf8").on("data", (chunk) => {
      stderr = (stderr + chunk).slice(-2000);
    });
    let ended = false;
    const stopped = new Promise((resolve) => {
      chrome.once("exit", () => {
        ended = true;
        resolve();
      });
      chrome.once("error", (error) => {
        ended = true;
        stderr = errorMessage(error);
        resolve();
      });
    });

    try {
      const debuggerOrigin = await waitForDebugOrigin(profile, () => ended);
      if (!Result.isOk(debuggerOrigin)) {
        return Result.err({ ...debuggerOrigin.error, stderr: stderr.trim() });
      }
      return await verify(debuggerOrigin.value);
    } finally {
      if (!ended) {
        chrome.kill("SIGTERM");
        const force = setTimeout(() => chrome.kill("SIGKILL"), 2000);
        await stopped;
        clearTimeout(force);
      }
    }
  } finally {
    await rm(profile, { recursive: true, force: true, maxRetries: 3, retryDelay: 100 });
  }
}

/** 専用 Chrome のタブを開き、処理が終わったら CDP 接続を閉じる。 */
export async function withChromeTab(debuggerOrigin, useTab) {
  const target = await requestJson(`${debuggerOrigin}/json/new?about:blank`, { method: "PUT", signal: AbortSignal.timeout(5000) });
  const webSocket = new URL(target.webSocketDebuggerUrl);
  const debuggerPort = new URL(debuggerOrigin).port;
  const isOwnDebugEndpoint = webSocket.protocol === "ws:"
    && webSocket.hostname === "127.0.0.1" && webSocket.port === debuggerPort;
  if (!isOwnDebugEndpoint) {
    return Result.err({ kind: "browser-start", message: "起動した Chrome とは異なる接続先が返りました" });
  }
  const cdp = await openCdp(webSocket);
  try {
    return await useTab(cdp);
  } finally {
    cdp.close();
  }
}

/** CSS ピクセルと PNG の画素を一対一にするデスクトップのビューポートを設定する。 */
export function setCaptureViewport(cdp, viewport) {
  return cdp.send("Emulation.setDeviceMetricsOverride", { ...viewport, deviceScaleFactor: 1, mobile: false });
}

/** ページに適用されるフォントの読み込みを待つ。 */
export function waitForPageFonts(cdp) {
  return evaluateInPage(cdp, async () => {
    await document.fonts.ready;
    return true;
  });
}

/** 描画を待ち、ビューポートまたは指定したページ座標の PNG を保存する。 */
export async function captureFrame(cdp, path, clip) {
  await evaluateInPage(cdp, () => new Promise((resolve) => {
    requestAnimationFrame(() => requestAnimationFrame(() => resolve(true)));
  }));
  const { data } = clip
    ? await cdp.send("Page.captureScreenshot", { format: "png", captureBeyondViewport: true, clip: { ...clip, scale: 1 } })
    : await captureScreenshot(cdp);
  await writeFile(path, Buffer.from(data, "base64"), { flag: "wx" });
  return path;
}
