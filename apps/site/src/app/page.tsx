import { ArrowRight } from "lucide-react";

import { ClosingPoster, HeroStage } from "@/components/instrument-sections";
import { NinjaMark } from "@/components/ninja-mark";

const DOWNLOAD_URL = "/download";

const PILLARS = [
  {
    title: "Whole-repo context",
    body: "Read full files, open any unchanged caller with ⌘K, and search every file on the branch with ⌘⇧F without checking it out.",
  },
  {
    title: "Before the pull request",
    body: "Review uncommitted and staged hunks from local Cursor sessions, stage as you verify, and send line notes back to your open chat.",
  },
  {
    title: "Previews beside the diff",
    body: "Open Vercel deployments and deep links from the PR description in remembered ⌘T tabs with persistent sign-in.",
  },
  {
    title: "Macintosh native",
    body: "Crafted in SwiftUI and AppKit with a Liquid Glass-inspired design, fluid diff scrolling, and first-class macOS controls.",
  },
];

const LEDGER = [
  {
    label: "macOS",
    detail: "Native SwiftUI and AppKit diff table, local cache, and Keychain credentials.",
  },
  {
    label: "GitHub",
    detail: "ETag polling with immediate reviews, draft toggles, merge, and auto-merge.",
  },
  {
    label: "Keyboard",
    keys: ["⌘K", "⌘⇧F", "J / K", "⌘T"],
    detail: "Quick open, repo search, hunk navigation, and built-in preview tabs.",
  },
  {
    label: "Direct",
    detail: "Talks straight to GitHub and your local Cursor workspace. No intermediary server.",
  },
];

export default function HomePage() {
  return (
    <div className="min-h-screen bg-bg text-fg">
      <header className="border-b border-rule">
        <div className="mx-auto flex max-w-[1160px] items-center justify-between px-6 py-4 sm:px-10">
          <a
            href="#"
            className="flex items-center gap-2.5 text-[14px] font-semibold tracking-[-0.02em] text-fg"
          >
            <NinjaMark size={24} frame="ink" />
            <span>Review Ninja</span>
          </a>

          <div className="flex items-center gap-4">
            <a
              href="https://github.com/pensono/review-ninja"
              className="text-[13px] text-fg-2 transition-colors hover:text-fg"
            >
              GitHub
            </a>
            <a
              href={DOWNLOAD_URL}
              className="inline-flex items-center gap-1.5 rounded-full bg-visor px-3.5 py-1.5 text-[12.5px] font-medium text-[#14171f] transition-opacity hover:opacity-90"
            >
              Download
              <ArrowRight className="h-3.5 w-3.5" />
            </a>
          </div>
        </div>
      </header>

      <main>
        <HeroStage />

        <section className="border-b border-rule">
          <div className="mx-auto grid max-w-[1160px] grid-cols-1 divide-y divide-rule px-6 sm:px-10 md:grid-cols-2 md:divide-y-0">
            {PILLARS.map((pillar, idx) => (
              <div
                key={pillar.title}
                className={`py-12 md:py-14 ${
                  idx % 2 === 0 ? "md:border-r md:border-rule md:pr-12" : "md:pl-12"
                } ${idx >= 2 ? "md:border-t md:border-rule" : ""}`}
              >
                <h2 className="text-[20px] font-semibold tracking-[-0.025em] text-fg">
                  {pillar.title}
                </h2>
                <p className="mt-3 text-[14.5px] leading-relaxed text-fg-2">
                  {pillar.body}
                </p>
              </div>
            ))}
          </div>
        </section>

        <section id="specs" className="border-b border-rule">
          <div className="mx-auto max-w-[1160px] divide-y divide-rule px-6 sm:px-10">
            {LEDGER.map((row) => (
              <div
                key={row.label}
                className="grid grid-cols-1 gap-2.5 py-6 md:grid-cols-12 md:items-center md:gap-8"
              >
                <div className="font-mono text-[13px] font-medium text-fg md:col-span-3">
                  {row.label}
                </div>
                <div className="flex flex-wrap items-center justify-between gap-4 md:col-span-9">
                  <p className="text-[14.5px] leading-relaxed text-fg-2">{row.detail}</p>
                  {row.keys && (
                    <div className="flex flex-wrap gap-1.5">
                      {row.keys.map((k) => (
                        <span key={k} className="keycap">
                          {k}
                        </span>
                      ))}
                    </div>
                  )}
                </div>
              </div>
            ))}
          </div>
        </section>

        <ClosingPoster />
      </main>

      <footer>
        <div className="mx-auto flex max-w-[1160px] items-center justify-between gap-4 px-6 py-7 font-mono text-[11.5px] text-fg-3 sm:px-10">
          <div className="flex items-center gap-2.5">
            <NinjaMark size={18} frame="ink" />
            <span className="text-fg-2">Review Ninja</span>
          </div>
          <span>macOS &amp; Web</span>
        </div>
      </footer>
    </div>
  );
}
