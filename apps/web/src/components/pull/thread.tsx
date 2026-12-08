"use client";

import DOMPurify from "dompurify";
import { Check, ChevronRight, MessageSquare, Trash2 } from "lucide-react";
import { useRouter } from "next/navigation";
import { memo, type MouseEvent, type RefObject, useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { createPortal } from "react-dom";

import { ImageLightbox, type LightboxImage } from "@/components/pull/image-lightbox";
import { MermaidDiagram } from "@/components/pull/mermaid";
import { AddReactionButton, ReactionsBar } from "@/components/pull/reactions";
import { Ago, Avatar, Badge, Button, IconButton, Kbd, SlowSwap, Spinner } from "@/components/ui";
import { CODEX_LOGIN } from "@/lib/github/bots";
import type { ReactionContent, ReviewComment, ReviewThread } from "@/lib/github/types";
import { findMermaidBlocks, hasMermaidMarkup } from "@/lib/mermaid";
import { usePrefs } from "@/lib/prefs";
import type { PullActions } from "@/lib/pull-hooks";
import { cn, parsePullLink, pullHref } from "@/lib/util";

let hooked = false;

/**
 * GitHub's rendered HTML is already sanitized, but it is still remote content
 * injected into this origin, so it is sanitized again before use.
 */
function sanitize(html: string): string {
  if (!hooked) {
    hooked = true;
    DOMPurify.addHook("afterSanitizeAttributes", (node) => {
      if (node.tagName === "A") {
        const href = node.getAttribute("href");
        const pullRef = href ? parsePullLink(href) : null;
        if (pullRef) {
          node.setAttribute("href", pullHref(pullRef));
          node.setAttribute("data-pull-href", "true");
          node.removeAttribute("target");
          node.removeAttribute("rel");
        } else {
          node.setAttribute("target", "_blank");
          node.setAttribute("rel", "noopener noreferrer");
        }
      }
    });
  }
  return DOMPurify.sanitize(html, { USE_PROFILES: { html: true } });
}

interface MermaidSlot {
  key: string;
  host: HTMLDivElement;
  source: string;
  originalHtml: string;
}

const MarkdownHtml = memo(function MarkdownHtml({
  html,
  className,
  containerRef,
  onClick,
  onDoubleClick,
}: {
  html: string;
  className?: string;
  containerRef: RefObject<HTMLDivElement | null>;
  onClick?: (event: MouseEvent<HTMLDivElement>) => void;
  onDoubleClick?: (event: MouseEvent<HTMLDivElement>) => void;
}) {
  const markup = useMemo(() => ({ __html: html }), [html]);
  return (
    <div
      ref={containerRef}
      className={cn("markdown", className)}
      onClick={onClick}
      onDoubleClick={onDoubleClick}
      dangerouslySetInnerHTML={markup}
    />
  );
});

function looksLikeImageUrl(raw: string): boolean {
  try {
    const url = new URL(raw);
    if (url.protocol !== "http:" && url.protocol !== "https:") return false;
    if (/\.(?:png|jpe?g|webp|gif|avif|bmp|tiff?|svg)$/i.test(url.pathname)) return true;
    const host = url.hostname.toLowerCase();
    if (
      host === "private-user-images.githubusercontent.com" ||
      host === "user-images.githubusercontent.com" ||
      host === "camo.githubusercontent.com"
    ) {
      return true;
    }
    return url.pathname.includes("/user-attachments/assets/");
  } catch {
    return false;
  }
}

function isSelfImageLink(anchor: HTMLAnchorElement, img: HTMLImageElement): boolean {
  if ((anchor.textContent ?? "").trim().length > 0) return false;
  const href = anchor.getAttribute("href");
  if (!href) return false;
  const rawSrc = img.getAttribute("src");
  const canonical = img.getAttribute("data-canonical-src");
  return (
    anchor.href === img.src ||
    href === rawSrc ||
    (canonical !== null && href === canonical) ||
    looksLikeImageUrl(anchor.href)
  );
}

export const Markdown = memo(function Markdown({
  html,
  className,
}: {
  html: string;
  className?: string;
}) {
  const router = useRouter();
  const clean = useMemo(() => sanitize(html), [html]);
  const containerRef = useRef<HTMLDivElement>(null);
  const [slots, setSlots] = useState<MermaidSlot[]>([]);
  const [lightbox, setLightbox] = useState<LightboxImage | null>(null);

  const handleClick = useCallback(
    (event: MouseEvent<HTMLDivElement>) => {
      if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) {
        return;
      }
      const target = event.target;
      if (!(target instanceof Element)) return;
      if (target instanceof HTMLImageElement) {
        const anchor = target.closest<HTMLAnchorElement>("a");
        // GitHub wraps uploaded screenshots in `<a href="..."><img src="..."></a>`; suppress plain
        // navigation so double-clicking to enlarge doesn't open a new tab on the first click.
        if (anchor && isSelfImageLink(anchor, target)) {
          event.preventDefault();
          return;
        }
      }
      const anchor = target.closest<HTMLAnchorElement>("a[data-pull-href='true']");
      const href = anchor?.getAttribute("href");
      if (!href) return;
      event.preventDefault();
      router.push(href);
    },
    [router],
  );

  const handleDoubleClick = useCallback((event: MouseEvent<HTMLDivElement>) => {
    const target = event.target;
    if (!(target instanceof HTMLImageElement)) return;
    const src = target.currentSrc || target.src;
    if (!src) return;
    event.preventDefault();
    event.stopPropagation();
    window.getSelection()?.removeAllRanges();
    const anchor = target.closest<HTMLAnchorElement>("a");
    const linkedFullSrc =
      anchor &&
      (anchor.textContent ?? "").trim().length === 0 &&
      anchor.href !== src &&
      looksLikeImageUrl(anchor.href)
        ? anchor.href
        : null;
    const href = linkedFullSrc ?? (src.startsWith("http://") || src.startsWith("https://") ? src : null);
    setLightbox({ src, fullSrc: linkedFullSrc, alt: target.alt || "", href });
  }, []);

  useLayoutEffect(() => {
    const root = containerRef.current;
    if (!root || !hasMermaidMarkup(clean)) {
      setSlots((prev) => (prev.length === 0 ? prev : []));
      return;
    }

    const matches = findMermaidBlocks(root);
    if (matches.length === 0) {
      setSlots((prev) => (prev.length === 0 ? prev : []));
      return;
    }

    const mounted: Array<{ host: HTMLDivElement; original: Element }> = [];
    const nextSlots: MermaidSlot[] = [];

    for (let i = 0; i < matches.length; i++) {
      const { element, source } = matches[i];
      const host = document.createElement("div");
      host.className = "mermaid-slot";
      const originalHtml = element.outerHTML;
      element.replaceWith(host);
      mounted.push({ host, original: element });
      nextSlots.push({ key: `${i}-${source.length}`, host, source, originalHtml });
    }

    setSlots(nextSlots);

    return () => {
      for (const { host, original } of mounted) {
        if (host.parentNode) host.replaceWith(original);
      }
    };
  }, [clean]);

  return (
    <>
      <MarkdownHtml
        html={clean}
        className={className}
        containerRef={containerRef}
        onClick={handleClick}
        onDoubleClick={handleDoubleClick}
      />
      {slots.map((slot) =>
        createPortal(
          <MermaidDiagram source={slot.source} originalHtml={slot.originalHtml} />,
          slot.host,
          slot.key,
        ),
      )}
      {lightbox && <ImageLightbox image={lightbox} onClose={() => setLightbox(null)} />}
    </>
  );
});

