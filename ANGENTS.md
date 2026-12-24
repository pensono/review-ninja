# Invariants

- Show every item in the PR timeline unless we know with certainty it is a special comment handled elsewhere in the UI
- In the image lightbox, zooming in keeps the part of the image under the mouse cursor frozen in place while everything else scales around it
- Use a shared comment action row on each platform. Keep Edit, Delete, and React in that order and brighten only the hovered icon, without a background.
- Keep the reaction picker available on collapsed timeline comments, even when they already have reactions.
- While a comment deletion is pending, collapse just that comment and show a spinner in place of its trash icon until the request finishes.
- Hydrate known PR state (cached details and partial details seeded from sidebar/triage summaries) in the sync engine layer rather than duplicating loading/summary views in UI components.
- Maintain 120Hz frame pacing everywhere in the app (never trigger parent-wide SwiftUI re-renders on scroll/hover, avoid per-row NSViewRepresentable overlays inside ScrollViews, don't leave hidden animated spinners mounted, and request 120Hz on CADisplayLink).
