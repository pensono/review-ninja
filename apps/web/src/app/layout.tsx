import type { Metadata, Viewport } from "next";
import { Suspense } from "react";

import { AppRoot, Splash } from "@/components/app-root";

import "./globals.css";

export const metadata: Metadata = {
  title: "Review Ninja",
  description: "Review GitHub pull requests a whole file at a time.",
};

export const viewport: Viewport = {
  themeColor: [
    { media: "(prefers-color-scheme: light)", color: "#f7f7f8" },
    { media: "(prefers-color-scheme: dark)", color: "#212124" },
  ],
};

/**
 * The interface is rendered in the browser, behind the session check, so no
 * route can paint meaningful content before its data arrives. Declaring that
 * here opts the app out of Next.js's instant-navigation validation, which
 * would otherwise report every route as blocking.
 */
export const instant = false;

export default function RootLayout({ children }: LayoutProps<"/">) {
  return (
    <html lang="en" className="h-full">
      <body className="h-full">
        <Suspense fallback={<Splash />}>
          <AppRoot>{children}</AppRoot>
        </Suspense>
      </body>
    </html>
  );
}
