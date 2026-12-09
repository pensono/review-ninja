import { NextResponse } from "next/server";

import { renderLlmsTxt, resolveSiteUrl } from "@/lib/agent-readiness";

export function GET() {
  const body = renderLlmsTxt(resolveSiteUrl());

  return new NextResponse(body, {
    status: 200,
    headers: {
      "Content-Type": "text/plain; charset=utf-8",
      "Cache-Control": "public, max-age=300, s-maxage=3600",
    },
  });
}
