import type { FileStatus, PullCommit, ViewedState } from "@/lib/github/types";

/** A line of `git status --porcelain=v1 -z`: a path and how it differs in the index and in the working tree. */
export interface StatusEntry {
  path: string;
  /** Git's letter for the index compared with HEAD; a space when they agree. */
  index: string;
  /** Git's letter for the working tree compared with the index; `?` for an untracked file. */
  worktree: string;
}

export function parseStatus(output: string): StatusEntry[] {
  const parts = output.split("\0");
  const entries: StatusEntry[] = [];
  for (let i = 0; i < parts.length; i++) {
    const part = parts[i];
    if (part.length < 4) continue;
    const index = part[0];
    entries.push({ path: part.slice(3), index, worktree: part[1] });
    // A rename or copy in the index is followed by the path it came from.
    if (index === "R" || index === "C") i++;
  }
  return entries;
}

export function isStaged(entry: StatusEntry): boolean {
  return entry.index !== " " && entry.index !== "?" && entry.index !== "!";
}

export function isUnstaged(entry: StatusEntry): boolean {
  return entry.worktree !== " " && entry.worktree !== "!";
}

/** How much of a file is staged, as the file tree's viewed mark shows it. */
export function stagedState(entry: StatusEntry | undefined): ViewedState {
  if (!entry || !isUnstaged(entry)) return "VIEWED";
  return isStaged(entry) ? "DISMISSED" : "UNVIEWED";
}

export interface NumstatEntry {
  path: string;
  previousPath: string | null;
  additions: number;
  deletions: number;
}

/** Parses `git diff --numstat -z`, where a rename's two paths follow its counts as fields of their own. */
export function parseNumstat(output: string): NumstatEntry[] {
  const parts = output.split("\0");
  const entries: NumstatEntry[] = [];
  for (let i = 0; i < parts.length; i++) {
    const part = parts[i];
    const first = part.indexOf("\t");
    const second = part.indexOf("\t", first + 1);
    if (first === -1 || second === -1) continue;
    const count = (text: string) => (text === "-" ? 0 : Number(text) || 0);
    const additions = count(part.slice(0, first));
    const deletions = count(part.slice(first + 1, second));
    const path = part.slice(second + 1);
    if (path) {
      entries.push({ path, previousPath: null, additions, deletions });
    } else {
      entries.push({ path: parts[i + 2] ?? "", previousPath: parts[i + 1] ?? null, additions, deletions });
      i += 2;
    }
  }
  return entries;
}

export interface PatchSection {
  status: FileStatus;
  /** The hunks, from the first `@@`, as GitHub gives them; null for binary files and changes of mode alone. */
  patch: string | null;
}

/** Splits `git diff` output into its files, in the order git lists them. */
export function splitPatch(output: string): PatchSection[] {
  const sections: PatchSection[] = [];
  let header: string[] = [];
  let hunks: string[] | null = null;
  const finish = () => {
    let status: FileStatus = "modified";
    if (header.some((line) => line.startsWith("new file mode"))) status = "added";
    else if (header.some((line) => line.startsWith("deleted file mode"))) status = "removed";
    else if (header.some((line) => line.startsWith("rename from"))) status = "renamed";
    else if (header.some((line) => line.startsWith("copy from"))) status = "copied";
    // Combined diffs, of files with conflicts, have hunks of a kind the diff view does not read.
    const combined = header[0]?.startsWith("diff --cc") || header[0]?.startsWith("diff --combined");
    sections.push({ status, patch: hunks && !combined ? hunks.join("\n") : null });
  };
  for (const line of output.split("\n")) {
    if (line.startsWith("diff --git ") || line.startsWith("diff --cc ") || line.startsWith("diff --combined ")) {
      if (header.length > 0) finish();
      header = [line];
      hunks = null;
    } else if (hunks) {
      hunks.push(line);
    } else if (line.startsWith("@@")) {
      hunks = [line];
    } else if (header.length > 0) {
      header.push(line);
    }
  }
  if (header.length > 0) finish();
  // The output ends with a newline, which is not a line of the last hunk.
  for (const section of sections) {
    if (section.patch?.endsWith("\n")) section.patch = section.patch.slice(0, -1);
  }
  return sections;
}

/** The format `parseLog` reads: each commit's fields split by NUL, and the commits by a record separator. */
export const LOG_FORMAT = "--format=%H%x00%P%x00%s%x00%an%x00%aI%x1e";

/** Parses `git log` in `LOG_FORMAT`, newest first as git lists them, into commits oldest first. */
export function parseLog(output: string): PullCommit[] {
  const commits: PullCommit[] = [];
  for (const record of output.split("\x1e")) {
    const [oid, parents, headline, author, at] = record.replace(/^\n/, "").split("\0");
    if (!oid || at === undefined) continue;
    commits.push({
      oid,
      shortOid: oid.slice(0, 7),
      headline,
      url: "",
      at,
      author: author ? { login: author, avatarUrl: null } : null,
      parentOid: parents.split(" ")[0] || null,
    });
  }
  return commits.reverse();
}

/** The GitHub repository a remote's URL names, as "owner/repo" in lower case; null for any other host. */
export function githubRepoOf(url: string): string | null {
  const match = /github\.com[:/]([^/\s]+)\/([^/\s]+?)(?:\.git)?\/?$/i.exec(url.trim());
  return match ? `${match[1]}/${match[2]}`.toLowerCase() : null;
}

/** Git's own heuristic: a NUL byte in the first 8000 bytes means binary. */
export function isBinary(bytes: Uint8Array): boolean {
  const end = Math.min(bytes.length, 8000);
  for (let i = 0; i < end; i++) if (bytes[i] === 0) return true;
  return false;
}

export function countLines(text: string): number {
  if (text === "") return 0;
  let count = 1;
  for (let i = 0; i < text.length; i++) if (text.charCodeAt(i) === 10) count++;
  return text.endsWith("\n") ? count - 1 : count;
}

/** A path relative to the checkout that stays inside it. Pathspec magic is turned off where paths are used. */
export function isSafePath(path: string): boolean {
  if (!path || path.includes("\0") || path.startsWith("/") || /^[A-Za-z]:/.test(path)) return false;
  return !path.split(/[\\/]/).some((part) => part === "..");
}
