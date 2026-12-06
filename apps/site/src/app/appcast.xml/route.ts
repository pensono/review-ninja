import { NextResponse } from "next/server";

import {
  buildAppcastXml,
  isSparkleUpdateMetadata,
  type AppcastItem,
} from "@/lib/appcast";

const REPO = "pensono/review-ninja";
const SPARKLE_META_ASSET = "sparkle-update.json";

interface GitHubAsset {
  name: string;
  size: number;
  browser_download_url: string;
}

interface GitHubRelease {
  tag_name: string;
  name: string | null;
  body: string | null;
  draft: boolean;
  prerelease: boolean;
  published_at: string | null;
  html_url: string;
  assets: GitHubAsset[];
}

function githubHeaders(): Record<string, string> {
  const headers: Record<string, string> = {
    Accept: "application/vnd.github+json",
    "User-Agent": "review-ninja-site",
  };
  const token = process.env.GITHUB_TOKEN;
  if (token) {
    headers.Authorization = `Bearer ${token}`;
  }
  return headers;
}

async function resolveAppcastItems(): Promise<AppcastItem[]> {
  try {
    const res = await fetch(`https://api.github.com/repos/${REPO}/releases?per_page=15`, {
      headers: githubHeaders(),
      next: { revalidate: 300 },
    });
    if (!res.ok) return [];

    const releases = (await res.json()) as GitHubRelease[];
    const stable = releases.filter((r) => !r.draft && !r.prerelease && r.assets.length > 0);

    const resolved = await Promise.all(
      stable.map(async (release): Promise<AppcastItem | null> => {
        const metaAsset = release.assets.find((a) => a.name === SPARKLE_META_ASSET);
        if (!metaAsset) return null;

        try {
          const metaRes = await fetch(metaAsset.browser_download_url, {
            headers: { "User-Agent": "review-ninja-site" },
            next: { revalidate: 300 },
          });
          if (!metaRes.ok) return null;

          const parsed: unknown = await metaRes.json();
          if (!isSparkleUpdateMetadata(parsed)) return null;

          const archiveAsset = release.assets.find((a) => a.name === parsed.assetName);
          if (!archiveAsset || archiveAsset.size !== parsed.length) return null;

          return {
            title: release.name?.trim() || `Review Ninja ${parsed.shortVersionString}`,
            version: parsed.version,
            shortVersionString: parsed.shortVersionString,
            minimumSystemVersion: parsed.minimumSystemVersion,
            pubDate: release.published_at ?? new Date().toISOString(),
            releaseUrl: release.html_url,
            downloadUrl: archiveAsset.browser_download_url,
            length: parsed.length,
            edSignature: parsed.edSignature,
            releaseNotesMarkdown: release.body ?? "",
          };
        } catch {
          return null;
        }
      }),
    );

    return resolved.filter((item): item is AppcastItem => item !== null);
  } catch {
    return [];
  }
}

export async function GET() {
  const items = await resolveAppcastItems();
  const xml = buildAppcastXml(items);

  return new NextResponse(xml, {
    status: 200,
    headers: {
      "Content-Type": "application/xml; charset=utf-8",
      "Cache-Control": "public, max-age=60, s-maxage=300",
    },
  });
}
