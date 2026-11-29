"use client";

import { useEffect, useId, useRef } from "react";

const MAX_X = 34;
const MAX_Y = 16;
const REACH_PX = 180;
const FOLLOW_RATE = 14;

interface PointerState {
  x: number;
  y: number;
  active: boolean;
}

const pointer: PointerState = { x: 0, y: 0, active: false };
const subscribers = new Set<() => void>();
let listening = false;

function notifySubscribers() {
  subscribers.forEach((fn) => fn());
}

function onPointerMove(event: PointerEvent) {
  pointer.x = event.clientX;
  pointer.y = event.clientY;
  pointer.active = true;
  notifySubscribers();
}

function onPointerLeave() {
  pointer.active = false;
  notifySubscribers();
}

function onPointerOut(event: PointerEvent) {
  if (!event.relatedTarget) {
    onPointerLeave();
  }
}

function onScrollOrResize() {
  if (pointer.active) notifySubscribers();
}

function ensureGlobalListeners() {
  if (listening || typeof window === "undefined") return;
  listening = true;
  window.addEventListener("pointermove", onPointerMove, { passive: true });
  window.addEventListener("pointerout", onPointerOut, { passive: true });
  document.documentElement.addEventListener("mouseleave", onPointerLeave);
  document.addEventListener("mouseleave", onPointerLeave);
  window.addEventListener("blur", onPointerLeave);
  window.addEventListener("scroll", onScrollOrResize, { passive: true });
  window.addEventListener("resize", onScrollOrResize, { passive: true });
}

function teardownGlobalListenersIfIdle() {
  if (!listening || subscribers.size > 0 || typeof window === "undefined") return;
  listening = false;
  window.removeEventListener("pointermove", onPointerMove);
  window.removeEventListener("pointerout", onPointerOut);
  document.documentElement.removeEventListener("mouseleave", onPointerLeave);
  document.removeEventListener("mouseleave", onPointerLeave);
  window.removeEventListener("blur", onPointerLeave);
  window.removeEventListener("scroll", onScrollOrResize);
  window.removeEventListener("resize", onScrollOrResize);
}

function applyEyeTransform(el: SVGGElement, x: number, y: number, sy: number) {
  if (Math.abs(sy - 1) > 0.001) {
    // Scale vertically around the visor's vertical center (512, 512) in viewBox units.
    el.setAttribute(
      "transform",
      `translate(${x.toFixed(2)} ${y.toFixed(2)}) translate(512 512) scale(1 ${sy.toFixed(3)}) translate(-512 -512)`,
    );
  } else if (Math.abs(x) > 0.01 || Math.abs(y) > 0.01) {
    el.setAttribute("transform", `translate(${x.toFixed(2)} ${y.toFixed(2)})`);
  } else {
    el.removeAttribute("transform");
  }
}

function useEyeTracker(
  svgRef: React.RefObject<SVGSVGElement | null>,
  eyesRef: React.RefObject<SVGGElement | null>,
  enabled: boolean,
  squint: boolean,
) {
  const squintRef = useRef(squint);
  const wakeRef = useRef<(() => void) | null>(null);

  useEffect(() => {
    squintRef.current = squint;
    wakeRef.current?.();
  }, [squint]);

  useEffect(() => {
    const eyes = eyesRef.current;
    if (!enabled || !eyes) {
      if (eyes) applyEyeTransform(eyes, 0, 0, squintRef.current ? 0.78 : 1);
      return;
    }

    const reducedMotion = window.matchMedia("(prefers-reduced-motion: reduce)");
    if (reducedMotion.matches) {
      applyEyeTransform(eyes, 0, 0, 1);
      return;
    }

    let rafId = 0;
    let lastTime = 0;
    let curX = 0;
    let curY = 0;
    let curSy = squintRef.current ? 0.78 : 1;

    const tick = (now: number) => {
      rafId = 0;
      const svg = svgRef.current;
      const group = eyesRef.current;
      if (!svg || !group) return;

      let targetX = 0;
      let targetY = 0;
      if (pointer.active) {
        const rect = svg.getBoundingClientRect();
        if (rect.width > 0 && rect.height > 0) {
          const cx = rect.left + rect.width / 2;
          const cy = rect.top + rect.height / 2;
          const dx = pointer.x - cx;
          const dy = pointer.y - cy;
          const dist = Math.hypot(dx, dy);
          if (dist > 0.5) {
            const strength = 1 - Math.exp(-dist / REACH_PX);
            const angle = Math.atan2(dy, dx);
            targetX = Math.cos(angle) * MAX_X * strength;
            targetY = Math.sin(angle) * MAX_Y * strength;
          }
        }
      }
      const targetSy = squintRef.current ? 0.78 : 1;

      const dt = lastTime ? Math.min(0.05, (now - lastTime) / 1000) : 1 / 60;
      lastTime = now;
      const alpha = 1 - Math.exp(-FOLLOW_RATE * dt);

      curX += (targetX - curX) * alpha;
      curY += (targetY - curY) * alpha;
      curSy += (targetSy - curSy) * alpha;

      const settled =
        Math.abs(targetX - curX) < 0.05 &&
        Math.abs(targetY - curY) < 0.05 &&
        Math.abs(targetSy - curSy) < 0.002;

      if (settled) {
        curX = targetX;
        curY = targetY;
        curSy = targetSy;
        lastTime = 0;
      }

      applyEyeTransform(group, curX, curY, curSy);

      if (!settled) {
        rafId = window.requestAnimationFrame(tick);
      }
    };

    const wake = () => {
      if (!rafId) {
        lastTime = 0;
        rafId = window.requestAnimationFrame(tick);
      }
    };

    wakeRef.current = wake;
    ensureGlobalListeners();
    subscribers.add(wake);
    if (pointer.active) wake();

    return () => {
      wakeRef.current = null;
      subscribers.delete(wake);
      if (rafId) window.cancelAnimationFrame(rafId);
      teardownGlobalListenersIfIdle();
    };
  }, [enabled, eyesRef, svgRef]);
}

