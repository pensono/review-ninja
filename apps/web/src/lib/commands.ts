import { useEffect, useSyncExternalStore } from "react";

import { isTyping } from "@/lib/util";

export interface Shortcut {
  /** `KeyboardEvent.key`, lower-cased. */
  key: string;
  /** Requires ⌘ on macOS, Ctrl elsewhere. */
  mod?: boolean;
  /** When set, Shift must match. Leave unset for symbols that need Shift to type. */
  shift?: boolean;
}

export interface Command {
  id: string;
  title: string;
  group: string;
  shortcut?: Shortcut;
  /** Additional shortcuts that also trigger this command. */
  extraShortcuts?: Shortcut[];
  /** Hidden from the palette; reachable only by its shortcut. */
  hidden?: boolean;
  run: () => void;
}

/** A plain letter key, which must be pressed without Shift. */
export function key(k: string): Shortcut {
  return { key: k, shift: false };
}

/** A symbol such as `?` or `[`, where Shift is part of typing it. */
export function symbol(k: string): Shortcut {
  return { key: k };
}

export function mod(k: string, shift = false): Shortcut {
  return { key: k, mod: true, shift };
}

const isMac = typeof navigator !== "undefined" && /Mac|iPhone|iPad/.test(navigator.platform);

const KEY_LABELS: Record<string, string> = {
  enter: "↵",
  escape: "esc",
  arrowup: "↑",
  arrowdown: "↓",
  arrowleft: "←",
  arrowright: "→",
  " ": "space",
};

/** The keys to show for a shortcut, in press order: `["⌘", "K"]`. */
export function shortcutKeys(shortcut: Shortcut): string[] {
  const keys: string[] = [];
  if (shortcut.mod) keys.push(isMac ? "⌘" : "Ctrl");
  if (shortcut.shift) keys.push("⇧");
  keys.push(KEY_LABELS[shortcut.key] ?? shortcut.key.toUpperCase());
  return keys;
}

/** A shortcut as one string for running text: `⌘⇧F`, or `Ctrl+⇧+F` off macOS. */
export function shortcutLabel(shortcut: Shortcut): string {
  return shortcutKeys(shortcut).join(isMac ? "" : "+");
}

function matches(event: KeyboardEvent, shortcut: Shortcut): boolean {
  if (event.altKey) return false;
  if (Boolean(shortcut.mod) !== (event.metaKey || event.ctrlKey)) return false;
  if (shortcut.shift !== undefined && shortcut.shift !== event.shiftKey) return false;
  return event.key.toLowerCase() === shortcut.key;
}

// Commands are registered by whichever views are mounted. The palette and the
// shortcut help read the same registry, so the three can never drift apart.
const registry = new Map<string, Command>();
const listeners = new Set<() => void>();
let snapshot: Command[] = [];

function publish() {
  snapshot = [...registry.values()];
  listeners.forEach((listener) => listener());
}

/** Registers commands for as long as the calling component is mounted. */
export function useCommands(commands: Command[]) {
  useEffect(() => {
    for (const command of commands) registry.set(command.id, command);
    publish();
    return () => {
      for (const command of commands) {
        // A newer registration under the same id must survive this cleanup.
        if (registry.get(command.id) === command) registry.delete(command.id);
      }
      publish();
    };
  }, [commands]);
}

export function useCommandList(): Command[] {
  return useSyncExternalStore(
    (listener) => {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
    () => snapshot,
    () => snapshot,
  );
}

const PRESSABLE =
  "button, a[href], select, summary, [role=button], [role=checkbox], [role=switch], [role=option], [role=menuitem], [role=tab]";

/** Space presses the focused button or checkbox, which keyboard users rely on. */
function pressesControl(event: KeyboardEvent): boolean {
  return event.key === " " && event.target instanceof Element && event.target.closest(PRESSABLE) !== null;
}

/**
 * Runs the command bound to a key press, if any. Shortcuts without a modifier
 * are ignored while the user is typing in a field.
 */
export function dispatchShortcut(event: KeyboardEvent): boolean {
  if (event.defaultPrevented || pressesControl(event)) return false;
  const typing = isTyping(event);
  for (const command of registry.values()) {
    const shortcuts = [
      ...(command.shortcut ? [command.shortcut] : []),
      ...(command.extraShortcuts ?? []),
    ];
    const matched = shortcuts.find((shortcut) => matches(event, shortcut));
    if (!matched) continue;
    if (typing && !matched.mod) continue;
    event.preventDefault();
    command.run();
    return true;
  }
  return false;
}
