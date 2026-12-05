#!/usr/bin/env node
/**
 * Interactive (and flag-driven) manager for Mac signing & notarization secrets
 * used by .github/workflows/mac-nightly.yml and .github/workflows/mac-release.yml.
 *
 * All files and values are persisted inside a gitignored `.signing-secrets/` folder
 * (mode 0700 / files 0600) so re-running reuses existing values by default.
 */
import { execFileSync, spawnSync } from "node:child_process";
import { randomBytes, sign as cryptoSign } from "node:crypto";
import {
  chmodSync,
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

import * as p from "@clack/prompts";
import pc from "picocolors";

const SCRIPT_DIR = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(SCRIPT_DIR, "../../..");
const IO = { output: process.stderr };

interface SigningState {
  apiKeyFile?: string;
  apiKeyId?: string;
  apiIssuer?: string;
  csrEmail?: string;
  csrCn?: string;
  csrFile?: string;
  privateKeyFile?: string;
  devIdFile?: string;
  devIdPassword?: string;
  devIdIdentity?: string;
  distFile?: string;
  distPassword?: string;
  distIdentity?: string;
  installerFile?: string;
  installerPassword?: string;
  installerIdentity?: string;
  profileFile?: string;
}

interface CliOptions {
  dir: string;
  out: string;
  upload: boolean;
  repo: string;
  prompt: boolean;
  apiKey: string;
  apiKeyId: string;
  apiIssuer: string;
  devIdP12: string;
  devIdPass: string;
  devIdId: string;
  distP12: string;
  distPass: string;
  distId: string;
  installerP12: string;
  installerPass: string;
  installerId: string;
  profile: string;
  generateCsr: boolean;
  csrOut: string;
  privateKey: string;
  auto: boolean;
}

function usage(): void {
  console.error(`Usage: export-signing-secrets.ts [options]

Manages GitHub Actions signing secrets in .env format (compatible with \`gh secret set -f\`).
All provided files and values are saved in a gitignored .signing-secrets/ directory (mode 0700)
and reused as defaults on subsequent runs. Type '-' at any prompt to clear a saved value.

Options:
  --dir PATH               Local vault directory (default: <repo>/.signing-secrets)
  --out PATH               Write .env output to PATH (chmod 600) instead of stdout
  --upload                 Pipe generated secrets directly to \`gh secret set -f -\`
  --repo OWNER/REPO        Target repository for --upload (passed to \`gh secret set -R\`)
  --no-prompt              Do not prompt; use CLI flags and saved .signing-secrets/ state

  Shared (Nightly notarization + App Store upload):
  --api-key PATH           Path to App Store Connect AuthKey_<KEY_ID>.p8
  --api-key-id ID          App Store Connect API Key ID (auto-detected from filename)
  --api-issuer UUID        App Store Connect API Issuer ID

  Mac Nightly (Direct Developer ID):
  --dev-id-p12 PATH        Path to Developer ID Application .cer or .p12
  --dev-id-password PASS   Password for --dev-id-p12 (not needed for .cer)
  --dev-id-identity NAME   Override signing identity (auto-extracted from cert)

  Mac App Store Release:
  --dist-p12 PATH          Path to Apple Distribution .cer or .p12
  --dist-password PASS     Password for --dist-p12 (not needed for .cer)
  --dist-identity NAME     Override distribution identity (auto-extracted from cert)
  --installer-p12 PATH     Path to Mac Installer Distribution .cer or .p12
  --installer-password P   Password for --installer-p12 (not needed for .cer)
  --installer-identity N   Override installer identity (auto-extracted from cert)
  --profile PATH           Path to Mac App Store .provisionprofile

  CSR / .cer helper:
  --auto                   Auto-provision missing certs & profile via App Store Connect API
  --generate-csr           Generate a fresh 2048-bit RSA key + CSR in the vault
  --csr-out PATH           Also copy the generated CSR to PATH
  --private-key PATH       Import an existing RSA private key (.pem/.key) into the vault

  -h, --help               Show this help`);
}

function parseArgs(argv: string[]): CliOptions {
  const opts: CliOptions = {
    dir: path.join(REPO_ROOT, ".signing-secrets"),
    out: "",
    upload: false,
    repo: "",
    prompt: true,
    apiKey: "",
    apiKeyId: "",
    apiIssuer: "",
    devIdP12: "",
    devIdPass: "",
    devIdId: "",
    distP12: "",
    distPass: "",
    distId: "",
    installerP12: "",
    installerPass: "",
    installerId: "",
    profile: "",
    generateCsr: false,
    csrOut: "",
    privateKey: "",
    auto: false,
  };

  const next = (i: number, flag: string): string => {
    const val = argv[i + 1];
    if (val === undefined) {
      console.error(pc.red(`error: missing value for ${flag}`));
      process.exit(64);
    }
    return val;
  };

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    switch (arg) {
      case "--dir": opts.dir = next(i++, arg); break;
      case "--out": opts.out = next(i++, arg); break;
      case "--upload": opts.upload = true; break;
      case "--repo": opts.repo = next(i++, arg); break;
      case "--no-prompt": opts.prompt = false; break;
      case "--api-key": opts.apiKey = next(i++, arg); break;
      case "--api-key-id": opts.apiKeyId = next(i++, arg); break;
      case "--api-issuer": opts.apiIssuer = next(i++, arg); break;
      case "--dev-id-p12": opts.devIdP12 = next(i++, arg); break;
      case "--dev-id-password": opts.devIdPass = next(i++, arg); break;
      case "--dev-id-identity": opts.devIdId = next(i++, arg); break;
      case "--dist-p12": opts.distP12 = next(i++, arg); break;
      case "--dist-password": opts.distPass = next(i++, arg); break;
      case "--dist-identity": opts.distId = next(i++, arg); break;
      case "--installer-p12": opts.installerP12 = next(i++, arg); break;
      case "--installer-password": opts.installerPass = next(i++, arg); break;
      case "--installer-identity": opts.installerId = next(i++, arg); break;
      case "--profile": opts.profile = next(i++, arg); break;
      case "--generate-csr": opts.generateCsr = true; break;
      case "--csr-out": opts.csrOut = next(i++, arg); break;
      case "--private-key": opts.privateKey = next(i++, arg); break;
      case "--auto": opts.auto = true; break;
      case "-h":
      case "--help":
        usage();
        process.exit(0);
      default:
        console.error(pc.red(`Unknown option: ${arg}`));
        usage();
        process.exit(64);
    }
  }
  return opts;
}

/** Strips surrounding quotes, Finder drag-and-drop escapes, and expands leading `~`. */
function cleanPath(raw: string): string {
  let out = raw.trim();
  if ((out.startsWith("'") && out.endsWith("'")) || (out.startsWith('"') && out.endsWith('"'))) {
    out = out.slice(1, -1);
  }
  out = out.replace(/\\ /g, " ");
  if (out === "~") return os.homedir();
  if (out.startsWith("~/")) return path.join(os.homedir(), out.slice(2));
  return out;
}

function isCerFile(filePath: string): boolean {
  const ext = path.extname(filePath).toLowerCase();
  return ext === ".cer" || ext === ".crt" || ext === ".pem";
}

function opensslBin(): string {
  return existsSync("/usr/bin/openssl") ? "/usr/bin/openssl" : "openssl";
}

