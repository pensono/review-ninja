import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";

import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

import {
  activePortlessSessions,
  matchingPortlessSessions,
  portlessAppLabel,
  portlessRouteUrl,
} from "./portless";

describe("portless discovery", () => {
  it("formats app labels and route URLs cleanly", () => {
    expect(portlessAppLabel("6075da.research.localhost")).toBe("Local · research");
    expect(portlessAppLabel("admin.localhost")).toBe("Local · admin");
    expect(portlessAppLabel("keyset-partial-loading-count.admin.localhost")).toBe("Local · admin");

    expect(portlessRouteUrl("6075da.research.localhost", true, 443)).toBe("https://6075da.research.localhost/");
    expect(portlessRouteUrl("app.localhost", false, 1355)).toBe("http://app.localhost:1355/");
  });

  it("discovers live routes from state dir and matches monorepo worktrees by branch and folder", async () => {
    const root = mkdtempSync(path.join(os.tmpdir(), "portless-web-test-"));
    try {
      const stateDir = path.join(root, "state");
      const repoDir = path.join(root, "worktree-a");
      const appDir = path.join(repoDir, "apps", "research");
      const dotGit = path.join(repoDir, ".git");

      mkdirSync(stateDir, { recursive: true });
      mkdirSync(appDir, { recursive: true });
      mkdirSync(dotGit, { recursive: true });

      writeFileSync(path.join(dotGit, "HEAD"), "ref: refs/heads/cursor/6075da\n");
      writeFileSync(
        path.join(dotGit, "config"),
        '[remote "origin"]\n\turl = git@github.com:regbase/regbase-research.git\n',
      );
      writeFileSync(path.join(stateDir, "proxy.pid"), "100\n");
      writeFileSync(path.join(stateDir, "proxy.port"), "443\n");
      writeFileSync(path.join(stateDir, "proxy.tls"), "1\n");
      writeFileSync(
        path.join(stateDir, "routes.json"),
        JSON.stringify([
          { hostname: "6075da.research.localhost", port: 4747, pid: 200 },
          { hostname: "dead.research.localhost", port: 4748, pid: 300 },
        ]),
      );

      const sessions = await activePortlessSessions({
        stateDir,
        isAlive: (pid) => pid === 100 || pid === 200,
        resolveCwds: async () => new Map([[200, appDir]]),
      });

      expect(sessions).toHaveLength(1);
      expect(sessions[0]).toMatchObject({
        hostname: "6075da.research.localhost",
        url: "https://6075da.research.localhost/",
        label: "Local · research",
        branch: "cursor/6075da",
        repos: ["regbase/regbase-research"],
      });

      expect(
        matchingPortlessSessions(sessions, { repo: "Regbase/regbase-research", branch: "cursor/6075da" }),
      ).toHaveLength(1);
      expect(
        matchingPortlessSessions(sessions, { repo: "regbase/regbase-research", branch: "main" }),
      ).toHaveLength(0);
      expect(matchingPortlessSessions(sessions, { folder: repoDir })).toHaveLength(1);
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });

  it("returns empty when proxy.pid is dead", async () => {
    const stateDir = mkdtempSync(path.join(os.tmpdir(), "portless-dead-test-"));
    try {
      writeFileSync(path.join(stateDir, "proxy.pid"), "999\n");
      writeFileSync(
        path.join(stateDir, "routes.json"),
        JSON.stringify([{ hostname: "app.localhost", port: 4000, pid: 200 }]),
      );
      const sessions = await activePortlessSessions({
        stateDir,
        isAlive: (pid) => pid === 200,
        resolveCwds: async () => new Map(),
      });
      expect(sessions).toEqual([]);
    } finally {
      rmSync(stateDir, { recursive: true, force: true });
    }
  });
});
