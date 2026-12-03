const LOCAL_ROWS = [
  {
    label: "Credentials",
    value: "macOS Keychain, gh CLI, or GITHUB_TOKEN",
  },
  {
    label: "Response cache",
    value: "~/Library/Caches on disk",
  },
  {
    label: "Local diffs",
    value: "Direct git read from your working tree",
  },
  {
    label: "Outbound",
    value: "api.github.com only. No Review Ninja server.",
  },
] as const;

export function LocalFirstSection() {
  return (
    <section id="local" className="border-b border-rule">
      <div className="mx-auto grid max-w-[1160px] grid-cols-1 gap-10 px-6 py-14 sm:px-10 md:py-16 lg:grid-cols-12 lg:items-center lg:gap-12">
        <div className="lg:col-span-5">
          <h2 className="text-[24px] font-semibold leading-[1.15] tracking-[-0.03em] text-fg sm:text-[28px]">
            Fully local.
          </h2>
          <p className="mt-3 max-w-[42ch] text-[14.5px] leading-relaxed text-fg-2">
            Your data never leaves your machine. The desktop app has no backend, no account, and no
            telemetry. It talks straight to GitHub and reads your local repositories from disk.
          </p>
        </div>

        <div className="lg:col-span-7">
          <dl className="divide-y divide-rule overflow-hidden rounded-xl border border-rule bg-surface">
            {LOCAL_ROWS.map((row) => (
              <div
                key={row.label}
                className="grid grid-cols-1 gap-1 px-5 py-3.5 sm:grid-cols-12 sm:items-baseline sm:gap-4"
              >
                <dt className="font-mono text-[12px] text-fg-3 sm:col-span-4">{row.label}</dt>
                <dd className="font-mono text-[12.5px] text-fg sm:col-span-8">{row.value}</dd>
              </div>
            ))}
          </dl>
        </div>
      </div>
    </section>
  );
}
