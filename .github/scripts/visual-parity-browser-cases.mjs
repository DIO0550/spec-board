import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { mkdir, mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";

const Execute = promisify(execFile);
const ParityScript = fileURLToPath(new URL("./visual-parity.mjs", import.meta.url));
const StoryId = "fixture--default";
const FrameSize = [1440, 900];
const PngSignature = Buffer.from("89504e470d0a1a0a", "hex");
async function withComparisonFixture(check) {
  const root = await mkdtemp(join(tmpdir(), "visual-parity-browser-cases-"));
  try {
    const storybook = join(root, "storybook");
    const temporary = join(root, "temporary");
    await Promise.all([mkdir(storybook), mkdir(temporary)]);
    // 比較先は撮影可能な最小の story。比較元は CLI が実際の UI 案から撮る。
    const story = { id: StoryId, title: "Fixture", name: "Default", type: "story" };
    await Promise.all([
      writeFile(join(storybook, "index.json"), JSON.stringify({ entries: { [StoryId]: story } })),
      writeFile(join(storybook, "iframe.html"), '<!doctype html><body class="sb-show-main"><main id="storybook-root">Fixture</main><script src="fixture.js"></script>'),
      writeFile(join(storybook, "fixture.js"), `globalThis.__STORYBOOK_PREVIEW__ = { currentRender: { id: ${JSON.stringify(StoryId)}, phase: "finished" } };`),
    ]);
    return await check({ root, storybook, temporary });
  } finally {
    await rm(root, { recursive: true, force: true });
  }
}

function compareFromCli({ storybook, temporary }, { screen, story = StoryId, out }) {
  const args = [ParityScript, "--design", screen, "--story", story, "--storybook-dir", storybook];
  const outputArgs = out === undefined ? [] : ["--out", out];
  return Execute(process.execPath, [...args, ...outputArgs], {
    env: { ...process.env, TMPDIR: temporary },
    timeout: 30_000,
  });
}

async function readCapture(result) {
  const { stdout } = await result;
  const { reportPath } = JSON.parse(stdout);
  const directory = dirname(reportPath);
  const images = await Promise.all(
    ["design.png", "story.png", "diff.png"].map((name) => readFile(join(directory, name))),
  );
  for (const image of images) {
    assert.deepEqual(image.subarray(0, PngSignature.length), PngSignature);
    assert.deepEqual([image.readUInt32BE(16), image.readUInt32BE(20)], FrameSize);
  }
  return images[0].toString("base64");
}

test("SpecBoard の UI 案を同じ寸法で明暗別に撮影する", async () => {
  await withComparisonFixture(async (fixture) => {
    const dark = await readCapture(compareFromCli(fixture, { screen: "Dark" }));
    const light = await readCapture(compareFromCli(fixture, { screen: "Light" }));
    assert.notEqual(dark, light);
  });
});

async function expectCliFailure(result, kind, surface) {
  await assert.rejects(result, (error) => {
    assert.equal(error.code, 1);
    const report = JSON.parse(error.stderr);
    assert.equal(report.kind, kind);
    assert.equal(report.surface, surface);
    return true;
  });
}

async function readAutomaticOutputNames(temporary) {
  return (await readdir(temporary)).filter((name) => name.startsWith("visual-parity-"));
}

test("未知の UI 案では自動出力用の一時領域を残さない", async () => {
  await withComparisonFixture(async (fixture) => {
    await expectCliFailure(compareFromCli(fixture, { screen: "Unknown" }), "unknown-design");
    assert.deepEqual(await readAutomaticOutputNames(fixture.temporary), []);
    const unavailableTemporary = { ...fixture, temporary: join(fixture.root, "unavailable") };
    await expectCliFailure(compareFromCli(unavailableTemporary, { screen: "Unknown" }), "unknown-design");
  });
});

test("story が存在せず途中で失敗しても自動出力を残さない", async () => {
  await withComparisonFixture(async (fixture) => {
    const chromeFile = join(fixture.temporary, ".com.google.Chrome.fixture");
    const chromeFileContents = "CLI の管理外";
    await writeFile(chromeFile, chromeFileContents);
    await expectCliFailure(compareFromCli(fixture, { screen: "Dark", story: "missing--story" }), "capture-failed", "story");
    assert.deepEqual(await readAutomaticOutputNames(fixture.temporary), []);
    assert.equal(await readFile(chromeFile, "utf8"), chromeFileContents);
  });
});

test("story が存在せず途中で失敗したら明示出力先に撮影済み画像を残す", async () => {
  await withComparisonFixture(async (fixture) => {
    const out = join(fixture.root, "explicit-output");
    await expectCliFailure(compareFromCli(fixture, { screen: "Dark", story: "missing--story", out }), "capture-failed", "story");
    assert.deepEqual(await readdir(out), ["design.png"]);
  });
});
