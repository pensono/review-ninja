import type { BotLink, BotProject, BotStatus, BotSummary, Preview } from "./types";
import { commitOidMatches } from "../review";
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
  projects?: BotProject[];
  previews?: Preview[];
  /** Outranks the same service's other posts, however recent they are. */
  authoritative?: boolean;
  /** True only when dedicated UI replaces this specific comment in the timeline. Defaults to true. */
  handled?: boolean;
  /** Explicit commit SHAs parsed from the post body; undefined falls back to `BotPost.commitOid`. */
  reviewedOids?: string[];
}

interface BotContext {
  openCodexFindings: number;
  openGreptileFindings: number;
  greptileApproved: boolean;
  greptileThumbsUp: boolean;
  cleanCodeOid?: string;
}

interface Bot {
  login: string;
  name: string;
  /** Null for posts that aren't status reports, which are shown as written. */
  read: (body: string, context: BotContext) => Reading | null;
}

export const CODEX_LOGIN = "chatgpt-codex-connector";
export const GREPTILE_LOGIN = "greptile-apps";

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

/** Maps a Vercel deployment inspector URL (`https://vercel.com/<team>/<project>/<id>`) to its logs page (`.../logs`). */
function vercelDeploymentLogsUrl(raw: string | undefined): string | undefined {
  if (!raw) return undefined;
  try {
    const parsed = new URL(raw);
    const host = parsed.hostname.toLowerCase();
    if (host === "vercel.com" || host === "www.vercel.com") {
      const segments = parsed.pathname.split("/").filter(Boolean);
      if (segments.length === 3) {
        parsed.pathname = `/${segments.join("/")}/logs`;
        return parsed.toString();
      }
    }
    return raw;
  } catch {
    return raw;
  }
}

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
  const botProjects: BotProject[] = [];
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
    const rawInspectorUrl = project.inspectorUrl || undefined;
    const logsUrl = vercelDeploymentLogsUrl(rawInspectorUrl);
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
    const botProject: BotProject = { name: project.name, status };
    if (url) botProject.deploymentUrl = url;
    if (logsUrl) botProject.logsUrl = logsUrl;
    if (at) botProject.at = at;
    botProjects.push(botProject);
    if (status === "success" && url) {
      links.push(link(named ? project.name : "Preview", url));
    } else if (status === "failure" && rawInspectorUrl) {
      links.push(link(named ? `${project.name} logs` : "Build logs", rawInspectorUrl));
    }
  }
  if (ready.length === 1) parts.push(`${ready[0]} ready`);
  else if (ready.length === active.length) parts.push(`${ready.length} deployments ready`);
  else if (ready.length > 1) parts.push(`${ready.length} ready`);
  if (skipped > 0) parts.push(`${skipped} skipped`);
  return { status: worst(statuses), text: parts.join(" · "), links, projects: botProjects, previews };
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

/** Clean reviews often arrive as issue comments, without GitHub's review commit field. */
function reviewedOid(post: BotPost): string | undefined {
  if (post.commitOid) return post.commitOid;
  if (post.login !== CODEX_LOGIN || !post.body.includes("codex-review-receipt")) return;
  return post.body.match(/^\*\*Reviewed commit:\*\*[ \t]*`([a-f0-9]{7,40})`/im)?.[1];
}

function latestCleanCodeOid(posts: BotPost[]): string | undefined {
  let latest: BotPost | undefined;
  for (const post of posts) {
    if (post.login !== CODEX_LOGIN || !post.body.includes("codex-review-receipt")) continue;
    if (!latest || post.at > latest.at) latest = post;
  }
  if (latest?.body.includes("Codex Review: Didn't find any major issues")) return reviewedOid(latest);
}

