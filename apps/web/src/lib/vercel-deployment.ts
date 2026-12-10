import type { PreviewPage } from "@/lib/github/types";

/** Deployment metadata extracted directly from Vercel HTTP response headers (and optional HTML snippet). */
export interface VercelResponseInfo {
  /** Normalized Vercel deployment ID (`dpl_...`), when present. */
  deploymentId: string | null;
  /** Server timestamp (ISO string) when Vercel served this response (`Date` header or `x-vercel-id` epoch fallback). */
  responseDate: string | null;
  /** `Last-Modified` header timestamp (ISO string), when present. */
  lastModified: string | null;
  /** `Age` header value in seconds, when present. */
  age: number | null;
  /** `ETag` header value, when present. */
  etag: string | null;
  /** Uppercased `x-vercel-cache` status (`HIT`, `MISS`, `PRERENDER`, etc.), when present. */
  cacheStatus: string | null;
  /** Leading edge region from `x-vercel-id` (e.g. `iad1`), when present. */
  region: string | null;
}

export interface VercelDeploymentStatus {
  /** ISO timestamp to display as a relative time next to the Vercel triangle. */
  timestamp: string | null;
  /** Whether the currently loaded page is behind a newer Vercel deployment. */
  isOutOfDate: boolean;
  loadedDeploymentId: string | null;
  latestDeploymentId: string | null;
  latestTimestamp: string | null;
  region: string | null;
  cacheStatus: string | null;
  /** Vercel deployment inspector URL for the currently loaded deployment, when derivable. */
  deploymentUrl: string | null;
}

export function deploymentInspectorUrl(
  baseInspectorUrl: string | null | undefined,
  deploymentId: string | null | undefined,
): string | null {
  if (!baseInspectorUrl) return null;
  if (!deploymentId) return baseInspectorUrl;
  const shortId = deploymentId.startsWith("dpl_") ? deploymentId.slice(4) : deploymentId;
  if (!shortId) return baseInspectorUrl;
  try {
    const parsed = new URL(baseInspectorUrl);
    const segments = parsed.pathname.split("/").filter(Boolean);
    if (segments.length < 3) return baseInspectorUrl;
    parsed.pathname = `/${segments[0]}/${segments[1]}/${shortId}`;
    return parsed.toString();
  } catch {
    return baseInspectorUrl;
  }
}

export function normalizeVercelDeploymentId(raw: string | null | undefined): string | null {
  const trimmed = raw?.trim();
  if (!trimmed) return null;
  if (trimmed.startsWith("dpl_")) return trimmed.length > 4 ? trimmed : null;
  return `dpl_${trimmed}`;
}

/** Extracts a normalized Vercel deployment ID from an inspector URL (`https://vercel.com/<team>/<project>/<id>`). */
export function deploymentIdFromInspectorUrl(raw: string | null | undefined): string | null {
  if (!raw) return null;
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    return null;
  }
  const host = url.hostname.toLowerCase();
  if (host !== "vercel.com" && host !== "www.vercel.com") return null;
  const segments = url.pathname.split("/").filter(Boolean);
  if (segments.length < 3) return null;
  const candidate = segments[2];
  if (candidate.length < 8 || !/^[A-Za-z0-9_-]+$/.test(candidate)) return null;
  return normalizeVercelDeploymentId(candidate);
}

