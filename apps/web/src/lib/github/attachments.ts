import {
  MAX_IMAGE_BYTES,
  SUPPORTED_IMAGE_MIMES,
  buildAttachmentUploadUrl,
  detectImageMime,
} from "@/lib/attachments";
import { encodePath, GitHubError, rest } from "@/lib/github/client";
import type { PullRef } from "@/lib/github/types";

const DEFAULT_UPLOADS = "https://uploads.github.com";

function uploadsBase(): string {
  const configured = process.env.GITHUB_UPLOADS_URL?.trim();
  return configured ? configured.replace(/\/+$/, "") : DEFAULT_UPLOADS;
}

const repoIdCache = new Map<string, number>();

async function resolveRepositoryId(token: string, owner: string, repo: string): Promise<number> {
  const key = `${owner}/${repo}`.toLowerCase();
  const cached = repoIdCache.get(key);
  if (cached !== undefined) return cached;
  const info = await rest<{ id: number }>(token, `/repos/${encodePath(owner)}/${encodePath(repo)}`);
  repoIdCache.set(key, info.id);
  return info.id;
}

/** Uploads a binary image attachment to GitHub for embedding in PR/review comments. */
export async function uploadAttachment(
  token: string,
  ref: Pick<PullRef, "owner" | "repo">,
  input: { filename: string; contentType?: string; data: Uint8Array },
): Promise<{ url: string }> {
  const { data } = input;
  if (data.byteLength === 0) {
    throw new GitHubError("The image file is empty.", 400);
  }
  if (data.byteLength > MAX_IMAGE_BYTES) {
    throw new GitHubError("Image exceeds GitHub's 10 MB limit.", 413);
  }

  const leaf = input.filename.split(/[\\/]/).pop()?.trim() || "screenshot.png";
  const detected = detectImageMime(data, leaf);
  const declared = input.contentType?.toLowerCase().trim();
  const contentType = detected ?? (declared && SUPPORTED_IMAGE_MIMES.has(declared) ? declared : null);
  if (!contentType || !SUPPORTED_IMAGE_MIMES.has(contentType)) {
    throw new GitHubError("Unsupported image format. Use PNG, JPEG, GIF, WebP, or SVG.", 422);
  }

  const repositoryId = await resolveRepositoryId(token, ref.owner, ref.repo);
  const url = buildAttachmentUploadUrl(uploadsBase(), leaf, contentType, repositoryId);

  const res = await fetch(url, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${token}`,
      Accept: "application/json",
      "Content-Type": contentType,
      "User-Agent": "review-ninja",
    },
    body: Buffer.from(data),
    cache: "no-store",
  });

  if (!res.ok) {
    let message = res.statusText || `GitHub responded with ${res.status}`;
    try {
      const body = (await res.json()) as { message?: string };
      if (body.message) message = body.message;
    } catch {
      // Non-JSON error body
    }
    if (res.status === 404) {
      throw new GitHubError(
        `Uploading images requires write access to ${ref.owner}/${ref.repo} and a user GitHub token.`,
        404,
      );
    }
    if (res.status === 413) {
      throw new GitHubError("Image exceeds GitHub's 10 MB limit.", 413);
    }
    throw new GitHubError(message, res.status);
  }

  const body = (await res.json()) as { url?: string };
  if (!body.url) {
    throw new GitHubError("GitHub did not return an attachment URL.", 502);
  }
  return { url: body.url };
}
