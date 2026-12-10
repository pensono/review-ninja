import { GitHubError, restRaw } from "@/lib/github/client";
import {
  candidateRepoImageSplits,
  contentTypeForImagePath,
  isCommitSha,
  isSafeRepoPath,
  isValidGitHubName,
} from "@/lib/github/repo-image";
import { authorized, errorResponse } from "@/lib/server/http";

const MAX_BYTES = 15 * 1024 * 1024;

function encodeRepoPath(path: string): string {
  return path.split("/").map(encodeURIComponent).join("/");
}

/**
 * Proxies raw image bytes from a GitHub repository using the signed-in viewer's token so
 * private repo blob/raw images embedded in PR descriptions and comments load cleanly.
 */
export async function GET(request: Request) {
  const url = new URL(request.url);
  const owner = url.searchParams.get("owner") ?? "";
  const repo = url.searchParams.get("repo") ?? "";
  const ref = url.searchParams.get("ref") ?? "";
  const path = url.searchParams.get("path") ?? "";

  if (!isValidGitHubName(owner) || !isValidGitHubName(repo) || !ref || ref.includes("..") || !isSafeRepoPath(path)) {
    return errorResponse("Invalid repository image parameters", 400);
  }

  const contentType = contentTypeForImagePath(path);
  if (!contentType) {
    return errorResponse("Unsupported image type", 400);
  }

  return authorized(request, async (token) => {
    const splits = candidateRepoImageSplits(ref, path);
    let upstream: Response | null = null;
    let lastError: unknown = null;

    for (let i = 0; i < splits.length; i++) {
      const split = splits[i];
      const apiPath = `/repos/${encodeURIComponent(owner)}/${encodeURIComponent(repo)}/contents/${encodeRepoPath(split.path)}?ref=${encodeURIComponent(split.ref)}`;
      try {
        upstream = await restRaw(token, apiPath, { accept: "application/vnd.github.raw+json" });
        break;
      } catch (error) {
        if (error instanceof GitHubError && error.status === 404 && i + 1 < splits.length) {
          lastError = error;
          continue;
        }
        throw error;
      }
    }

    if (!upstream) {
      throw lastError ?? new GitHubError("Not found", 404);
    }

    const upstreamType = (upstream.headers.get("content-type") ?? "").toLowerCase();
    // Submodules and directories return JSON metadata rather than raw file bytes.
    if (upstreamType.includes("application/json")) {
      return errorResponse("Path is not a file", 404);
    }

    const declaredLength = Number(upstream.headers.get("content-length") ?? "0");
    if (Number.isFinite(declaredLength) && declaredLength > MAX_BYTES) {
      return errorResponse("Image exceeds 15 MB limit", 413);
    }

    const bytes = await upstream.arrayBuffer();
    if (bytes.byteLength === 0) {
      return errorResponse("Empty image response", 502);
    }
    if (bytes.byteLength > MAX_BYTES) {
      return errorResponse("Image exceeds 15 MB limit", 413);
    }

    const cacheControl = isCommitSha(ref)
      ? "private, max-age=31536000, immutable"
      : "private, max-age=300";

    return new Response(bytes, {
      status: 200,
      headers: {
        "Content-Type": contentType,
        "Content-Length": String(bytes.byteLength),
        "Cache-Control": cacheControl,
        "X-Content-Type-Options": "nosniff",
        "Content-Security-Policy": "default-src 'none'; sandbox",
      },
    });
  });
}
