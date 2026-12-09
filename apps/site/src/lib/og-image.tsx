import { ImageResponse } from "next/og";

export const OG_IMAGE_ALT =
  "Review Ninja: Code review for software with consequences.";

export const OG_IMAGE_SIZE = {
  width: 1200,
  height: 630,
} as const;

export const OG_IMAGE_CONTENT_TYPE = "image/png";

const COLORS = {
  bg: "#090b0f",
  surface: "#0f1219",
  panel: "#14171f",
  visor: "#f4f6fa",
  fg: "#f4f6fa",
  fg2: "#a5adbd",
  fg3: "#757e91",
  rule: "rgba(244, 246, 250, 0.09)",
  ruleStrong: "rgba(244, 246, 250, 0.16)",
  add: "#56d364",
  addBg: "rgba(46, 160, 67, 0.15)",
  del: "#ff7b72",
  delBg: "rgba(248, 81, 73, 0.14)",
  warn: "#e3b341",
  kw: "#ff7b72",
  type: "#79c0ff",
} as const;

interface Token {
  text: string;
  color?: string;
}

interface DiffRow {
  no: string;
  kind: "ctx" | "add" | "del";
  tokens: Token[];
}

const DIFF_ROWS: DiffRow[] = [
  {
    no: "42",
    kind: "ctx",
    tokens: [
      { text: "  if let ", color: COLORS.kw },
      { text: "existing = inFlight[key] {", color: COLORS.fg2 },
    ],
  },
  {
    no: "43",
    kind: "del",
    tokens: [
      { text: "    return try await ", color: COLORS.fg2 },
      { text: "existing.value", color: COLORS.fg2 },
    ],
  },
  {
    no: "43",
    kind: "add",
    tokens: [
      { text: "    return try await ", color: COLORS.kw },
      { text: "withCancellation", color: COLORS.type },
      { text: "(existing)", color: COLORS.fg },
    ],
  },
  {
    no: "44",
    kind: "ctx",
    tokens: [{ text: "  }", color: COLORS.fg2 }],
  },
  {
    no: "45",
    kind: "del",
    tokens: [{ text: "  let task = Task { try await load() }", color: COLORS.fg2 }],
  },
  {
    no: "45",
    kind: "add",
    tokens: [
      { text: "  let ", color: COLORS.kw },
      { text: "task = ", color: COLORS.fg },
      { text: "Task", color: COLORS.type },
      { text: " { ", color: COLORS.fg },
      { text: "defer", color: COLORS.kw },
      { text: " { clear(key) } }", color: COLORS.fg },
    ],
  },
  {
    no: "46",
    kind: "add",
    tokens: [{ text: "  inFlight[key] = task", color: COLORS.fg }],
  },
];

type FontSpec = {
  name: string;
  data: ArrayBuffer;
  weight: 400 | 500 | 600;
  style: "normal";
};

