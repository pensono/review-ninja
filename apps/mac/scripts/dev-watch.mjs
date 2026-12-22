#!/usr/bin/env node
// Watches Mac app sources/resources and incrementally rebuilds in the background
// WITHOUT interrupting or restarting the running app. When a new debug build is
// ready, the running app surfaces an in-app "Reload" pill (⌘⇧R); clicking it (or
// typing `r` + Enter here) cleanly restarts the app and restores window state.

import { spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import readline from "node:readline";
import { fileURLToPath } from "node:url";

const scriptsDir = path.dirname(fileURLToPath(import.meta.url));
const macDir = path.resolve(scriptsDir, "..");
const webLibDir = path.resolve(macDir, "../web/src/lib");
const devDistDir = path.join(macDir, "dist/dev");
const buildInProgressFile = path.join(devDistDir, ".dev-build-in-progress");
const appBinary = path.join(devDistDir, "Review Ninja.app/Contents/MacOS/Review Ninja");
const stateFile = path.join(os.tmpdir(), `review-ninja-dev-state-${process.pid}.json`);
const RELOAD_EXIT_CODE = 42;

function setBuildInProgress(active) {
  try {
    if (active) {
      fs.mkdirSync(devDistDir, { recursive: true });
      const tmp = `${buildInProgressFile}.${process.pid}`;
      fs.writeFileSync(tmp, `${process.pid}\n`);
      fs.renameSync(tmp, buildInProgressFile);
    } else {
      fs.rmSync(buildInProgressFile, { force: true });
    }
  } catch {}
}

const webResourceFiles = new Set([
  "browser-mcp.js",
  "mcp-page.html",
  "mcp-streamdown.bundle.js",
]);

let focusOnReload = true;
let autoRestart = false;
let autoBuild = true;
let debounceMs = 1500;
const appArgs = [];

for (const arg of process.argv.slice(2)) {
  if (arg === "--focus") {
    focusOnReload = true;
  } else if (arg === "--no-focus") {
    focusOnReload = false;
  } else if (arg === "--auto") {
    autoRestart = true;
    focusOnReload = false;
  } else if (arg === "--no-autobuild" || arg === "--manual") {
    autoBuild = false;
  } else if (arg.startsWith("--debounce=")) {
    const parsed = Number(arg.slice("--debounce=".length));
    if (Number.isFinite(parsed) && parsed >= 100) debounceMs = parsed;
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
let relaunchPendingAfterBuild = false;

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
    if (shuttingDown || intentionalStop) return;
    if (code === RELOAD_EXIT_CODE) {
      if (building) {
        log("Reload requested — waiting for active build to finish…");
        relaunchPendingAfterBuild = true;
      } else {
        log("Reloading app with updated debug build…");
        launchApp({ isReload: true });
      }
      return;
    }
    log(
      `App exited (${signal ? `signal ${signal}` : `code ${code ?? 0}`}) — still watching (press r + Enter to relaunch, Ctrl-C to stop)`
    );
  });
}

let building = false;
let pendingChanges = new Set();
let pendingNeedsSwiftBuild = false;
let pendingForceRelaunch = false;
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

function scheduleBuild(label, { needsSwiftBuild, forceRelaunch = false }) {
  if (shuttingDown) return;
  if (!autoBuild && !forceRelaunch) return;
  pendingChanges.add(label);
  if (needsSwiftBuild) pendingNeedsSwiftBuild = true;
  if (forceRelaunch) pendingForceRelaunch = true;
  if (debounceTimer) clearTimeout(debounceTimer);
  debounceTimer = setTimeout(
    () => {
      debounceTimer = null;
      void flushBuild();
    },
    forceRelaunch ? 50 : debounceMs
  );
}

