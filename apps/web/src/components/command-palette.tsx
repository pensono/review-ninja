"use client";

import { CornerDownLeft, GitPullRequest, Search, Terminal } from "lucide-react";
import { useRouter } from "next/navigation";
import { useEffect, useMemo, useRef, useState, type ReactNode } from "react";

import { StatusBadge } from "@/components/pull/file-tree";
import { Dialog, Kbd, PullStateIcon } from "@/components/ui";
import { shortcutKeys, useCommandList } from "@/lib/commands";
import { useInbox } from "@/lib/inbox";
import { usePaletteFiles, type PaletteMode } from "@/lib/palette";
import { basename, cn, dirname, fuzzyScore, parsePullRef, pullHref } from "@/lib/util";

interface Entry {
  id: string;
  group: string;
  icon: ReactNode;
  title: string;
  detail?: string;
  keys?: string[];
  /** Text the query is matched against. */
  search: string;
  run: () => void;
}

const MAX_RESULTS = 60;

export function CommandPalette({ mode, onClose }: { mode: PaletteMode; onClose: () => void }) {
  const router = useRouter();
  const commands = useCommandList();
  const files = usePaletteFiles();
  const inbox = useInbox();
  const [query, setQuery] = useState("");
  const [cursor, setCursor] = useState(0);
  const list = useRef<HTMLDivElement>(null);

  const entries = useMemo<Entry[]>(() => {
    const out: Entry[] = [];
    for (const file of files?.files ?? []) {
      out.push({
        id: `file:${file.path}`,
        group: "Files",
        icon: <StatusBadge status={file.status} />,
        title: basename(file.path),
        detail: dirname(file.path),
        search: file.path,
        run: () => files!.open(file.path),
      });
    }
    if (mode === "files") return out;

    for (const command of commands) {
      if (command.hidden) continue;
      out.push({
        id: `command:${command.id}`,
        group: command.group,
        icon: <Terminal size={13} className="text-fg-3" />,
        title: command.title,
        keys: command.shortcut ? shortcutKeys(command.shortcut) : undefined,
        search: command.title,
        run: command.run,
      });
    }

    const seen = new Set<string>();
    for (const pull of inbox.sections.flatMap((section) => section.data?.pulls ?? [])) {
      if (seen.has(pull.id)) continue;
      seen.add(pull.id);
      out.push({
        id: `pull:${pull.id}`,
        group: "Pull requests",
        icon: <PullStateIcon state={pull.state} isDraft={pull.isDraft} size={13} />,
        title: pull.title,
        detail: `${pull.owner}/${pull.repo} #${pull.number}`,
        search: `${pull.title} ${pull.owner}/${pull.repo}#${pull.number}`,
        run: () => router.push(pullHref(pull)),
      });
    }
    return out;
  }, [files, commands, inbox.sections, mode, router]);

  const results = useMemo(() => {
    const text = query.trim();
    const direct = parsePullRef(text);
    const out: Entry[] = [];
    if (direct) {
      out.push({
        id: "direct",
        group: "Open",
        icon: <GitPullRequest size={13} className="text-add" />,
        title: `Open ${direct.owner}/${direct.repo} #${direct.number}`,
        search: "",
        run: () => router.push(pullHref(direct)),
      });
    }
    if (!text) return [...out, ...entries.slice(0, MAX_RESULTS)];
    const scored = entries
      .map((entry) => ({ entry, score: fuzzyScore(text, entry.search) }))
      .filter((item): item is { entry: Entry; score: number } => item.score !== null)
      .sort((a, b) => b.score - a.score)
      .slice(0, MAX_RESULTS)
      .map((item) => item.entry);
    return [...out, ...scored];
  }, [query, entries, router]);

  const active = Math.min(cursor, results.length - 1);

  useEffect(() => {
    list.current?.querySelector('[data-active="true"]')?.scrollIntoView({ block: "nearest" });
  }, [active, results]);

  const choose = (entry: Entry | undefined) => {
    if (!entry) return;
    onClose();
    entry.run();
  };

  // With no query the list is in its natural order, where group headings help.
  // Once ranked by relevance, headings would break the list into fragments.
  const showGroups = query.trim() === "";

  return (
    <Dialog onClose={onClose} label="Command palette" align="top" className="max-w-[620px]">
      <label className="flex h-12 shrink-0 items-center gap-2.5 border-b border-line-soft px-4">
        <Search size={15} className="shrink-0 text-fg-3" />
        <input
          autoFocus
          value={query}
          onChange={(event) => {
            setQuery(event.target.value);
            setCursor(0);
          }}
          onKeyDown={(event) => {
            if (event.key === "ArrowDown") {
              event.preventDefault();
              setCursor(Math.min(active + 1, results.length - 1));
            } else if (event.key === "ArrowUp") {
              event.preventDefault();
              setCursor(Math.max(active - 1, 0));
            } else if (event.key === "Enter") {
              event.preventDefault();
              choose(results[active]);
            }
          }}
          placeholder={
            mode === "files"
              ? "Go to file…"
              : "Search files, pull requests and commands, or paste a pull request URL"
          }
          className="selectable min-w-0 flex-1 bg-transparent text-sm outline-none placeholder:text-fg-3"
        />
      </label>

      <div ref={list} className="max-h-[420px] min-h-0 overflow-y-auto p-1.5">
        {results.map((entry, index) => (
          <div key={entry.id}>
            {showGroups && entry.group !== results[index - 1]?.group && (
              <div className="px-2.5 pt-2 pb-1 text-[11px] font-semibold text-fg-3">{entry.group}</div>
            )}
            <div
              role="option"
              aria-selected={index === active}
              data-active={index === active}
              onMouseMove={() => setCursor(index)}
              onClick={() => choose(entry)}
              className={cn(
                "flex h-8 items-center gap-2.5 rounded-md px-2.5",
                index === active && "bg-accent text-accent-fg",
              )}
            >
              <span className={cn("flex w-4 shrink-0 justify-center", index === active && "[&_*]:text-accent-fg")}>
                {entry.icon}
              </span>
              <span className="truncate">{entry.title}</span>
              {entry.detail && (
                <span className={cn("truncate text-xs", index === active ? "text-accent-fg/75" : "text-fg-3")}>
                  {entry.detail}
                </span>
              )}
              <span className="ml-auto flex shrink-0 items-center gap-1">
                {index === active ? (
                  <CornerDownLeft size={12} className="text-accent-fg/75" />
                ) : (
                  entry.keys?.map((keyLabel) => <Kbd key={keyLabel}>{keyLabel}</Kbd>)
                )}
              </span>
            </div>
          </div>
        ))}
        {results.length === 0 && <div className="px-3 py-6 text-center text-fg-3">No results</div>}
      </div>
    </Dialog>
  );
}
