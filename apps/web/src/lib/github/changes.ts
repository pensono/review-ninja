import { REACTION_CONTENTS, type PullAction, type PullDetail, type ReactionContent, type ReactionGroup } from "./types";

/** A change that turns something on or off, which only the last of quick changes needs to reach GitHub. */
export type PullToggle = Extract<PullAction, { type: "viewed" | "resolve" | "closed" | "draft" | "react" }>;

/** What is loaded from GitHub about a pull request, each loaded again when a change makes it out of date. */
export type PullRecord = "pull" | "merge-options" | "inbox";

export function isToggle(action: PullAction): action is PullToggle {
  return (
    action.type === "viewed" ||
    action.type === "resolve" ||
    action.type === "closed" ||
    action.type === "draft" ||
    action.type === "react"
  );
}

/** Names what a toggle turns, shared by both ways of turning it. */
export function toggleKey(toggle: PullToggle): string {
  switch (toggle.type) {
    case "viewed":
      return `viewed:${toggle.path}`;
    case "resolve":
      return `resolved:${toggle.threadId}`;
    case "react":
      return `react:${toggle.subjectId}:${toggle.content}`;
    case "closed":
    case "draft":
      return toggle.type;
  }
}

export function isOn(toggle: PullToggle): boolean {
  switch (toggle.type) {
    case "viewed":
      return toggle.viewed;
    case "resolve":
      return toggle.resolved;
    case "react":
      return toggle.reacted;
    case "closed":
      return toggle.closed;
    case "draft":
      return toggle.draft;
  }
}

export function turned(toggle: PullToggle, on: boolean): PullToggle {
  switch (toggle.type) {
    case "viewed":
      return { ...toggle, viewed: on };
    case "resolve":
      return { ...toggle, resolved: on };
    case "react":
      return { ...toggle, reacted: on };
    case "closed":
      return { ...toggle, closed: on };
    case "draft":
      return { ...toggle, draft: on };
  }
}

/** What a change to a pull request makes out of date once GitHub has it. */
export function affects(action: PullAction): PullRecord[] {
  switch (action.type) {
    case "viewed":
    case "react":
      return [];
    case "resolve":
    case "enable-auto-merge":
    case "disable-auto-merge":
      // A branch may require every conversation resolved before merging.
      return ["merge-options"];
    case "add-thread":
    case "reply":
    case "comment":
    case "update-comment":
    case "delete-comment":
    case "discard-review":
      return ["pull"];
    case "rename":
      return ["pull", "inbox"];
    case "closed":
    case "draft":
    case "submit-review":
    case "request-reviewer":
    case "remove-reviewer":
    case "merge":
      return ["pull", "merge-options", "inbox"];
  }
}

const REACTION_RANK = new Map<ReactionContent, number>(REACTION_CONTENTS.map((c, i) => [c, i]));

/** Applies an idempotent toggle of `content` to `groups`, keeping GitHub's canonical emoji order. */
export function togglingReaction(
  groups: readonly ReactionGroup[] | undefined,
  content: ReactionContent,
  on: boolean,
  viewer?: string | null,
): ReactionGroup[] {
  const list = groups ? [...groups] : [];
  const viewerLogin = viewer?.trim() || null;
  const index = list.findIndex((g) => g.content === content);
  if (index !== -1) {
    const existing = list[index];
    if (existing.viewerHasReacted === on) return list;
    const count = existing.count + (on ? 1 : -1);
    if (count <= 0) {
      list.splice(index, 1);
    } else {
      let users = existing.users ? [...existing.users] : undefined;
      if (viewerLogin && users) {
        const lower = viewerLogin.toLowerCase();
        if (on) {
          if (!users.some((u) => u.toLowerCase() === lower)) users.push(viewerLogin);
        } else {
          users = users.filter((u) => u.toLowerCase() !== lower);
        }
      }
      list[index] = {
        ...existing,
        count,
        viewerHasReacted: on,
        ...(users !== undefined ? { users } : {}),
      };
    }
    return list;
  }
  if (!on) return list;
  const rank = REACTION_RANK.get(content) ?? REACTION_CONTENTS.length;
  const insertAt = list.findIndex((g) => (REACTION_RANK.get(g.content) ?? REACTION_CONTENTS.length) > rank);
  const created: ReactionGroup = {
    content,
    count: 1,
    viewerHasReacted: true,
    ...(viewerLogin ? { users: [viewerLogin] } : {}),
  };
  if (insertAt === -1) list.push(created);
  else list.splice(insertAt, 0, created);
  return list;
}

