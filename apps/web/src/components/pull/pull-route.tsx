"use client";

import { useParams } from "next/navigation";
import { useMemo } from "react";

import { PullView } from "./pull-view";

/** Reads the pull request from the URL, which mirrors GitHub's own path layout. */
export function PullRoute() {
  const params = useParams<{ owner: string; repo: string; number: string }>();
  const number = Number(params.number);

  // A stable object: hooks downstream key their work on its identity.
  const pullRef = useMemo(
    () => ({ owner: params.owner, repo: params.repo, number }),
    [params.owner, params.repo, number],
  );

  if (!Number.isInteger(number) || number <= 0) {
    return (
      <div className="flex h-full items-center justify-center text-fg-2">
        “{params.number}” is not a pull request number.
      </div>
    );
  }
  return <PullView pullRef={pullRef} />;
}
