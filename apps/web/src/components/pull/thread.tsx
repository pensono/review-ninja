"use client";

import DOMPurify from "dompurify";
import { AlertTriangle, Check, ChevronRight, MessageSquare } from "lucide-react";
import { useRouter } from "next/navigation";
import { memo, type MouseEvent, type RefObject, useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { createPortal } from "react-dom";

import { CommentActions } from "@/components/pull/comment-actions";
import { ImageLightbox, type LightboxImage } from "@/components/pull/image-lightbox";
import { MentionTextarea } from "@/components/pull/mention-textarea";
import { MermaidDiagram } from "@/components/pull/mermaid";
import { ReactionsBar } from "@/components/pull/reactions";
import { Ago, Avatar, Badge, Button, Kbd, SlowSwap, Spinner } from "@/components/ui";
import { CODEX_LOGIN } from "@/lib/github/bots";
import { rewriteGitHubImageUrl } from "@/lib/github/repo-image";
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
      } else if (node.tagName === "IMG") {
        const src = node.getAttribute("src");
        const rewritten = src ? rewriteGitHubImageUrl(src) : null;
        if (rewritten && src) {
          node.setAttribute("data-original-src", src);
          node.setAttribute("src", rewritten);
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

interface BrokenImageSlot {
  key: string;
  host: HTMLSpanElement;
  alt: string;
  url: string;
  error: string;
}

function brokenImageLabel(alt: string, url: string): string {
  const trimmed = alt.trim();
  if (trimmed) return trimmed;
  try {
    const parsed = new URL(url);
    const segment = parsed.pathname.split("/").filter(Boolean).pop();
    if (segment) return decodeURIComponent(segment);
  } catch {
    // Fall back to generic label.
  }
  return "Image unavailable";
}

function BrokenImageBox({ alt, url, error }: { alt: string; url: string; error: string }) {
  const iconRef = useRef<HTMLSpanElement>(null);
  const [tooltipPos, setTooltipPos] = useState<{ left: number; top: number; below: boolean } | null>(null);
  const label = brokenImageLabel(alt, url);

  const showTooltip = useCallback(() => {
    const el = iconRef.current;
    if (!el) return;
    const rect = el.getBoundingClientRect();
    const maxW = 320;
    const left = Math.min(Math.max(rect.left - 8, 8), window.innerWidth - maxW - 8);
    const below = rect.top < 110;
    setTooltipPos({ left, top: below ? rect.bottom + 6 : rect.top - 6, below });
  }, []);

  const hideTooltip = useCallback(() => {
    setTooltipPos(null);
  }, []);

  return (
    <span className="broken-image-box" title={`Image failed to load: ${error}`}>
      <span
        ref={iconRef}
        className="broken-image-warn"
        tabIndex={0}
        role="img"
        aria-label={`Image failed to load: ${error}`}
        onMouseEnter={showTooltip}
        onMouseLeave={hideTooltip}
        onFocus={showTooltip}
        onBlur={hideTooltip}
        onClick={(e) => {
          e.preventDefault();
          e.stopPropagation();
        }}
      >
        <AlertTriangle className="size-3.5" aria-hidden="true" />
      </span>
      <span className="broken-image-label">{label}</span>
      {tooltipPos &&
        createPortal(
          <div
            role="tooltip"
            className="broken-image-tooltip"
            style={{
              left: tooltipPos.left,
              top: tooltipPos.top,
              transform: tooltipPos.below ? "none" : "translateY(-100%)",
            }}
          >
            <div className="flex items-center gap-1.5 text-[11.5px] font-semibold text-fg">
              <AlertTriangle className="size-3.5 shrink-0 text-warn" aria-hidden="true" />
              <span>Image failed to load</span>
            </div>
            <div className="mt-1 text-[11px] text-fg-2">{error}</div>
            {url && <div className="mt-1 break-all font-mono text-[10px] text-fg-3 line-clamp-3">{url}</div>}
          </div>,
          document.body,
        )}
    </span>
  );
}

const MarkdownHtml = memo(function MarkdownHtml({
  html,
  className,
  containerRef,
  onClick,
}: {
  html: string;
  className?: string;
  containerRef: RefObject<HTMLDivElement | null>;
  onClick?: (event: MouseEvent<HTMLDivElement>) => void;
}) {
  const markup = useMemo(() => ({ __html: html }), [html]);
  return (
    <div
      ref={containerRef}
      className={cn("markdown", className)}
      onClick={onClick}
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
  const original = img.getAttribute("data-original-src");
  const canonical = img.getAttribute("data-canonical-src");
  return (
    anchor.href === img.src ||
    href === rawSrc ||
    (original !== null && href === original) ||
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
  const [brokenImages, setBrokenImages] = useState<BrokenImageSlot[]>([]);
  const [lightbox, setLightbox] = useState<LightboxImage | null>(null);

  const handleClick = useCallback(
    (event: MouseEvent<HTMLDivElement>) => {
      if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) {
        return;
      }
      const target = event.target;
      if (!(target instanceof Element)) return;
      if (target instanceof HTMLImageElement) {
        const selection = window.getSelection();
        if (selection && !selection.isCollapsed) return;
        const anchor = target.closest<HTMLAnchorElement>("a");
        // Open standalone images and GitHub self-image links (`<a href="..."><img src="..."></a>`)
        // in the lightbox on a single click; keep normal navigation for linked badges.
        if (!anchor || isSelfImageLink(anchor, target)) {
          const src = target.currentSrc || target.src;
          if (!src) return;
          event.preventDefault();
          event.stopPropagation();
          const originalSrc = target.getAttribute("data-original-src");
          const anchorIsSelfImage =
            anchor !== null &&
            (anchor.textContent ?? "").trim().length === 0 &&
            looksLikeImageUrl(anchor.href);
          const anchorRewritten = anchorIsSelfImage ? rewriteGitHubImageUrl(anchor.href) : null;
          const resolvedAnchorHref = anchorIsSelfImage
            ? anchorRewritten
              ? new URL(anchorRewritten, window.location.origin).href
              : anchor.href
            : null;
          const linkedFullSrc =
            resolvedAnchorHref && resolvedAnchorHref !== src ? resolvedAnchorHref : null;
          const href =
            (anchorIsSelfImage ? anchor.href : null) ??
            originalSrc ??
            (src.startsWith("http://") || src.startsWith("https://") ? src : null);
          setLightbox({ src, fullSrc: linkedFullSrc, alt: target.alt || "", href });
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

  useEffect(() => {
    const root = containerRef.current;
    if (!root) return;

    let cancelled = false;
    let counter = 0;
    const seen = new WeakSet<HTMLImageElement>();
    const mounted: Array<{ host: HTMLSpanElement; original: HTMLImageElement }> = [];

    const markBroken = (img: HTMLImageElement) => {
      if (cancelled || seen.has(img) || !img.parentNode) return;
      seen.add(img);

      const rawSrc = img.getAttribute("src") ?? "";
      const originalSrc = img.getAttribute("data-original-src");
      const displayUrl = originalSrc || img.currentSrc || img.src || rawSrc;
      const alt = img.getAttribute("alt") ?? "";
      const key = `broken-${counter++}-${displayUrl}`;

      const host = document.createElement("span");
      host.className = "broken-image-slot";
      img.replaceWith(host);
      mounted.push({ host, original: img });

      setBrokenImages((prev) => [
        ...prev,
        { key, host, alt, url: displayUrl, error: "Could not load image" },
      ]);

      if (rawSrc.startsWith("/api/github/raw?")) {
        void (async () => {
          try {
            const res = await fetch(rawSrc, { cache: "no-store" });
            if (cancelled || res.ok) return;
            let detail = res.statusText || `Request failed (${res.status})`;
            try {
              const body = (await res.json()) as { error?: string };
              if (body.error) detail = body.error;
            } catch {
              // Non-JSON error body; keep status text.
            }
            const message = `HTTP ${res.status} — ${detail}`;
            setBrokenImages((prev) =>
              prev.map((slot) => (slot.key === key ? { ...slot, error: message } : slot)),
            );
          } catch {
            // Network error; keep generic message.
          }
        })();
      }
    };

    const onError = (event: Event) => {
      if (event.target instanceof HTMLImageElement) {
        markBroken(event.target);
      }
    };

    root.addEventListener("error", onError, true);
    for (const img of root.querySelectorAll("img")) {
      if (img.complete && img.naturalWidth === 0) {
        markBroken(img);
      }
    }

    return () => {
      cancelled = true;
      root.removeEventListener("error", onError, true);
      for (const { host, original } of mounted) {
        if (host.parentNode) host.replaceWith(original);
      }
      setBrokenImages((prev) => (prev.length === 0 ? prev : []));
    };
  }, [clean]);

  return (
    <>
      <MarkdownHtml
        html={clean}
        className={className}
        containerRef={containerRef}
        onClick={handleClick}
      />
      {slots.map((slot) =>
        createPortal(
          <MermaidDiagram
            source={slot.source}
            originalHtml={slot.originalHtml}
            onOpenImage={setLightbox}
          />,
          slot.host,
          slot.key,
        ),
      )}
      {brokenImages.map((slot) =>
        createPortal(
          <BrokenImageBox alt={slot.alt} url={slot.url} error={slot.error} />,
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

export function restoreDraft(draftKey: string, body: string): void {
  if (!drafts.has(draftKey)) drafts.set(draftKey, body);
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
      <MentionTextarea
        ref={textarea}
        value={body}
        placeholder={placeholder}
        disabled={sendingToCursor}
        onValueChange={change}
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
      <MentionTextarea
        ref={textarea}
        value={body}
        placeholder="Leave a comment"
        aria-label="Comment on this pull request"
        onValueChange={change}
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

/** Inline editor for modifying an existing comment authored by the viewer. */
export function CommentEditForm({
  initialBody,
  onSave,
  onCancel,
}: {
  initialBody: string;
  onSave: (body: string) => Promise<void>;
  onCancel: () => void;
}) {
  const [body, setBody] = useState(initialBody);
  const [saving, setSaving] = useState(false);
  const textarea = useRef<HTMLTextAreaElement>(null);

  useEffect(() => {
    const el = textarea.current;
    if (!el) return;
    el.focus();
    el.setSelectionRange(el.value.length, el.value.length);
  }, []);

  useLayoutEffect(() => {
    const el = textarea.current;
    if (!el) return;
    el.style.height = "auto";
    el.style.height = `${Math.max(64, el.scrollHeight + 2)}px`;
  }, [body]);

  const canSave = body.trim() !== "" && body !== initialBody && !saving;

  const submit = () => {
    if (!canSave) return;
    setSaving(true);
    void onSave(body).then(
      () => {
        setSaving(false);
        onCancel();
      },
      () => {
        setSaving(false);
      },
    );
  };

  return (
    <div className="mt-1.5 flex flex-col gap-2 font-sans">
      <MentionTextarea
        ref={textarea}
        value={body}
        placeholder="Edit comment"
        aria-label="Edit comment"
        disabled={saving}
        onValueChange={setBody}
        onKeyDown={(event) => {
          if (event.key === "Escape") {
            event.preventDefault();
            if (!saving) onCancel();
          } else if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) {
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
          <span className="ml-0.5">to save</span>
        </span>
        <Button size="sm" disabled={saving} onClick={onCancel}>
          Cancel
        </Button>
        <Button variant="primary" size="sm" disabled={!canSave} onClick={submit}>
          {saving ? "Saving…" : "Save"}
        </Button>
      </div>
    </div>
  );
}

/** Builds a concise, editable Markdown blockquote prefix for replying to a timeline comment. */
export function quoteReplyPrefix(body: string): string {
  const nonEmpty = body
    .replace(/\r\n/g, "\n")
    .split("\n")
    .map((line) => line.trim())
    .filter((line) => line.length > 0);
  const unquoted = nonEmpty.filter((line) => !line.startsWith(">"));
  const lines = unquoted.length > 0 ? unquoted : nonEmpty;
  if (lines.length === 0) return "";
  const quoted: string[] = [];
  let chars = 0;
  for (const line of lines.slice(0, 3)) {
    const remaining = 220 - chars;
    if (remaining <= 0) break;
    if (line.length > remaining) {
      quoted.push(`> ${line.slice(0, remaining)}…`);
      chars = 220;
      break;
    }
    quoted.push(`> ${line}`);
    chars += line.length;
  }
  if (lines.length > 3 && chars < 220 && quoted.length > 0 && !quoted[quoted.length - 1].endsWith("…")) {
    quoted[quoted.length - 1] += "…";
  }
  return `${quoted.join("\n")}\n\n`;
}

/** Inline composer for quote-replying to a top-level timeline comment or review body. */
export function CommentReplyForm({
  draftKey,
  initialQuote,
  placeholder,
  onSubmit,
  onCancel,
}: {
  draftKey: string;
  initialQuote: string;
  placeholder: string;
  onSubmit: (body: string) => Promise<void>;
  onCancel: () => void;
}) {
  const [body, setBody] = useState(() => {
    const saved = drafts.get(draftKey);
    if (saved !== undefined && saved.trim() !== "") return saved;
    if (initialQuote) drafts.set(draftKey, initialQuote);
    return initialQuote;
  });
  const textarea = useRef<HTMLTextAreaElement>(null);

  useEffect(() => {
    const el = textarea.current;
    if (!el) return;
    el.focus();
    el.setSelectionRange(el.value.length, el.value.length);
  }, []);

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

  const canSend = body.trim() !== "";

  const submit = () => {
    if (!canSend) return;
    const submitted = body;
    drafts.delete(draftKey);
    onCancel();
    void onSubmit(submitted).catch(() => {
      if (!drafts.has(draftKey)) drafts.set(draftKey, submitted);
    });
  };

  return (
    <div className="flex flex-col gap-2 font-sans">
      <MentionTextarea
        ref={textarea}
        value={body}
        placeholder={placeholder}
        aria-label={placeholder}
        onValueChange={change}
        onKeyDown={(event) => {
          if (event.key === "Escape") {
            event.preventDefault();
            onCancel();
          } else if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) {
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
          <span className="ml-0.5">to reply</span>
        </span>
        <Button size="sm" onClick={onCancel}>
          Cancel
        </Button>
        <Button variant="primary" size="sm" disabled={!canSend} onClick={submit}>
          Reply
        </Button>
      </div>
    </div>
  );
}

function CommentView({
  comment,
  deleting,
  onEdit,
  onDelete,
  onReact,
}: {
  comment: ReviewComment;
  deleting: boolean;
  onEdit: ((body: string) => Promise<void>) | null;
  onDelete: (() => Promise<void>) | null;
  onReact: ((content: ReactionContent, reacted: boolean) => void) | null;
}) {
  const [editing, setEditing] = useState(false);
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
          {(!editing || deleting) && (
            <CommentActions
              className="ml-auto"
              comment={comment}
              deleting={deleting}
              onEdit={onEdit ? () => setEditing(true) : undefined}
              onDelete={onDelete}
              onReact={onReact}
            />
          )}
        </div>
        {deleting ? null : editing && onEdit ? (
          <CommentEditForm initialBody={comment.body ?? ""} onSave={onEdit} onCancel={() => setEditing(false)} />
        ) : (
          <Markdown html={comment.bodyHTML} className={cn("mt-0.5", comment.isSending && "opacity-75")} />
        )}
        {!deleting && reactions.length > 0 && (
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

export interface FloatingCardChrome {
  /** Whether this floating window is currently hovered or focused. */
  active?: boolean;
  /** Starts dragging the floating window from its title bar. */
  onDragStart: (event: React.PointerEvent) => void;
  /** Double-click handler to snap the floating window back to its default anchor position. */
  onResetPosition?: () => void;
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
  /** Present when rendered as a draggable floating window over the diff. */
  floating?: FloatingCardChrome;
}

export const ThreadCard = memo(function ThreadCard({
  thread,
  hasPendingReview,
  actions,
  location,
  expanded,
  onExpandedChange,
  floating,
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
    <div
      className={cn(
        "overflow-hidden rounded-lg border bg-raised font-sans",
        floating
          ? cn(
              "floating-comment-window",
              floating.active ? "border-accent/60" : "border-line",
            )
          : "border-line shadow-[0_1px_2px_rgb(0_0_0/0.04)]",
      )}
    >
      {expanded !== null &&
        (floating ? (
          <div
            className="relative flex h-[26px] cursor-grab items-center gap-1.5 border-b border-line-soft bg-panel px-2.5 text-[11px] text-fg-2 select-none active:cursor-grabbing"
            onPointerDown={floating.onDragStart}
            onDoubleClick={floating.onResetPosition}
          >
            <span
              aria-hidden="true"
              className={cn(
                "pointer-events-none absolute top-1/2 left-1/2 h-[3px] w-7 -translate-x-1/2 -translate-y-1/2 rounded-full transition-colors",
                floating.active ? "bg-fg-3/50" : "bg-fg-3/30",
              )}
            />
            {thread.subjectType === "FILE" && <span className="truncate font-medium">Whole file</span>}
            {thread.isOutdated && <Badge>Outdated</Badge>}
            {thread.isResolved && (
              <span className="inline-flex items-center gap-1 text-add">
                <Check size={11} /> Resolved
              </span>
            )}
            <div className="ml-auto flex items-center" onPointerDown={(e) => e.stopPropagation()}>
              <button
                type="button"
                className="flex items-center gap-1 hover:text-fg"
                onClick={() => setExpanded(false)}
              >
                Hide
              </button>
            </div>
          </div>
        ) : (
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
        ))}
      <div className={cn("divide-y divide-line-soft", floating && "max-h-[360px] overflow-y-auto")}>
        {thread.comments.map((comment) => (
          <CommentView
            key={comment.id}
            comment={comment}
            deleting={actions.isDeletingComment(comment.id)}
            onEdit={
              comment.viewerCanUpdate
                ? (body) => actions.updateComment(comment.id, "review-comment", body)
                : null
            }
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
