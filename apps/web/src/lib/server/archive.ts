import "server-only";

import { createHash } from "node:crypto";
import { gunzipSync } from "node:zlib";

import { GitHubError, restRaw } from "@/lib/github/client";
import { isBinary } from "@/lib/github/pull";
import type { SearchableFile } from "@/lib/search";

/** Repositories bigger than this, compressed, are not downloaded for searching. */
const MAX_ARCHIVE_BYTES = 200 * 1024 * 1024;
/** Larger files are almost always generated or vendored, and are not searched. */
const MAX_FILE_BYTES = 1024 * 1024;
const CACHED_ARCHIVES = 3;

const decoder = new TextDecoder("utf-8");

function field(bytes: Uint8Array, start: number, length: number): string {
  const slice = bytes.subarray(start, start + length);
  const end = slice.indexOf(0);
  return decoder.decode(end === -1 ? slice : slice.subarray(0, end));
}

function octal(bytes: Uint8Array, start: number, length: number): number {
  const text = field(bytes, start, length).trim();
  return text === "" ? 0 : parseInt(text, 8);
}

/** Reads the `path` record of a pax extended header, whose lengths count bytes. */
function paxPath(data: Uint8Array): string | null {
  let at = 0;
  while (at < data.length) {
    const space = data.indexOf(0x20, at);
    if (space === -1) break;
    const length = parseInt(decoder.decode(data.subarray(at, space)), 10);
    if (!(length > 0)) break;
    const record = decoder.decode(data.subarray(space + 1, at + length - 1));
    if (record.startsWith("path=")) return record.slice("path=".length);
    at += length;
  }
  return null;
}

/**
 * Lists the regular files in a tar archive. GitHub's archives put everything
 * under one top-level directory, which is removed from each path.
 */
export function readTar(tar: Uint8Array): { path: string; data: Uint8Array }[] {
  const files: { path: string; data: Uint8Array }[] = [];
  let offset = 0;
  let longPath: string | null = null;
  while (offset + 512 <= tar.length) {
    const header = tar.subarray(offset, offset + 512);
    if (header[0] === 0) break;
    const size = octal(header, 124, 12);
    const type = header[156] === 0 ? "0" : String.fromCharCode(header[156]);
    const data = tar.subarray(offset + 512, offset + 512 + size);
    offset += 512 + Math.ceil(size / 512) * 512;

    if (type === "x") {
      longPath = paxPath(data);
      continue;
    }
    if (type === "L") {
      longPath = field(data, 0, data.length);
      continue;
    }
    if (type === "g") continue;

    const ustar = field(header, 257, 6) === "ustar";
    const name = field(header, 0, 100);
    const prefix = ustar ? field(header, 345, 155) : "";
    const full = longPath ?? (prefix ? `${prefix}/${name}` : name);
    longPath = null;
    if (type !== "0" && type !== "7") continue;

    const path = full.slice(full.indexOf("/") + 1);
    if (path !== "") files.push({ path, data });
  }
  return files;
}

async function download(
  token: string,
  repo: { owner: string; repo: string },
  sha: string,
): Promise<SearchableFile[]> {
  let res: Response;
  try {
    res = await restRaw(token, `/repos/${repo.owner}/${repo.repo}/tarball/${sha}`);
  } catch (error) {
    if (error instanceof GitHubError && error.status === 404) {
      throw new GitHubError("This commit's files could not be downloaded", 404);
    }
    throw error;
  }
  if (Number(res.headers.get("content-length") ?? 0) > MAX_ARCHIVE_BYTES) {
    throw new GitHubError("This repository is too large to search", 413);
  }
  const compressed = new Uint8Array(await res.arrayBuffer());
  if (compressed.byteLength > MAX_ARCHIVE_BYTES) {
    throw new GitHubError("This repository is too large to search", 413);
  }

  const files = readTar(gunzipSync(compressed)).map(({ path, data }) => ({
    path,
    text: data.byteLength > MAX_FILE_BYTES || isBinary(data) ? null : decoder.decode(data),
  }));
  return files.sort((a, b) => (a.path < b.path ? -1 : a.path > b.path ? 1 : 0));
}

// Keyed by token as well, so one user's download is never served to another
// who may not be able to read the repository.
const archives = new Map<string, Promise<SearchableFile[]>>();

/** The repository's files at a commit, sorted by path. Kept for a few commits at a time. */
export function loadArchive(
  token: string,
  repo: { owner: string; repo: string },
  sha: string,
): Promise<SearchableFile[]> {
  const who = createHash("sha256").update(token).digest("hex").slice(0, 16);
  const key = `${who}:${repo.owner}/${repo.repo}@${sha}`;
  const known = archives.get(key);
  if (known) {
    archives.delete(key);
    archives.set(key, known);
    return known;
  }
  const loading = download(token, repo, sha);
  archives.set(key, loading);
  loading.catch(() => {
    if (archives.get(key) === loading) archives.delete(key);
  });
  if (archives.size > CACHED_ARCHIVES) archives.delete(archives.keys().next().value!);
  return loading;
}
