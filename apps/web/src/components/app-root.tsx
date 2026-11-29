"use client";

import { QueryCache, QueryClient, QueryClientProvider, useQuery, useQueryClient } from "@tanstack/react-query";
import { use, useEffect, type ReactNode } from "react";
import { browser } from "react-dom";

import { Shell } from "@/components/shell";
import { SignIn } from "@/components/sign-in";
import { Button, Spinner } from "@/components/ui";
import { ApiFailure, api, keys } from "@/lib/api";
import { usePrefs } from "@/lib/prefs";
import { clearPreviewPool } from "@/lib/preview-cache";
import { claimAccount, forgetQueries, syncPersister } from "@/lib/sync";
import { chosenTheme, themeVariables } from "@/lib/syntax-theme";

let queryClient: QueryClient | undefined;

function getQueryClient(): QueryClient {
  queryClient ??= new QueryClient({
    queryCache: new QueryCache({
      onError: (error) => {
        // Any 401 means the session ended; re-checking it brings up the sign-in screen.
        if (error instanceof ApiFailure && error.status === 401) {
          clearPreviewPool();
          void forgetQueries(keys.session);
          void queryClient?.invalidateQueries({ queryKey: keys.session });
        }
      },
    }),
    defaultOptions: {
      queries: {
        persister: syncPersister,
        // Retrying a request GitHub refused (not found, forbidden) only delays the error.
        retry: (failures, error) =>
          failures < 2 && !(error instanceof ApiFailure && error.status >= 400 && error.status < 500),
      },
    },
  });
  return queryClient;
}

/**
 * The client application. Everything it shows depends on the signed-in
 * session and on preferences stored in the browser, so nothing below this
 * point is rendered on the server.
 */
export function AppRoot({ children }: { children: ReactNode }) {
  use(browser("Review Ninja renders from the browser's session and stored preferences."));
  useSyntaxColors();
  return (
    <QueryClientProvider client={getQueryClient()}>
      <SessionGate>{children}</SessionGate>
    </QueryClientProvider>
  );
}

/** Gives the stylesheet the colours of the syntax themes chosen for light and dark mode. */
function useSyntaxColors() {
  const { syntaxLight, syntaxDark, importedThemes } = usePrefs();
  useEffect(() => {
    const variables = {
      ...themeVariables(chosenTheme(syntaxLight, false, importedThemes), "light"),
      ...themeVariables(chosenTheme(syntaxDark, true, importedThemes), "dark"),
    };
    const style = document.documentElement.style;
    for (const [name, value] of Object.entries(variables)) style.setProperty(name, value);
  }, [syntaxLight, syntaxDark, importedThemes]);
}

/**
 * The last session seen is shown straight away, so the app opens on the kept
 * copy of GitHub data while the token is checked in the background.
 */
function SessionGate({ children }: { children: ReactNode }) {
  const client = useQueryClient();
  const session = useQuery({
    queryKey: keys.session,
    queryFn: async () => {
      const fresh = await api.session();
      await claimAccount(client, fresh.viewer.login, keys.session);
      return fresh;
    },
    staleTime: 5 * 60_000,
    retry: false,
  });

  // A 401 wins over cached session data: the token has stopped working.
  if (session.error instanceof ApiFailure && session.error.status === 401) return <SignIn />;
  if (session.data) return <Shell session={session.data}>{children}</Shell>;

  if (session.error) {
    return (
      <div className="flex h-full flex-col items-center justify-center gap-3 p-8 text-center">
        <div className="text-[15px] font-semibold">Could not reach GitHub</div>
        <div className="text-fg-2">{session.error.message}</div>
        <Button onClick={() => void session.refetch()}>Try again</Button>
      </div>
    );
  }

  return <Splash />;
}

export function Splash() {
  return (
    <div className="flex h-full items-center justify-center">
      <Spinner size={20} />
    </div>
  );
}