/** The pull request as it is with `toggle` made. */
export function withToggle(pull: PullDetail, toggle: PullToggle, viewer?: string | null): PullDetail {
  switch (toggle.type) {
    case "viewed":
      return {
        ...pull,
        files: pull.files.map((file) =>
          file.path === toggle.path ? { ...file, viewed: toggle.viewed ? "VIEWED" : "UNVIEWED" } : file,
        ),
      };
    case "resolve": {
      const threads = pull.threads.map((thread) =>
        thread.id === toggle.threadId
          ? {
              ...thread,
              isResolved: toggle.resolved,
              viewerCanResolve: !toggle.resolved,
              viewerCanUnresolve: toggle.resolved,
            }
          : thread,
      );
      return {
        ...pull,
        threads,
        openThreadCount: threads.filter((thread) => !thread.isResolved).length,
      };
    }
    case "react": {
      const { subjectId, content, reacted } = toggle;
      return {
        ...pull,
        ...(pull.id === subjectId ? { reactions: togglingReaction(pull.reactions, content, reacted, viewer) } : {}),
        activity: pull.activity.map((entry) => {
          let next = entry;
          if (entry.id === subjectId) {
            next = { ...next, reactions: togglingReaction(next.reactions, content, reacted, viewer) };
          }
          if (next.kind.type === "review" && next.kind.inline.some((item) => item.comment.id === subjectId)) {
            next = {
              ...next,
              kind: {
                ...next.kind,
                inline: next.kind.inline.map((item) =>
                  item.comment.id === subjectId
                    ? {
                        ...item,
                        comment: {
                          ...item.comment,
                          reactions: togglingReaction(item.comment.reactions, content, reacted, viewer),
                        },
                      }
                    : item,
                ),
              },
            };
          }
          return next;
        }),
        threads: pull.threads.map((thread) =>
          thread.comments.some((c) => c.id === subjectId)
            ? {
                ...thread,
                comments: thread.comments.map((c) =>
                  c.id === subjectId ? { ...c, reactions: togglingReaction(c.reactions, content, reacted, viewer) } : c,
                ),
              }
            : thread,
        ),
      };
    }
    case "closed":
      return { ...pull, state: toggle.closed ? "CLOSED" : "OPEN" };
    case "draft":
      return { ...pull, isDraft: toggle.draft };
  }
}

/** Whether what `toggle` turns is on in `pull`, whichever way `toggle` turns it. */
export function isOnIn(pull: PullDetail, toggle: PullToggle): boolean {
  switch (toggle.type) {
    case "viewed":
      return pull.files.some((file) => file.path === toggle.path && file.viewed === "VIEWED");
    case "resolve":
      return pull.threads.some((thread) => thread.id === toggle.threadId && thread.isResolved);
    case "react": {
      const has = (groups: readonly ReactionGroup[] | undefined) =>
        groups?.some((g) => g.content === toggle.content && g.viewerHasReacted) ?? false;
      if (pull.id === toggle.subjectId) return has(pull.reactions);
      const entry = pull.activity.find((e) => e.id === toggle.subjectId);
      if (entry) return has(entry.reactions);
      for (const thread of pull.threads) {
        const comment = thread.comments.find((c) => c.id === toggle.subjectId);
        if (comment) return has(comment.reactions);
      }
      return false;
    }
    case "closed":
      return pull.state === "CLOSED";
    case "draft":
      return pull.isDraft;
  }
}