async function loadGoogleFont(
  family: string,
  weight: 400 | 500 | 600,
): Promise<FontSpec> {
  const url = `https://fonts.googleapis.com/css2?family=${encodeURIComponent(family)}:wght@${weight}&display=swap`;
  const css = await fetch(url, {
    headers: { "User-Agent": "Mozilla/5.0" },
  }).then((res) => {
    if (!res.ok) {
      throw new Error(`Failed to fetch Google Fonts CSS for ${family} ${weight}`);
    }
    return res.text();
  });

  const match =
    css.match(/src:\s*url\(([^)]+)\)\s*format\(['"](?:truetype|opentype|woff)['"]\)/) ??
    css.match(/src:\s*url\(([^)]+)\)/);
  if (!match?.[1]) {
    throw new Error(`Font URL not found for ${family} ${weight}`);
  }

  const data = await fetch(match[1]).then((res) => {
    if (!res.ok) {
      throw new Error(`Failed to fetch font binary for ${family} ${weight}`);
    }
    return res.arrayBuffer();
  });

  return { name: family, data, weight, style: "normal" };
}

let cachedFonts: Promise<FontSpec[]> | undefined;

function getFonts(): Promise<FontSpec[]> {
  cachedFonts ??= Promise.all([
    loadGoogleFont("Inter", 400),
    loadGoogleFont("Inter", 600),
    loadGoogleFont("JetBrains Mono", 400),
    loadGoogleFont("JetBrains Mono", 500),
  ]);
  return cachedFonts;
}

export async function renderOgImage(): Promise<ImageResponse> {
  const fonts = await getFonts();

  return new ImageResponse(
    (
      <div
        style={{
          width: OG_IMAGE_SIZE.width,
          height: OG_IMAGE_SIZE.height,
          display: "flex",
          position: "relative",
          overflow: "hidden",
          backgroundColor: COLORS.bg,
          color: COLORS.fg,
          fontFamily: "Inter",
        }}
      >
        {/* Subtle ambient radial glow behind the diff card */}
        <div
          style={{
            position: "absolute",
            top: -80,
            right: -40,
            width: 720,
            height: 720,
            borderRadius: 999,
            background:
              "radial-gradient(circle, rgba(86, 211, 100, 0.07) 0%, rgba(76, 154, 255, 0.07) 42%, rgba(9, 11, 15, 0) 70%)",
          }}
        />

        {/* Left editorial column */}
        <div
          style={{
            display: "flex",
            flexDirection: "column",
            justifyContent: "center",
            gap: 36,
            width: 590,
            padding: "64px 40px 64px 72px",
          }}
        >
          <div style={{ display: "flex", alignItems: "center", gap: 18 }}>
            <svg
              xmlns="http://www.w3.org/2000/svg"
              viewBox="100 100 824 824"
              width={64}
              height={64}
            >
              <path
                d="M286 100 H738 C840.3 100 924 183.7 924 286 V738 C924 840.3 840.3 924 738 924 H286 C183.7 924 100 840.3 100 738 V286 C100 183.7 183.7 100 286 100 Z"
                fill={COLORS.panel}
                stroke="rgba(244, 246, 250, 0.18)"
                strokeWidth={18}
              />
              <rect
                x={212}
                y={420}
                width={600}
                height={184}
                rx={92}
                fill={COLORS.visor}
              />
              <path
                d="M325 485 L475 523 C471 577 377.5 560 325 485 Z M699 485 L549 523 C553 577 646.5 560 699 485 Z"
                fill={COLORS.panel}
              />
            </svg>
            <span
              style={{
                fontSize: 54,
                fontWeight: 600,
                lineHeight: 1,
                letterSpacing: "-0.04em",
                color: COLORS.fg,
              }}
            >
              Review Ninja
            </span>
          </div>

          <div style={{ display: "flex", flexDirection: "column", gap: 18 }}>
            <div
              style={{
                display: "flex",
                flexDirection: "column",
                fontSize: 44,
                fontWeight: 600,
                lineHeight: 1.08,
                letterSpacing: "-0.038em",
                color: COLORS.fg,
              }}
            >
              <span>Code review for</span>
              <span>software with</span>
              <span>consequences.</span>
            </div>
            <div
              style={{
                fontSize: 20,
                lineHeight: 1.45,
                color: COLORS.fg2,
                maxWidth: 440,
              }}
            >
              Built for the people who keep production standing.
            </div>
          </div>
        </div>

        {/* Right chromeless minimal diff card bleeding off the right edge */}
        <div
          style={{
            display: "flex",
            flexDirection: "column",
            position: "absolute",
            top: 94,
            right: -44,
            width: 626,
            height: 442,
            borderRadius: 18,
            backgroundColor: COLORS.surface,
            border: `1px solid ${COLORS.ruleStrong}`,
            boxShadow: "0 28px 80px rgba(0, 0, 0, 0.68)",
            overflow: "hidden",
          }}
        >
          {/* File header */}
          <div
            style={{
              display: "flex",
              alignItems: "center",
              justifyContent: "space-between",
              height: 48,
              padding: "0 24px",
              backgroundColor: COLORS.panel,
              borderBottom: `1px solid ${COLORS.rule}`,
              fontFamily: "JetBrains Mono",
              fontSize: 13.5,
            }}
          >
            <div style={{ display: "flex", alignItems: "center", gap: 10 }}>
              <span style={{ color: COLORS.warn, fontWeight: 500 }}>M</span>
              <span style={{ color: COLORS.fg }}>
                Sources/Cache/RefreshQueue.swift
              </span>
            </div>
            <div style={{ display: "flex", gap: 8, marginRight: 44 }}>
              <span style={{ color: COLORS.add }}>+18</span>
              <span style={{ color: COLORS.del }}>-4</span>
            </div>
          </div>

          {/* Diff rows */}
          <div
            style={{
              display: "flex",
              flexDirection: "column",
              justifyContent: "center",
              padding: "20px 0",
              fontFamily: "JetBrains Mono",
              fontSize: 16.5,
              lineHeight: 2.55,
              flex: 1,
            }}
          >
            {DIFF_ROWS.map((row, idx) => (
              <div
                key={`${row.no}-${row.kind}-${idx}`}
                style={{
                  display: "flex",
                  alignItems: "center",
                  padding: "0 24px",
                  backgroundColor:
                    row.kind === "add"
                      ? COLORS.addBg
                      : row.kind === "del"
                        ? COLORS.delBg
                        : "transparent",
                  borderLeft:
                    row.kind === "add"
                      ? `3px solid ${COLORS.add}`
                      : row.kind === "del"
                        ? `3px solid ${COLORS.del}`
                        : "3px solid transparent",
                  whiteSpace: "pre",
                }}
              >
                <span
                  style={{
                    width: 34,
                    flexShrink: 0,
                    color:
                      row.kind === "add"
                        ? "rgba(86,211,100,0.8)"
                        : row.kind === "del"
                          ? "rgba(255,123,114,0.8)"
                          : COLORS.fg3,
                    fontSize: 13.5,
                  }}
                >
                  {row.no}
                </span>
                <span
                  style={{
                    width: 22,
                    flexShrink: 0,
                    color:
                      row.kind === "add"
                        ? COLORS.add
                        : row.kind === "del"
                          ? COLORS.del
                          : "transparent",
                  }}
                >
                  {row.kind === "add" ? "+" : row.kind === "del" ? "-" : " "}
                </span>
                <div style={{ display: "flex", whiteSpace: "pre" }}>
                  {row.tokens.map((token, tokenIdx) => (
                    <span
                      key={tokenIdx}
                      style={{
                        whiteSpace: "pre",
                        color: token.color ?? COLORS.fg,
                      }}
                    >
                      {token.text}
                    </span>
                  ))}
                </div>
              </div>
            ))}
          </div>
        </div>
      </div>
    ),
    {
      ...OG_IMAGE_SIZE,
      fonts,
    },
  );
}
