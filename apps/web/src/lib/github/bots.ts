import type { BotLink, BotStatus, BotSummary, Preview } from "./types";
import { deploymentIdFromInspectorUrl } from "../vercel-deployment";

/** A comment or review, with the Markdown source the services hide their data in. */
export interface BotPost {
  id: string;
  login: string;
  avatarUrl: string | null;
  body: string;
  url: string | null;
  at: string;
  /** Commit SHA the post reviewed, when it came from a pull request review. */
  commitOid?: string | null;
}

interface Reading {
  status: BotStatus;
  text: string;
  links?: BotLink[];
  previews?: Preview[];
  /** Outranks the same service's other posts, however recent they are. */
  authoritative?: boolean;
  /** True only when dedicated UI replaces this specific comment in the timeline. Defaults to true. */
  handled?: boolean;
  /** Explicit commit SHAs parsed from the post body; undefined falls back to `BotPost.commitOid`. */
  reviewedOids?: string[];
}

interface Bot {
  login: string;
  name: string;
  /** Null for posts that aren't status reports, which are shown as written. */
  read: (body: string, context: { openCodexFindings: number }) => Reading | null;
}

export const CODEX_LOGIN = "chatgpt-codex-connector";

const RANK: Record<BotStatus, number> = { failure: 4, pending: 3, warning: 2, success: 1, neutral: 0 };

function worst(statuses: BotStatus[]): BotStatus {
  return statuses.reduce<BotStatus>((a, b) => (RANK[b] > RANK[a] ? b : a), "neutral");
}

const plural = (count: number, word: string) => `${count} ${word}${count === 1 ? "" : "s"}`;

/** The first line of prose, without Markdown decoration. */
function firstLine(markdown: string): string {
  const line = markdown
    .split("\n")
    .map((l) => l.trim())
    .find((l) => l && !l.startsWith("[") && !l.startsWith("<") && !l.startsWith("|"));
  return (line ?? "")
    .replace(/\[([^\]]*)\]\([^)]*\)/g, "$1")
    .replace(/[*_`]/g, "")
    .trim();
}

function decodeBase64(text: string): string {
  return new TextDecoder().decode(Uint8Array.from(atob(text), (c) => c.charCodeAt(0)));
}

const VERCEL_STATUS: Record<string, [word: string, status: BotStatus]> = {
  DEPLOYED: ["ready", "success"],
  FAILED: ["failed", "failure"],
  CANCELED: ["canceled", "neutral"],
};

/** Vercel keeps one comment up to date, with its deployments as base64 JSON in a hidden link definition. */
function readVercel(body: string): Reading | null {
  const data = body.match(/^\[vc\]: #[^:\s]*:(\S+)/m)?.[1];
  if (!data) return null;
  let projects: { name: string; nextCommitStatus?: string; previewUrl?: string; inspectorUrl?: string }[];
  try {
    projects = JSON.parse(decodeBase64(data)).projects ?? [];
  } catch {
    return null;
  }
  const active = projects.filter((p) => p.nextCommitStatus !== "SKIPPED");
  const skipped = projects.length - active.length;
  if (active.length === 0) {
    return { status: "neutral", text: skipped > 0 ? "All deployments skipped" : "No deployments" };
  }
  // The visible table has each project's last update; the hidden data has none.
  const updated = new Map<string, string>();
  for (const [, name, at] of body.matchAll(
    /^\|.*?\[([^\]]+)\]\(https:\/\/vercel\.com\/[^)]*\).*?<relative-time datetime="([^"]+)"/gm,
  )) {
    updated.set(name, at);
  }
  const named = active.length > 1;
  const statuses: BotStatus[] = [];
  const parts: string[] = [];
  const ready: string[] = [];
  const links: BotLink[] = [];
  const previews: Preview[] = [];
  for (const project of active) {
    const [word, status] = VERCEL_STATUS[project.nextCommitStatus ?? ""] ?? ["building", "pending"];
    statuses.push(status);
    if (status === "success") ready.push(project.name);
    else parts.push(`${project.name} ${word}`);
    const at = updated.get(project.name);
    const link = (label: string, url: string): BotLink => (at ? { label, url, at } : { label, url });
    const url = project.previewUrl
      ? /^https?:/.test(project.previewUrl)
        ? project.previewUrl
        : `https://${project.previewUrl}`
      : null;
    // A deployment still building shows Vercel's progress page, and then the deployment, in the Preview tab.
    if (url) {
      const deploymentId = deploymentIdFromInspectorUrl(project.inspectorUrl);
      const preview: Preview = { name: project.name, url };
      if (deploymentId) {
        preview.deploymentId = deploymentId;
        if (project.inspectorUrl) preview.inspectorUrl = project.inspectorUrl;
      }
      if (at) preview.deployedAt = at;
      if (deploymentId || at) preview.deploymentReady = status === "success";
      previews.push(preview);
    }
    if (status === "success" && url) {
      links.push(link(named ? project.name : "Preview", url));
    } else if (status === "failure" && project.inspectorUrl) {
      links.push(link(named ? `${project.name} logs` : "Build logs", project.inspectorUrl));
    }
  }
  if (ready.length === 1) parts.push(`${ready[0]} ready`);
  else if (ready.length === active.length) parts.push(`${ready.length} deployments ready`);
  else if (ready.length > 1) parts.push(`${ready.length} ready`);
  if (skipped > 0) parts.push(`${skipped} skipped`);
  return { status: worst(statuses), text: parts.join(" · "), links, previews };
}

