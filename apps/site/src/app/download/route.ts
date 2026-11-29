import { NextResponse } from "next/server";

const REPO = "pensono/review-ninja";
const FALLBACK_DMG_URL = `https://github.com/${REPO}/releases/latest/download/Review-Ninja.dmg`;

interface GitHubAsset {
  name: string;
  browser_download_url: string;
}

interface GitHubRelease {
  draft: boolean;
  prerelease: boolean;
  assets: GitHubAsset[];
}

async function resolveLatestDownloadUrl(): Promise<string> {
  try {
    const headers: Record<string, string> = {
      Accept: "application/vnd.github+json",
      "User-Agent": "review-ninja-site",
    };
    const token = process.env.GITHUB_TOKEN;
    if (token) {
      headers.Authorization = `Bearer ${token}`;
    }

    const res = await fetch(`https://api.github.com/repos/${REPO}/releases?per_page=10`, {
      headers,
      next: { revalidate: 300 },
    });
    if (!res.ok) return FALLBACK_DMG_URL;

    const releases = (await res.json()) as GitHubRelease[];
    const published = releases.filter((r) => !r.draft && r.assets.length > 0);
    if (published.length === 0) return FALLBACK_DMG_URL;

    const stable = published.find((r) => !r.prerelease);
    const chosen = stable ?? published[0];

    const dmg = chosen.assets.find((a) => a.name.toLowerCase().endsWith(".dmg"));
    if (dmg) return dmg.browser_download_url;

    const zip = chosen.assets.find((a) => a.name.toLowerCase().endsWith(".zip"));
    if (zip) return zip.browser_download_url;

    return FALLBACK_DMG_URL;
  } catch {
    return FALLBACK_DMG_URL;
  }
}

export async function GET() {
  const target = await resolveLatestDownloadUrl();
  return NextResponse.redirect(target, {
    status: 302,
    headers: {
      "Cache-Control": "public, max-age=60, s-maxage=300",
    },
  });
}
