import { frameRefusal, type FrameRefusal } from "@/lib/server/framing";
import { authorized, errorResponse } from "@/lib/server/http";
import { parseVercelResponseHeaders, type VercelResponseInfo } from "@/lib/vercel-deployment";

const MAX_HTML_SNIPPET_BYTES = 16 * 1024;

async function readHtmlSnippet(response: Response): Promise<string | null> {
  const type = (response.headers.get("content-type") ?? "").toLowerCase();
  if (response.status < 200 || response.status >= 300 || !type.includes("text/html") || !response.body) {
    await response.body?.cancel();
    return null;
  }
  const reader = response.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (total < MAX_HTML_SNIPPET_BYTES) {
      const { done, value } = await reader.read();
      if (done || !value) break;
      chunks.push(value);
      total += value.byteLength;
    }
  } finally {
    await reader.cancel().catch(() => {});
  }
  const merged = new Uint8Array(Math.min(total, MAX_HTML_SNIPPET_BYTES));
  let offset = 0;
  for (const chunk of chunks) {
    const take = Math.min(chunk.byteLength, merged.byteLength - offset);
    if (take <= 0) break;
    merged.set(chunk.subarray(0, take), offset);
    offset += take;
  }
  return new TextDecoder().decode(merged);
}

/**
 * Checks whether a Vercel deployment's page can show in a frame and returns
 * Vercel deployment metadata parsed directly from its HTTP response headers.
 * Only `*.vercel.app` pages are fetched; anything else is assumed to frame.
 */
export async function GET(request: Request) {
  const { searchParams } = new URL(request.url);
  const raw = searchParams.get("url");
  const refresh = searchParams.get("refresh") === "1";

  let url: URL;
  try {
    url = new URL(raw ?? "");
  } catch {
    return errorResponse("Expected a `url`", 400);
  }

  return authorized(request, async () => {
    let refusal: FrameRefusal | null = null;
    let vercel: VercelResponseInfo | null = null;

    if (url.protocol === "https:" && (url.hostname === "vercel.com" || url.hostname === "www.vercel.com")) {
      refusal = "refused";
    } else if (url.protocol === "https:" && url.hostname.endsWith(".vercel.app")) {
      try {
        const response = await fetch(url, {
          redirect: "manual",
          cache: "no-store",
          headers: refresh ? { "Cache-Control": "no-cache", Pragma: "no-cache" } : undefined,
          signal: AbortSignal.timeout(5000),
        });
        refusal = frameRefusal(response.status, response.headers);
        const html = refusal ? (await response.body?.cancel(), null) : await readHtmlSnippet(response);
        vercel = parseVercelResponseHeaders(response.headers, html);
      } catch {
        // Unreachable pages fail in the frame just as clearly.
      }
    }

    return Response.json(
      { refusal, vercel },
      { headers: { "Cache-Control": refresh ? "no-store" : "private, max-age=60" } },
    );
  });
}
