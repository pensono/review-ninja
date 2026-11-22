import { describe, expect, it } from "vitest";

import { frameRefusal } from "./framing";

describe("frameRefusal", () => {
  it("recognizes Vercel Authentication", () => {
    const sso = new Headers({ location: "https://vercel.com/sso-api?url=x", "x-frame-options": "DENY" });
    expect(frameRefusal(302, sso)).toBe("protected");
  });

  it("honors X-Frame-Options and frame-ancestors", () => {
    expect(frameRefusal(200, new Headers({ "x-frame-options": "sameorigin" }))).toBe("refused");
    const self = new Headers({ "content-security-policy": "default-src 'self'; frame-ancestors 'self'" });
    expect(frameRefusal(200, self)).toBe("refused");
    const any = new Headers({ "content-security-policy": "frame-ancestors *" });
    expect(frameRefusal(200, any)).toBeNull();
  });

  it("lets other pages through", () => {
    expect(frameRefusal(200, new Headers())).toBeNull();
    expect(frameRefusal(307, new Headers({ location: "https://web-acme.vercel.app/en" }))).toBeNull();
  });
});
