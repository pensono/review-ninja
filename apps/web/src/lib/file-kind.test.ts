import { describe, expect, it } from "vitest";

import { fileKind } from "./file-kind";

describe("fileKind", () => {
  it("knows tests by name and by folder", () => {
    expect(fileKind("app/use-source-translation.test.tsx")).toBe("test");
    expect(fileKind("tests/web/search.e2e.ts")).toBe("test");
    expect(fileKind("lib/__tests__/parse.ts")).toBe("test");
    expect(fileKind("pkg/server_test.go")).toBe("test");
    expect(fileKind("Tests/ReviewCoreTests/CommitsTests.swift")).toBe("test");
    expect(fileKind("src/fixtures/pull.json")).toBe("test");
  });

  it("tells source, style, docs and assets apart by extension", () => {
    expect(fileKind("app/api/source-translation/route.ts")).toBe("source");
    expect(fileKind("scripts/source-translation-preview.mts")).toBe("source");
    expect(fileKind("Sources/ReviewNinja/PullModel.swift")).toBe("source");
    expect(fileKind("src/app/globals.css")).toBe("style");
    expect(fileKind("docs/source-translation-sample.md")).toBe("docs");
    expect(fileKind("public/logo.SVG")).toBe("asset");
  });

  it("treats manifests, dotfiles and tool configs as config", () => {
    expect(fileKind("apps/regbase-research/package.json")).toBe("config");
    expect(fileKind(".github/workflows/ci.yml")).toBe("config");
    expect(fileKind(".gitignore")).toBe("config");
    expect(fileKind("vitest.config.ts")).toBe("config");
    expect(fileKind("Dockerfile")).toBe("config");
  });

  it("knows docs without an extension", () => {
    expect(fileKind("LICENSE")).toBe("docs");
    expect(fileKind("README.md")).toBe("docs");
  });

  it("gives up on what it does not know", () => {
    expect(fileKind("bin/run")).toBe("other");
    expect(fileKind("data.bin")).toBe("other");
    expect(fileKind("Sources/latest.swift")).toBe("source");
  });
});
