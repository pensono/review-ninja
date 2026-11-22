import { useEffect, useSyncExternalStore } from "react";

import type { ChangedFile } from "@/lib/github/types";

/** The files of the pull request on screen, offered by the palette for quick jumps. */
export interface PaletteFiles {
  files: readonly ChangedFile[];
  open: (path: string) => void;
}

let current: PaletteFiles | null = null;
const listeners = new Set<() => void>();

function publish(next: PaletteFiles | null) {
  current = next;
  listeners.forEach((listener) => listener());
}

/** Offers files to the palette for as long as the calling component is mounted. */
export function useProvidePaletteFiles(value: PaletteFiles) {
  useEffect(() => {
    publish(value);
    return () => {
      if (current === value) publish(null);
    };
  }, [value]);
}

export function usePaletteFiles(): PaletteFiles | null {
  return useSyncExternalStore(
    (listener) => {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
    () => current,
    () => null,
  );
}

export type PaletteMode = "all" | "files";

let openPalette: ((mode: PaletteMode) => void) | null = null;

/** Lets the shell, which owns the palette, expose how to open it. */
export function registerPaletteOpener(open: ((mode: PaletteMode) => void) | null) {
  openPalette = open;
}

export function showPalette(mode: PaletteMode) {
  openPalette?.(mode);
}
