import "server-only";

import { cookies } from "next/headers";

const COOKIE = "rn_token";
const ONE_YEAR = 60 * 60 * 24 * 365;

export type TokenSource = "cookie" | "env";

/**
 * Resolves the GitHub token for the current request. A token the user signed
 * in with wins; `GITHUB_TOKEN` is a fallback for single-user local use.
 */
export async function getToken(): Promise<{ token: string; source: TokenSource } | null> {
  const fromCookie = (await cookies()).get(COOKIE)?.value;
  if (fromCookie) return { token: fromCookie, source: "cookie" };
  const fromEnv = process.env.GITHUB_TOKEN?.trim();
  if (fromEnv) return { token: fromEnv, source: "env" };
  return null;
}

export async function setToken(token: string): Promise<void> {
  (await cookies()).set(COOKIE, token, {
    httpOnly: true,
    sameSite: "lax",
    secure: process.env.NODE_ENV === "production",
    path: "/",
    maxAge: ONE_YEAR,
  });
}

export async function clearToken(): Promise<void> {
  (await cookies()).delete(COOKIE);
}
