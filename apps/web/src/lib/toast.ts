import { useSyncExternalStore } from "react";

export interface Toast {
  id: number;
  message: string;
  kind: "error" | "info" | "success";
}

const DURATION_MS = 6000;
const SUCCESS_DURATION_MS = 3000;

let toasts: Toast[] = [];
let nextId = 1;
const listeners = new Set<() => void>();

function publish(next: Toast[]) {
  toasts = next;
  listeners.forEach((listener) => listener());
}

export function dismissToast(id: number) {
  publish(toasts.filter((toast) => toast.id !== id));
}

export function showToast(message: string, kind: Toast["kind"] = "info") {
  const id = nextId++;
  publish([...toasts, { id, message, kind }]);
  setTimeout(() => dismissToast(id), kind === "success" ? SUCCESS_DURATION_MS : DURATION_MS);
}

export function useToasts(): Toast[] {
  return useSyncExternalStore(
    (listener) => {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
    () => toasts,
    () => toasts,
  );
}
