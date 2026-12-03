"use client";

import { ArrowRight } from "lucide-react";

import { InteractiveWorkbench } from "@/components/interactive-workbench";
import { VisorEmblem } from "@/components/ninja-mark";

const DOWNLOAD_URL = "/download";

export function HeroStage() {
  return (
    <section className="border-b border-rule">
      <div className="mx-auto max-w-[1160px] px-6 pt-14 sm:px-10 sm:pt-20">
        <div className="mb-10 flex items-center gap-4 sm:mb-14">
          <div className="inline-flex shrink-0 rounded-[18px] bg-panel p-3.5 ring-1 ring-rule-strong">
            <VisorEmblem trackPointer className="h-8 w-auto sm:h-9" />
          </div>
          <span className="text-[28px] font-semibold leading-none tracking-[-0.038em] text-fg sm:text-[36px]">
            Review Ninja
          </span>
        </div>

        <div className="grid grid-cols-1 gap-10 lg:grid-cols-[minmax(0,1.45fr)_minmax(0,1fr)] lg:items-end lg:gap-12">
          <div>
            <h1 className="text-[36px] font-semibold leading-[1.05] tracking-[-0.04em] text-fg sm:text-[44px] lg:text-[42px] xl:text-[48px]">
              Code review for software
              <br className="hidden sm:inline" />{" "}
              with consequences.
            </h1>
          </div>

          <div>
            <p className="max-w-[38ch] text-[16px] leading-relaxed text-fg-2">
              Built for the people who keep production standing. Read every change in whole-repo context, before the PR exists, with live previews beside the diff.
            </p>
            <div className="mt-7 flex flex-wrap items-center gap-3">
              <a
                href={DOWNLOAD_URL}
                className="inline-flex items-center gap-2 rounded-full bg-visor px-5 py-2.5 text-[13.5px] font-medium text-[#14171f] transition-opacity hover:opacity-90"
              >
                Download for macOS
                <ArrowRight className="h-3.5 w-3.5" />
              </a>
              <a
                href="https://github.com/pensono/review-ninja"
                className="inline-flex items-center gap-2 rounded-full border border-rule-strong px-5 py-2.5 text-[13.5px] font-medium text-fg transition-colors hover:bg-hover"
              >
                GitHub
              </a>
            </div>
          </div>
        </div>
      </div>

      <div className="mx-auto mt-14 max-w-[1280px] px-4 pb-20 sm:mt-16 sm:px-8 sm:pb-24">
        <InteractiveWorkbench />
      </div>
    </section>
  );
}

export function ClosingPoster() {
  return (
    <section id="download" className="border-b border-rule bg-panel">
      <div className="mx-auto max-w-[1160px] px-6 py-24 sm:px-10 sm:py-32">
        <div className="flex flex-col items-start justify-between gap-12 lg:flex-row lg:items-center">
          <div className="w-full max-w-[300px] sm:max-w-[340px]">
            <VisorEmblem trackPointer className="h-auto w-full" />
          </div>

          <div className="lg:max-w-[520px]">
            <h2 className="text-[36px] font-semibold leading-[1.04] tracking-[-0.04em] text-fg sm:text-[50px]">
              Keep reading the code.
            </h2>
            <p className="mt-3 text-[15px] text-fg-2">
              Runs locally on your Mac. Sign in with the GitHub CLI or a personal access token.
            </p>
            <div className="mt-8 flex flex-wrap items-center gap-3">
              <a
                href={DOWNLOAD_URL}
                className="inline-flex items-center gap-2 rounded-full bg-visor px-5 py-2.5 text-[14px] font-medium text-[#14171f] transition-opacity hover:opacity-90"
              >
                Download for macOS
                <ArrowRight className="h-4 w-4" />
              </a>
              <a
                href="https://github.com/pensono/review-ninja"
                className="inline-flex items-center gap-2 rounded-full border border-rule-strong px-5 py-2.5 text-[14px] font-medium text-fg transition-colors hover:bg-hover"
              >
                GitHub
              </a>
            </div>
          </div>
        </div>
      </div>
    </section>
  );
}