const excerpts = new Map<string, string>();

/**
 * First line of a comment as plain text, for one-line summaries. Derived from
 * the rendered HTML because the Markdown source is full of badges and markup.
 */
export function excerpt(comment: Pick<ReviewComment, "id" | "bodyHTML">): string {
  const cached = excerpts.get(comment.id);
  if (cached !== undefined) return cached;
  // A parsed document is inert: nothing in it loads or runs.
  const text = new DOMParser().parseFromString(comment.bodyHTML, "text/html").body.textContent ?? "";
  const line =
    text
      .split("\n")
      .map((part) => part.trim())
      .find((part) => part !== "") ?? "";
  const short = line.length > 200 ? `${line.slice(0, 200)}…` : line;
  excerpts.set(comment.id, short);
  return short;
}

// Unsent text survives the composer being scrolled out of view or closed by
// accident: virtualized rows unmount, and losing a half-written comment is costly.
const drafts = new Map<string, string>();

export function hasDraft(draftKey: string): boolean {
  return (drafts.get(draftKey) ?? "").trim() !== "";
}

interface ComposerProps {
  draftKey: string;
  placeholder: string;
  /** Whether the viewer already has an unsubmitted review to add to. */
  hasPendingReview: boolean;
  autoFocus?: boolean;
  onSubmit: (body: string, publish: boolean) => Promise<void>;
  onCancel: () => void;
  /** When set, "Send to Cursor" is the primary action (⌘↵). */
  onSendToCursor?: (body: string) => Promise<void>;
  /** Whether GitHub comment actions are available alongside Cursor. */
  canPostToGitHub?: boolean;
}

