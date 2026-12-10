"use client";

import { AlertTriangle, Image as ImageIcon, ImagePlus, Users, X } from "lucide-react";
import {
  createContext,
  forwardRef,
  useCallback,
  useContext,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type ClipboardEvent,
  type DragEvent,
  type KeyboardEvent,
  type ReactNode,
  type TextareaHTMLAttributes,
} from "react";
import { createPortal } from "react-dom";

import { Avatar, Spinner } from "@/components/ui";
import { api } from "@/lib/api";
import {
  MAX_IMAGE_BYTES,
  attachmentMarkdown,
  attachmentPlaceholder,
  composeCommentWithAttachments,
  isSupportedImageFile,
  removeAttachmentPlaceholder,
  replaceAttachmentPlaceholder,
  splitCommentAttachments,
  type CommentAttachmentToken,
} from "@/lib/attachments";
import type { PullDetail, PullRef, ReviewerCandidate } from "@/lib/github/types";
import {
  activeMention,
  applyMention,
  mentionCandidateKey,
  mentionHandle,
  mergeMentionCandidates,
  pullMentionParticipants,
  rankMentionCandidates,
  type MentionCandidate,
  type MentionRange,
} from "@/lib/mentions";
import { cn } from "@/lib/util";

interface MentionContextValue {
  owner: string;
  pullRef: PullRef;
  candidates: readonly MentionCandidate[];
  isLoading: boolean;
  ensureLoaded: () => void;
}

const MentionContext = createContext<MentionContextValue | null>(null);

const remoteCache = new Map<string, ReviewerCandidate[]>();
const remoteInFlight = new Map<string, Promise<ReviewerCandidate[]>>();

/** Provides PR participants immediately and lazily fetches org/repo mentionable users on first `@`. */
export function MentionProvider({ pull, children }: { pull: PullDetail; children: ReactNode }) {
  const pullKey = `${pull.owner}/${pull.repo}#${pull.number}`;
  const [loaded, setLoaded] = useState<{ key: string; list: ReviewerCandidate[] } | null>(() => {
    const cached = remoteCache.get(pullKey);
    return cached ? { key: pullKey, list: cached } : null;
  });
  const [loadingKey, setLoadingKey] = useState<string | null>(() => (remoteInFlight.has(pullKey) ? pullKey : null));

  const participants = useMemo(() => pullMentionParticipants(pull), [pull]);
  const candidates = useMemo(() => {
    const remote = loaded?.key === pullKey ? loaded.list : (remoteCache.get(pullKey) ?? []);
    return mergeMentionCandidates(participants, remote);
  }, [participants, loaded, pullKey]);

  const isLoading = loadingKey === pullKey && loaded?.key !== pullKey && !remoteCache.has(pullKey);

  const mountedRef = useRef(true);
  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  const ensureLoaded = useCallback(() => {
    if (remoteCache.has(pullKey)) {
      const cached = remoteCache.get(pullKey)!;
      setLoaded((prev) => (prev?.key === pullKey ? prev : { key: pullKey, list: cached }));
      setLoadingKey((prev) => (prev === pullKey ? null : prev));
      return;
    }
    setLoadingKey(pullKey);
    let promise = remoteInFlight.get(pullKey);
    if (!promise) {
      promise = api
        .reviewerCandidates({ owner: pull.owner, repo: pull.repo, number: pull.number })
        .then((fetched) => {
          remoteCache.set(pullKey, fetched);
          return fetched;
        })
        .catch(() => [] as ReviewerCandidate[])
        .finally(() => {
          remoteInFlight.delete(pullKey);
        });
      remoteInFlight.set(pullKey, promise);
    }
    void promise.then((fetched) => {
      if (mountedRef.current) {
        setLoaded({ key: pullKey, list: fetched });
        setLoadingKey((prev) => (prev === pullKey ? null : prev));
      }
    });
  }, [pullKey, pull.owner, pull.repo, pull.number]);

  const pullRef = useMemo<PullRef>(
    () => ({ owner: pull.owner, repo: pull.repo, number: pull.number }),
    [pull.owner, pull.repo, pull.number],
  );

  const value = useMemo(
    () => ({ owner: pull.owner, pullRef, candidates, isLoading, ensureLoaded }),
    [pull.owner, pullRef, candidates, isLoading, ensureLoaded],
  );

  return <MentionContext.Provider value={value}>{children}</MentionContext.Provider>;
}

