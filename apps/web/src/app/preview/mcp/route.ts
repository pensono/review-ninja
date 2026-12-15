import { readFile } from "node:fs/promises";
import path from "node:path";

import { errorResponse, local } from "@/lib/server/http";

export async function GET(request: Request) {
  return local(request, async () => {
    const host = request.headers.get("host") ?? "";
    if (!/^(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$/i.test(host)) {
      return errorResponse("Open Review Ninja on localhost to use MCP previews.", 403);
    }
    const file = path.join(process.cwd(), "src/lib/mcp-page.html");
    const html = await readFile(file, "utf8");
    return new Response(html, {
      status: 200,
      headers: {
        "Content-Type": "text/html; charset=utf-8",
        "Cache-Control": "no-store",
        "X-Frame-Options": "SAMEORIGIN",
      },
    });
  });
}
