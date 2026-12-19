import { TriageView } from "@/components/triage/triage-view";

// Rendered in the browser behind the session check; see the root layout.
export const instant = false;

export default function Page() {
  return <TriageView />;
}
