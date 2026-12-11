"use client";

import { useMemo } from "react";

import { Dialog, Kbd } from "@/components/ui";
import { shortcutKeys, useCommandList, type Command } from "@/lib/commands";

/** Lists every shortcut currently in effect, straight from the command registry. */
export function ShortcutsHelp({ onClose }: { onClose: () => void }) {
  const commands = useCommandList();

  const groups = useMemo(() => {
    const byGroup = new Map<string, Command[]>();
    for (const command of commands) {
      if (!command.shortcut || command.hidden) continue;
      const list = byGroup.get(command.group);
      if (list) list.push(command);
      else byGroup.set(command.group, [command]);
    }
    return [...byGroup.entries()];
  }, [commands]);

  return (
    <Dialog onClose={onClose} label="Keyboard shortcuts" className="max-w-[640px]">
      <div className="border-b border-line-soft px-4 py-3 text-[15px] font-semibold">Keyboard shortcuts</div>
      <div className="grid grid-cols-2 gap-x-8 gap-y-5 overflow-y-auto p-4">
        {groups.map(([group, list]) => (
          <div key={group}>
            <div className="mb-1.5 text-[11px] font-semibold tracking-wide text-fg-3 uppercase">{group}</div>
            <div className="flex flex-col">
              {list.map((command) => (
                <div key={command.id} className="flex min-h-7 items-center gap-3 py-0.5">
                  <span className="min-w-0 flex-1 text-fg-2">{command.title}</span>
                  <span className="flex shrink-0 items-center gap-1">
                    {[command.shortcut!, ...(command.extraShortcuts ?? [])].map((shortcut, index) => (
                      <span key={shortcutKeys(shortcut).join("+")} className="flex items-center gap-1">
                        {index > 0 && <span className="text-[11px] text-fg-3">/</span>}
                        {shortcutKeys(shortcut).map((keyLabel) => (
                          <Kbd key={keyLabel}>{keyLabel}</Kbd>
                        ))}
                      </span>
                    ))}
                  </span>
                </div>
              ))}
            </div>
          </div>
        ))}
      </div>
    </Dialog>
  );
}
