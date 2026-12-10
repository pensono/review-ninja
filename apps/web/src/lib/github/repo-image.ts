export interface GitHubRepoImageUrl {
  owner: string;
  repo: string;
  ref: string;
  path: string;
  isRawHost: boolean;
}

const GITHUB_NAME = /^[A-Za-z0-9._-]+$/;
const COMMIT_SHA = /^[0-9a-f]{40}$/i;

const IMAGE_MIME_BY_EXT: Record<string, string> = {
  png: "image/png",
  jpg: "image/jpeg",
  jpeg: "image/jpeg",
  webp: "image/webp",
  gif: "image/gif",
  avif: "image/avif",
  bmp: "image/bmp",
  tif: "image/tiff",
  tiff: "image/tiff",
  ico: "image/x-icon",
  svg: "image/svg+xml; charset=utf-8",
};

export function isValidGitHubName(value: string): boolean {
  return value.length > 0 && value !== "." && value !== ".." && GITHUB_NAME.test(value);
}

export function isCommitSha(ref: string): boolean {
  return COMMIT_SHA.test(ref);
}

/** Returns the safe image MIME type for a repository path, or null if it is not a supported image extension. */
export function contentTypeForImagePath(path: string): string | null {
  const base = path.split("/").pop() ?? "";
  const dot = base.lastIndexOf(".");
  if (dot <= 0 || dot === base.length - 1) return null;
  const ext = base.slice(dot + 1).toLowerCase();
  return IMAGE_MIME_BY_EXT[ext] ?? null;
}

/** Validates a decoded repository relative path (no empty segments or `.` / `..` traversal). */
export function isSafeRepoPath(path: string): boolean {
  if (!path || path.startsWith("/") || path.endsWith("/")) return false;
  const segments = path.split("/");
  return segments.every((seg) => seg.length > 0 && seg !== "." && seg !== "..");
}

/**
 * Parses GitHub repository file URLs that fail unauthenticated on private repos:
 * - `https://github.com/<owner>/<repo>/blob/<ref>/<path...>` (with or without `?raw=true`)
 * - `https://github.com/<owner>/<repo>/raw/<ref>/<path...>`
 * - `https://raw.githubusercontent.com/<owner>/<repo>/<ref>/<path...>` (without `?token=`)
 */
export function parseGitHubRepoImageUrl(raw: string): GitHubRepoImageUrl | null {
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    return null;
  }

  if (url.protocol !== "https:" && url.protocol !== "http:") return null;

  const host = url.hostname.toLowerCase();
  let isRawHost: boolean;
  if (host === "github.com" || host === "www.github.com") {
    isRawHost = false;
  } else if (host === "raw.githubusercontent.com") {
    isRawHost = true;
  } else {
    return null;
  }

  if (isRawHost) {
    for (const [key, value] of url.searchParams) {
      if (key.toLowerCase() === "token" && value.length > 0) return null;
    }
  }

  const rawSegments = url.pathname.split("/").filter(Boolean);
  const segments: string[] = [];
  for (const seg of rawSegments) {
    let decoded: string;
    try {
      decoded = decodeURIComponent(seg);
    } catch {
      return null;
    }
    if (!decoded) return null;
    segments.push(decoded);
  }

  let owner: string;
  let repo: string;
  let restStart: number;

  if (isRawHost) {
    if (segments.length < 4) return null;
    [owner, repo] = segments;
    restStart = 2;
  } else {
    if (segments.length < 5) return null;
    const kind = segments[2];
    if (kind !== "blob" && kind !== "raw") return null;
    [owner, repo] = segments;
    restStart = 3;
  }

  if (!isValidGitHubName(owner) || !isValidGitHubName(repo)) return null;

  const rest = segments.slice(restStart);
  let ref: string;
  let pathSegments: string[];

  if (rest.length >= 4 && rest[0] === "refs" && (rest[1] === "heads" || rest[1] === "tags")) {
    ref = `${rest[0]}/${rest[1]}/${rest[2]}`;
    pathSegments = rest.slice(3);
  } else if (rest.length >= 2) {
    ref = rest[0];
    pathSegments = rest.slice(1);
  } else {
    return null;
  }

  if (!ref || ref.includes("..") || pathSegments.length === 0) return null;
  const path = pathSegments.join("/");
  if (!isSafeRepoPath(path)) return null;

  return { owner, repo, ref, path, isRawHost };
}

/**
 * Generates candidate `(ref, path)` splits to resolve branches containing `/` (e.g. `feat/foo/docs/a.png`).
 */
export function candidateRepoImageSplits(
  ref: string,
  path: string,
  maxExtraSplits = 3,
): Array<{ ref: string; path: string }> {
  const splits: Array<{ ref: string; path: string }> = [{ ref, path }];
  if (isCommitSha(ref) || maxExtraSplits <= 0) return splits;

  const segments = path.split("/");
  if (segments.length <= 1) return splits;

  const extra = Math.min(maxExtraSplits, segments.length - 1);
  let currentRef = ref;
  for (let i = 0; i < extra; i++) {
    currentRef = `${currentRef}/${segments[i]}`;
    splits.push({ ref: currentRef, path: segments.slice(i + 1).join("/") });
  }
  return splits;
}

/**
 * Rewrites a GitHub repo image URL to our authenticated `/api/github/raw` proxy when it points to an image file.
 * Returns null for non-matching URLs or non-image paths.
 */
export function rewriteGitHubImageUrl(raw: string): string | null {
  const parsed = parseGitHubRepoImageUrl(raw);
  if (!parsed) return null;
  if (!contentTypeForImagePath(parsed.path)) return null;
  const params = new URLSearchParams({
    owner: parsed.owner,
    repo: parsed.repo,
    ref: parsed.ref,
    path: parsed.path,
  });
  return `/api/github/raw?${params.toString()}`;
}