export function Composer({
  draftKey,
  placeholder,
  hasPendingReview,
  autoFocus = true,
  onSubmit,
  onCancel,
  onSendToCursor,
  canPostToGitHub = true,
}: ComposerProps) {
  const [body, setBody] = useState(() => drafts.get(draftKey) ?? "");
  const [sendingToCursor, setSendingToCursor] = useState(false);
  const textarea = useRef<HTMLTextAreaElement>(null);
  // Comments can only join a review that is under way; otherwise the preference picks what ⌘↵ does.
  const startsReview = usePrefs().commentsStartReview;

  useEffect(() => {
    if (autoFocus) textarea.current?.focus({ preventScroll: true });
  }, [autoFocus]);

  // Grow with the content instead of scrolling inside a small box.
  useLayoutEffect(() => {
    const el = textarea.current;
    if (!el) return;
    el.style.height = "auto";
    el.style.height = `${Math.max(64, el.scrollHeight + 2)}px`;
  }, [body]);

  const change = (value: string) => {
    setBody(value);
    drafts.set(draftKey, value);
  };

  const submit = (publish: boolean) => {
    if (body.trim() === "" || sendingToCursor) return;
    const submitted = body;
    drafts.delete(draftKey);
    void onSubmit(submitted, publish).catch(() => {
      // Restore the text if the viewer hasn't started typing something else.
      if (!drafts.has(draftKey)) drafts.set(draftKey, submitted);
    });
  };

  const sendToCursor = async () => {
    if (!onSendToCursor || body.trim() === "" || sendingToCursor) return;
    setSendingToCursor(true);
    try {
      await onSendToCursor(body);
      drafts.delete(draftKey);
    } catch {
      // The failure is reported by the caller; keep the text so nothing is lost.
      setSendingToCursor(false);
    }
  };

  const empty = body.trim() === "";
  const githubLabel = hasPendingReview ? "Add to review" : startsReview ? "Start review" : "Comment";
  const githubPublish = !hasPendingReview && !startsReview;

  return (
    <div className="flex flex-col gap-2 font-sans">
      <textarea
        ref={textarea}
        value={body}
        placeholder={placeholder}
        disabled={sendingToCursor}
        onChange={(event) => change(event.target.value)}
        onKeyDown={(event) => {
          if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) {
            event.preventDefault();
            if (onSendToCursor) {
              if (event.shiftKey && canPostToGitHub) submit(githubPublish);
              else void sendToCursor();
            } else {
              // Shift takes the other choice, which only exists outside a pending review.
              submit(!hasPendingReview && event.shiftKey === startsReview);
            }
          } else if (event.key === "Escape") {
            event.preventDefault();
            event.stopPropagation();
            onCancel();
          }
        }}
        className="selectable w-full resize-none rounded-md border border-line bg-bg px-2.5 py-2 text-[13px] leading-snug outline-none placeholder:text-fg-3 focus:border-accent"
      />
      <div className="flex items-center gap-2">
        <span className="mr-auto flex items-center gap-1 text-[11px] text-fg-3">
          <Kbd>⌘</Kbd>
          <Kbd>↵</Kbd>
          <span className="ml-0.5">
            {onSendToCursor
              ? "to send to Grok Build"
              : hasPendingReview
                ? "to add"
                : startsReview
                  ? "to start a review"
                  : "to comment"}
          </span>
        </span>
        <Button variant="ghost" size="sm" onClick={onCancel} disabled={sendingToCursor}>
          Cancel
        </Button>
        {onSendToCursor ? (
          <>
            {canPostToGitHub && (
              <Button
                size="sm"
                disabled={empty || sendingToCursor}
                onClick={() => submit(githubPublish)}
                title={`${githubLabel} on GitHub (⇧⌘↵)`}
              >
                {githubLabel}
              </Button>
            )}
            <Button
              variant="primary"
              size="sm"
              disabled={empty || sendingToCursor}
              busy={sendingToCursor}
              onClick={() => void sendToCursor()}
            >
              Send to Grok Build
            </Button>
          </>
        ) : hasPendingReview ? (
          <Button variant="primary" size="sm" disabled={empty || sendingToCursor} onClick={() => submit(false)}>
            Add to review
          </Button>
        ) : (
          [!startsReview, startsReview].map((review) => {
            const primary = review === startsReview;
            return (
              <Button
                key={String(review)}
                variant={primary ? "primary" : undefined}
                size="sm"
                disabled={empty || sendingToCursor}
                onClick={() => submit(!review)}
                title={
                  primary
                    ? undefined
                    : review
                      ? "Start a review with this comment (⇧⌘↵)"
                      : "Post this comment now (⇧⌘↵)"
                }
              >
                {review ? "Start review" : "Comment"}
              </Button>
            );
          })
        )}
      </div>
    </div>
  );
}

