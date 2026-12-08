import type { DiffSide, PullRef } from "@/lib/github/types";

export type CursorChatTarget =
  | { type: "file" }
  | { type: "lines"; start: number; end: number; side: DiffSide; lines: readonly string[] };

export type CursorChatDelivery = "started" | "steered" | "queued";

export interface FormatCursorMessageInput {
  path: string;
  target: CursorChatTarget;
  reply: string;
  pull?: PullRef | null;
}

function formatHeader({ path, target, pull }: Omit<FormatCursorMessageInput, "reply">): string {
  let location = path;
  let sideNote = "";
  if (target.type === "lines") {
    location = target.start !== target.end ? `${path}:${target.start}-${target.end}` : `${path}:${target.end}`;
    if (target.side === "LEFT") sideNote = " (removed)";
  }
  const pullNote = pull ? ` on ${pull.owner}/${pull.repo}#${pull.number}` : "";
  return `In \`${location}\`${sideNote}${pullNote}:`;
}

function fenced(code: string): string {
  let longest = 0;
  let run = 0;
  for (const ch of code) {
    if (ch === "`") {
      run += 1;
      if (run > longest) longest = run;
    } else {
      run = 0;
    }
  }
  const fence = "`".repeat(Math.max(3, longest + 1));
  return `${fence}\n${code}\n${fence}`;
}

/** Formats a diff selection and reply into a concise prompt for Cursor. */
export function formatCursorMessage(input: FormatCursorMessageInput): string {
  const trimmedReply = input.reply.trim();
  const header = formatHeader(input);
  if (input.target.type === "file" || input.target.lines.length === 0) {
    return `${header}\n\n${trimmedReply}`;
  }
  return `${header}\n${fenced(input.target.lines.join("\n"))}\n\n${trimmedReply}`;
}

/** Sends a diff reply directly into an existing Cursor chat via the local Review Ninja server. */
export async function sendToCursorChat(
  sessionId: string,
  input: FormatCursorMessageInput,
): Promise<{ delivery: CursorChatDelivery }> {
  const text = formatCursorMessage(input);
  const response = await fetch(`/api/sessions/${encodeURIComponent(sessionId)}/send`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ text }),
  });
  const payload = (await response.json().catch(() => null)) as
    | { delivery?: CursorChatDelivery; error?: string }
    | null;
  if (!response.ok) {
    throw new Error(payload?.error ?? `Grok Build request failed (${response.status})`);
  }
  return { delivery: payload?.delivery ?? "started" };
}