interface NinjaMarkProps {
  size?: number;
  trackPointer?: boolean;
  squint?: boolean;
  className?: string;
  frame?: "ink" | "framed";
}

/**
 * Exact Review Ninja icon geometry (`#14171f` squircle, `#f4f6fa` pill visor, peering eyes).
 */
export function NinjaMark({
  size = 28,
  trackPointer = false,
  squint = false,
  className,
  frame = "framed",
}: NinjaMarkProps) {
  const clipId = useId();
  const svgRef = useRef<SVGSVGElement | null>(null);
  const eyesRef = useRef<SVGGElement | null>(null);

  useEyeTracker(svgRef, eyesRef, trackPointer, squint);

  return (
    <svg
      ref={svgRef}
      xmlns="http://www.w3.org/2000/svg"
      viewBox="100 100 824 824"
      width={size}
      height={size}
      className={className}
      aria-hidden="true"
    >
      <defs>
        <clipPath id={clipId}>
          <rect x="212" y="420" width="600" height="184" rx="92" />
        </clipPath>
      </defs>
      <path
        d="M286 100 H738 C840.3 100 924 183.7 924 286 V738 C924 840.3 840.3 924 738 924 H286 C183.7 924 100 840.3 100 738 V286 C100 183.7 183.7 100 286 100 Z"
        fill="#14171f"
        stroke={frame === "framed" ? "rgba(244, 246, 250, 0.16)" : "none"}
        strokeWidth={frame === "framed" ? 16 : 0}
      />
      <rect x="212" y="420" width="600" height="184" rx="92" fill="#f4f6fa" />
      <g clipPath={`url(#${clipId})`}>
        <g ref={eyesRef}>
          <path
            d="M325 485 L475 523 C471 577 377.5 560 325 485 Z M699 485 L549 523 C553 577 646.5 560 699 485 Z"
            fill="#14171f"
          />
        </g>
      </g>
    </svg>
  );
}

interface VisorEmblemProps {
  trackPointer?: boolean;
  squint?: boolean;
  className?: string;
}

/**
 * Isolated pill visor and peering eyes extracted directly from the icon geometry,
 * used at architectural scale on dark `#14171f` / `#090b0f` surfaces.
 */
export function VisorEmblem({
  trackPointer = false,
  squint = false,
  className,
}: VisorEmblemProps) {
  const clipId = useId();
  const svgRef = useRef<SVGSVGElement | null>(null);
  const eyesRef = useRef<SVGGElement | null>(null);

  useEyeTracker(svgRef, eyesRef, trackPointer, squint);

  return (
    <svg
      ref={svgRef}
      xmlns="http://www.w3.org/2000/svg"
      viewBox="200 408 624 208"
      className={className}
      aria-hidden="true"
    >
      <defs>
        <clipPath id={clipId}>
          <rect x="212" y="420" width="600" height="184" rx="92" />
        </clipPath>
      </defs>
      <rect x="212" y="420" width="600" height="184" rx="92" fill="#f4f6fa" />
      <g clipPath={`url(#${clipId})`}>
        <g ref={eyesRef}>
          <path
            d="M325 485 L475 523 C471 577 377.5 560 325 485 Z M699 485 L549 523 C553 577 646.5 560 699 485 Z"
            fill="#14171f"
          />
        </g>
      </g>
    </svg>
  );
}