const MIRROR_STYLES: ReadonlyArray<keyof CSSStyleDeclaration> = [
  "boxSizing",
  "width",
  "fontFamily",
  "fontSize",
  "fontWeight",
  "fontStyle",
  "letterSpacing",
  "lineHeight",
  "paddingTop",
  "paddingRight",
  "paddingBottom",
  "paddingLeft",
  "borderTopWidth",
  "borderRightWidth",
  "borderBottomWidth",
  "borderLeftWidth",
  "textTransform",
  "wordSpacing",
  "tabSize",
];

/** Measures the viewport rectangle of the character at `index` inside a `<textarea>`. */
function caretViewportRect(
  textarea: HTMLTextAreaElement,
  index: number,
): { left: number; top: number; bottom: number } {
  const box = textarea.getBoundingClientRect();
  const computed = window.getComputedStyle(textarea);
  const mirror = document.createElement("div");
  mirror.style.position = "fixed";
  mirror.style.visibility = "hidden";
  mirror.style.pointerEvents = "none";
  mirror.style.whiteSpace = "pre-wrap";
  mirror.style.wordWrap = "break-word";
  mirror.style.overflowWrap = "break-word";
  mirror.style.top = "0";
  mirror.style.left = "-9999px";
  for (const prop of MIRROR_STYLES) {
    const val = computed[prop];
    if (typeof val === "string") {
      (mirror.style as unknown as Record<string, string>)[prop as string] = val;
    }
  }
  mirror.style.width = `${textarea.clientWidth}px`;

  const prefix = textarea.value.slice(0, index);
  mirror.textContent = prefix;
  const marker = document.createElement("span");
  marker.textContent = textarea.value[index] || "\u200b";
  mirror.appendChild(marker);
  document.body.appendChild(mirror);

  const lineHeight = parseFloat(computed.lineHeight) || parseFloat(computed.fontSize) * 1.4 || 18;
  const top = box.top + marker.offsetTop - textarea.scrollTop;
  const left = box.left + marker.offsetLeft - textarea.scrollLeft;
  document.body.removeChild(mirror);

  return {
    left: Math.max(box.left, Math.min(left, box.right - 20)),
    top: Math.max(box.top, Math.min(top, box.bottom)),
    bottom: Math.max(box.top + lineHeight, Math.min(top + lineHeight, box.bottom)),
  };
}

function hasFilePayload(dataTransfer: DataTransfer | null): boolean {
  if (!dataTransfer) return false;
  return Array.from(dataTransfer.types).includes("Files");
}

function randomUploadToken(): string {
  if (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function") {
    return crypto.randomUUID().slice(0, 8);
  }
  return Math.random().toString(36).slice(2, 10);
}

export interface MentionTextareaProps
  extends Omit<TextareaHTMLAttributes<HTMLTextAreaElement>, "value" | "onChange"> {
  value: string;
  onValueChange: (value: string) => void;
}

const MENU_WIDTH = 264;
const MENU_MAX_HEIGHT = 252;

