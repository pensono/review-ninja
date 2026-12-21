#!/usr/bin/env node
// Watches Mac app sources/resources, incrementally rebuilds in the background while
// keeping the current app running on compile errors, then swaps the binary and relaunches
// with DEBUG window/tab/Settings state restoration.

import { spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import readline from "node:readline";
import { fileURLToPath } from "node:url";

const scriptsDir = path.dirname(fileURLToPath(import.meta.url));
const macDir = path.resolve(scriptsDir, "..");
const webLibDir = path.resolve(macDir, "../web/src/lib");
const appBinary = path.join(macDir, "dist/dev/Review Ninja.app/Contents/MacOS/Review Ninja");
const stateFile = path.join(os.tmpdir(), `review-ninja-dev-state-${process.pid}.json`);

const webResourceFiles = new Set([
  "browser-mcp.js",
  "mcp-page.html",
  "mcp-streamdown.bundle.js",
]);

let focusOnReload = false;
const appArgs = [];
for (const arg of process.argv.slice(2)) {
  if (arg === "--focus") {
    focusOnReload = true;
  } else {
    appArgs.push(arg);
  }
}

const log = (msg) => {
  const time = new Date().toLocaleTimeString("en-US", { hour12: false });
  process.stderr.write(`\x1b[36m[watch ${time}]\x1b[0m ${msg}\n`);
};

const logError = (msg) => {
  const time = new Date().toLocaleTimeString("en-US", { hour12: false });
  process.stderr.write(`\x1b[31m[watch ${time}]\x1b[0m ${msg}\n`);
};

function runCommand(cmd, args, { env = process.env, captureOnSuccess = false } = {}) {
  return new Promise((resolve) => {
    const child = spawn(cmd, args, {
      cwd: macDir,
      env,
      stdio: captureOnSuccess ? ["ignore", "pipe", "pipe"] : ["ignore", "inherit", "inherit"],
    });
    let output = "";
    if (captureOnSuccess) {
      child.stdout?.on("data", (chunk) => {
        output += chunk.toString();
      });
      child.stderr?.on("data", (chunk) => {
        output += chunk.toString();
      });
    }
    child.on("close", (code) => {
      if (captureOnSuccess && code !== 0 && output) {
        process.stderr.write(output);
      }
      resolve({ code: code ?? 1, output });
    });
  });
}

let appProc = null;
let intentionalStop = false;

function stopApp() {
  return new Promise((resolve) => {
    const proc = appProc;
    if (!proc || proc.exitCode !== null) {
      appProc = null;
      resolve();
      return;
    }
    intentionalStop = true;
    const timer = setTimeout(() => {
      if (proc.exitCode === null) {
        try {
          proc.kill("SIGKILL");
        } catch {}
      }
    }, 1500);
    proc.once("exit", () => {
      clearTimeout(timer);
      if (appProc === proc) appProc = null;
      intentionalStop = false;
      resolve();
    });
    try {
      proc.kill("SIGTERM");
    } catch {
      clearTimeout(timer);
      appProc = null;
      intentionalStop = false;
      resolve();
    }
  });
}

function launchApp({ isReload }) {
  const proc = spawn(appBinary, appArgs, {
    cwd: macDir,
    env: {
      ...process.env,
      OS_ACTIVITY_DT_MODE: "YES",
      REVIEW_NINJA_DEV_WATCH: "1",
      REVIEW_NINJA_DEV_RELOAD: isReload ? "1" : "0",
      REVIEW_NINJA_DEV_FOCUS: focusOnReload ? "1" : "0",
      REVIEW_NINJA_DEV_STATE_FILE: stateFile,
    },
    stdio: ["ignore", "inherit", "inherit"],
  });
  appProc = proc;
  proc.once("exit", (code, signal) => {
    if (appProc === proc) appProc = null;
    if (!intentionalStop && !shuttingDown) {
      log(
        `App exited (${signal ? `signal ${signal}` : `code ${code ?? 0}`}) — still watching (press r + Enter to relaunch, Ctrl-C to stop)`
      );
    }
  });
}

let building = false;
let pendingChanges = new Set();
let pendingNeedsSwiftBuild = false;
let debounceTimer = null;
let shuttingDown = false;

function isIgnoredFilename(name) {
  if (!name) return true;
  const base = path.basename(name);
  return (
    base.startsWith(".") ||
    base.endsWith("~") ||
    base.endsWith(".swp") ||
    base.endsWith(".tmp") ||
    base.startsWith("#") ||
    base === ".DS_Store"
  );
}

function scheduleReload(label, { needsSwiftBuild }) {
  if (shuttingDown) return;
  pendingChanges.add(label);
  if (needsSwiftBuild) pendingNeedsSwiftBuild = true;
  if (debounceTimer) clearTimeout(debounceTimer);
  debounceTimer = setTimeout(() => {
    debounceTimer = null;
    void flushReload();
  }, 120);
}

async function flushReload() {
  if (building || shuttingDown || pendingChanges.size === 0) return;

  const changed = Array.from(pendingChanges);
  const needsSwiftBuild = pendingNeedsSwiftBuild;
  pendingChanges.clear();
  pendingNeedsSwiftBuild = false;
  building = true;

  const totalStart = performance.now();
  const summary = changed.length <= 2 ? changed.join(", ") : `${changed[0]} (+${changed.length - 1} more)`;
  log(`Changed ${summary} — rebuilding…`);

  try {
    let buildMs = 0;
    if (needsSwiftBuild) {
      const t0 = performance.now();
      const res = await runCommand("swift", ["build", "-c", "debug", "--product", "ReviewNinja"], {
        captureOnSuccess: true,
      });
      buildMs = performance.now() - t0;
      if (res.code !== 0) {
        logError(`Build failed (${(buildMs / 1000).toFixed(1)}s) — keeping current app running`);
        return;
      }
    }

    const hadRunningApp = appProc !== null && appProc.exitCode === null;
    await stopApp();
    if (shuttingDown) return;

    const tBundle = performance.now();
    const bundleRes = await runCommand("./scripts/bundle.sh", ["debug"], {
      env: { ...process.env, SKIP_SWIFT_BUILD: "1" },
      captureOnSuccess: true,
    });
    const bundleMs = performance.now() - tBundle;
    if (bundleRes.code !== 0) {
      logError(`Bundle failed (${(bundleMs / 1000).toFixed(1)}s)`);
      return;
    }

    launchApp({ isReload: hadRunningApp || fs.existsSync(stateFile) });
    const totalS = ((performance.now() - totalStart) / 1000).toFixed(2);
    const parts = [];
    if (needsSwiftBuild) parts.push(`compile ${(buildMs / 1000).toFixed(2)}s`);
    parts.push(`bundle ${(bundleMs / 1000).toFixed(2)}s`);
    log(`Reloaded in ${totalS}s (${parts.join(", ")})`);
  } finally {
    building = false;
    if (pendingChanges.size > 0 && !shuttingDown) {
      void flushReload();
    }
  }
}

const watchers = [];

function startWatchers() {
  const watchRecursive = (dir, prefix, needsSwiftBuild) => {
    if (!fs.existsSync(dir)) return;
    const w = fs.watch(dir, { recursive: true }, (_event, filename) => {
      if (!filename || isIgnoredFilename(filename)) return;
      scheduleReload(`${prefix}/${filename}`, { needsSwiftBuild });
    });
    watchers.push(w);
  };

  watchRecursive(path.join(macDir, "Sources"), "Sources", true);
  watchRecursive(path.join(macDir, "Resources"), "Resources", false);

  const pkgPath = path.join(macDir, "Package.swift");
  if (fs.existsSync(pkgPath)) {
    watchers.push(
      fs.watch(pkgPath, () => {
        scheduleReload("Package.swift", { needsSwiftBuild: true });
      })
    );
  }

  if (fs.existsSync(webLibDir)) {
    watchers.push(
      fs.watch(webLibDir, (_event, filename) => {
        if (!filename || !webResourceFiles.has(filename)) return;
        scheduleReload(`web/${filename}`, { needsSwiftBuild: false });
      })
    );
  }
}

async function shutdown() {
  if (shuttingDown) return;
  shuttingDown = true;
  if (debounceTimer) clearTimeout(debounceTimer);
  for (const w of watchers) {
    try {
      w.close();
    } catch {}
  }
  await stopApp();
  try {
    fs.rmSync(stateFile, { force: true });
  } catch {}
  process.exit(0);
}

process.on("SIGINT", () => void shutdown());
process.on("SIGTERM", () => void shutdown());

async function main() {
  try {
    fs.rmSync(stateFile, { force: true });
  } catch {}

  log("Building initial debug bundle…");
  const t0 = performance.now();
  const initial = await runCommand("./scripts/bundle.sh", ["debug"]);
  if (initial.code !== 0) {
    logError("Initial build failed.");
    process.exit(initial.code);
  }
  log(`Ready in ${((performance.now() - t0) / 1000).toFixed(2)}s — watching Sources/, Resources/, Package.swift`);
  log("Tip: edits reload automatically without stealing focus (pass --focus to activate on reload, or r + Enter to force reload)");

  launchApp({ isReload: false });
  startWatchers();

  if (process.stdin.isTTY) {
    const rl = readline.createInterface({ input: process.stdin });
    rl.on("line", (line) => {
      if (line.trim().toLowerCase() === "r") {
        scheduleReload("manual reload", { needsSwiftBuild: true });
      }
    });
  }
}

void main();