/** Supabase reports on the preview database it makes for the branch, in status tables of emoji. */
function readSupabase(body: string): Reading | null {
  if (!/^\[supa\]:/m.test(body)) return null;
  if (/has been ignored/.test(body)) {
    if (/no changes detected/.test(body)) {
      return { status: "neutral", text: "Skipped: no changes to the supabase directory" };
    }
    if (/limit of concurrent preview branches/.test(body)) {
      return { status: "warning", text: "Skipped: preview branch limit reached" };
    }
    return { status: "neutral", text: "Skipped" };
  }
  const branch = body.match(/\[Preview Branch \(([^)]+)\)[^\]]*\]\((https?:\/\/[^)\s]+)\)/);
  if (!branch) return { status: "neutral", text: firstLine(body.replace(/^\[supa\]:.*$/m, "")) };

  const failed: string[] = [];
  const warned: string[] = [];
  let pending = false;
  for (const row of body.matchAll(/^\|\s*([^|]+?)\s*\|\s*([^|]*?)\s*\|/gm)) {
    const [, name, cell] = row;
    if (!cell || /^-+$/.test(cell) || cell === "Status") continue;
    if (cell.includes("❌")) failed.push(name);
    else if (cell.includes("⚠")) warned.push(name);
    else if (!cell.includes("✅")) pending = true;
  }
  const branchName = branch[1].trim();
  const links = [{ label: branchName || "Branch", url: branch[2] }];
  if (failed.length) return { status: "failure", text: `Preview branch failed: ${failed.join(", ")}`, links };
  if (pending) return { status: "pending", text: "Preview branch updating", links };
  if (warned.length) {
    return { status: "warning", text: `Preview branch has warnings: ${warned.join(", ")}`, links };
  }
  return { status: "success", text: "Preview branch ready", links };
}

