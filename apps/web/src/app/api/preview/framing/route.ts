import { frameRefusal, type FrameRefusal } from "@/lib/server/framing";
import { authorized, errorResponse } from "@/lib/server/http";

/**
 * Whether a Vercel deployment's page, given as `url`, can show in a frame. Only
 * `*.vercel.app` pages are fetched; anything else is assumed to frame.
 */
export async function GET(request: Request) {
  const raw = new URL(request.url).searchParams.get("url");
  let url: URL;
  try {
    url = new URL(raw ?? "");
  } catch {
    return errorResponse("Expected a `url`", 400);
  }

  return authorized(request, async () => {
    let refusal: FrameRefusal | null = null;
    if (url.protocol === "https:" && url.hostname.endsWith(".vercel.app")) {
      try {
        const response = await fetch(url, { redirect: "manual", signal: AbortSignal.timeout(5000) });
        await response.body?.cancel();
        refusal = frameRefusal(response.status, response.headers);
      } catch {
        // Unreachable pages fail in the frame just as clearly.
      }
    }
    return Response.json({ refusal }, { headers: { "Cache-Control": "private, max-age=60" } });
  });
}
