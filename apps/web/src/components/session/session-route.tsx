"use client";

import { useParams } from "next/navigation";

import { SessionView } from "./session-view";

export function SessionRoute() {
  const { id } = useParams<{ id: string }>();
  return <SessionView id={decodeURIComponent(id)} />;
}