/** Posts a comment on the whole pull request; it stays open for the next one. */
export function CommentBox({ draftKey, onSubmit }: { draftKey: string; onSubmit: (body: string) => Promise<void> }) {
  const [body, setBody] = useState(() => drafts.get(draftKey) ?? "");
  const textarea = useRef<HTMLTextAreaElement>(null);

  useLayoutEffect(() => {
    const el = textarea.current;
    if (!el) return;
    el.style.height = "auto";
    el.style.height = `${Math.max(64, el.scrollHeight + 2)}px`;
  }, [body]);

  const change = (value: string) => {
    setBody(value);
    drafts.set(draftKey, value);
  };

  const submit = () => {
    if (body.trim() === "") return;
    const submitted = body;
    setBody("");
    drafts.delete(draftKey);
    void onSubmit(submitted).catch(() => {
      // Restore the text if the viewer hasn't started typing something else.
      setBody((current) => {
        if (current.trim() !== "") return current;
        drafts.set(draftKey, submitted);
        return submitted;
      });
    });
  };

  return (
    <div className="flex flex-col gap-2 font-sans">
      <textarea
        ref={textarea}
        value={body}
        placeholder="Leave a comment"
        aria-label="Comment on this pull request"
        onChange={(event) => change(event.target.value)}
        onKeyDown={(event) => {
          if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) {
            event.preventDefault();
            submit();
          }
        }}
        className="selectable w-full resize-none rounded-md border border-line bg-bg px-2.5 py-2 text-[13px] leading-snug outline-none placeholder:text-fg-3 focus:border-accent"
      />
      <div className="flex items-center gap-2">
        <span className="mr-auto flex items-center gap-1 text-[11px] text-fg-3">
          <Kbd>⌘</Kbd>
          <Kbd>↵</Kbd>
          <span className="ml-0.5">to comment</span>
        </span>
        <Button variant="primary" size="sm" disabled={body.trim() === ""} onClick={submit}>
          Comment
        </Button>
      </div>
    </div>
  );
}