function codexReview(
  label: string,
  review: CodexReview | undefined,
  open: number | null,
  cleanCodeOid?: string,
): Reading | null {
  if (!review?.status) return null;
  if (review.status === "completed") {
    if (review.has_unresolved_findings) {
      return { status: "warning", text: `${label}: ${open ? plural(open, "open finding") : "open findings"}` };
    }
    // The summary can retain earlier findings even after a clean re-review of this commit.
    const cleanRereview =
      open === 0 &&
      review.has_any_findings === true &&
      review.has_unresolved_findings === false &&
      typeof review.commit_sha === "string" &&
      commitOidMatches(review.commit_sha, cleanCodeOid);
    if (review.has_any_findings === false || cleanRereview) {
      return { status: "success", text: `${label}: no major issues` };
    }
    if (review.has_any_findings === true) return { status: "neutral", text: `${label}: findings resolved` };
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
function readCodex(body: string, { openCodexFindings, cleanCodeOid }: BotContext): Reading | null {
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
      codexReview("Code review", parsed.code_review, openCodexFindings, cleanCodeOid),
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
  if (openCodexFindings > 0) {
    return { status: "warning", text: `Code review: ${plural(openCodexFindings, "open finding")}`, handled: false };
  }
  if (/Didn't find any major issues/.test(body)) {
    return { status: "success", text: "Code review: no major issues", handled: false };
  }
  return { status: "neutral", text: "Code review: findings resolved", handled: false };
}

/**
 * Greptile keeps one summary comment up to date with a confidence score, last reviewed commit,
 * and optionally reacts with 👍 on the pull request.
 */
function readGreptile(
  body: string,
  { openGreptileFindings, greptileApproved, greptileThumbsUp }: BotContext,
): Reading | null {
  let scorePair: { score: number; outOf: number } | null = null;
  const headingMatch = body.match(/Confidence Score:\s*(\d+)\s*\/\s*(\d+)/i);
  if (headingMatch) {
    const score = Number.parseInt(headingMatch[1], 10);
    const outOf = Number.parseInt(headingMatch[2], 10);
    if (outOf > 0) scorePair = { score, outOf };
  } else {
    const commentMatch = body.match(/<!--\s*greptile_confidence_score:(\d+)\s*-->/i);
    if (commentMatch) {
      scorePair = { score: Number.parseInt(commentMatch[1], 10), outOf: 5 };
    }
  }
  const isSummary = body.includes("<!-- greptile_summary -->") || scorePair !== null;
  if (!isSummary) return null;

  const commitSha = body.match(/Last reviewed commit:.*?\/commit\/([a-f0-9]{7,40})/i)?.[1];
  const links: BotLink[] = [];
  const linkMatch = body.match(/<a\s+href="(https:\/\/app\.greptile\.com\/[^"]+)"[^>]*>[\s\S]*?View in Greptile/i);
  if (linkMatch) {
    links.push({ label: "View in Greptile", url: linkMatch[1].replace(/&amp;/g, "&") });
  }

  let status: BotStatus;
  if (openGreptileFindings > 0) {
    status = "warning";
  } else if (greptileApproved) {
    status = "success";
  } else if (scorePair) {
    if (scorePair.score <= 1) status = "failure";
    else if (scorePair.score <= 3) status = "warning";
    else status = "neutral";
  } else {
    status = "neutral";
  }

  const parts: string[] = [];
  const thumbsPrefix = status === "neutral" && greptileThumbsUp ? "👍 " : "";
  if (scorePair) {
    parts.push(`${thumbsPrefix}${scorePair.score}/${scorePair.outOf} Confidence`);
  } else if (thumbsPrefix) {
    parts.push("👍 Reviewed");
  } else {
    parts.push("Reviewed");
  }
  if (openGreptileFindings > 0) {
    parts.push(plural(openGreptileFindings, "open finding"));
  }

  return {
    status,
    text: parts.join(" · "),
    links,
    authoritative: true,
    handled: false,
    ...(commitSha ? { reviewedOids: [commitSha] } : {}),
  };
}

const BOTS: Bot[] = [
  { login: "vercel", name: "Vercel", read: readVercel },
  { login: "supabase", name: "Supabase", read: readSupabase },
  { login: "testerarmy", name: "TesterArmy", read: readTesterArmy },
  { login: CODEX_LOGIN, name: "Codex", read: readCodex },
  { login: GREPTILE_LOGIN, name: "Greptile", read: readGreptile },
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
  options?: { openGreptileFindings?: number; greptileApproved?: boolean; greptileThumbsUp?: boolean },
): { bots: BotSummary[]; handled: Set<string>; previews: Preview[] } {
  const openGreptileFindings = options?.openGreptileFindings ?? 0;
  const greptileApproved = options?.greptileApproved ?? false;
  const greptileThumbsUp = options?.greptileThumbsUp ?? false;
  const handled = new Set<string>();
  const best = new Map<Bot, { reading: Reading; post: BotPost }>();
  const context: BotContext = {
    openCodexFindings,
    openGreptileFindings,
    greptileApproved,
    greptileThumbsUp,
    cleanCodeOid: latestCleanCodeOid(posts),
  };
  for (const post of posts) {
    const bot = BOTS.find((b) => b.login === post.login);
    const reading = bot?.read(post.body, context);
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
  const bots: BotSummary[] = BOTS.flatMap<BotSummary>((bot) => {
    const found = best.get(bot);
    if (found) {
      const { reading, post } = found;
      const oid = reviewedOid(post);
      const reviewedOids = reading.reviewedOids ?? (oid ? [oid] : []);
      return [
        {
          id: post.id,
          name: bot.name,
          avatarUrl: post.avatarUrl,
          status: reading.status,
          text: reading.text,
          links: reading.links ?? [],
          ...(reading.projects?.length ? { projects: reading.projects } : {}),
          url: post.url,
          at: post.at,
          reviewedOids,
        },
      ];
    }
    if (bot.login === GREPTILE_LOGIN && (greptileApproved || greptileThumbsUp)) {
      const status: BotStatus = openGreptileFindings > 0 ? "warning" : greptileApproved ? "success" : "neutral";
      const base = greptileApproved ? "Approved" : "👍";
      return [
        {
          id: "greptile-thumbs-up",
          name: bot.name,
          avatarUrl: `https://github.com/apps/${GREPTILE_LOGIN}.png?size=64`,
          status,
          text: openGreptileFindings > 0 ? `${base} · ${plural(openGreptileFindings, "open finding")}` : base,
          links: [],
          url: null,
          at: "",
          reviewedOids: [],
        },
      ];
    }
    return [];
  });
  const previews = BOTS.flatMap((bot) => best.get(bot)?.reading.previews ?? []);
  return { bots, handled, previews };
}
