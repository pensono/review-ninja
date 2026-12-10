import { describe, expect, it } from "vitest";

import {
  candidateRepoImageSplits,
  contentTypeForImagePath,
  isCommitSha,
  parseGitHubRepoImageUrl,
  rewriteGitHubImageUrl,
} from "./repo-image";

describe("parseGitHubRepoImageUrl", () => {
  it("parses github.com blob URLs with ?raw=true", () => {
    const parsed = parseGitHubRepoImageUrl(
      "https://github.com/regbase/regbase-research/blob/7401a96c50f279431b76e4f665360f270bab570d/agent-chat-resize-before.png?raw=true",
    );
    expect(parsed).toEqual({
      owner: "regbase",
      repo: "regbase-research",
      ref: "7401a96c50f279431b76e4f665360f270bab570d",
      path: "agent-chat-resize-before.png",
      isRawHost: false,
    });
    expect(isCommitSha(parsed!.ref)).toBe(true);
  });

  it("parses github.com raw URLs with percent-encoded nested paths", () => {
    const parsed = parseGitHubRepoImageUrl(
      "https://github.com/acme/my.repo/raw/main/docs/screen%20shots/demo.webp",
    );
    expect(parsed).toEqual({
      owner: "acme",
      repo: "my.repo",
      ref: "main",
      path: "docs/screen shots/demo.webp",
      isRawHost: false,
    });
  });

  it("parses raw.githubusercontent.com URLs with refs/heads", () => {
    const parsed = parseGitHubRepoImageUrl(
      "https://raw.githubusercontent.com/acme/repo/refs/heads/main/assets/logo.svg",
    );
    expect(parsed).toEqual({
      owner: "acme",
      repo: "repo",
      ref: "refs/heads/main",
      path: "assets/logo.svg",
      isRawHost: true,
    });
  });

  it("skips raw.githubusercontent.com URLs that already have a token", () => {
    expect(
      parseGitHubRepoImageUrl("https://raw.githubusercontent.com/acme/repo/main/img.png?token=GHSAT0AAA"),
    ).toBeNull();
  });

  it("rejects non-repo URLs and traversal paths", () => {
    expect(parseGitHubRepoImageUrl("https://github.com/user-attachments/assets/abc")).toBeNull();
    expect(parseGitHubRepoImageUrl("https://github.com/acme/repo/issues/12")).toBeNull();
    expect(parseGitHubRepoImageUrl("https://example.com/acme/repo/blob/main/a.png")).toBeNull();
    expect(parseGitHubRepoImageUrl("https://github.com/acme/repo/blob/main/../secret.png")).toBeNull();
    expect(parseGitHubRepoImageUrl("https://github.com/acme/repo/blob/main/")).toBeNull();
  });
});

describe("rewriteGitHubImageUrl", () => {
  it("rewrites matching image URLs to /api/github/raw", () => {
    expect(
      rewriteGitHubImageUrl(
        "https://github.com/regbase/regbase-research/blob/7401a96c50f279431b76e4f665360f270bab570d/agent-chat-resize-before.png?raw=true",
      ),
    ).toBe(
      "/api/github/raw?owner=regbase&repo=regbase-research&ref=7401a96c50f279431b76e4f665360f270bab570d&path=agent-chat-resize-before.png",
    );
  });

  it("ignores non-image repo files", () => {
    expect(rewriteGitHubImageUrl("https://github.com/acme/repo/blob/main/README.md")).toBeNull();
    expect(rewriteGitHubImageUrl("https://github.com/acme/repo/blob/main/.env")).toBeNull();
  });
});

describe("candidateRepoImageSplits", () => {
  it("keeps commit SHAs as a single split", () => {
    const sha = "7401a96c50f279431b76e4f665360f270bab570d";
    expect(candidateRepoImageSplits(sha, "docs/a.png")).toEqual([{ ref: sha, path: "docs/a.png" }]);
  });

  it("produces progressively longer refs for slashed branch names", () => {
    expect(candidateRepoImageSplits("feat", "chat-resize/docs/before.png")).toEqual([
      { ref: "feat", path: "chat-resize/docs/before.png" },
      { ref: "feat/chat-resize", path: "docs/before.png" },
      { ref: "feat/chat-resize/docs", path: "before.png" },
    ]);
  });
});

describe("contentTypeForImagePath", () => {
  it("maps image extensions and rejects non-images", () => {
    expect(contentTypeForImagePath("a/b/shot.PNG")).toBe("image/png");
    expect(contentTypeForImagePath("diagram.svg")).toBe("image/svg+xml; charset=utf-8");
    expect(contentTypeForImagePath("script.js")).toBeNull();
  });
});
