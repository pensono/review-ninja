"use client";

import { GitPullRequest } from "lucide-react";
import { useRouter } from "next/navigation";
import { useEffect, useState } from "react";

import { Button, Kbd } from "@/components/ui";
import { showPalette } from "@/lib/palette";
import { setPrefs } from "@/lib/prefs";
import { parsePullRef, pullHref } from "@/lib/util";

/** The landing view: nothing is selected yet, so say how to select something. */
export function Home() {
  const router = useRouter();
  const [input, setInput] = useState("");
  const [invalid, setInvalid] = useState(false);

  // The list of pull requests is the only way forward from here, so make sure it is visible.
  useEffect(() => {
    setPrefs({ sidebarOpen: true });
  }, []);

  const submit = (event: React.FormEvent) => {
    event.preventDefault();
    const ref = parsePullRef(input);
    if (ref) router.push(pullHref(ref));
    else setInvalid(true);
  };

  return (
    <div className="flex h-full flex-col items-center justify-center gap-5 p-8 text-center">
      <GitPullRequest size={32} strokeWidth={1.5} className="text-fg-3" />
      <div>
        <div className="text-[15px] font-semibold">Choose a pull request</div>
        <div className="mt-1 text-fg-2">Pick one from the list, or open any pull request by URL.</div>
      </div>

      <form onSubmit={submit} className="flex w-full max-w-[440px] flex-col gap-1.5">
        <div className="flex gap-2">
          <input
            value={input}
            onChange={(event) => {
              setInput(event.target.value);
              setInvalid(false);
            }}
            aria-label="Pull request URL"
            aria-invalid={invalid}
            placeholder="github.com/owner/repo/pull/123  or  owner/repo#123"
            className="selectable h-8 min-w-0 flex-1 rounded-md border border-line bg-bg px-2.5 outline-none placeholder:text-fg-3 focus:border-accent"
          />
          <Button type="submit" className="h-8" disabled={!input.trim()}>
            Open
          </Button>
        </div>
        {invalid && (
          <div role="alert" className="text-left text-xs text-del">
            Enter a pull request URL, or a reference like owner/repo#123.
          </div>
        )}
      </form>

      <div className="flex items-center gap-4 text-xs text-fg-3">
        <button type="button" className="flex items-center gap-1.5 hover:text-fg-2" onClick={() => showPalette("all")}>
          <Kbd>⌘</Kbd>
          <Kbd>K</Kbd> Search everything
        </button>
        <span className="flex items-center gap-1.5">
          <Kbd>?</Kbd> Keyboard shortcuts
        </span>
      </div>
    </div>
  );
}
