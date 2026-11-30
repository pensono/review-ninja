"use client";

import { useCallback, useEffect, useRef, useState } from "react";

import { api } from "@/lib/api";
import { immediateDefinitionTarget, type DefinitionTarget } from "@/lib/definition";
import type { PullRef } from "@/lib/github/types";
import { showToast } from "@/lib/toast";

import type { DefinitionClickRequest } from "./definition-link";
import type { DefinitionPickerState } from "./definition-popover";
import type { SearchHit } from "./search-panel";

/**
 * Shared Go-to-Definition controller for both pull request views and local Cursor session views.
 */
export function useGoToDefinition({
  pullRef,
  sha,
  sessionId,
  currentPath,
  onOpenHit,
}: {
  pullRef?: PullRef;
  sha?: string;
  sessionId?: string;
  currentPath: string | null;
  onOpenHit: (hit: SearchHit) => void;
}) {
  const [pickerState, setPickerState] = useState<{ forPath: string; state: DefinitionPickerState } | null>(null);
  const controllerRef = useRef<AbortController | null>(null);

  useEffect(() => () => controllerRef.current?.abort(), []);

  const picker = pickerState && pickerState.forPath === currentPath ? pickerState.state : null;

  const jumpTo = useCallback(
    (target: DefinitionTarget) => {
      setPickerState(null);
      onOpenHit({
        path: target.path,
        line: target.line,
      });
    },
    [onOpenHit],
  );

  const handleGoToDefinition = useCallback(
    (request: DefinitionClickRequest) => {
      if (!currentPath) return;
      if (!sessionId && (!pullRef || !sha)) return;

      controllerRef.current?.abort();
      const controller = new AbortController();
      controllerRef.current = controller;
      setPickerState(null);

      let slowTimer: ReturnType<typeof setTimeout> | null = null;
      if (!sessionId) {
        slowTimer = setTimeout(() => {
          if (!controller.signal.aborted) {
            showToast(`Loading repository files for "${request.token.name}"…`);
          }
        }, 350);
      }

      const promise = sessionId
        ? api.sessionDefinition(sessionId, request.token, currentPath, request.line, controller.signal)
        : api.definition(pullRef!, sha!, request.token, currentPath, request.line, controller.signal);

      void promise
        .then((result) => {
          if (slowTimer) clearTimeout(slowTimer);
          if (controller.signal.aborted) return;

          const immediate = immediateDefinitionTarget(result);
          if (immediate) {
            jumpTo(immediate);
          } else if (result.targets.length > 0) {
            setPickerState({
              forPath: currentPath,
              state: {
                symbol: request.token.name,
                targets: result.targets,
                anchor: {
                  left: request.rect.left,
                  top: request.rect.top,
                  bottom: request.rect.bottom,
                },
              },
            });
          } else if (result.alreadyAtDefinition) {
            showToast(`Already at definition of ${request.token.name}`);
          } else {
            showToast(`No definition found for "${request.token.name}"`);
          }
        })
        .catch((error: unknown) => {
          if (slowTimer) clearTimeout(slowTimer);
          if (controller.signal.aborted) return;
          const message = error instanceof Error ? error.message : String(error);
          showToast(`Could not look up "${request.token.name}": ${message}`);
        });
    },
    [currentPath, sessionId, pullRef, sha, jumpTo],
  );

  const closePicker = useCallback(() => setPickerState(null), []);

  return { picker, jumpTo, closePicker, handleGoToDefinition };
}
