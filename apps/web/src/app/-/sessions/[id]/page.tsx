import { SessionRoute } from "@/components/session/session-route";

// Rendered in the browser behind the session check; see the root layout.
export const instant = false;

/** A session pinned in Cursor, with the changes in its folder to review and stage. */
export default function Page() {
  return <SessionRoute />;
}
