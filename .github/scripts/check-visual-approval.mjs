#!/usr/bin/env node
// node check-visual-approval.mjs <今回のレポート> <照合資料>。標準出力は VRT コメントに載せる本文。
// 正常なら終了 0、承認できなければ「未承認」で始まる行を出して終了 1。
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";

const [reportDir, evidenceDir] = process.argv.slice(2);
const { GITHUB_EVENT_PATH, GITHUB_REPOSITORY, GITHUB_RUN_ID, GITHUB_RUN_ATTEMPT, VISUAL_APPROVAL_LABEL } = process.env;
const marker = process.env.VISUAL_COMMENT_MARKER ?? "<!-- sticky-comment: storybook-visual-regression -->";
const author = process.env.VISUAL_COMMENT_AUTHOR ?? "github-actions[bot]";
const readJson = (path) => JSON.parse(readFileSync(path, "utf8"));
const evidence = (name) => readJson(join(evidenceDir, name + ".json"));

const sha256 = (bytes) => createHash("sha256").update(bytes).digest("hex");

// 寸法が違えば odiff は差分画像を作らない。ピクセル差分のファイル欠損とは別に記録する。
function storyImages(row) {
  const { story, reason, hasActual, hasExpected, hasDiff } = row;
  const pixel = reason === "pixel-diff";
  const knownReason = pixel || reason === "layout-diff";
  const complete = hasActual === true && hasExpected === true;
  const validDiff = knownReason && hasDiff === pixel;
  const hasRequiredImages = complete && validDiff;
  if (!hasRequiredImages) {
    return null;
  }

  const image = (part) => sha256(readFileSync(join(reportDir, part, story + ".png")));
  return [story, reason, image("expected"), image("actual"), pixel ? image("diff") : null];
}

function isValidStoryId(story) {
  return typeof story === "string" && /^[^/\\]+$/.test(story);
}

function reportDigest(summary) {
  const counts = { changed: 0, passed: 0, new: 0, deleted: 0 };
  const stories = new Set();
  for (const { story, status } of summary.results) {
    if (!Object.hasOwn(counts, status)) {
      return null;
    }
    const isUniqueStory = isValidStoryId(story) && !stories.has(story);
    if (!isUniqueStory) {
      return null;
    }
    stories.add(story);
    counts[status]++;
  }
  const consistent = Object.keys(counts).every((status) => summary[status] === counts[status]);
  const hasConsistentCounts = consistent && summary.failed === counts.changed;
  if (!hasConsistentCounts) {
    return null;
  }
  const changes = summary.results.filter((row) => row.status === "changed").map(storyImages);
  if (changes.includes(null)) {
    return null;
  }
  changes.sort(([left], [right]) => Buffer.compare(Buffer.from(left), Buffer.from(right)));
  return sha256(JSON.stringify(changes));
}

function deny(reason) {
  console.log("未承認。" + reason);
  process.exitCode = 1;
}

// SHA・run・試行は人に提示した版の特定に使う。画像が同じ別コミットにも承認は引き継ぐ。
function isSamePublication(summary, report) {
  const sameRevision = summary.pr === report.pr && summary.reportVersion === report.reportVersion;
  const sameRun = summary.runId === report.runId && summary.runAttempt === report.runAttempt;
  return sameRevision && sameRun;
}

function isValidReport(report, current) {
  const sameChanges = report?.pr === current.pr && report.digest === current.digest;
  if (!sameChanges) {
    return false;
  }
  if (!/^[a-f0-9]{40}$/.test(report.reportVersion)) {
    return false;
  }
  const isRunId = (id) => typeof id === "string" && /^[1-9]\d*$/.test(id);
  return [report.runId, report.runAttempt].every(isRunId);
}

function isVisualComment(comment) {
  return comment.user?.login === author && comment.body.split("\n", 1)[0] === marker;
}

function previousReport() {
  const comments = evidence("comments").filter(isVisualComment);
  if (comments.length !== 1) {
    return null;
  }
  const [comment] = comments;
  const records = [...comment.body.matchAll(/^<!-- vrt-v1 (.+) -->$/gm)];
  if (records.length !== 1) {
    return null;
  }
  return { ...JSON.parse(records[0][1]), updatedAt: comment.updated_at };
}

function isApprovalEvent(item) {
  return item.label?.name === VISUAL_APPROVAL_LABEL && ["labeled", "unlabeled"].includes(item.event);
}

function activeLabel() {
  const present = evidence("labels").some((label) => label.name === VISUAL_APPROVAL_LABEL);
  if (!present) {
    return null;
  }
  const changes = evidence("events").filter(isApprovalEvent);
  const latest = changes.sort((a, b) => a.id - b.id).at(-1);
  const isActiveLabel = latest?.event === "labeled" && Number.isSafeInteger(latest.id);
  return isActiveLabel ? latest : null;
}

// 付与時の再撮影は照合対象。承認元には付与前に公開・案内済みの候補だけを使う。
function approvalFor(current, event) {
  const label = activeLabel();
  if (!label) {
    return null;
  }
  const previous = previousReport();
  if (!isValidReport(previous?.candidate, current)) {
    return null;
  }
  const { candidate, approval, updatedAt } = previous;
  // 過去の解除を再実行しても、その後に付け直したラベルの承認は有効。
  if (approval?.eventId === label.id) {
    return isValidReport(approval, current) ? approval : null;
  }
  const initialLabel = event.action === "labeled" && event.label?.name === VISUAL_APPROVAL_LABEL;
  const isNewApproval = initialLabel && GITHUB_RUN_ATTEMPT === "1";
  if (!isNewApproval) {
    return null;
  }
  if (label.actor?.id !== event.sender?.id) {
    return null;
  }
  const presentedBefore = Date.parse(updatedAt) < Date.parse(label.created_at);
  const isReviewedRevision = presentedBefore && candidate.reportVersion === current.reportVersion;
  if (!isReviewedRevision) {
    return null;
  }
  if (!isSamePublication(evidence("published"), candidate)) {
    return null;
  }
  return { ...candidate, eventId: label.id };
}

function announce(candidate, event) {
  let approval = null;
  try {
    approval = approvalFor(candidate, event);
  } catch {
    console.error("前回の VRT 承認を確認できませんでした。");
  }
  console.log("<!-- vrt-v1 " + JSON.stringify({ candidate, approval }) + " -->");
  if (!approval) {
    return deny("今回のレポートを確認し、意図した変更なら人が `" + VISUAL_APPROVAL_LABEL + "` を付けてください。既に付いていれば一度外して付け直してください。");
  }
  const source = "https://github.com/" + GITHUB_REPOSITORY + "/actions/runs/" + approval.runId + "/attempts/" + approval.runAttempt;
  console.log("確認済みの画像差分と一致しました。承認元 [" + approval.reportVersion + "](" + source + ")");
}

function check() {
  const event = readJson(GITHUB_EVENT_PATH);
  const summary = readJson(join(reportDir, "summary.json"));
  const current = {
    pr: event.number,
    reportVersion: event.pull_request.head.sha,
    runId: GITHUB_RUN_ID,
    runAttempt: GITHUB_RUN_ATTEMPT,
  };
  if (!isSamePublication(summary, current)) {
    return deny("今回の撮影結果を特定できません。");
  }
  const digest = reportDigest(summary);
  if (!digest) {
    return deny("比較結果が不正です。");
  }
  if (!summary.changed) {
    return console.log("承認が必要な差分はありません。");
  }
  announce({ ...current, digest }, event);
}

try {
  check();
} catch (error) {
  console.error(error.message);
  deny("レポートまたは承認の記録を読み取れませんでした。");
}