function isFile(filePath: string): boolean {
  try {
    return statSync(filePath).isFile();
  } catch {
    return false;
  }
}

function ensureVault(dir: string): void {
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  chmodSync(dir, 0o700);
}

function statePath(dir: string): string {
  return path.join(dir, "state.json");
}

function loadState(dir: string): SigningState {
  const file = statePath(dir);
  if (!isFile(file)) return {};
  try {
    return JSON.parse(readFileSync(file, "utf8")) as SigningState;
  } catch {
    return {};
  }
}

function saveState(dir: string, state: SigningState): void {
  ensureVault(dir);
  const file = statePath(dir);
  writeFileSync(file, `${JSON.stringify(state, null, 2)}\n`, { mode: 0o600 });
  chmodSync(file, 0o600);
}

function vaultFile(dir: string, name: string | undefined): string | null {
  if (!name) return null;
  const full = path.join(dir, name);
  return isFile(full) ? full : null;
}

function storeFileInVault(dir: string, srcPath: string, destName: string): string {
  ensureVault(dir);
  const src = path.resolve(cleanPath(srcPath));
  const dest = path.join(dir, destName);
  if (src !== path.resolve(dest)) {
    copyFileSync(src, dest);
  }
  chmodSync(dest, 0o600);
  return dest;
}

function encodeBase64(filePath: string): string {
  return readFileSync(filePath).toString("base64");
}

