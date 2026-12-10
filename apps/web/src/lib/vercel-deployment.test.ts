import { describe, expect, it } from "vitest";

import {
  deploymentIdFromInspectorUrl,
  isVercelResponseSuperseded,
  parseVercelResponseHeaders,
  resolveVercelDeploymentStatus,
  vercelHeaderTimestamp,
} from "./vercel-deployment";

describe("parseVercelResponseHeaders", () => {
  it("returns null for non-Vercel headers", () => {
    const headers = new Headers({ server: "nginx", date: "Thu, 10 Dec 2026 16:44:02 GMT" });
    expect(parseVercelResponseHeaders(headers)).toBeNull();
  });

  it("parses cached Vercel headers and derives Date - Age", () => {
    const headers = new Headers({
      server: "Vercel",
      date: "Thu, 10 Dec 2026 16:44:02 GMT",
      age: "3600",
      etag: '"abc123"',
      "x-vercel-cache": "HIT",
      "x-vercel-id": "iad1::ljqwt-1796921041500-459007b3fc1b",
    });
    const info = parseVercelResponseHeaders(headers);
    expect(info).not.toBeNull();
    expect(info!.region).toBe("iad1");
    expect(info!.cacheStatus).toBe("HIT");
    expect(info!.etag).toBe('"abc123"');
    expect(vercelHeaderTimestamp(info!)).toBe("2026-12-10T15:44:02.000Z");
  });

  it("extracts deployment ID from headers, cookies, HTML, and inspector URL", () => {
    expect(
      parseVercelResponseHeaders(new Headers({ server: "Vercel", "x-nextjs-deployment-id": "dpl_ABC123456" }))
        ?.deploymentId,
    ).toBe("dpl_ABC123456");

    expect(
      parseVercelResponseHeaders(new Headers({ server: "Vercel", "set-cookie": "__vdpl=dpl_COOKIE123; Path=/" }))
        ?.deploymentId,
    ).toBe("dpl_COOKIE123");

    expect(
      parseVercelResponseHeaders(
        new Headers({ server: "Vercel" }),
        '<html data-dpl-id="dpl_EPDaNvd9f1D6Arh2EthtjD3MRUKH">',
      )?.deploymentId,
    ).toBe("dpl_EPDaNvd9f1D6Arh2EthtjD3MRUKH");

    expect(deploymentIdFromInspectorUrl("https://vercel.com/regbase/regbase-research/EPDaNvd9f1D6Arh2EthtjD3MRUKH")).toBe(
      "dpl_EPDaNvd9f1D6Arh2EthtjD3MRUKH",
    );
    expect(deploymentIdFromInspectorUrl("https://vercel.com/i/2")).toBeNull();
  });
});

describe("resolveVercelDeploymentStatus", () => {
  it("flags outdated deployment when PR has a newer deployment ID and preserves old timestamp", () => {
    const loaded = {
      deploymentId: "dpl_OLD12345",
      responseDate: "2026-12-10T16:00:00.000Z",
      lastModified: null,
      age: 0,
      etag: null,
      cacheStatus: "MISS",
      region: "iad1",
    };
    const latestPage = {
      label: "web",
      url: "https://web-git-feat.vercel.app",
      deploymentId: "dpl_NEW67890",
      deployedAt: "2026-12-10T16:30:00.000Z",
      deploymentReady: true,
      inspectorUrl: "https://vercel.com/acme/web/NEW67890",
    };
    const known = new Map([["dpl_OLD12345", "2026-12-10T15:00:00.000Z"]]);

    const status = resolveVercelDeploymentStatus({ loaded, latestPage, knownDeploymentDates: known });
    expect(status.isOutOfDate).toBe(true);
    expect(status.timestamp).toBe("2026-12-10T15:00:00.000Z");
    expect(status.latestDeploymentId).toBe("dpl_NEW67890");
    expect(status.latestTimestamp).toBe("2026-12-10T16:30:00.000Z");
    expect(status.deploymentUrl).toBe("https://vercel.com/acme/web/OLD12345");
  });

  it("ignores ETag drift on uncached dynamic SSR pages", () => {
    const base = {
      deploymentId: null,
      responseDate: "2026-12-10T16:00:00.000Z",
      lastModified: null,
      age: 0,
      etag: '"a"',
      cacheStatus: "MISS",
      region: "iad1",
    };
    expect(isVercelResponseSuperseded(base, { ...base, etag: '"b"' })).toBe(false);
    expect(
      isVercelResponseSuperseded({ ...base, cacheStatus: "HIT" }, { ...base, cacheStatus: "HIT", etag: '"b"' }),
    ).toBe(true);
  });
});
