import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";

import {
  isKnownSitePath,
  prefersMarkdown,
  renderHomepageMarkdown,
  renderNotFoundMarkdown,
  resolveSiteUrl,
} from "@/lib/agent-readiness";

export function proxy(request: NextRequest) {
  if (request.method !== "GET" && request.method !== "HEAD") {
    return NextResponse.next();
  }

  const { pathname } = request.nextUrl;
  const wantsMarkdown = prefersMarkdown(request.headers.get("accept"));
  const siteUrl = resolveSiteUrl();

  if (pathname === "/") {
    if (wantsMarkdown) {
      const body = request.method === "HEAD" ? null : renderHomepageMarkdown(siteUrl);
      return new NextResponse(body, {
        status: 200,
        headers: {
          "Content-Type": "text/markdown; charset=utf-8",
          Vary: "Accept",
          "Cache-Control": "public, max-age=0, must-revalidate",
        },
      });
    }

    const response = NextResponse.next();
    response.headers.append("Vary", "Accept");
    return response;
  }

  if (!isKnownSitePath(pathname)) {
    if (wantsMarkdown) {
      const body = request.method === "HEAD" ? null : renderNotFoundMarkdown(pathname, siteUrl);
      return new NextResponse(body, {
        status: 404,
        headers: {
          "Content-Type": "text/markdown; charset=utf-8",
          Vary: "Accept",
          "Cache-Control": "no-store",
        },
      });
    }

    const response = NextResponse.next();
    response.headers.append("Vary", "Accept");
    return response;
  }

  return NextResponse.next();
}

export const config = {
  matcher: [
    "/((?!_next/static|_next/image|_vercel|favicon\\.ico|icon\\.svg|opengraph-image|twitter-image|download|appcast\\.xml|robots\\.txt|sitemap\\.xml|llms\\.txt).*)",
  ],
};
