import { constants } from "node:fs";
import { copyFile, mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath, pathToFileURL } from "node:url";
import { compare } from "odiff-bin";
import { Result } from "../../src/utils/result/index.ts";
import { parseOptionPairs } from "./lib/cli-options.mjs";
import { captureFrame, evaluateInPage, setCaptureViewport, waitForPageFonts, withChrome, withChromeTab, withStaticFiles } from "./lib/storybook-browser.mjs";
import { captureStoryViewport } from "./verify-storybook.mjs";

const RenderTimeoutMs = 10_000;
const DesignDirectory = fileURLToPath(new URL("../../docs/", import.meta.url));
const DesignMockupUrlPath = "/spec-board/spec-board.html";
const InitialViewport = { width: 1440, height: 900 };
const Usage = "node .github/scripts/visual-parity.mjs --design SCREEN --story ID [--storybook-dir DIR] [--out NEW_DIR]";
const PixelComparison = { threshold: 0, antialiasing: false, failOnLayoutDiff: true, diffColor: "#ff00aa" };
const errorMessage = (error) => error instanceof Error ? error.message : String(error);

const DesignScreens = ["Dark", "Light"];

/**
 * UI 案の画面名を確定する。
 *
 * @param label 比較対象として入力された画面名
 * @returns 確定した画面名、または未知の画面を表す失敗
 */
export function resolveDesignScreen(label) {
  if (!DesignScreens.includes(label)) {
    return Result.err({ kind: "unknown-design", message: `UI 案の画面名を指定してください: ${DesignScreens.join(" / ")}` });
  }
  return Result.ok(label);
}

/**
 * 指定した画面を撮影し、差分の画像と比較結果を出力する。
 *
 * @param request 比較する画面名・story ID と、新規出力先の指定
 * @param captureScreens 画面名・story ID・両撮影先を受け取り、ビューポートまたは失敗を返す撮影口
 * @returns 比較結果、または実行できなかった理由
 */
export async function runVisualParity(request, captureScreens) {
  const { design, story, out } = request;
  const screen = resolveDesignScreen(design);
  if (!Result.isOk(screen)) {
    return screen;
  }
  const directory = await mkdir(out).then(Result.ok, (error) =>
    Result.err({ kind: error.code === "EEXIST" ? "refused-output" : "output-failed", message: errorMessage(error) }),
  );
  if (!Result.isOk(directory)) {
    return directory;
  }

  const designPath = join(out, "design.png");
  const storyPath = join(out, "story.png");
  const diffPath = join(out, "diff.png");
  const capture = await captureScreens({ design: screen.value, story, designPath, storyPath });
  if (!Result.isOk(capture)) {
    return capture;
  }
  const difference = await compare(designPath, storyPath, diffPath, PixelComparison)
    .then(Result.ok, (error) => Result.err({ kind: "compare-failed", message: errorMessage(error) }));
  if (!Result.isOk(difference)) {
    return difference;
  }
  if (difference.value.match) {
    // ODiff は一致時に差分画像を書かないので、強調箇所ゼロの基準画像を出す。
    const copied = await copyFile(designPath, diffPath, constants.COPYFILE_EXCL).then(
      Result.ok, (error) => Result.err({ kind: "output-failed", message: errorMessage(error) }),
    );
    if (!Result.isOk(copied)) {
      return copied;
    }
  }
  const hasLayoutDifference = !difference.value.match && difference.value.reason === "layout-diff";
  if (hasLayoutDifference) {
    return Result.err({ kind: "dimension-mismatch", message: "UI 案と Storybook の PNG の寸法が一致しません" });
  }
  const report = {
    design: screen.value, story, scope: "board-window",
    viewport: { ...capture.value, deviceScaleFactor: 1 },
    status: difference.value.match ? "match" : "different",
    diffPixels: difference.value.match ? 0 : difference.value.diffCount,
    reportPath: join(out, "report.json"),
  };
  return writeFile(report.reportPath, JSON.stringify(report, null, 2) + "\n", { flag: "wx" })
    .then(() => Result.ok(report), (error) => Result.err({ kind: "output-failed", message: errorMessage(error) }));
}

function readDesignFrame(label) {
  const frame = document.querySelector(".app");
  if (!document.querySelector("#board")?.childElementCount) {
    return { kind: "pending" };
  }
  const theme = label.toLowerCase();
  if (document.documentElement.dataset.theme !== theme) {
    document.documentElement.dataset.theme = theme;
    return { kind: "pending" };
  }
  if (!frame?.checkVisibility({ visibilityProperty: true, opacityProperty: true })) {
    return { kind: "pending" };
  }
  const { x, y, width, height } = frame.getBoundingClientRect();
  const hasEmptyDimensions = width === 0 || height === 0;
  if (hasEmptyDimensions) {
    return { kind: "pending" };
  }
  return { kind: "ready", clip: { x: x + window.scrollX, y: y + window.scrollY, width, height } };
}

