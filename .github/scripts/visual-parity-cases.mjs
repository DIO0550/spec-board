import { mkdtemp, mkdir, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { isDeepStrictEqual } from "node:util";
import { compare } from "odiff-bin";
import { Result } from "../../src/utils/result/index.ts";
import { resolveDesignScreen, runVisualParity } from "./visual-parity.mjs";

const DesignLabels = ["Dark", "Light"];
const DefaultStory = "app--shell-board-composition";
const BlackPixels = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAAC0lEQVR4nGNgAAMAAAcAAbKGrPQAAAAASUVORK5CYII=", "base64");
const ChangedPixel = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAAD0lEQVR4nGP4//8/AwMDAA74Av7Ji4P1AAAAAElFTkSuQmCC", "base64");
const NarrowerPixels = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYGAAAAAEAAH2FzhVAAAAAElFTkSuQmCC", "base64");
const FixtureViewport = { width: 2, height: 1 };
const ResultFiles = ["design.png", "diff.png", "report.json", "story.png"];
// 5×5 の縦の境界で、story は中央の灰色だけ 128 から 130 に変えている。
const GrayEdgeDesign = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAUAAAAFCAIAAAACDbGyAAAAHklEQVR4nGNgYGBgYGBoaGj4////////mRhQAal8AAEZB4MsEjqtAAAAAElFTkSuQmCC", "base64");
const GrayEdgeStory = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAUAAAAFCAIAAAACDbGyAAAAJUlEQVR4nFXHsQ0AMBACsROTMzmkiV7CnQEA223bivUvaZ5kfh5JeQqD6zhrggAAAABJRU5ErkJggg==", "base64");
const GrayEdgeExpectedDiff = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAUAAAAFCAYAAACNbyblAAAAK0lEQVR4nHXLMREAIBDEwAzK7+0gCDuh4hsg9QZAwCSeBp8ElHnLymr13DcdVRrx0MkqjwAAAABJRU5ErkJggg==", "base64");
const GrayEdgeViewport = { width: 5, height: 5 };

/** 比較を一回ずつ隔離し、出力する前に存在しないディレクトリを渡す。 */
async function withComparisonDirectory(verify) {
  const root = await mkdtemp(join(tmpdir(), "visual-parity-cases-"));
  try {
    return await verify({ design: "Dark", story: DefaultStory, out: join(root, "comparison") });
  } finally {
    await rm(root, { recursive: true, force: true });
  }
}

/** ブラウザ撮影の代わりに既知のピクセルを持つ PNG を書き出す。 */
function captureFixture(storyPng) {
  return async ({ designPath, storyPath }) => {
    await Promise.all([writeFile(designPath, BlackPixels), writeFile(storyPath, storyPng)]);
    return Result.ok(FixtureViewport);
  };
}

/** 3 枚の PNG、差の画素数、レポートが比較結果と一致するかを確かめる。 */
async function compareFixture(storyPng, expected) {
  return withComparisonDirectory(async (request) => {
    const result = await runVisualParity(request, captureFixture(storyPng));
    if (!Result.isOk(result)) {
      return result.error.kind;
    }
    const files = (await readdir(request.out)).sort();
    if (!isDeepStrictEqual(files, ResultFiles)) {
      return "incomplete-output";
    }
    const [design, story, diff, report] = await Promise.all([
      readFile(join(request.out, "design.png")),
      readFile(join(request.out, "story.png")),
      readFile(join(request.out, "diff.png")),
      readFile(join(request.out, "report.json"), "utf8").then(JSON.parse),
    ]);
    const pngHeader = BlackPixels.subarray(0, 24);
    const capturesMatch = design.equals(BlackPixels) && story.equals(storyPng);
    const diffIsPngOfSameSize = diff.subarray(0, 24).equals(pngHeader);
    const countMatches = result.value.diffPixels === expected.diffPixels && report.diffPixels === expected.diffPixels;
    const statusMatches = result.value.status === expected.status && report.status === expected.status;
    const hasExpectedProof = capturesMatch && diffIsPngOfSameSize && countMatches && statusMatches;
    if (!hasExpectedProof) {
      return "incorrect-output";
    }
    return `${expected.status}-with-3-png`;
  });
}

const VisualParityCases = [
  {
    label: "UI 案のテーマ名をその画面として解決する",
    expected: "accepted-themes",
    measure() {
      const resolved = DesignLabels.map((label) => resolveDesignScreen(label));
      const failure = resolved.find((result) => !Result.isOk(result));
      if (failure) {
        return failure.error.kind;
      }
      const actual = resolved.map(({ value }) => value);
      return isDeepStrictEqual(actual, DesignLabels) ? "accepted-themes" : "different-label";
    },
  },
  {
    label: "UI 案にない名前を拒否する",
    expected: "unknown-design",
    measure() {
      const result = resolveDesignScreen("__proto__");
      return Result.isOk(result) ? "accepted" : result.error.kind;
    },
  },
  {
    label: "同寸の画像に違う画素があれば画素数と三枚の PNG を出す",
    expected: "different-with-3-png",
    measure: () => compareFixture(ChangedPixel, { status: "different", diffPixels: 1 }),
  },
  {
    label: "同一の画像なら差をゼロとし三枚の PNG を出す",
    expected: "match-with-3-png",
    measure: () => compareFixture(BlackPixels, { status: "match", diffPixels: 0 }),
  },
  {
    label: "寸法の違う画像を比較の失敗として返す",
    expected: "dimension-mismatch",
    measure: () => withComparisonDirectory(async (request) => {
      const result = await runVisualParity(request, captureFixture(NarrowerPixels));
      return Result.isOk(result) ? "compared" : result.error.kind;
    }),
  },
  {
    label: "既存の出力先を拒否し内容を残す",
    expected: "refused-output",
    measure: () => withComparisonDirectory(async (request) => {
      const contents = "別の作業の記録";
      const marker = join(request.out, "keep.txt");
      await mkdir(request.out);
      await writeFile(marker, contents);
      const result = await runVisualParity(request, captureFixture(ChangedPixel));
      const files = await readdir(request.out).catch(() => []);
      const saved = await readFile(marker, "utf8").catch(() => "");
      const preservesOutput = isDeepStrictEqual(files, ["keep.txt"]) && saved === contents;
      if (!preservesOutput) {
        return "changed-output";
      }
      return Result.isOk(result) ? "compared" : result.error.kind;
    }),
  },
  {
    label: "story の撮影に失敗したら比較結果を出さない",
    expected: "capture-failed",
    measure: () => withComparisonDirectory(async (request) => {
      const result = await runVisualParity(request, async ({ designPath }) => {
        await writeFile(designPath, BlackPixels);
        return Result.err({ kind: "capture-failed", surface: "story", message: "撮影できない story" });
      });
      const files = await readdir(request.out).catch(() => []);
      const fabricatedPng = files.includes("diff.png") || files.includes("story.png");
      const report = await readFile(join(request.out, "report.json"), "utf8")
        .then(JSON.parse, () => ({}));
      const fabricatedVerdict = "diffPixels" in report || ["match", "different"].includes(report.status);
      const fabricatedOutput = fabricatedPng || fabricatedVerdict;
      if (fabricatedOutput) {
        return "fabricated-output";
      }
      return Result.isOk(result) ? "compared" : result.error.kind;
    }),
  },
  {
    label: "同一の画像なら差分 PNG の内容は基準 PNG と同一になる",
    expected: "identical-diff",
    measure: () => withComparisonDirectory(async (request) => {
      const result = await runVisualParity(request, captureFixture(BlackPixels));
      if (!Result.isOk(result)) {
        return result.error.kind;
      }
      const diff = await readFile(join(request.out, "diff.png"));
      return diff.equals(BlackPixels) ? "identical-diff" : "changed-diff";
    }),
  },
  {
    label: "境界の色がわずかに変わればその一画素だけをピンクで強調する",
    expected: "one-highlighted-pixel",
    measure: () => withComparisonDirectory(async (request) => {
      const result = await runVisualParity(request, async ({ designPath, storyPath }) => {
        await Promise.all([writeFile(designPath, GrayEdgeDesign), writeFile(storyPath, GrayEdgeStory)]);
        return Result.ok(GrayEdgeViewport);
      });
      if (!Result.isOk(result)) {
        return result.error.kind;
      }
      const detectedSinglePixel = result.value.status === "different" && result.value.diffPixels === 1;
      if (!detectedSinglePixel) {
        return "missed-edge-difference";
      }
      const expectedDiffPath = join(request.out, "expected-diff.png");
      await writeFile(expectedDiffPath, GrayEdgeExpectedDiff);
      // PNG の符号化ではなく、強調された画素の色と位置を固定する。
      const expectedPixels = await compare(expectedDiffPath, join(request.out, "diff.png"), join(request.out, "diff-verification.png"), {
        threshold: 0, antialiasing: false, failOnLayoutDiff: true,
      });
      return expectedPixels.match ? "one-highlighted-pixel" : "unexpected-diff-pixels";
    }),
  },
];

const caseId = process.argv[2];
const selected = caseId === undefined
  ? VisualParityCases
  : VisualParityCases.filter((_test, index) => String(index + 1) === caseId);
if (selected.length === 0) {
  console.error(`比較の判定表にケース ${caseId} はありません`);
  process.exitCode = 1;
}
for (const { label, expected, measure } of selected) {
  const actual = await Promise.resolve().then(measure).catch((error) => {
    console.error(error);
    return "broken";
  });
  if (actual === expected) {
    console.log(`ok   ${label}`);
    continue;
  }
  console.log(`NG   expected=${expected} got=${actual}  ${label}`);
  process.exitCode = 1;
}
