import type { Metadata } from "next";

import { ClosingPoster, HeroStage } from "@/components/instrument-sections";
import { LocalFirstSection } from "@/components/local-first-section";
import { NinjaMark } from "@/components/ninja-mark";
import { PillarShowcase } from "@/components/pillar-showcase";
import {
  buildHomepageJsonLd,
  resolveSiteUrl,
  serializeJsonLd,
} from "@/lib/agent-readiness";

export const metadata: Metadata = {
  alternates: {
    canonical: "/",
  },
};

const LEDGER = [
  {
    label: "macOS",
    detail: "Native SwiftUI and AppKit diff table, local cache, and Keychain credentials.",
  },
  {
    label: "GitHub",
    detail:
      "Review GitHub pull requests with ETag polling, immediate reviews, draft toggles, merge, and auto-merge.",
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
  const jsonLd = serializeJsonLd(buildHomepageJsonLd(resolveSiteUrl()));

  return (
    <div className="min-h-screen bg-bg text-fg">
      <script
        type="application/ld+json"
        dangerouslySetInnerHTML={{ __html: jsonLd }}
      />
      <main>
        <HeroStage />

        <PillarShowcase />

        <LocalFirstSection />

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