/** Extracts a `dpl_...` deployment ID from an HTML document snippet (`data-dpl-id` or `?dpl=`). */
export function extractDeploymentIdFromHtml(html: string): string | null {
  const attr = /data-dpl-id=["'](dpl_[A-Za-z0-9_-]+)["']/i.exec(html);
  if (attr) return attr[1];
  const query = /[?&]dpl=(dpl_[A-Za-z0-9_-]+)/.exec(html);
  return query ? query[1] : null;
}

function parseHttpDate(value: string | null): string | null {
  if (!value) return null;
  const ms = Date.parse(value);
  return Number.isFinite(ms) ? new Date(ms).toISOString() : null;
}

function parseVercelId(value: string): { region: string | null; date: string | null } {
  const parts = value.split("::");
  const region = parts[0]?.trim() || null;
  const tail = parts[parts.length - 1] ?? "";
  const pieces = tail.split("-");
  let date: string | null = null;
  if (pieces.length >= 2) {
    const ms = Number(pieces[1]);
    if (Number.isFinite(ms) && ms > 1_000_000_000_000) {
      date = new Date(ms).toISOString();
    }
  }
  return { region, date };
}

function extractVdplCookie(setCookie: string | null): string | null {
  if (!setCookie) return null;
  const match = /(?:^|[,;\s])__vdpl=([^;\s,]+)/.exec(setCookie);
  return match ? match[1] : null;
}

/**
 * Parses Vercel deployment metadata from response headers (and an optional HTML snippet).
 * Returns null when the response does not come from Vercel (`server: Vercel`, `x-vercel-id`, or `x-vercel-cache`).
 */
export function parseVercelResponseHeaders(headers: Headers, html?: string | null): VercelResponseInfo | null {
  const server = (headers.get("server") ?? "").toLowerCase();
  const vercelId = headers.get("x-vercel-id");
  const cacheStatus = headers.get("x-vercel-cache")?.trim().toUpperCase() || null;

  if (!server.includes("vercel") && !vercelId && !cacheStatus) return null;

  const parsedId = vercelId ? parseVercelId(vercelId) : { region: null, date: null };
  const responseDate = parseHttpDate(headers.get("date")) ?? parsedId.date;
  const lastModified = parseHttpDate(headers.get("last-modified"));
  const rawAge = headers.get("age");
  const parsedAge = rawAge !== null && rawAge.trim() !== "" ? Number(rawAge) : NaN;
  const age = Number.isFinite(parsedAge) && parsedAge >= 0 ? parsedAge : null;
  const etag = headers.get("etag")?.trim() || null;

  const deploymentId =
    normalizeVercelDeploymentId(headers.get("x-vercel-deployment-id")) ??
    normalizeVercelDeploymentId(headers.get("x-nextjs-deployment-id")) ??
    normalizeVercelDeploymentId(headers.get("x-deployment-id")) ??
    normalizeVercelDeploymentId(extractVdplCookie(headers.get("set-cookie"))) ??
    (html ? extractDeploymentIdFromHtml(html) : null);

  return {
    deploymentId,
    responseDate,
    lastModified,
    age,
    etag,
    cacheStatus,
    region: parsedId.region,
  };
}

/** Best timestamp derivable purely from Vercel response headers. */
export function vercelHeaderTimestamp(info: VercelResponseInfo): string | null {
  if (info.lastModified) return info.lastModified;
  if (info.responseDate && info.age !== null && info.age > 0) {
    const ms = Date.parse(info.responseDate);
    if (Number.isFinite(ms)) return new Date(ms - info.age * 1000).toISOString();
  }
  return info.responseDate;
}

function isEdgeCached(status: string | null): boolean {
  return status === "HIT" || status === "PRERENDER" || status === "REVALIDATED";
}

/** Whether a newer probe response from Vercel proves `loaded` is out of date. */
export function isVercelResponseSuperseded(loaded: VercelResponseInfo, probe: VercelResponseInfo): boolean {
  if (loaded.deploymentId && probe.deploymentId) {
    return loaded.deploymentId !== probe.deploymentId;
  }
  if (loaded.lastModified && probe.lastModified) {
    const a = Date.parse(loaded.lastModified);
    const b = Date.parse(probe.lastModified);
    if (Number.isFinite(a) && Number.isFinite(b) && b - a > 1000) return true;
  }
  if (loaded.etag && probe.etag && loaded.etag !== probe.etag && isEdgeCached(loaded.cacheStatus) && isEdgeCached(probe.cacheStatus)) {
    return true;
  }
  return false;
}

/**
 * Resolves the address-bar Vercel badge state by combining the loaded page's Vercel headers,
 * an optional live probe response, and optional PR deployment metadata from the Vercel bot.
 */
export function resolveVercelDeploymentStatus({
  loaded,
  latestPage,
  probe,
  knownDeploymentDates,
}: {
  loaded: VercelResponseInfo;
  latestPage?: PreviewPage | null;
  probe?: VercelResponseInfo | null;
  knownDeploymentDates?: ReadonlyMap<string, string>;
}): VercelDeploymentStatus {
  const latestReady = latestPage?.deploymentReady ?? true;
  const latestId = latestPage?.deploymentId ?? null;
  const latestDate = latestPage?.deployedAt ?? null;

  let isOutOfDate = false;
  let newerId: string | null = null;
  let newerDate: string | null = null;

  if (probe && isVercelResponseSuperseded(loaded, probe)) {
    isOutOfDate = true;
    newerId = probe.deploymentId;
    newerDate = vercelHeaderTimestamp(probe);
  }

  if (latestReady && latestPage) {
    if (loaded.deploymentId && latestId) {
      if (loaded.deploymentId !== latestId) {
        isOutOfDate = true;
        newerId = latestId;
        newerDate = latestDate ?? newerDate;
      }
    } else if (!loaded.deploymentId && latestDate && loaded.responseDate) {
      const pageMs = Date.parse(latestDate);
      const servedMs = Date.parse(loaded.responseDate);
      if (Number.isFinite(pageMs) && Number.isFinite(servedMs) && pageMs - servedMs > 5000) {
        isOutOfDate = true;
        newerId = latestId ?? newerId;
        newerDate = latestDate;
      }
    }
  }

  let timestamp: string | null = null;
  if (loaded.deploymentId && latestId && loaded.deploymentId === latestId && latestDate) {
    timestamp = latestDate;
  } else if (loaded.deploymentId && knownDeploymentDates?.has(loaded.deploymentId)) {
    timestamp = knownDeploymentDates.get(loaded.deploymentId) ?? null;
  } else if (!isOutOfDate && !loaded.deploymentId && latestDate && loaded.responseDate) {
    const pageMs = Date.parse(latestDate);
    const servedMs = Date.parse(loaded.responseDate);
    if (Number.isFinite(pageMs) && Number.isFinite(servedMs) && servedMs - pageMs >= -5000) {
      timestamp = latestDate;
    } else {
      timestamp = vercelHeaderTimestamp(loaded);
    }
  } else {
    timestamp = vercelHeaderTimestamp(loaded);
  }

  return {
    timestamp,
    isOutOfDate,
    loadedDeploymentId: loaded.deploymentId,
    latestDeploymentId: isOutOfDate ? newerId : null,
    latestTimestamp: isOutOfDate ? newerDate : null,
    region: loaded.region,
    cacheStatus: loaded.cacheStatus,
    deploymentUrl: deploymentInspectorUrl(latestPage?.inspectorUrl, loaded.deploymentId),
  };
}
