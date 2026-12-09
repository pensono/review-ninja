import type { MetadataRoute } from "next";

import { resolveSiteUrl } from "@/lib/agent-readiness";

export default function sitemap(): MetadataRoute.Sitemap {
  const siteUrl = resolveSiteUrl();

  return [
    {
      url: `${siteUrl}/`,
      changeFrequency: "weekly",
      priority: 1,
    },
    {
      url: `${siteUrl}/llms.txt`,
      changeFrequency: "weekly",
      priority: 0.7,
    },
  ];
}
