import { chmodSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";

import { afterEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
vi.mock("next/headers", () => ({
  cookies: vi.fn(async () => ({
    get: () => undefined,
    set: () => {},
    delete: () => {},
  })),
}));

import {
  buildFxProcessEnv,
  extractChoicePrompt,
  extractProviderAuthorizeUrl,
  extractUserCode,
  parseFxStatusJson,
  resolveFxRuntime,
} from "./fx-runtime";

function writeFakeFx(filePath: string, script = "#!/bin/sh\necho 0.0.20\n") {
  mkdirSync(path.dirname(filePath), { recursive: true });
  writeFileSync(filePath, script, "utf8");
  chmodSync(filePath, 0o755);
}

describe("fx-runtime", () => {
  const temps: string[] = [];

  function makeTemp() {
    const dir = mkdtempSync(path.join(tmpdir(), "rn-fx-runtime-test-"));
    temps.push(dir);
    return dir;
  }

  afterEach(() => {
    for (const dir of temps.splice(0)) {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("auto prefers local fx and falls back to embedded when local is absent", async () => {
    const root = makeTemp();
    const home = path.join(root, "home");
    const localBin = path.join(home, ".local/bin/fx");
    const bundledBin = path.join(root, "bundled/fx");
    const managedBin = path.join(root, "cache/bin/fx");
    const embeddedHome = path.join(root, "config/fx-home");

    writeFakeFx(bundledBin);
    writeFakeFx(managedBin);

    const paths = {
      bundledCandidates: [bundledBin],
      managedBinaryPath: managedBin,
      embeddedHomePath: embeddedHome,
    };
    const env = { HOME: home, PATH: "/nonexistent" };

    // Without local fx, auto falls back to bundled embedded.
    const fallback = await resolveFxRuntime({ method: "auto", savedApiKey: null, paths, env });
    expect(fallback.source).toBe("embedded");
    expect(fallback.isBundled).toBe(true);
    expect(fallback.bin).toBe(bundledBin);
    expect(fallback.env.FX_AUTO_UPGRADE).toBe("0");
    expect(fallback.env.FX_DISABLE_KEYCHAIN).toBe("1");
    expect(fallback.env.FX_HOME).toBe(embeddedHome);

    // Once local fx exists, auto prefers local.
    writeFakeFx(localBin);
    const preferred = await resolveFxRuntime({ method: "auto", savedApiKey: null, paths, env });
    expect(preferred.source).toBe("local");
    expect(preferred.bin).toBe(localBin);
    expect(preferred.env.FX_HOME).toBeUndefined();

    // Explicit embedded modes always select embedded even when local exists.
    const forcedOAuth = await resolveFxRuntime({
      method: "embedded-oauth",
      savedApiKey: { provider: "vercel", key: "vck_ignored" },
      paths,
      env,
    });
    expect(forcedOAuth.source).toBe("embedded");
    expect(forcedOAuth.bin).toBe(bundledBin);
    expect(forcedOAuth.env.AI_GATEWAY_API_KEY).toBeUndefined();

    const forcedApiKey = await resolveFxRuntime({
      method: "embedded-api-key",
      savedApiKey: { provider: "vercel", key: "vck_active" },
      paths,
      env,
    });
    expect(forcedApiKey.source).toBe("embedded");
    expect(forcedApiKey.bin).toBe(bundledBin);
    expect(forcedApiKey.env.AI_GATEWAY_API_KEY).toBe("vck_active");

    // Explicit local fails cleanly when local is missing.
    rmSync(localBin);
    await expect(resolveFxRuntime({ method: "local", savedApiKey: null, paths, env }))
      .rejects.toThrow("Local fx CLI not found");
  });

  it("builds isolated process env and injects provider API keys cleanly", () => {
    const embeddedEnv = buildFxProcessEnv({
      source: "embedded",
      embeddedHomePath: "/cfg/fx-home",
      savedApiKey: { provider: "vercel", key: "vck_test_123" },
    });
    expect(embeddedEnv).toEqual({
      FX_AUTO_UPGRADE: "0",
      FX_DISABLE_KEYCHAIN: "1",
      FX_HOME: "/cfg/fx-home",
      FX_PROVIDER: "gateway",
      AI_GATEWAY_API_KEY: "vck_test_123",
    });

    const isolatedEnv = buildFxProcessEnv({
      source: "embedded",
      embeddedHomePath: "/cfg/fx-home",
      isolatedProfilePath: "/tmp/iso/.fx",
      savedApiKey: { provider: "google", key: "AIza_test" },
    });
    expect(isolatedEnv.FX_HOME).toBe("/tmp/iso/.fx");
    expect(isolatedEnv.FX_PROVIDER).toBe("google");
    expect(isolatedEnv.GEMINI_API_KEY).toBe("AIza_test");

    const loginEnv = buildFxProcessEnv({
      source: "embedded",
      embeddedHomePath: "/cfg/fx-home",
      savedApiKey: { provider: "vercel", key: "vck_test_123" },
      includeApiKey: false,
    });
    expect(loginEnv.AI_GATEWAY_API_KEY).toBeUndefined();
    expect(loginEnv.FX_PROVIDER).toBeUndefined();

    const localEnv = buildFxProcessEnv({
      source: "local",
      embeddedHomePath: "/cfg/fx-home",
      savedApiKey: { provider: "vercel", key: "vck_test_123" },
    });
    expect(localEnv).toEqual({});
  });

  it("parses authorize URLs, device verification codes, and fx status JSON", () => {
    const vercel = [
      "Open https://vercel.com/oauth/device?user_code=JPLM-HMFM",
      "Code: JPLM-HMFM",
      "",
      "Waiting for authentication...",
    ].join("\n");
    expect(extractProviderAuthorizeUrl(vercel)).toBe("https://vercel.com/oauth/device?user_code=JPLM-HMFM");
    expect(extractUserCode(vercel)).toBe("JPLM-HMFM");

    const google = "Open this URL to sign in with Google:\nhttps://accounts.google.com/o/oauth2/v2/auth?client_id=abc";
    expect(extractProviderAuthorizeUrl(google)).toBe("https://accounts.google.com/o/oauth2/v2/auth?client_id=abc");
    expect(extractUserCode(google)).toBeNull();

    expect(parseFxStatusJson(JSON.stringify({
      auth: "fx login",
      auth_refreshable: true,
      team: "regbase",
      model: "google/gemini-4-neon",
    }))).toEqual({
      authenticated: true,
      auth: "fx login",
      authRefreshable: true,
      authHelp: undefined,
      team: "regbase",
      model: "google/gemini-4-neon",
      fxHome: undefined,
    });

    expect(parseFxStatusJson(JSON.stringify({ auth: "missing" }))?.authenticated).toBe(false);
    expect(parseFxStatusJson("not-json")).toBeNull();

    const teamPrompt = [
      "",
      "Select a Vercel team for AI Gateway:",
      "Model requests will use the selected team; Gateway access may still require billing or API setup.",
      "",
      "  1. Regbase (regbase) (default)",
      "  2. pensono's projects (pensonos-projects)",
      "Team [1]: ",
    ].join("\n");
    expect(extractChoicePrompt(teamPrompt)).toEqual({
      title: "Select a Vercel team for AI Gateway",
      choices: [
        { value: "1", label: "Regbase (regbase)", isDefault: true },
        { value: "2", label: "pensono's projects (pensonos-projects)", isDefault: false },
      ],
    });
  });
});