function CommentView({
  comment,
  onDelete,
  onReact,
}: {
  comment: ReviewComment;
  onDelete: (() => Promise<void>) | null;
  onReact: ((content: ReactionContent, reacted: boolean) => void) | null;
}) {
  const [deleting, setDeleting] = useState(false);
  const login = comment.author?.login ?? "ghost";
  const reactions = comment.reactions ?? [];
  const canReact = Boolean(comment.viewerCanReact && !comment.isSending && onReact);
  return (
    <div className="group/comment flex gap-2.5 px-3 py-2.5">
      <Avatar src={comment.author?.avatarUrl} name={login} size={20} invertInDark={login === CODEX_LOGIN} />
      <div className="min-w-0 flex-1">
        <div className="flex h-5 items-center gap-2">
          <span className="truncate font-semibold">{login}</span>
          {comment.isSending ? (
            <span className="inline-flex items-center gap-1.5 text-fg-2">
              <Spinner size={11} />
              <span>Posting…</span>
            </span>
          ) : (
            <span className="text-fg-3" title={new Date(comment.createdAt).toLocaleString()}>
              <Ago at={comment.createdAt} />
            </span>
          )}
          {comment.isPending && <Badge tone="warn">Pending</Badge>}
          <div className="ml-auto flex items-center gap-0.5">
            {reactions.length === 0 && canReact && onReact && (
              <AddReactionButton
                reactions={reactions}
                borderless
                onToggle={onReact}
                className="opacity-0 group-hover/comment:opacity-100 focus-visible:opacity-100 data-[open]:opacity-100"
              />
            )}
            {onDelete && (
              <IconButton
                label="Delete comment"
                className="size-5 opacity-0 group-hover/comment:opacity-100 focus-visible:opacity-100"
                disabled={deleting}
                onClick={() => {
                  setDeleting(true);
                  onDelete().catch(() => setDeleting(false));
                }}
              >
                <Trash2 size={12} />
              </IconButton>
            )}
          </div>
        </div>
        <Markdown html={comment.bodyHTML} className={cn("mt-0.5", comment.isSending && "opacity-75")} />
        {reactions.length > 0 && (
          <ReactionsBar
            reactions={reactions}
            canReact={canReact}
            onToggle={onReact ?? undefined}
            className="mt-2"
          />
        )}
      </div>
    </div>
  );
}

interface ThreadCardProps {
  thread: ReviewThread;
  hasPendingReview: boolean;
  actions: PullActions;
  /** Shows the file and line, for threads listed away from their code. */
  location?: string;
  /** Null for one that always shows its comments, with no header: whoever shows it says where and what it is. */
  expanded: boolean | null;
  onExpandedChange?: (threadId: string, expanded: boolean) => void;
}