/** Drop-in `<textarea>` with caret-anchored `@mention` typeahead and drag-and-drop / paste image upload. */
export const MentionTextarea = forwardRef<HTMLTextAreaElement, MentionTextareaProps>(function MentionTextarea(
  {
    value,
    onValueChange,
    onKeyDown,
    onBlur,
    onClick,
    onKeyUp,
    onSelect,
    onDragEnter,
    onDragOver,
    onDragLeave,
    onDrop,
    onPaste,
    disabled,
    className,
    ...rest
  },
  forwardedRef,
) {
  const mentionCtx = useContext(MentionContext);
  const innerRef = useRef<HTMLTextAreaElement | null>(null);
  const dismissedStartRef = useRef<number | null>(null);
  const valueRef = useRef(value);
  const mountedRef = useRef(true);
  const previewUrlsRef = useRef<Map<string, string>>(new Map());

  useLayoutEffect(() => {
    valueRef.current = value;
  }, [value]);

  useEffect(() => {
    mountedRef.current = true;
    const previews = previewUrlsRef.current;
    return () => {
      mountedRef.current = false;
      for (const objectUrl of previews.values()) {
        URL.revokeObjectURL(objectUrl);
      }
      previews.clear();
    };
  }, []);

  const [activeRange, setActiveRange] = useState<MentionRange | null>(null);
  const [highlightState, setHighlightState] = useState<{ query: string; index: number }>({ query: "", index: 0 });
  const [coords, setCoords] = useState<{ top: number; left: number; openAbove: boolean } | null>(null);
  const [isDropTargeted, setIsDropTargeted] = useState(false);
  const [uploadError, setUploadError] = useState<string | null>(null);
  const [previews, setPreviews] = useState<Record<string, string>>({});

  const canUploadImages = Boolean(mentionCtx && !disabled);
  const { prose, attachments } = useMemo(() => splitCommentAttachments(value), [value]);

  const commitValue = useCallback(
    (next: string) => {
      valueRef.current = next;
      onValueChange(next);
    },
    [onValueChange],
  );

  const commitProse = useCallback(
    (nextProse: string) => {
      const currentAttachments = splitCommentAttachments(valueRef.current).attachments;
      commitValue(composeCommentWithAttachments(nextProse, currentAttachments));
    },
    [commitValue],
  );

  const removeAttachment = useCallback(
    (token: CommentAttachmentToken) => {
      const cleaned = removeAttachmentPlaceholder(valueRef.current, token.rawMarkdown);
      commitValue(cleaned);
    },
    [commitValue],
  );

  const uploadFiles = useCallback(
    (files: File[]) => {
      if (!mentionCtx || disabled || files.length === 0) return;
      const supported = files.filter(isSupportedImageFile);
      if (supported.length === 0) {
        setUploadError("Unsupported image format. Drop a PNG, JPEG, GIF, WebP, or SVG.");
        return;
      }

      setUploadError(null);

      for (const file of supported) {
        if (file.size === 0) {
          setUploadError("The image file is empty.");
          continue;
        }
        if (file.size > MAX_IMAGE_BYTES) {
          setUploadError("Image exceeds GitHub's 10 MB limit.");
          continue;
        }

        const filename = file.name || "screenshot.png";
        const token = randomUploadToken();
        const placeholder = attachmentPlaceholder(filename, token);
        const placeholderUrl = `#uploading-${token}`;
        const previewUrl = URL.createObjectURL(file);
        previewUrlsRef.current.set(placeholderUrl, previewUrl);
        setPreviews((prev) => ({ ...prev, [placeholderUrl]: previewUrl }));

        const current = valueRef.current;
        const sep = current.length > 0 && !current.endsWith("\n") ? "\n" : "";
        commitValue(`${current}${sep}${placeholder}`);

        const pullRef = mentionCtx.pullRef;
        void api
          .uploadAttachment(pullRef, file)
          .then(({ url }) => {
            if (!mountedRef.current) return;
            previewUrlsRef.current.set(url, previewUrl);
            setPreviews((prev) => ({ ...prev, [url]: previewUrl }));
            const markdown = attachmentMarkdown(filename, url);
            const updated = replaceAttachmentPlaceholder(valueRef.current, placeholder, markdown);
            if (updated !== valueRef.current) {
              commitValue(updated);
            }
          })
          .catch((error: unknown) => {
            if (!mountedRef.current) return;
            const cleaned = removeAttachmentPlaceholder(valueRef.current, placeholder);
            if (cleaned !== valueRef.current) {
              commitValue(cleaned);
            }
            const message = error instanceof Error ? error.message : "Could not upload image.";
            setUploadError(message);
          });
      }
    },
    [mentionCtx, disabled, commitValue],
  );

  const setRefs = useCallback(
    (node: HTMLTextAreaElement | null) => {
      innerRef.current = node;
      if (typeof forwardedRef === "function") forwardedRef(node);
      else if (forwardedRef) forwardedRef.current = node;
    },
    [forwardedRef],
  );

  const matches = useMemo(() => {
    if (!mentionCtx || !activeRange || disabled) return [];
    return rankMentionCandidates(mentionCtx.candidates, activeRange.query, mentionCtx.owner, 8);
  }, [mentionCtx, activeRange, disabled]);

  const rawHighlight = activeRange && highlightState.query === activeRange.query ? highlightState.index : 0;
  const highlight = matches.length > 0 ? Math.min(rawHighlight, matches.length - 1) : 0;
  const isLoading = Boolean(mentionCtx?.isLoading);
  const isOpen = Boolean(activeRange && (matches.length > 0 || isLoading) && !disabled);

  const syncMention = useCallback(
    (text: string, selectionStart: number | null, selectionEnd: number | null) => {
      if (!mentionCtx || disabled || selectionStart === null || selectionStart !== selectionEnd) {
        dismissedStartRef.current = null;
        setActiveRange(null);
        return;
      }
      const range = activeMention(text, selectionStart);
      if (!range) {
        dismissedStartRef.current = null;
        setActiveRange(null);
        return;
      }
      if (dismissedStartRef.current === range.start) {
        setActiveRange(null);
        return;
      }
      dismissedStartRef.current = null;
      mentionCtx.ensureLoaded();
      setActiveRange((prev) =>
        prev && prev.start === range.start && prev.end === range.end && prev.query === range.query ? prev : range,
      );
    },
    [mentionCtx, disabled],
  );

  const updatePosition = useCallback(() => {
    const el = innerRef.current;
    if (!el || !activeRange) return;
    const caret = caretViewportRect(el, activeRange.start);
    const spaceBelow = window.innerHeight - caret.bottom;
    const estimatedHeight = matches.length * 32 + (isLoading ? 34 : 0) + 16;
    const openAbove = spaceBelow < Math.min(MENU_MAX_HEIGHT, estimatedHeight) && caret.top > spaceBelow;
    const left = Math.max(8, Math.min(caret.left, window.innerWidth - MENU_WIDTH - 8));
    setCoords({ top: openAbove ? caret.top - 4 : caret.bottom + 4, left, openAbove });
  }, [activeRange, matches.length, isLoading]);

  useLayoutEffect(() => {
    if (!isOpen) return;
    updatePosition();
    window.addEventListener("scroll", updatePosition, true);
    window.addEventListener("resize", updatePosition);
    return () => {
      window.removeEventListener("scroll", updatePosition, true);
      window.removeEventListener("resize", updatePosition);
    };
  }, [isOpen, updatePosition]);

  const accept = useCallback(
    (candidate: MentionCandidate) => {
      if (!mentionCtx || !activeRange) return;
      const handle = mentionHandle(candidate, mentionCtx.owner);
      const next = applyMention(prose, activeRange, handle);
      setActiveRange(null);
      dismissedStartRef.current = null;
      commitProse(next.text);
      requestAnimationFrame(() => {
        const el = innerRef.current;
        if (!el) return;
        el.focus();
        el.setSelectionRange(next.cursor, next.cursor);
      });
    },
    [mentionCtx, activeRange, prose, commitProse],
  );

  const handleKeyDown = (event: KeyboardEvent<HTMLTextAreaElement>) => {
    if (isOpen) {
      if (matches.length > 0 && event.key === "ArrowDown") {
        event.preventDefault();
        setHighlightState({
          query: activeRange!.query,
          index: (highlight + 1) % matches.length,
        });
        return;
      }
      if (matches.length > 0 && event.key === "ArrowUp") {
        event.preventDefault();
        setHighlightState({
          query: activeRange!.query,
          index: (highlight - 1 + matches.length) % matches.length,
        });
        return;
      }
      if (matches.length > 0 && ((event.key === "Enter" && !event.metaKey && !event.ctrlKey) || event.key === "Tab")) {
        event.preventDefault();
        event.stopPropagation();
        if (matches[highlight]) accept(matches[highlight]);
        return;
      }
      if (event.key === "Escape") {
        event.preventDefault();
        event.stopPropagation();
        dismissedStartRef.current = activeRange?.start ?? null;
        setActiveRange(null);
        return;
      }
      if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) {
        setActiveRange(null);
      }
    }
    onKeyDown?.(event);
  };

  const handleDragEnter = (event: DragEvent<HTMLTextAreaElement>) => {
    if (canUploadImages && hasFilePayload(event.dataTransfer)) {
      event.preventDefault();
      setIsDropTargeted(true);
    }
    onDragEnter?.(event);
  };

  const handleDragOver = (event: DragEvent<HTMLTextAreaElement>) => {
    if (canUploadImages && hasFilePayload(event.dataTransfer)) {
      event.preventDefault();
      event.dataTransfer.dropEffect = "copy";
      if (!isDropTargeted) setIsDropTargeted(true);
    }
    onDragOver?.(event);
  };

  const handleDragLeave = (event: DragEvent<HTMLTextAreaElement>) => {
    setIsDropTargeted(false);
    onDragLeave?.(event);
  };

  const handleDrop = (event: DragEvent<HTMLTextAreaElement>) => {
    setIsDropTargeted(false);
    if (canUploadImages && event.dataTransfer.files.length > 0) {
      event.preventDefault();
      event.stopPropagation();
      uploadFiles(Array.from(event.dataTransfer.files));
      return;
    }
    onDrop?.(event);
  };

  const handlePaste = (event: ClipboardEvent<HTMLTextAreaElement>) => {
    if (canUploadImages && event.clipboardData) {
      const files: File[] = [];
      for (const item of Array.from(event.clipboardData.items)) {
        if (item.kind === "file") {
          const file = item.getAsFile();
          if (file && isSupportedImageFile(file)) files.push(file);
        }
      }
      if (files.length > 0) {
        event.preventDefault();
        uploadFiles(files);
        return;
      }
    }
    onPaste?.(event);
  };

  return (
    <div className="flex w-full flex-col gap-1.5">
      <div className="relative w-full">
        <textarea
          ref={setRefs}
          value={prose}
          disabled={disabled}
          onChange={(event) => {
            const nextProse = event.target.value;
            commitProse(nextProse);
            syncMention(nextProse, event.target.selectionStart, event.target.selectionEnd);
          }}
          onSelect={(event) => {
            syncMention(
              event.currentTarget.value,
              event.currentTarget.selectionStart,
              event.currentTarget.selectionEnd,
            );
            onSelect?.(event);
          }}
          onClick={(event) => {
            syncMention(
              event.currentTarget.value,
              event.currentTarget.selectionStart,
              event.currentTarget.selectionEnd,
            );
            onClick?.(event);
          }}
          onKeyUp={(event) => {
            if (event.key !== "ArrowDown" && event.key !== "ArrowUp" && event.key !== "Escape") {
              syncMention(
                event.currentTarget.value,
                event.currentTarget.selectionStart,
                event.currentTarget.selectionEnd,
              );
            }
            onKeyUp?.(event);
          }}
          onKeyDown={handleKeyDown}
          onDragEnter={handleDragEnter}
          onDragOver={handleDragOver}
          onDragLeave={handleDragLeave}
          onDrop={handleDrop}
          onPaste={handlePaste}
          onBlur={(event) => {
            setActiveRange(null);
            onBlur?.(event);
          }}
          className={cn(
            "text-fg",
            className,
            isDropTargeted && "border-accent ring-2 ring-accent/25",
          )}
          {...rest}
        />
        {isDropTargeted && (
          <div className="pointer-events-none absolute inset-0 flex items-center justify-center rounded-md bg-accent/8">
            <span className="inline-flex items-center gap-1.5 rounded-full border border-accent/30 bg-raised/95 px-2.5 py-1 text-[12px] font-medium text-accent shadow-sm">
              <ImagePlus size={13} />
              Drop image to upload
            </span>
          </div>
        )}
      </div>
      {attachments.length > 0 && (
        <div className="flex flex-wrap items-center gap-1.5">
          {attachments.map((item, idx) => {
            const preview = previews[item.url];
            return (
              <span
                key={`${item.url}-${idx}`}
                title={item.isUploading ? item.label : `${item.label} (attached image)`}
                className={cn(
                  "inline-flex max-w-[220px] items-center gap-1.5 rounded-md border px-1.5 py-0.5 text-[11.5px] font-medium",
                  item.isUploading
                    ? "border-line bg-hover/60 text-fg-2"
                    : "border-accent/35 bg-accent/12 text-fg",
                )}
              >
                {item.isUploading ? (
                  <Spinner className="size-3 shrink-0" />
                ) : preview ? (
                  // eslint-disable-next-line @next/next/no-img-element
                  <img
                    src={preview}
                    alt=""
                    className="size-3.5 shrink-0 rounded-[2px] object-cover"
                  />
                ) : (
                  <ImageIcon size={12} className="shrink-0 text-accent" />
                )}
                <span className="truncate">{item.label}</span>
                {!disabled && (
                  <button
                    type="button"
                    aria-label={`Remove ${item.label}`}
                    onClick={() => removeAttachment(item)}
                    className="shrink-0 rounded p-0.5 text-fg-3 hover:bg-hover hover:text-fg"
                  >
                    <X size={10.5} />
                  </button>
                )}
              </span>
            );
          })}
        </div>
      )}
      {uploadError && (
        <div role="alert" className="flex items-center gap-1.5 px-0.5 text-[11px] text-danger">
          <AlertTriangle size={12} className="shrink-0" />
          <span className="min-w-0 flex-1">{uploadError}</span>
          <button
            type="button"
            aria-label="Dismiss upload error"
            onClick={() => setUploadError(null)}
            className="shrink-0 rounded p-0.5 hover:bg-hover"
          >
            <X size={11} />
          </button>
        </div>
      )}
      {isOpen &&
        coords &&
        mentionCtx &&
        createPortal(
          <div
            role="listbox"
            aria-label="Mention suggestions"
            style={{
              position: "fixed",
              left: coords.left,
              top: coords.top,
              width: MENU_WIDTH,
              transform: coords.openAbove ? "translateY(-100%)" : undefined,
            }}
            className="z-50 overflow-hidden rounded-lg border border-line bg-raised p-1 shadow-lg"
          >
            {matches.map((candidate, index) => {
              const active = index === highlight;
              const handle = mentionHandle(candidate, mentionCtx.owner);
              const key = mentionCandidateKey(candidate);
              return (
                <button
                  key={key}
                  type="button"
                  role="option"
                  aria-selected={active}
                  onMouseDown={(event) => {
                    // Prevent textarea blur before the mention is inserted.
                    event.preventDefault();
                    accept(candidate);
                  }}
                  onMouseEnter={() => {
                    if (activeRange) {
                      setHighlightState({ query: activeRange.query, index });
                    }
                  }}
                  className={cn(
                    "flex w-full items-center gap-2 rounded-md px-2 py-1 text-left text-[12.5px]",
                    active ? "bg-accent text-white" : "text-fg hover:bg-hover",
                  )}
                >
                  {candidate.isTeam && !candidate.avatarUrl ? (
                    <span
                      className={cn(
                        "flex size-[18px] shrink-0 items-center justify-center rounded-full",
                        active ? "bg-white/20 text-white" : "bg-hover text-fg-2",
                      )}
                    >
                      <Users size={11} />
                    </span>
                  ) : (
                    <Avatar src={candidate.avatarUrl} name={candidate.name ?? candidate.login} size={18} />
                  )}
                  <span className="min-w-0 flex-1 truncate">
                    <span className="font-medium">{handle}</span>
                    {candidate.name && candidate.name !== candidate.login && (
                      <span className={cn("ml-1.5 text-[11.5px]", active ? "text-white/80" : "text-fg-2")}>
                        {candidate.name}
                      </span>
                    )}
                  </span>
                  {candidate.isTeam && (
                    <span className={cn("shrink-0 text-[10.5px]", active ? "text-white/75" : "text-fg-3")}>
                      Team
                    </span>
                  )}
                </button>
              );
            })}
            {isLoading && (
              <div
                onMouseDown={(event) => event.preventDefault()}
                className={cn(
                  "flex items-center gap-1.5 px-2 py-1.5 text-[11.5px] text-fg-3",
                  matches.length > 0 && "mt-0.5 border-t border-line-soft pt-1.5",
                )}
              >
                <Spinner className="size-3" />
                <span>{matches.length === 0 ? "Loading people…" : "Loading more…"}</span>
              </div>
            )}
          </div>,
          document.body,
        )}
    </div>
  );
});