function envEscape(val: string): string {
  if (/^[A-Za-z0-9_./+=:-]+$/.test(val)) return val;
  if (!val.includes("'")) return `'${val}'`;
  const escaped = val
    .replace(/\\/g, "\\\\")
    .replace(/"/g, '\\"')
    .replace(/\$/g, "\\$")
    .replace(/`/g, "\\`");
  return `"${escaped}"`;
}

function defaultGitEmail(): string {
  try {
    return execFileSync("git", ["config", "user.email"], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
  } catch {
    return "";
  }
}

function displayRel(filePath: string): string {
  const rel = path.relative(REPO_ROOT, filePath);
  return rel && !rel.startsWith("..") ? rel : filePath;
}

function runOpenSsl(
  args: string[],
  options: { input?: string; env?: NodeJS.ProcessEnv; bin?: string } = {},
): { ok: boolean; stdout: string; stderr: string } {
  const bin = options.bin ?? opensslBin();
  const res = spawnSync(bin, args, {
    encoding: "utf8",
    input: options.input,
    env: options.env ? { ...process.env, ...options.env } : process.env,
  });
  return {
    ok: res.status === 0,
    stdout: res.stdout ?? "",
    stderr: res.stderr ?? "",
  };
}

/** Extracts the certificate Common Name (CN) from a .p12 file and verifies its password. */
function extractP12Cn(p12Path: string, password: string): string {
  const env = { P12_IN_PASS: password };
  const attempts: Array<{ bin: string; args: string[] }> = [
    { bin: "openssl", args: ["pkcs12", "-nokeys", "-clcerts", "-in", p12Path, "-passin", "env:P12_IN_PASS"] },
    { bin: "openssl", args: ["pkcs12", "-legacy", "-nokeys", "-clcerts", "-in", p12Path, "-passin", "env:P12_IN_PASS"] },
  ];
  if (existsSync("/usr/bin/openssl")) {
    attempts.push({
      bin: "/usr/bin/openssl",
      args: ["pkcs12", "-nokeys", "-clcerts", "-in", p12Path, "-passin", "env:P12_IN_PASS"],
    });
  }

  let certPem = "";
  for (const attempt of attempts) {
    const res = runOpenSsl(attempt.args, { bin: attempt.bin, env });
    if (res.ok && res.stdout.includes("BEGIN CERTIFICATE")) {
      certPem = res.stdout;
      break;
    }
  }
  if (!certPem) {
    throw new Error(`Could not read ${path.basename(p12Path)} (wrong password or invalid PKCS#12 file).`);
  }

  const subj = runOpenSsl(["x509", "-noout", "-subject", "-nameopt", "sep_multiline,utf8"], { input: certPem });
  if (!subj.ok) {
    throw new Error(`Could not parse certificate subject in ${path.basename(p12Path)}.`);
  }
  const match = subj.stdout.match(/^\s*CN\s*=\s*(.+)$/m);
  if (!match?.[1]?.trim()) {
    throw new Error(`Could not extract Common Name (CN) from ${path.basename(p12Path)}.`);
  }
  return match[1].trim();
}

/** Converts a DER or PEM .cer + matching RSA private key into a .p12 file and returns its CN. */
function bundleCerAsP12(
  label: string,
  cerPath: string,
  privateKeyPath: string | null,
  outP12Path: string,
  password: string,
  tmpDir: string,
): string {
  if (!privateKeyPath || !isFile(privateKeyPath)) {
    throw new Error(
      `${label} is a .cer file, which needs its matching private key. Generate a CSR here, pass --private-key, or export a .p12 from Keychain Access.`,
    );
  }

  const certPemPath = path.join(tmpDir, `${path.basename(outP12Path)}.pem`);
  let converted = runOpenSsl(["x509", "-inform", "der", "-in", cerPath, "-out", certPemPath]);
  if (!converted.ok) {
    converted = runOpenSsl(["x509", "-inform", "pem", "-in", cerPath, "-out", certPemPath]);
  }
  if (!converted.ok) {
    throw new Error(`Could not read ${label} as a DER or PEM certificate: ${cerPath}`);
  }

  const certMod = runOpenSsl(["x509", "-noout", "-modulus", "-in", certPemPath]);
  const keyMod = runOpenSsl(["rsa", "-noout", "-modulus", "-in", privateKeyPath]);
  if (!certMod.ok || !keyMod.ok || certMod.stdout.trim() !== keyMod.stdout.trim()) {
    throw new Error(
      `${label} (${path.basename(cerPath)}) does not match the saved private key (${path.basename(privateKeyPath)}). Make sure the certificate was issued using the current CSR.`,
    );
  }

  const env = { P12_EXPORT_PASS: password };
  let exported = runOpenSsl(
    ["pkcs12", "-export", "-inkey", privateKeyPath, "-in", certPemPath, "-out", outP12Path, "-passout", "env:P12_EXPORT_PASS"],
    { env },
  );
  if (!exported.ok) {
    exported = runOpenSsl(
      [
        "pkcs12",
        "-legacy",
        "-export",
        "-inkey",
        privateKeyPath,
        "-in",
        certPemPath,
        "-out",
        outP12Path,
        "-passout",
        "env:P12_EXPORT_PASS",
      ],
      { env },
    );
  }
  if (!exported.ok) {
    throw new Error(`Failed to bundle ${label} into .p12: ${exported.stderr.trim()}`);
  }
  chmodSync(outP12Path, 0o600);
  return extractP12Cn(outP12Path, password);
}

function generateCsrAndKey(dir: string, email: string, cn: string, extraCsrOut?: string): {
  keyFile: string;
  csrFile: string;
  keyPath: string;
  csrPath: string;
} {
  ensureVault(dir);
  const keyFile = "ReviewNinja.key";
  const csrFile = "ReviewNinja.certSigningRequest";
  const keyPath = path.join(dir, keyFile);
  const csrPath = path.join(dir, csrFile);

  const gen = runOpenSsl(["genrsa", "-out", keyPath, "2048"]);
  if (!gen.ok) throw new Error(`Failed to generate RSA private key: ${gen.stderr.trim()}`);
  chmodSync(keyPath, 0o600);

  const escCn = cn.replace(/\//g, "\\/");
  let subj = `/CN=${escCn}`;
  if (email) {
    const escEmail = email.replace(/\//g, "\\/");
    subj = `/emailAddress=${escEmail}${subj}`;
  }
  const req = runOpenSsl(["req", "-new", "-sha256", "-key", keyPath, "-out", csrPath, "-subj", subj]);
  if (!req.ok) throw new Error(`Failed to generate CSR: ${req.stderr.trim()}`);
  chmodSync(csrPath, 0o600);

  if (extraCsrOut) {
    const target = cleanPath(extraCsrOut);
    mkdirSync(path.dirname(target), { recursive: true });
    copyFileSync(csrPath, target);
  }

  return { keyFile, csrFile, keyPath, csrPath };
}

const APP_BUNDLE_ID = "dev.reviewninja.mac";
const APP_PROFILE_NAME = "Review Ninja Mac App Store";

function makeAscJwt(apiKeyPath: string, keyId: string, issuerId: string): string {
  const keyPem = readFileSync(apiKeyPath, "utf8");
  const b64u = (obj: object) => Buffer.from(JSON.stringify(obj)).toString("base64url");
  const now = Math.floor(Date.now() / 1000);
  const header = b64u({ alg: "ES256", kid: keyId, typ: "JWT" });
  const payload = b64u({ iss: issuerId, iat: now, exp: now + 1200, aud: "appstoreconnect-v1" });
  const sig = cryptoSign("sha256", Buffer.from(`${header}.${payload}`), {
    key: keyPem,
    dsaEncoding: "ieee-p1363",
  }).toString("base64url");
  return `${header}.${payload}.${sig}`;
}

interface AscErrorBody {
  errors?: Array<{ status?: string; code?: string; title?: string; detail?: string }>;
}

async function ascRequest<T>(
  token: string,
  method: string,
  apiPath: string,
  body?: unknown,
): Promise<{ status: number; data: T | null; errorText: string }> {
  const res = await fetch(`https://api.appstoreconnect.apple.com${apiPath}`, {
    method,
    headers: {
      Authorization: `Bearer ${token}`,
      ...(body !== undefined ? { "Content-Type": "application/json" } : {}),
    },
    body: body !== undefined ? JSON.stringify(body) : undefined,
  });
  if (res.status === 204) return { status: 204, data: null, errorText: "" };
  const text = await res.text();
  let parsed: unknown = null;
  try {
    parsed = text ? JSON.parse(text) : null;
  } catch {
    parsed = null;
  }
  if (!res.ok) {
    const errors = (parsed as AscErrorBody | null)?.errors;
    const msg = errors?.length
      ? errors.map((e) => [e.code, e.title, e.detail].filter(Boolean).join(": ")).join(" | ")
      : `HTTP ${res.status}${text ? `: ${text.slice(0, 200)}` : ""}`;
    return { status: res.status, data: null, errorText: msg };
  }
  return { status: res.status, data: parsed as T, errorText: "" };
}

function certMatchesKey(cerPath: string, keyPath: string, tmpDir: string): boolean {
  const ssl = opensslBin();
  const pemPath = path.join(tmpDir, `check-${randomBytes(4).toString("hex")}.pem`);
  let conv = runOpenSsl(["x509", "-inform", "der", "-in", cerPath, "-out", pemPath], { bin: ssl });
  if (!conv.ok) conv = runOpenSsl(["x509", "-inform", "pem", "-in", cerPath, "-out", pemPath], { bin: ssl });
  if (!conv.ok) return false;
  const cm = runOpenSsl(["x509", "-noout", "-modulus", "-in", pemPath], { bin: ssl });
  const km = runOpenSsl(["rsa", "-noout", "-modulus", "-in", keyPath], { bin: ssl });
  return cm.ok && km.ok && cm.stdout.trim() === km.stdout.trim();
}

function extractCertDer(certPath: string, password: string, tmpDir: string): Buffer | null {
  const ssl = opensslBin();
  const derPath = path.join(tmpDir, `cert-${randomBytes(4).toString("hex")}.der`);
  if (isCerFile(certPath)) {
    let conv = runOpenSsl(["x509", "-inform", "der", "-in", certPath, "-outform", "der", "-out", derPath], {
      bin: ssl,
    });
    if (!conv.ok) {
      conv = runOpenSsl(["x509", "-inform", "pem", "-in", certPath, "-outform", "der", "-out", derPath], {
        bin: ssl,
      });
    }
    return conv.ok && isFile(derPath) ? readFileSync(derPath) : null;
  }

  const pemPath = path.join(tmpDir, `p12-${randomBytes(4).toString("hex")}.pem`);
  let ext = runOpenSsl(
    ["pkcs12", "-in", certPath, "-clcerts", "-nokeys", "-passin", "env:P12_PASS", "-out", pemPath],
    { bin: ssl, env: { P12_PASS: password } },
  );
  if (!ext.ok) {
    ext = runOpenSsl(
      ["pkcs12", "-legacy", "-in", certPath, "-clcerts", "-nokeys", "-passin", "env:P12_PASS", "-out", pemPath],
      { bin: ssl, env: { P12_PASS: password } },
    );
  }
  if (!ext.ok || !isFile(pemPath)) return null;
  const conv = runOpenSsl(["x509", "-inform", "pem", "-in", pemPath, "-outform", "der", "-out", derPath], {
    bin: ssl,
  });
  return conv.ok && isFile(derPath) ? readFileSync(derPath) : null;
}

function profileMatchesCert(
  profilePath: string,
  certPath: string,
  password: string,
  tmpDir: string,
): boolean {
  const certDer = extractCertDer(certPath, password, tmpDir);
  if (!certDer) return false;
  const decoded = spawnSync("security", ["cms", "-D", "-i", profilePath], {
    encoding: "buffer",
    stdio: ["ignore", "pipe", "pipe"],
  });
  if (decoded.status !== 0 || !decoded.stdout?.length) return false;
  const plistPath = path.join(tmpDir, `profile-${randomBytes(4).toString("hex")}.plist`);
  writeFileSync(plistPath, decoded.stdout);
  const check = spawnSync(
    "python3",
    [
      "-c",
      "import hashlib, plistlib, sys; p=plistlib.load(open(sys.argv[1],'rb')); target=sys.argv[2]; sys.exit(0 if any(hashlib.sha1(c).hexdigest()==target for c in p.get('DeveloperCertificates',[])) else 1)",
      plistPath,
      execFileSync("openssl", ["x509", "-inform", "der", "-noout", "-fingerprint", "-sha1"], {
        input: certDer,
        encoding: "utf8",
      })
        .replace(/^.*=/, "")
        .replace(/:/g, "")
        .trim()
        .toLowerCase(),
    ],
    { stdio: "ignore" },
  );
  return check.status === 0;
}

/**
 * Automatically generates a CSR + private key in the vault (if needed), creates the 3 Mac signing
 * certificates and the Mac App Store provisioning profile via the App Store Connect API, and saves
 * everything into `.signing-secrets/`.
 */
async function autoProvisionViaAsc(
  vaultDir: string,
  state: SigningState,
  tmpDir: string,
  interactive: boolean,
  forceRegenerate: boolean,
): Promise<{ devIdNeedsManual: boolean; profileNeedsManual: boolean }> {
  const apiKeyPath = vaultFile(vaultDir, state.apiKeyFile);
  const keyId = state.apiKeyId;
  const issuerId = state.apiIssuer;
  if (!apiKeyPath || !keyId || !issuerId) {
    throw new Error("App Store Connect API key, Key ID, and Issuer ID are required for auto-provisioning.");
  }

  const spin = interactive ? p.spinner(IO) : null;
  const step = (msg: string) => {
    if (spin) spin.message(msg);
    else console.error(pc.dim(`  … ${msg}`));
  };
  spin?.start("Preparing CSR & private key...");

  let keyPath = vaultFile(vaultDir, state.privateKeyFile);
  let csrPath = vaultFile(vaultDir, state.csrFile);
  if (forceRegenerate || !keyPath || !csrPath) {
    const email = state.csrEmail || defaultGitEmail();
    const cn = state.csrCn || "Review Ninja CI";
    const generated = generateCsrAndKey(vaultDir, email, cn);
    state.csrEmail = email;
    state.csrCn = cn;
    state.privateKeyFile = generated.keyFile;
    state.csrFile = generated.csrFile;
    saveState(vaultDir, state);
    keyPath = generated.keyPath;
    csrPath = generated.csrPath;
  }

  const csrContent = readFileSync(csrPath, "utf8");
  const token = makeAscJwt(apiKeyPath, keyId, issuerId);

  const createCert = async (
    certificateType: "DEVELOPER_ID_APPLICATION" | "DISTRIBUTION" | "MAC_INSTALLER_DISTRIBUTION",
    destName: string,
    fileKey: "devIdFile" | "distFile" | "installerFile",
    passKey: "devIdPassword" | "distPassword" | "installerPassword",
    idKey: "devIdIdentity" | "distIdentity" | "installerIdentity",
  ): Promise<{ id: string | null; forbidden: boolean }> => {
    step(`Creating ${certificateType} certificate via App Store Connect API...`);
    const res = await ascRequest<{
      data: { id: string; attributes: { certificateContent: string; name?: string } };
    }>(token, "POST", "/v1/certificates", {
      data: {
        type: "certificates",
        attributes: { certificateType, csrContent },
      },
    });
    if (res.status === 403) {
      return { id: null, forbidden: true };
    }
    if (!res.data) {
      throw new Error(`Failed to create ${certificateType} certificate: ${res.errorText}`);
    }
    const cerPath = path.join(vaultDir, destName);
    writeFileSync(cerPath, Buffer.from(res.data.data.attributes.certificateContent, "base64"), { mode: 0o600 });
    chmodSync(cerPath, 0o600);
    state[fileKey] = destName;
    delete state[passKey];
    delete state[idKey];
    saveState(vaultDir, state);
    return { id: res.data.data.id, forbidden: false };
  };

  let devIdNeedsManual = false;
  let profileNeedsManual = false;
  try {
    // 1. Developer ID Application
    const existingDevId = vaultFile(vaultDir, state.devIdFile);
    const devIdValid =
      !forceRegenerate &&
      existingDevId !== null &&
      (isCerFile(existingDevId) ? certMatchesKey(existingDevId, keyPath, tmpDir) : true);
    if (!devIdValid) {
      const devRes = await createCert(
        "DEVELOPER_ID_APPLICATION",
        "developer-id.cer",
        "devIdFile",
        "devIdPassword",
        "devIdIdentity",
      );
      if (devRes.forbidden) {
        devIdNeedsManual = true;
      }
    }

    // 2. Apple Distribution (needed for provisioning profile too)
    let distCertId: string | null = null;
    const existingDist = vaultFile(vaultDir, state.distFile);
    const distValid =
      !forceRegenerate &&
      existingDist !== null &&
      (isCerFile(existingDist) ? certMatchesKey(existingDist, keyPath, tmpDir) : true);
    if (!distValid) {
      const distRes = await createCert(
        "DISTRIBUTION",
        "apple-distribution.cer",
        "distFile",
        "distPassword",
        "distIdentity",
      );
      if (distRes.forbidden) {
        throw new Error("App Store Connect API key lacks permission to create Apple Distribution certificates (needs App Manager or Admin role).");
      }
      distCertId = distRes.id;
    }

    // 3. Mac Installer Distribution
    const existingInstaller = vaultFile(vaultDir, state.installerFile);
    const installerValid =
      !forceRegenerate &&
      existingInstaller !== null &&
      (isCerFile(existingInstaller) ? certMatchesKey(existingInstaller, keyPath, tmpDir) : true);
    if (!installerValid) {
      const instRes = await createCert(
        "MAC_INSTALLER_DISTRIBUTION",
        "mac-installer.cer",
        "installerFile",
        "installerPassword",
        "installerIdentity",
      );
      if (instRes.forbidden) {
        throw new Error("App Store Connect API key lacks permission to create Mac Installer Distribution certificates.");
      }
    }

    // 4. Provisioning Profile (create if missing, regenerating, new Distribution cert, or cert mismatch)
    const existingProfile = vaultFile(vaultDir, state.profileFile);
    const activeDist = vaultFile(vaultDir, state.distFile);
    const profileMatchesDist =
      existingProfile !== null &&
      activeDist !== null &&
      profileMatchesCert(existingProfile, activeDist, state.distPassword ?? "", tmpDir);
    if (forceRegenerate || !existingProfile || distCertId || !profileMatchesDist) {
      if (!distCertId) {
        // Look up the matching DISTRIBUTION cert ID from Apple if we reused a saved dist cert.
        const certsRes = await ascRequest<{
          data: Array<{ id: string; attributes: { certificateContent: string } }>;
        }>(token, "GET", "/v1/certificates?filter[certificateType]=DISTRIBUTION&limit=50");
        const localDer = activeDist ? extractCertDer(activeDist, state.distPassword ?? "", tmpDir) : null;
        if (certsRes.data && localDer) {
          const matched = certsRes.data.data.find((c) =>
            Buffer.from(c.attributes.certificateContent, "base64").equals(localDer),
          );
          distCertId = matched?.id ?? null;
        }
      }

      if (distCertId) {
        step(`Looking up App ID '${APP_BUNDLE_ID}'...`);
        const bundleRes = await ascRequest<{
          data: Array<{ id: string; attributes: { identifier: string; platform: string } }>;
        }>(token, "GET", `/v1/bundleIds?filter[identifier]=${encodeURIComponent(APP_BUNDLE_ID)}&limit=20`);
        let bundleIdId =
          bundleRes.data?.data.find((b) => b.attributes.identifier === APP_BUNDLE_ID)?.id ?? null;

        if (!bundleIdId) {
          step(`Registering App ID '${APP_BUNDLE_ID}'...`);
          const createBundle = await ascRequest<{ data: { id: string } }>(token, "POST", "/v1/bundleIds", {
            data: {
              type: "bundleIds",
              attributes: { identifier: APP_BUNDLE_ID, name: "Review Ninja", platform: "MAC_OS" },
            },
          });
          if (!createBundle.data) {
            throw new Error(`Failed to register App ID ${APP_BUNDLE_ID}: ${createBundle.errorText}`);
          }
          bundleIdId = createBundle.data.data.id;
        }

        // Remove any existing profile with the same name so Apple allows creating a fresh one cleanly.
        step(`Refreshing '${APP_PROFILE_NAME}' provisioning profile...`);
        const profilesRes = await ascRequest<{
          data: Array<{ id: string; attributes: { name: string } }>;
        }>(token, "GET", `/v1/profiles?filter[name]=${encodeURIComponent(APP_PROFILE_NAME)}&limit=20`);
        for (const existing of profilesRes.data?.data ?? []) {
          if (existing.attributes.name === APP_PROFILE_NAME) {
            await ascRequest(token, "DELETE", `/v1/profiles/${existing.id}`);
          }
        }

        const createProfile = await ascRequest<{
          data: { id: string; attributes: { profileContent: string } };
        }>(token, "POST", "/v1/profiles", {
          data: {
            type: "profiles",
            attributes: { name: APP_PROFILE_NAME, profileType: "MAC_APP_STORE" },
            relationships: {
              bundleId: { data: { type: "bundleIds", id: bundleIdId } },
              certificates: { data: [{ type: "certificates", id: distCertId }] },
            },
          },
        });
        if (createProfile.status === 403) {
          profileNeedsManual = true;
        } else {
          if (!createProfile.data) {
            throw new Error(`Failed to create provisioning profile: ${createProfile.errorText}`);
          }
          const profilePath = path.join(vaultDir, "appstore.provisionprofile");
          writeFileSync(profilePath, Buffer.from(createProfile.data.data.attributes.profileContent, "base64"), {
            mode: 0o600,
          });
          chmodSync(profilePath, 0o600);
          state.profileFile = "appstore.provisionprofile";
          saveState(vaultDir, state);
        }
      }
    }

    spin?.stop("Provisioned certificates & profile via App Store Connect API.");
    if (devIdNeedsManual) {
      const msg =
        "Apple only allows Admin API keys to create Developer ID Application certs via API. " +
        `Upload ${csrPath} once at https://developer.apple.com/account/resources/certificates/add and drop the downloaded .cer below.`;
      if (interactive) p.log.warn(msg, IO);
      else console.error(pc.yellow(`! ${msg}`));
    }
    if (profileNeedsManual) {
      const msg =
        "App Store Connect API key lacks Admin permission to create provisioning profiles via API. " +
        "Create/update the Mac App Store profile at https://developer.apple.com/account/resources/profiles/add " +
        "using your latest Apple Distribution cert and pass it with --profile PATH.";
      if (interactive) p.log.warn(msg, IO);
      else console.error(pc.yellow(`! ${msg}`));
    }
    return { devIdNeedsManual, profileNeedsManual };
  } catch (err) {
    spin?.stop("Auto-provisioning failed", 1);
    throw err;
  }
}

function unwrap<T>(value: T | symbol, vaultDir: string): T {
  if (p.isCancel(value)) {
    p.cancel(`Cancelled. Saved progress is kept in ${displayRel(vaultDir)}`, IO);
    process.exit(130);
  }
  return value as T;
}

async function promptFilePath(
  message: string,
  vaultDir: string,
  savedLabel?: string,
): Promise<{ kind: "keep" } | { kind: "clear" } | { kind: "set"; path: string }> {
  const value = unwrap(
    await p.text({
      message,
      placeholder: savedLabel ? `Enter to keep [${savedLabel}], drag new file, or '-' to clear` : "Drag/paste path (or Enter to skip)",
      defaultValue: "",
      validate: (raw) => {
        const trimmed = (raw ?? "").trim();
        if (!trimmed || trimmed === "-") return undefined;
        const resolved = cleanPath(trimmed);
        if (!isFile(resolved)) return `File not found: ${resolved}`;
        return undefined;
      },
      ...IO,
    }),
    vaultDir,
  ).trim();

  if (value === "-") return { kind: "clear" };
  if (!value) return { kind: "keep" };
  return { kind: "set", path: cleanPath(value) };
}

interface CertSlot {
  label: string;
  slug: string;
  fileKey: "devIdFile" | "distFile" | "installerFile";
  passKey: "devIdPassword" | "distPassword" | "installerPassword";
  idKey: "devIdIdentity" | "distIdentity" | "installerIdentity";
  envPrefix: string;
  cliPath: string;
  cliPass: string;
  cliId: string;
  showGuide?: () => void;
}

async function main(): Promise<void> {
  const opts = parseArgs(process.argv.slice(2));
  const vaultDir = path.resolve(cleanPath(opts.dir));
  ensureVault(vaultDir);
  const state = loadState(vaultDir);

  const tmpDir = mkdtempSync(path.join(os.tmpdir(), "review-ninja-signing-"));
  process.on("exit", () => {
    try {
      rmSync(tmpDir, { recursive: true, force: true });
    } catch {
      // ignore
    }
  });

  const interactive = opts.prompt;
  let skipManualCerts = new Set<string>();
  let skipManualProfile = false;

  if (interactive) {
    p.intro(pc.bgCyan(pc.black(" Review Ninja — Mac Signing Secrets ")), IO);
    p.log.info(
      `Vault: ${pc.cyan(displayRel(vaultDir))} ${pc.dim("(gitignored, mode 0700)")}\n` +
        pc.dim("Press Enter to reuse saved values, drag files from Finder, or type '-' to clear."),
      IO,
    );
  }

  // Handle explicit CLI private key / CSR flags immediately.
  if (opts.privateKey) {
    const src = cleanPath(opts.privateKey);
    if (!isFile(src)) throw new Error(`Private key not found: ${src}`);
    storeFileInVault(vaultDir, src, "ReviewNinja.key");
    state.privateKeyFile = "ReviewNinja.key";
    saveState(vaultDir, state);
  }

  if (opts.generateCsr) {
    const email = state.csrEmail ?? defaultGitEmail();
    const cn = state.csrCn ?? "Review Ninja CI";
    const generated = generateCsrAndKey(vaultDir, email, cn, opts.csrOut || undefined);
    state.csrEmail = email;
    state.csrCn = cn;
    state.privateKeyFile = generated.keyFile;
    state.csrFile = generated.csrFile;
    saveState(vaultDir, state);
    if (interactive) {
      p.log.success(`Generated CSR: ${pc.bold(generated.csrPath)}`, IO);
    } else {
      console.error(pc.green(`✓ Generated CSR: ${generated.csrPath}`));
    }
  }

  // 1. Shared: App Store Connect API Key
  if (opts.apiKey) {
    const src = cleanPath(opts.apiKey);
    if (!isFile(src)) throw new Error(`API key (.p8) not found: ${src}`);
    const base = path.basename(src);
    storeFileInVault(vaultDir, src, base);
    state.apiKeyFile = base;
    const inferred = base.match(/^AuthKey_([A-Za-z0-9]+)\.p8$/)?.[1];
    if (inferred && !opts.apiKeyId) state.apiKeyId = inferred;
    saveState(vaultDir, state);
  }
  if (opts.apiKeyId) {
    state.apiKeyId = opts.apiKeyId;
    saveState(vaultDir, state);
  }
  if (opts.apiIssuer) {
    state.apiIssuer = opts.apiIssuer;
    saveState(vaultDir, state);
  }

  if (interactive) {
    p.note(
      [
        "https://appstoreconnect.apple.com/access/integrations/api",
        "Team Keys -> + -> Name: e.g. 'Review Ninja CI' (any label)",
        "Access: App Manager or Developer -> Download AuthKey_XXXXXX.p8 & copy Issuer ID",
      ].join("\n"),
      "Shared: App Store Connect API Key (notarization + App Store upload)",
      IO,
    );

    if (!opts.apiKey) {
      const savedApiFile = vaultFile(vaultDir, state.apiKeyFile);
      const res = await promptFilePath(
        "Path to AuthKey_XXXXXX.p8",
        vaultDir,
        savedApiFile ? state.apiKeyFile : undefined,
      );
      if (res.kind === "clear") {
        delete state.apiKeyFile;
        delete state.apiKeyId;
        delete state.apiIssuer;
        saveState(vaultDir, state);
      } else if (res.kind === "set") {
        const base = path.basename(res.path);
        storeFileInVault(vaultDir, res.path, base);
        state.apiKeyFile = base;
        const inferred = base.match(/^AuthKey_([A-Za-z0-9]+)\.p8$/)?.[1];
        if (inferred) {
          state.apiKeyId = inferred;
          p.log.success(`Detected APPLE_API_KEY_ID=${pc.bold(inferred)}`, IO);
        }
        saveState(vaultDir, state);
      }
    }

    if (vaultFile(vaultDir, state.apiKeyFile)) {
      if (!opts.apiKeyId && !state.apiKeyId) {
        const inferred = (state.apiKeyFile ?? "").match(/^AuthKey_([A-Za-z0-9]+)\.p8$/)?.[1];
        if (inferred) {
          state.apiKeyId = inferred;
          saveState(vaultDir, state);
          p.log.success(`Detected APPLE_API_KEY_ID=${pc.bold(inferred)}`, IO);
        } else {
          const id = unwrap(
            await p.text({
              message: "App Store Connect API Key ID",
              placeholder: "e.g. 4WZQY46SXC",
              validate: (v) => (!v?.trim() ? "Key ID is required" : undefined),
              ...IO,
            }),
            vaultDir,
          ).trim();
          state.apiKeyId = id;
          saveState(vaultDir, state);
        }
      } else if (state.apiKeyId) {
        p.log.success(`APPLE_API_KEY_ID=${pc.bold(state.apiKeyId)}`, IO);
      }

      if (!opts.apiIssuer) {
        const issuer = unwrap(
          await p.text({
            message: "App Store Connect API Issuer ID (UUID)",
            placeholder: state.apiIssuer ? `Enter to keep [${state.apiIssuer}]` : "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx",
            defaultValue: state.apiIssuer ?? "",
            validate: (v) => {
              const trimmed = (v ?? "").trim();
              if (!trimmed && !state.apiIssuer) return "Issuer ID is required";
              return undefined;
            },
            ...IO,
          }),
          vaultDir,
        ).trim();
        if (issuer === "-") {
          delete state.apiIssuer;
          saveState(vaultDir, state);
        } else if (issuer) {
          state.apiIssuer = issuer;
          saveState(vaultDir, state);
        }
      }
    }

    // 2. Certificates & Provisioning Profile setup mode
    const hasAscCreds = Boolean(vaultFile(vaultDir, state.apiKeyFile) && state.apiKeyId && state.apiIssuer);
    const savedKeyPath = vaultFile(vaultDir, state.privateKeyFile);
    const savedCertReady = (fileKey: "devIdFile" | "distFile" | "installerFile"): boolean => {
      const f = vaultFile(vaultDir, state[fileKey]);
      if (!f) return false;
      if (isCerFile(f)) return Boolean(savedKeyPath && certMatchesKey(f, savedKeyPath, tmpDir));
      return true;
    };
    const savedProfileFile = vaultFile(vaultDir, state.profileFile);
    const savedDistFile = vaultFile(vaultDir, state.distFile);
    const savedProfileReady =
      savedProfileFile !== null &&
      savedDistFile !== null &&
      profileMatchesCert(savedProfileFile, savedDistFile, state.distPassword ?? "", tmpDir);
    const allSavedReady =
      savedCertReady("devIdFile") &&
      savedCertReady("distFile") &&
      savedCertReady("installerFile") &&
      savedProfileReady;

    let certMode: "reuse-all" | "auto" | "manual" = opts.auto ? "auto" : "manual";
    if (!opts.auto && hasAscCreds) {
      if (allSavedReady) {
        certMode = unwrap(
          await p.select({
            message: "Certificates & provisioning profile",
            options: [
              { value: "reuse-all", label: "Reuse all saved certificates & profile", hint: displayRel(vaultDir) },
              {
                value: "auto",
                label: "Auto-provision fresh certs & profile via App Store Connect API",
                hint: "generates new CSR + certs + profile",
              },
              { value: "manual", label: "Edit files individually", hint: "keep or replace one by one" },
            ],
            ...IO,
          }),
          vaultDir,
        );
      } else {
        certMode = unwrap(
          await p.select({
            message: "How do you want to set up signing certificates & provisioning profile?",
            options: [
              {
                value: "auto",
                label: "Auto-provision via App Store Connect API (Recommended)",
                hint: "generates CSR + creates certs & profile automatically",
              },
              {
                value: "manual",
                label: "Provide .cer / .p12 / .provisionprofile files manually",
                hint: "portal / Keychain Access",
              },
            ],
            ...IO,
          }),
          vaultDir,
        );
      }
    }

    if (certMode === "auto") {
      const { devIdNeedsManual, profileNeedsManual } = await autoProvisionViaAsc(
        vaultDir,
        state,
        tmpDir,
        true,
        allSavedReady,
      );
      skipManualProfile = !profileNeedsManual && Boolean(vaultFile(vaultDir, state.profileFile));
      skipManualCerts = devIdNeedsManual ? new Set(["apple-distribution", "mac-installer"]) : new Set(["developer-id", "apple-distribution", "mac-installer"]);
    } else if (certMode === "reuse-all") {
      skipManualProfile = true;
      skipManualCerts = new Set(["developer-id", "apple-distribution", "mac-installer"]);
    } else {
      // Manual CSR + Private Key setup
      const existingKey = vaultFile(vaultDir, state.privateKeyFile);
      const existingCsr = vaultFile(vaultDir, state.csrFile);

      let csrAction: "reuse" | "new" | "skip";
      if (existingKey && existingCsr) {
        csrAction = unwrap(
          await p.select({
            message: "Signing CSR & private key",
            options: [
              { value: "reuse", label: "Reuse saved CSR & private key", hint: displayRel(existingCsr) },
              { value: "new", label: "Generate a fresh CSR & private key", hint: "overwrites saved key in vault" },
              { value: "skip", label: "Skip CSR", hint: "use exported .p12 files from Keychain Access" },
            ],
            ...IO,
          }),
          vaultDir,
        );
      } else {
        const generate = unwrap(
          await p.confirm({
            message: "Generate a CSR now? (lets you drop downloaded .cer files directly — no Keychain Access needed)",
            initialValue: true,
            ...IO,
          }),
          vaultDir,
        );
        csrAction = generate ? "new" : "skip";
      }

      if (csrAction === "new") {
        const defaultEmail = state.csrEmail || defaultGitEmail();
        const email = unwrap(
          await p.text({
            message: "Email for CSR",
            placeholder: defaultEmail || "optional",
            defaultValue: defaultEmail,
            ...IO,
          }),
          vaultDir,
        ).trim();

        const defaultCn = state.csrCn || "Review Ninja CI";
        const cn =
          unwrap(
            await p.text({
              message: "Common Name for CSR",
              placeholder: defaultCn,
              defaultValue: defaultCn,
              ...IO,
            }),
            vaultDir,
          ).trim() || defaultCn;

        const generated = generateCsrAndKey(vaultDir, email, cn, opts.csrOut || undefined);
        state.csrEmail = email;
        state.csrCn = cn;
        state.privateKeyFile = generated.keyFile;
        state.csrFile = generated.csrFile;
        saveState(vaultDir, state);

        p.note(
          [
            `CSR: ${pc.bold(generated.csrPath)}`,
            `Key: ${pc.dim(displayRel(generated.keyPath))} (saved in vault, mode 0600)`,
            "",
            "Upload this CSR at: https://developer.apple.com/account/resources/certificates/add",
            "Tip: press ⌘⇧G in the browser file picker and paste the CSR path above.",
            "Reuse this single CSR for Developer ID Application, Apple Distribution, and Mac Installer Distribution.",
          ].join("\n"),
          "Generated CSR",
          IO,
        );
      } else if (csrAction === "reuse" && existingCsr) {
        p.log.info(`CSR path: ${pc.bold(existingCsr)} ${pc.dim("(⌘⇧G in browser file picker)")}`, IO);
      }
    }
  } else if (opts.auto) {
    await autoProvisionViaAsc(vaultDir, state, tmpDir, false, false);
  }

  const activePrivateKey = vaultFile(vaultDir, state.privateKeyFile);
  const activeCsr = vaultFile(vaultDir, state.csrFile);
  const certExt = activePrivateKey ? ".cer or .p12" : ".p12";

  // 3. Certificates
  const certSlots: CertSlot[] = [
    {
      label: "Developer ID Application",
      slug: "developer-id",
      fileKey: "devIdFile",
      passKey: "devIdPassword",
      idKey: "devIdIdentity",
      envPrefix: "APPLE_DEVELOPER_ID",
      cliPath: opts.devIdP12,
      cliPass: opts.devIdPass,
      cliId: opts.devIdId,
      showGuide: () => {
        p.note(
          activeCsr
            ? [
                "https://developer.apple.com/account/resources/certificates/add",
                "Choose 'Developer ID Application' -> upload your CSR -> download .cer",
              ].join("\n")
            : [
                "Create in Xcode: Settings -> Accounts -> Manage Certificates -> + -> Developer ID Application",
                "or at https://developer.apple.com/account/resources/certificates/add",
                "Then export cert + private key as .p12 from Keychain Access -> login -> My Certificates.",
              ].join("\n"),
          "Mac Nightly: Developer ID Application certificate",
          IO,
        );
      },
    },
    {
      label: "Apple Distribution",
      slug: "apple-distribution",
      fileKey: "distFile",
      passKey: "distPassword",
      idKey: "distIdentity",
      envPrefix: "APPLE_DISTRIBUTION",
      cliPath: opts.distP12,
      cliPass: opts.distPass,
      cliId: opts.distId,
      showGuide: () => {
        p.note(
          [
            "https://developer.apple.com/account/resources/certificates/add",
            activeCsr
              ? "Reuse the same CSR for 'Apple Distribution' and 'Mac Installer Distribution', then drop both .cer files below."
              : "Create both 'Apple Distribution' and 'Mac Installer Distribution', install into Keychain Access, and export each as .p12.",
          ].join("\n"),
          "Mac App Store Release: Distribution + Installer certs + Profile",
          IO,
        );
      },
    },
    {
      label: "Mac Installer Distribution",
      slug: "mac-installer",
      fileKey: "installerFile",
      passKey: "installerPassword",
      idKey: "installerIdentity",
      envPrefix: "APPLE_INSTALLER",
      cliPath: opts.installerP12,
      cliPass: opts.installerPass,
      cliId: opts.installerId,
    },
  ];

  const resolvedCerts = new Map<string, { p12Path: string; password: string; identity: string }>();

  for (const slot of certSlots) {
    if (slot.cliPath) {
      const src = cleanPath(slot.cliPath);
      if (!isFile(src)) throw new Error(`${slot.label} not found: ${src}`);
      const ext = path.extname(src).toLowerCase() || ".p12";
      const destName = `${slot.slug}${ext}`;
      storeFileInVault(vaultDir, src, destName);
      state[slot.fileKey] = destName;
      if (isCerFile(src)) delete state[slot.passKey];
      delete state[slot.idKey];
      saveState(vaultDir, state);
    }
    if (slot.cliPass) {
      state[slot.passKey] = slot.cliPass;
      saveState(vaultDir, state);
    }
    if (slot.cliId) {
      state[slot.idKey] = slot.cliId;
      saveState(vaultDir, state);
    }

    const promptThisSlot = interactive && !slot.cliPath && !skipManualCerts.has(slot.slug);
    if (promptThisSlot && slot.showGuide) slot.showGuide();

    const validateAndPrepare = (certPath: string): { p12Path: string; password: string; identity: string } => {
      if (isCerFile(certPath)) {
        const outP12 = path.join(tmpDir, `${slot.slug}.p12`);
        const pass = state[slot.passKey] || randomBytes(24).toString("base64");
        const cn = bundleCerAsP12(slot.label, certPath, activePrivateKey, outP12, pass, tmpDir);
        const identity = slot.cliId || cn;
        state[slot.passKey] = pass;
        state[slot.idKey] = identity;
        saveState(vaultDir, state);
        return { p12Path: outP12, password: pass, identity };
      }
      const pass = state[slot.passKey] ?? "";
      const cn = extractP12Cn(certPath, pass);
      const identity = slot.cliId || cn;
      state[slot.idKey] = identity;
      saveState(vaultDir, state);
      return { p12Path: certPath, password: pass, identity };
    };

    if (promptThisSlot) {
      while (true) {
        const savedFile = vaultFile(vaultDir, state[slot.fileKey]);
        const savedLabel = savedFile
          ? state[slot.idKey]
            ? `${state[slot.fileKey]} — ${state[slot.idKey]}`
            : state[slot.fileKey]
          : undefined;
        const res = await promptFilePath(`Path to ${slot.label} (${certExt})`, vaultDir, savedLabel);
        if (res.kind === "clear") {
          delete state[slot.fileKey];
          delete state[slot.passKey];
          delete state[slot.idKey];
          saveState(vaultDir, state);
          break;
        }

        let certPath = savedFile;
        if (res.kind === "set") {
          const ext = path.extname(res.path).toLowerCase() || ".p12";
          const destName = `${slot.slug}${ext}`;
          certPath = storeFileInVault(vaultDir, res.path, destName);
          state[slot.fileKey] = destName;
          if (isCerFile(certPath)) delete state[slot.passKey];
          delete state[slot.idKey];
          saveState(vaultDir, state);
        }

        if (!certPath) break;

        if (!isCerFile(certPath) && !slot.cliPass) {
          const enteredPass = unwrap(
            await p.password({
              message: state[slot.passKey]
                ? `Export password for ${slot.label} .p12 (Enter to keep saved)`
                : `Export password for ${slot.label} .p12`,
              ...IO,
            }),
            vaultDir,
          );
          if (enteredPass) {
            state[slot.passKey] = enteredPass;
            saveState(vaultDir, state);
          }
        }

        try {
          const prepared = validateAndPrepare(certPath);
          resolvedCerts.set(slot.slug, prepared);
          p.log.success(`${slot.envPrefix}_IDENTITY=${pc.bold(prepared.identity)}`, IO);
          break;
        } catch (err) {
          p.log.warn(err instanceof Error ? err.message : String(err), IO);
          if (isCerFile(certPath)) {
            delete state[slot.fileKey];
            delete state[slot.passKey];
            delete state[slot.idKey];
            saveState(vaultDir, state);
          }
        }
      }
    } else {
      const certPath = vaultFile(vaultDir, state[slot.fileKey]);
      if (certPath) {
        const prepared = validateAndPrepare(certPath);
        resolvedCerts.set(slot.slug, prepared);
        if (interactive) {
          p.log.success(`${slot.envPrefix}_IDENTITY=${pc.bold(prepared.identity)}`, IO);
        } else {
          console.error(pc.green(`✓ ${slot.envPrefix}_IDENTITY=${prepared.identity}`));
        }
      }
    }
  }

  // 4. Provisioning Profile
  if (opts.profile) {
    const src = cleanPath(opts.profile);
    if (!isFile(src)) throw new Error(`Provisioning profile not found: ${src}`);
    storeFileInVault(vaultDir, src, "appstore.provisionprofile");
    state.profileFile = "appstore.provisionprofile";
    saveState(vaultDir, state);
  }

  if (interactive && !opts.profile && !skipManualProfile) {
    p.note(
      [
        "Register App ID 'dev.reviewninja.mac' (if needed):",
        "  https://developer.apple.com/account/resources/identifiers/add/bundleId",
        "Create & download provisioning profile:",
        "  https://developer.apple.com/account/resources/profiles/add",
        "  Distribution -> Mac App Store Connect -> Profile Type: Mac (not Mac Catalyst)",
        "  -> App ID: dev.reviewninja.mac -> Apple Distribution cert",
        "  -> Name: e.g. 'Review Ninja Mac App Store' (any label)",
      ].join("\n"),
      "Mac App Store Provisioning Profile",
      IO,
    );

    const savedProfile = vaultFile(vaultDir, state.profileFile);
    const res = await promptFilePath(
      "Path to Mac App Store .provisionprofile",
      vaultDir,
      savedProfile ? state.profileFile : undefined,
    );
    if (res.kind === "clear") {
      delete state.profileFile;
      saveState(vaultDir, state);
    } else if (res.kind === "set") {
      storeFileInVault(vaultDir, res.path, "appstore.provisionprofile");
      state.profileFile = "appstore.provisionprofile";
      saveState(vaultDir, state);
      p.log.success(`Saved ${state.profileFile}`, IO);
    }
  }

  // Build .env payload
  const entries: Array<[string, string]> = [];

  const apiKeyPath = vaultFile(vaultDir, state.apiKeyFile);
  if (apiKeyPath) {
    const keyId = state.apiKeyId || state.apiKeyFile?.match(/^AuthKey_([A-Za-z0-9]+)\.p8$/)?.[1];
    if (!keyId) throw new Error("Missing App Store Connect API Key ID (--api-key-id).");
    if (!state.apiIssuer) throw new Error("Missing App Store Connect API Issuer ID (--api-issuer).");
    entries.push(["APPLE_API_KEY_BASE64", encodeBase64(apiKeyPath)]);
    entries.push(["APPLE_API_KEY_ID", keyId]);
    entries.push(["APPLE_API_ISSUER_ID", state.apiIssuer]);
  }

  for (const slot of certSlots) {
    const cert = resolvedCerts.get(slot.slug);
    if (!cert) continue;
    entries.push([`${slot.envPrefix}_CERT_P12_BASE64`, encodeBase64(cert.p12Path)]);
    entries.push([`${slot.envPrefix}_CERT_PASSWORD`, cert.password]);
    entries.push([`${slot.envPrefix}_IDENTITY`, cert.identity]);
  }

  const profilePath = vaultFile(vaultDir, state.profileFile);
  if (profilePath) {
    const distCert = resolvedCerts.get("apple-distribution");
    if (distCert && !profileMatchesCert(profilePath, distCert.p12Path, distCert.password, tmpDir)) {
      throw new Error(
        "Mac App Store provisioning profile does not contain the Apple Distribution certificate " +
          "(App Store Connect would reject with ITMS-90284). Re-run with --auto to regenerate the profile.",
      );
    }
    entries.push(["APPLE_APPSTORE_PROVISIONING_PROFILE_BASE64", encodeBase64(profilePath)]);
  }

  if (entries.length === 0) {
    if (interactive) {
      p.outro(pc.yellow("No secrets generated (nothing provided)."), IO);
    } else {
      console.error(pc.yellow("No secrets generated (nothing provided)."));
    }
    return;
  }

  const envText = `${entries.map(([k, v]) => `${k}=${envEscape(v)}`).join("\n")}\n`;

  let shouldUpload = opts.upload;
  if (interactive && !opts.upload && !opts.out) {
    p.note(entries.map(([k]) => `• ${k}`).join("\n"), `Ready (${entries.length} secrets)`, IO);
    shouldUpload = unwrap(
      await p.confirm({
        message: `Upload ${entries.length} secrets to GitHub Actions now via \`gh\`?`,
        initialValue: true,
        ...IO,
      }),
      vaultDir,
    );
  }

  if (shouldUpload) {
    const spin = interactive ? p.spinner(IO) : null;
    spin?.start(`Uploading ${entries.length} secrets to GitHub Actions...`);
    const ghArgs = ["secret", "set", "-f", "-"];
    if (opts.repo) ghArgs.push("-R", opts.repo);
    const res = spawnSync("gh", ghArgs, {
      input: envText,
      encoding: "utf8",
      stdio: ["pipe", "pipe", "pipe"],
    });
    if (res.error) {
      spin?.stop("Upload failed", 1);
      throw new Error(`gh CLI failed: ${res.error.message}`);
    }
    if (res.status !== 0) {
      spin?.stop("Upload failed", 1);
      throw new Error((res.stderr || res.stdout || "gh secret set failed").trim());
    }
    spin?.stop(`Uploaded ${entries.length} secrets to GitHub Actions.`);
    const doneMsg = `Done! Local copies kept in ${displayRel(vaultDir)} for future re-runs.`;
    if (interactive) {
      p.outro(pc.green(doneMsg), IO);
    } else {
      console.error(pc.green(`✓ ${doneMsg}`));
    }
  } else if (opts.out) {
    const outPath = cleanPath(opts.out);
    writeFileSync(outPath, envText, { mode: 0o600 });
    chmodSync(outPath, 0o600);
    const msg = `Wrote ${entries.length} secrets to ${outPath} (mode 600). Upload with: gh secret set -f "${outPath}" && rm -f "${outPath}"`;
    if (interactive) {
      p.outro(pc.green(msg), IO);
    } else {
      console.error(pc.green(`✓ ${msg}`));
    }
  } else {
    process.stdout.write(envText);
    if (interactive) {
      p.outro(pc.dim(`Printed ${entries.length} secrets to stdout.`), IO);
    }
  }
}

main().catch((err) => {
  p.log.error(err instanceof Error ? err.message : String(err), IO);
  process.exit(1);
});
