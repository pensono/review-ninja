"use client";

import { useQueryClient } from "@tanstack/react-query";
import { useState } from "react";

import { Button } from "@/components/ui";
import { ApiFailure, api, keys } from "@/lib/api";

const TOKEN_URL =
  "https://github.com/settings/tokens/new?scopes=repo,read:org&description=Review%20Ninja";

export function SignIn() {
  const client = useQueryClient();
  const [token, setToken] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const submit = async (event: React.FormEvent) => {
    event.preventDefault();
    if (!token.trim() || busy) return;
    setBusy(true);
    setError(null);
    try {
      const session = await api.signIn(token);
      client.setQueryData(keys.session, session);
    } catch (failure) {
      setError(failure instanceof ApiFailure ? failure.message : "Could not sign in");
      setBusy(false);
    }
  };

  return (
    <div className="flex h-full items-center justify-center bg-panel p-6">
      <form onSubmit={submit} className="w-full max-w-[380px] rounded-xl bg-raised p-6 shadow-popover">
        <h1 className="text-lg font-semibold">Review Ninja</h1>
        <p className="mt-1 text-fg-2">
          Sign in with a GitHub personal access token. It needs the <code className="font-mono">repo</code>{" "}
          scope to read pull requests and post reviews.
        </p>

        <label htmlFor="token" className="mt-5 block text-xs font-medium text-fg-2">
          Personal access token
        </label>
        <input
          id="token"
          type="password"
          autoFocus
          autoComplete="off"
          spellCheck={false}
          value={token}
          onChange={(event) => setToken(event.target.value)}
          placeholder="ghp_…"
          aria-invalid={error !== null}
          aria-describedby={error ? "token-error" : undefined}
          className="selectable mt-1 h-8 w-full rounded-md border border-line bg-bg px-2.5 font-mono text-xs outline-none placeholder:text-fg-3 focus:border-accent"
        />
        {error && (
          <p id="token-error" role="alert" className="mt-1.5 text-xs text-del">
            {error}
          </p>
        )}

        <Button type="submit" variant="primary" className="mt-4 h-8 w-full" busy={busy} disabled={!token.trim()}>
          Sign in
        </Button>

        <p className="mt-4 text-xs text-fg-3">
          The token is kept in a cookie that page scripts cannot read, and is sent only to GitHub.{" "}
          <a href={TOKEN_URL} target="_blank" rel="noopener noreferrer" className="text-accent hover:underline">
            Create a token
          </a>
        </p>
      </form>
    </div>
  );
}
