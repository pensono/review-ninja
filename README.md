<p align="center">
  <img src="apps/site/src/app/icon.svg" alt="Review Ninja" width="72" height="72" />
</p>

<h1 align="center">Review Ninja</h1>

<p align="center">
  <strong>Code review for software with consequences.</strong><br />
  A local-first macOS and web client for reviewing GitHub pull requests and local Grok Build sessions in whole-repo context.
</p>

<p align="center">
  <a href="https://reviewninja.dev">Website</a> ·
  <a href="https://reviewninja.dev/download">Download for macOS</a> ·
  <a href="https://github.com/pensono/review-ninja/releases">Releases</a>
</p>

---

Review Ninja talks directly to GitHub and your local workspace—no intermediary server, no hosted index, no account beyond GitHub.

### Highlights

- **Native macOS diff workbench** — SwiftUI and AppKit diff viewer with unified and split modes, hunk-level intraline highlights, sticky signatures, syntax themes, and local response caching.
- **Whole-repo context** — Repository-wide search (`⌘⇧F`), file tree browsing, and jump-to-definition right alongside the diff.
- **Live previews beside the diff** — Built-in preview browser tabs (`⌘T`) for Vercel, Supabase, and deployment previews without leaving your review.
- **Local Grok Build sessions** — Inspect unpushed commits, staged/unstaged changes, and agent turns directly from local checkouts.
- **Keyboard-first** — Quick open (`⌘K`), single-key file and hunk navigation (`j`/`k`, `z`/`Z`), viewed toggles (`v`), inline comments (`c`), and review submission (`r`).
- **Full GitHub workflow** — Inline review threads, check runs, draft toggles, merge, and auto-merge with Keychain-stored credentials.

### Download

- **macOS (14.0+):** Download the signed and notarized disk image from [reviewninja.dev/download](https://reviewninja.dev/download) or [GitHub Releases](https://github.com/pensono/review-ninja/releases). Direct downloads receive automatic in-app updates via Sparkle.

### Repository Structure

| Path | Description |
| --- | --- |
| `apps/mac` | Native macOS app (`ReviewCore` + `ReviewNinja` Swift package) |
| `apps/web` | Local Next.js web app |
| `apps/site` | Marketing site, download redirect, and Sparkle appcast (`reviewninja.dev`) |

### Development

Install workspace dependencies:

```bash
pnpm install
```

#### macOS app

Requires macOS 14+ and Swift 6 (Xcode / Command Line Tools).

```bash
pnpm mac:dev      # Build and run a debug bundle in the foreground
pnpm mac:build    # Build release bundle at apps/mac/dist/Review Ninja.app
pnpm mac:test     # Run ReviewCore Swift tests
```

#### Web app

```bash
pnpm dev          # Start local dev server
pnpm typecheck    # TypeScript check
pnpm lint         # ESLint
pnpm test         # Vitest unit tests
```

#### Marketing site

```bash
pnpm site:dev
pnpm site:build
```

### License

Licensed under the [Apache License, Version 2.0](LICENSE).