/** TesterArmy keeps one comment up to date, with the run's verdict leading its results table. */
function readTesterArmy(body: string): Reading | null {
  if (!/<!-- ta:\S+ -->/.test(body)) return null;
  if (/run out of test runs/.test(body)) return { status: "warning", text: "Skipped: out of test runs this month" };
  const row = body.match(/^\|\s*([^|]*?)\s*\|\s*\[Open\]\((https:\/\/tester\.army\/[^)\s]+)\)/m);
  const links: BotLink[] = row ? [{ label: "Results", url: row[2] }] : [];
  const recording = body.match(/\]\((https:\/\/tester\.army\/api\/shared-runs\/[^)\s]+)\)/)?.[1];
  if (recording) links.push({ label: "Recording", url: recording });
  const verdict = row?.[1] ?? "";
  if (verdict.includes("⏭") || /skipped tests/.test(body)) {
    const reason = firstLine(body.match(/^### Why tests were skipped\n+([^\n]+)/m)?.[1] ?? "").replace(/\.$/, "");
    return { status: "neutral", text: reason ? `Skipped: ${reason}` : "Tests skipped", links };
  }
  if (verdict.includes("🚧")) return { status: "warning", text: "Blocked by the environment", links };
  const total = body.match(/^### Planned Steps \(\d+\/(\d+) completed\)/m)?.[1];
  if (verdict.includes("❌")) {
    const step = body.match(/^\*\*Step (\d+): (.+?)\*\*$/m);
    const text = step && total ? `Failed at step ${step[1]} of ${total}: ${step[2]}` : "Tests failed";
    return { status: "failure", text, links };
  }
  if (verdict.includes("✅")) {
    return { status: "success", text: total ? `Passed all ${total} steps` : "Tests passed", links };
  }
  return { status: "pending", text: "Tests running", links };
}

interface CodexReview {
  commit_sha?: string | null;
  status: string | null;
  has_any_findings: boolean | null;
  has_unresolved_findings: boolean | null;
}

function codexReview(label: string, review: CodexReview | undefined, open: number | null): Reading | null {
  if (!review?.status) return null;
  if (review.status === "completed") {
    if (review.has_unresolved_findings) {
      return { status: "warning", text: `${label}: ${open ? plural(open, "open finding") : "open findings"}` };
    }
    if (review.has_any_findings === true) return { status: "neutral", text: `${label}: findings resolved` };
    if (review.has_any_findings === false) return { status: "success", text: `${label}: no major issues` };
    return { status: "neutral", text: `${label}: completed` };
  }
  if (/fail|error/.test(review.status)) return { status: "failure", text: `${label} failed` };
  return { status: "pending", text: `${label} running` };
}

/** Codex only counts as green when every active review (code and security) responded affirmatively. */
function codexStatus(statuses: BotStatus[]): BotStatus {
  if (statuses.includes("failure")) return "failure";
  if (statuses.includes("pending")) return "pending";
  if (statuses.includes("warning")) return "warning";
  return statuses.length > 0 && statuses.every((s) => s === "success") ? "success" : "neutral";
}

/**
 * Codex keeps a summary comment with its state as hidden JSON, and posts a
 * receipt for each review. Its findings are review threads, listed with the
 * other conversations.
 */
function readCodex(body: string, { openCodexFindings }: { openCodexFindings: number }): Reading | null {
  const state = body.match(/<!-- codex-review-state:v1 (\{.*?\}) -->/)?.[1];
  if (state) {
    let parsed: { code_review?: CodexReview; security_review?: CodexReview };
    try {
      parsed = JSON.parse(state);
    } catch {
      return null;
    }
    const active = [parsed.code_review, parsed.security_review].filter(
      (r): r is CodexReview => Boolean(r?.status),
    );
    const readings = [
      codexReview("Code review", parsed.code_review, openCodexFindings),
      codexReview("Security review", parsed.security_review, null),
    ].filter((r): r is Reading => r !== null);
    if (readings.length === 0) {
      return { status: "neutral", text: "No reviews yet", authoritative: true, reviewedOids: [] };
    }
    const shas = active
      .map((r) => r.commit_sha)
      .filter((sha): sha is string => typeof sha === "string" && sha.length > 0);
    return {
      status: codexStatus(readings.map((r) => r.status)),
      text: readings.map((r) => r.text).join(" · "),
      authoritative: true,
      reviewedOids: shas.length === active.length ? shas : [],
    };
  }
  if (!body.includes("codex-review-receipt")) return null;
  // Individual review receipts stay in the timeline; only the live summary comment above is replaced by UI.
  if (/Didn't find any major issues/.test(body)) {
    return { status: "success", text: "Code review: no major issues", handled: false };
  }
  if (openCodexFindings > 0) {
    return { status: "warning", text: `Code review: ${plural(openCodexFindings, "open finding")}`, handled: false };
  }
  return { status: "neutral", text: "Code review: findings resolved", handled: false };
}

const BOTS: Bot[] = [
  { login: "vercel", name: "Vercel", read: readVercel },
  { login: "supabase", name: "Supabase", read: readSupabase },
  { login: "testerarmy", name: "TesterArmy", read: readTesterArmy },
  { login: CODEX_LOGIN, name: "Codex", read: readCodex },
];

/** True for the services whose activity is summarized rather than listed. */
export const isSummarizedBot = (login: string) => BOTS.some((bot) => bot.login === login);

/** Friendly name for a known service login (for example, `Codex` for `chatgpt-codex-connector`). */
export const botDisplayName = (login: string): string | null => BOTS.find((bot) => bot.login === login)?.name ?? null;

/**
 * Sorts out the status reports of known services from the people's comments
 * and reviews, keeping one summary per service: its most telling post.
 * `handled` contains only IDs of special status comments replaced by dedicated UI.
 */
export function summarizeBots(
  posts: BotPost[],
  openCodexFindings: number,
): { bots: BotSummary[]; handled: Set<string>; previews: Preview[] } {
  const handled = new Set<string>();
  const best = new Map<Bot, { reading: Reading; post: BotPost }>();
  for (const post of posts) {
    const bot = BOTS.find((b) => b.login === post.login);
    const reading = bot?.read(post.body, { openCodexFindings });
    if (!bot || !reading) continue;
    if (reading.handled !== false) handled.add(post.id);
    const current = best.get(bot);
    const rank = (r: Reading) => (r.authoritative ? 1 : 0);
    const outranks =
      !current ||
      rank(reading) > rank(current.reading) ||
      (rank(reading) === rank(current.reading) && post.at > current.post.at);
    if (outranks) best.set(bot, { reading, post });
  }
  const bots = BOTS.flatMap((bot) => {
    const found = best.get(bot);
    if (!found) return [];
    const { reading, post } = found;
    const reviewedOids = reading.reviewedOids ?? (post.commitOid ? [post.commitOid] : []);
    return [
      {
        id: post.id,
        name: bot.name,
        avatarUrl: post.avatarUrl,
        status: reading.status,
        text: reading.text,
        links: reading.links ?? [],
        url: post.url,
        at: post.at,
        reviewedOids,
      },
    ];
  });
  const previews = BOTS.flatMap((bot) => best.get(bot)?.reading.previews ?? []);
  return { bots, handled, previews };
}