async function flushBuild() {
  if (building || shuttingDown || pendingChanges.size === 0) return;

  const changed = Array.from(pendingChanges);
  const needsSwiftBuild = pendingNeedsSwiftBuild;
  const shouldRelaunch = pendingForceRelaunch || autoRestart;
  pendingChanges.clear();
  pendingNeedsSwiftBuild = false;
  pendingForceRelaunch = false;
  building = true;
  setBuildInProgress(true);

  const totalStart = performance.now();
  const summary = changed.length <= 2 ? changed.join(", ") : `${changed[0]} (+${changed.length - 1} more)`;
  log(`Changed ${summary} — building in background…`);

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
    if (shouldRelaunch && hadRunningApp) {
      await stopApp();
      if (shuttingDown) return;
    }

    const tBundle = performance.now();
    const bundleRes = await runCommand("./scripts/bundle.sh", ["debug"], {
      env: { ...process.env, SKIP_SWIFT_BUILD: "1", DEV_WATCH_OWNED_BUILDING: "1" },
      captureOnSuccess: true,
    });
    const bundleMs = performance.now() - tBundle;
    if (bundleRes.code !== 0) {
      logError(`Bundle failed (${(bundleMs / 1000).toFixed(1)}s)`);
      return;
    }

    const totalS = ((performance.now() - totalStart) / 1000).toFixed(2);
    const parts = [];
    if (needsSwiftBuild) parts.push(`compile ${(buildMs / 1000).toFixed(2)}s`);
    parts.push(`bundle ${(bundleMs / 1000).toFixed(2)}s`);

    if (shouldRelaunch || relaunchPendingAfterBuild || !hadRunningApp) {
      relaunchPendingAfterBuild = false;
      setBuildInProgress(false);
      launchApp({ isReload: hadRunningApp || fs.existsSync(stateFile) });
      log(`Reloaded in ${totalS}s (${parts.join(", ")})`);
    } else {
      log(`Build ready in ${totalS}s (${parts.join(", ")}) — click Reload Changes (⌘⇧R) in app or press r + Enter`);
    }
  } finally {
    building = false;
    setBuildInProgress(false);
    if (relaunchPendingAfterBuild && !shuttingDown) {
      relaunchPendingAfterBuild = false;
      launchApp({ isReload: true });
    } else if (pendingChanges.size > 0 && !shuttingDown) {
      void flushBuild();
    }
  }
}

const watchers = [];

function startWatchers() {
  if (!autoBuild) return;

  const watchRecursive = (dir, prefix, needsSwiftBuild) => {
    if (!fs.existsSync(dir)) return;
    const w = fs.watch(dir, { recursive: true }, (_event, filename) => {
      if (!filename || isIgnoredFilename(filename)) return;
      scheduleBuild(`${prefix}/${filename}`, { needsSwiftBuild });
    });
    watchers.push(w);
  };

  watchRecursive(path.join(macDir, "Sources"), "Sources", true);
  watchRecursive(path.join(macDir, "Resources"), "Resources", false);

  const pkgPath = path.join(macDir, "Package.swift");
  if (fs.existsSync(pkgPath)) {
    watchers.push(
      fs.watch(pkgPath, () => {
        scheduleBuild("Package.swift", { needsSwiftBuild: true });
      })
    );
  }

  if (fs.existsSync(webLibDir)) {
    watchers.push(
      fs.watch(webLibDir, (_event, filename) => {
        if (!filename || !webResourceFiles.has(filename)) return;
        scheduleBuild(`web/${filename}`, { needsSwiftBuild: false });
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
  setBuildInProgress(false);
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
  if (autoBuild) {
    log(`Ready in ${((performance.now() - t0) / 1000).toFixed(2)}s — watching Sources/, Resources/, Package.swift`);
    log(
      autoRestart
        ? "Auto-restart enabled (--auto); press r + Enter to force reload"
        : "Edits build quietly in background without restarting the app — click Reload (⌘⇧R) in app or press r + Enter"
    );
  } else {
    log(`Ready in ${((performance.now() - t0) / 1000).toFixed(2)}s — manual mode (press r + Enter or click Reload ⌘⇧R when a build is ready)`);
  }

  launchApp({ isReload: false });
  startWatchers();

  if (process.stdin.isTTY) {
    const rl = readline.createInterface({ input: process.stdin });
    rl.on("line", (line) => {
      if (line.trim().toLowerCase() === "r") {
        scheduleBuild("manual reload", { needsSwiftBuild: true, forceRelaunch: true });
      }
    });
  }
}

void main();
