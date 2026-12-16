export type FxRuntimeMethod = "auto" | "local" | "embedded-oauth" | "embedded-api-key";
export type FxBinarySource = "local" | "embedded";
export type FxProvider = "vercel" | "google" | "codex" | "grok";

export interface FxProviderMeta {
  id: FxProvider;
  label: string;
  envProviderName: string;
  apiKeyEnvName?: string;
  apiKeyPlaceholder?: string;
  acceptsManualInput: boolean;
}

export const FX_PROVIDERS: readonly FxProviderMeta[] = [
  {
    id: "vercel",
    label: "Vercel AI Gateway",
    envProviderName: "gateway",
    apiKeyEnvName: "AI_GATEWAY_API_KEY",
    apiKeyPlaceholder: "vck_…",
    acceptsManualInput: false,
  },
  {
    id: "google",
    label: "Google",
    envProviderName: "google",
    apiKeyEnvName: "GEMINI_API_KEY",
    apiKeyPlaceholder: "AIza…",
    acceptsManualInput: true,
  },
  {
    id: "codex",
    label: "ChatGPT (Codex)",
    envProviderName: "codex",
    acceptsManualInput: false,
  },
  {
    id: "grok",
    label: "Grok",
    envProviderName: "grok",
    acceptsManualInput: true,
  },
] as const;

export const FX_API_KEY_PROVIDERS: readonly FxProviderMeta[] = FX_PROVIDERS.filter(
  (provider) => Boolean(provider.apiKeyEnvName),
);

export function isFxRuntimeMethod(value: unknown): value is FxRuntimeMethod {
  return value === "auto" || value === "local" || value === "embedded-oauth" || value === "embedded-api-key";
}

export function parseFxRuntimeMethod(value: unknown): FxRuntimeMethod {
  if (value === "embedded") return "embedded-oauth";
  return isFxRuntimeMethod(value) ? value : "auto";
}

export function isFxProvider(value: unknown): value is FxProvider {
  return value === "vercel" || value === "google" || value === "codex" || value === "grok";
}

export function getFxProviderMeta(provider: FxProvider): FxProviderMeta {
  return FX_PROVIDERS.find((p) => p.id === provider) ?? FX_PROVIDERS[0];
}

export interface FxAuthStatus {
  authenticated: boolean;
  auth: string;
  authRefreshable: boolean;
  authHelp?: string;
  team?: string;
  model?: string;
  fxHome?: string;
}

export interface FxRuntimeStatusPayload {
  method: FxRuntimeMethod;
  provider: FxProvider;
  localInstalled: boolean;
  localVersion: string | null;
  embeddedInstalled: boolean;
  embeddedVersion: string | null;
  embeddedBundled: boolean;
  autoSource: FxBinarySource | null;
  autoLabel: string;
  activeSource: FxBinarySource | null;
  status: FxAuthStatus | null;
  hasSavedApiKey: boolean;
  savedApiKeyProvider: FxProvider | null;
}

export interface FxProviderLoginStartPayload {
  loginId: string;
  provider: FxProvider;
  authorizeUrl: string;
  userCode: string | null;
  acceptsManualInput: boolean;
}

export interface FxLoginChoice {
  value: string;
  label: string;
  isDefault: boolean;
}

export interface FxLoginChoicePrompt {
  title: string;
  choices: FxLoginChoice[];
}

export interface FxProviderLoginPollPayload {
  status: "pending" | "completed" | "failed";
  prompt?: FxLoginChoicePrompt | null;
  error?: string;
}
