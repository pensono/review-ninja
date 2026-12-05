import type { PullAction, PullDetail } from "./types";

/** A change that turns something on or off, which only the last of quick changes needs to reach GitHub. */
export type PullToggle = Extract<PullAction, { type: "viewed" | "resolve" | "closed" | "draft" }>;

/** What is loaded from GitHub about a pull request, each loaded again when a change makes it out of date. */
export type PullRecord = "pull" | "merge-options" | "inbox";

export function isToggle(action: PullAction): action is PullToggle {
  return action.type === "viewed" || action.type === "resolve" || action.type === "closed" || action.type === "draft";
}

/** Names what a toggle turns, shared by both ways of turning it. */
export function toggleKey(toggle: PullToggle): string {
  switch (toggle.type) {
    case "viewed":
      return `viewed:${toggle.path}`;
    case "resolve":
      return `resolved:${toggle.threadId}`;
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
      return [];
    case "resolve":
    case "enable-auto-merge":
    case "disable-auto-merge":
      // A branch may require every conversation resolved before merging.
      return ["merge-options"];
    case "add-thread":
    case "reply":
    case "comment":
    case "delete-comment":
    case "discard-review":
      return ["pull"];
    case "closed":
    case "draft":
    case "submit-review":
    case "request-reviewer":
    case "remove-reviewer":
    case "merge":
      return ["pull", "merge-options", "inbox"];
  }
}

/** The pull request as it is with `toggle` made. */
export function withToggle(pull: PullDetail, toggle: PullToggle): PullDetail {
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
    case "closed":
      return pull.state === "CLOSED";
    case "draft":
      return pull.isDraft;
  }
}
