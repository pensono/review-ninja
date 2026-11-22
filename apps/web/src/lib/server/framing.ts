/** Why a page won't show in a frame on another site. */
export type FrameRefusal = "protected" | "refused";

/**
 * Whether a response forbids framing it on another site. A page behind Vercel
 * Authentication can't be framed even once signed in, as Vercel's session
 * cookie isn't sent to frames on other sites.
 */
export function frameRefusal(status: number, headers: Headers): FrameRefusal | null {
  const location = headers.get("location");
  if (status >= 300 && status < 400 && location && new URL(location).host === "vercel.com") return "protected";
  if (status === 401) return "protected";
  const options = headers.get("x-frame-options")?.trim().toUpperCase();
  if (options === "DENY" || options === "SAMEORIGIN") return "refused";
  const ancestors = /(?:^|;)\s*frame-ancestors\s+([^;]*)/i.exec(headers.get("content-security-policy") ?? "")?.[1];
  if (ancestors !== undefined && !ancestors.trim().split(/\s+/).includes("*")) return "refused";
  return null;
}
