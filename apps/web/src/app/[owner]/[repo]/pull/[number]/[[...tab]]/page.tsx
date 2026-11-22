import { PullRoute } from "@/components/pull/pull-route";

// Rendered in the browser behind the session check; see the root layout.
export const instant = false;

/**
 * Matches GitHub's pull request URLs, including trailing tabs such as
 * `/files`, so a github.com link works here with only the host changed.
 */
export default function Page() {
  return <PullRoute />;
}
