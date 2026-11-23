import { useEffect, useState } from "react";

/** True once `active` has stayed true for `delay` milliseconds, so quick work shows no indicator. */
export function useDelayed(active: boolean, delay = 1000): boolean {
  const [elapsed, setElapsed] = useState(false);
  useEffect(() => {
    if (!active) return;
    const timer = setTimeout(() => setElapsed(true), delay);
    return () => {
      clearTimeout(timer);
      setElapsed(false);
    };
  }, [active, delay]);
  return active && elapsed;
}