export const ThreadCard = memo(function ThreadCard({
  thread,
  hasPendingReview,
  actions,
  location,
  expanded,
  onExpandedChange,
}: ThreadCardProps) {
  const setExpanded = (value: boolean) => onExpandedChange?.(thread.id, value);
  const draftKey = `reply:${thread.id}`;
  const [replying, setReplying] = useState(() => hasDraft(draftKey));
  const first = thread.comments[0];
  const canToggleResolved = thread.isResolved ? thread.viewerCanUnresolve : thread.viewerCanResolve;
  const resolveSlow = actions.isSlow({ type: "resolve", threadId: thread.id, resolved: true });

  const toggleResolved = () => {
    const next = !thread.isResolved;
    // A conversation that was just resolved gets out of the way.
    if (next) setExpanded(false);
    actions.setResolved(thread.id, next).catch(() => {});
  };

  if (expanded === false) {
    return (
      <button
        type="button"
        onClick={() => setExpanded(true)}
        className="flex h-8 w-full items-center gap-2 rounded-lg border border-line bg-raised px-3 text-left font-sans text-fg-2 hover:bg-hover"
      >
        <ChevronRight size={13} className="shrink-0 text-fg-3" />
        {thread.isResolved ? (
          <>
            <SlowSwap slow={resolveSlow} size={13}>
              <Check size={13} className="shrink-0 text-add" />
            </SlowSwap>
            <span className="shrink-0 font-medium">Resolved</span>
          </>
        ) : (
          <MessageSquare size={13} className="shrink-0 text-accent" />
        )}
        {first && (
          <span className="truncate text-fg-3">
            {first.author?.login ?? "ghost"}: {excerpt(first)}
          </span>
        )}
        {thread.comments.length > 1 && (
          <span className="ml-auto shrink-0 text-fg-3">{thread.comments.length} comments</span>
        )}
      </button>
    );
  }

  return (
    <div className="overflow-hidden rounded-lg border border-line bg-raised font-sans shadow-[0_1px_2px_rgb(0_0_0/0.04)]">
      {expanded !== null && (
        <div className="flex h-7 items-center gap-2 border-b border-line-soft bg-panel px-3 text-[11px] text-fg-2">
          {location && <span className="truncate font-mono">{location}</span>}
          {thread.isOutdated && <Badge>Outdated</Badge>}
          <button
            type="button"
            className="ml-auto flex items-center gap-1 hover:text-fg"
            onClick={() => setExpanded(false)}
          >
            {thread.isResolved ? (
              <>
                <Check size={12} className="text-add" /> Resolved · Hide
              </>
            ) : (
              "Hide"
            )}
          </button>
        </div>
      )}
      <div className="divide-y divide-line-soft">
        {thread.comments.map((comment) => (
          <CommentView
            key={comment.id}
            comment={comment}
            onDelete={comment.viewerCanDelete ? () => actions.deleteComment(comment.id) : null}
            onReact={
              comment.viewerCanReact
                ? (content, reacted) => {
                    void actions.setReaction(comment.id, content, reacted);
                  }
                : null
            }
          />
        ))}
      </div>
      {(replying || thread.viewerCanReply || canToggleResolved) && (
        <div className="border-t border-line-soft bg-panel px-3 py-2">
          {replying ? (
            <Composer
              draftKey={draftKey}
              placeholder="Reply…"
              hasPendingReview={hasPendingReview}
              onSubmit={(body, publish) => {
                setReplying(false);
                return actions.reply(thread.id, body, publish).catch((error) => {
                  if (!drafts.has(draftKey)) drafts.set(draftKey, body);
                  setReplying(true);
                  throw error;
                });
              }}
              onCancel={() => setReplying(false)}
            />
          ) : (
            <div className="flex items-center gap-2">
              {thread.viewerCanReply && (
                <button
                  type="button"
                  onClick={() => setReplying(true)}
                  className="h-7 flex-1 cursor-text rounded-md border border-line bg-bg px-2.5 text-left text-fg-3 hover:border-fg-3"
                >
                  Reply…
                </button>
              )}
              {canToggleResolved && (
                <Button size="md" className="ml-auto" onClick={toggleResolved}>
                  {resolveSlow && <Spinner size={12} />}
                  {thread.isResolved ? "Unresolve" : "Resolve"}
                </Button>
              )}
            </div>
          )}
        </div>
      )}
    </div>
  );
});