async function waitForDesignFrame(cdp, design) {
  const deadline = Date.now() + RenderTimeoutMs;
  while (Date.now() < deadline) {
    const frame = await evaluateInPage(cdp, readDesignFrame, [design]);
    if (frame.kind === "ready") {
      return Result.ok(frame.clip);
    }
    await sleep(50);
  }
  return Result.err({ kind: "render-timeout", message: `${design} の表示枠が一意に見つかりません` });
}

function captureDesignWindow({ design, path }, debuggerOrigin) {
  return withStaticFiles(DesignDirectory, (origin) => withChromeTab(debuggerOrigin, async (cdp) => {
    await setCaptureViewport(cdp, InitialViewport);
    const navigated = await cdp.send("Page.navigate", { url: new URL(DesignMockupUrlPath, origin).href });
    if (navigated.errorText) {
      return Result.err({ kind: "render-error", message: navigated.errorText });
    }
    const frame = await waitForDesignFrame(cdp, design);
    if (!Result.isOk(frame)) {
      return frame;
    }
    const { width, height } = frame.value;
    const hasNonIntegerDimensions = !Number.isInteger(width) || !Number.isInteger(height);
    if (hasNonIntegerDimensions) {
      return Result.err({ kind: "frame-size", message: "UI 案の表示枠の寸法が整数ではありません" });
    }
    const viewport = { width, height };
    await setCaptureViewport(cdp, viewport);
    await waitForPageFonts(cdp);
    const ready = await waitForDesignFrame(cdp, design);
    if (!Result.isOk(ready)) {
      return ready;
    }
    const captureViewportChangedFrame = ready.value.width !== width || ready.value.height !== height;
    if (captureViewportChangedFrame) {
      return Result.err({ kind: "frame-size", message: "ビューポートを設定した後に UI 案の表示枠の寸法が変わりました" });
    }
    await captureFrame(cdp, path, ready.value);
    return Result.ok(viewport);
  }));
}

async function captureSurface(surface, capture) {
  const photographed = await capture().catch((error) => Result.err({ message: errorMessage(error) }));
  if (!Result.isOk(photographed)) {
    return Result.err({ kind: "capture-failed", surface, cause: photographed.error });
  }
  return photographed;
}

function captureInBrowser({ design, story, designPath, storyPath }, storybookDir) {
  return withChrome(async (debuggerOrigin) => {
    const designFrame = await captureSurface("design", () =>
      captureDesignWindow({ design, path: designPath }, debuggerOrigin),
    );
    if (!Result.isOk(designFrame)) {
      return designFrame;
    }
    const viewport = designFrame.value;
    const storyFrame = await captureSurface("story", () =>
      captureStoryViewport({ id: story, storybookDir, viewport, debuggerOrigin, path: storyPath }),
    );
    if (!Result.isOk(storyFrame)) {
      return storyFrame;
    }
    return Result.ok(viewport);
  });
}

function parseArguments(args) {
  const parsed = parseOptionPairs(args, ["--design", "--story", "--storybook-dir", "--out"]);
  if (!Result.isOk(parsed)) {
    return parsed;
  }
  const hasComparisonOptions = parsed.value.has("--design") && parsed.value.has("--story");
  if (!hasComparisonOptions) {
    return Result.err({ kind: "invalid-input", message: "--design と --story が必要です" });
  }
  return parsed;
}

async function main(args) {
  const requestsHelp = args.length === 1 && args[0] === "--help";
  if (requestsHelp) {
    console.log(Usage);
    console.log(`SCREEN: ${DesignScreens.join(" / ")}`);
    return 0;
  }
  const parsed = parseArguments(args);
  if (!Result.isOk(parsed)) {
    console.error(`${parsed.error.message}\n${Usage}`);
    return 1;
  }
  const options = parsed.value;
  const screen = resolveDesignScreen(options.get("--design"));
  if (!Result.isOk(screen)) {
    console.error(JSON.stringify(screen.error, null, 2));
    return 1;
  }

  const temporaryRoot = options.has("--out") ? null : await mkdtemp(join(tmpdir(), "visual-parity-"));
  let comparisonSucceeded = false;
  try {
    const out = temporaryRoot === null ? resolve(options.get("--out")) : join(temporaryRoot, "comparison");
    const request = { design: screen.value, story: options.get("--story"), out };
    const comparison = await runVisualParity(request, (screens) => captureInBrowser(screens, options.get("--storybook-dir")));
    if (!Result.isOk(comparison)) {
      console.error(JSON.stringify(comparison.error, null, 2));
      return 1;
    }
    console.log(JSON.stringify(comparison.value, null, 2));
    comparisonSucceeded = true;
    return 0;
  } finally {
    const shouldRemoveOutput = temporaryRoot !== null && !comparisonSucceeded;
    if (shouldRemoveOutput) {
      await rm(temporaryRoot, { recursive: true, force: true });
    }
  }
}

const isScriptEntry = process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href;
if (isScriptEntry) {
  process.exitCode = await main(process.argv.slice(2)).catch((error) => {
    console.error(errorMessage(error));
    return 1;
  });
}
