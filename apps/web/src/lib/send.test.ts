import { QueryClient } from "@tanstack/react-query";
import { describe, expect, it, vi } from "vitest";

import { optimisticBodyHTML } from "./pull-hooks";
import { inOrder, sendLatest, sendOptimistic, toggle, withUnsent } from "./send";

function deferred() {
  let resolve!: () => void;
  let reject!: (error: unknown) => void;
  const promise = new Promise<void>((yes, no) => {
    resolve = yes;
    reject = no;
  });
  return { promise, resolve, reject };
}

interface Thing {
  on: boolean;
}

/** A query holding one switch, and a way to flip it whose requests wait until let go. */
function setUp() {
  const client = new QueryClient();
  const queryKey = ["thing"];
  client.setQueryData<Thing>(queryKey, { on: false });
  const sent: boolean[] = [];
  const requests: ReturnType<typeof deferred>[] = [];
  const turn = (on: boolean) =>
    toggle<Thing>(client, {
      queryKey,
      key: "switch",
      on,
      current: client.getQueryData<Thing>(queryKey)!.on,
      show: (_, on) => ({ on }),
      send: (on) => {
        sent.push(on);
        const request = deferred();
        requests.push(request);
        return request.promise;
      },
    });
  const shown = () => client.getQueryData<Thing>(queryKey)!.on;
  return { queryKey, sent, requests, turn, shown };
}

describe("sendLatest", () => {
  it("sends a change made while a request is out once that one is done", async () => {
    const sent: boolean[] = [];
    let wanted = true;
    const result = await sendLatest(
      false,
      () => wanted,
      async (on) => {
        sent.push(on);
        if (sent.length === 1) wanted = false;
      },
    );
    expect(sent).toEqual([true, false]);
    expect(result).toEqual({ confirmed: false, failed: false });
  });

  it("stops at a failure, with what was sent last", async () => {
    let wanted = true;
    const result = await sendLatest(
      false,
      () => wanted,
      async (on) => {
        if (!on) throw new Error("refused");
        wanted = false;
      },
    );
    expect(result).toMatchObject({ confirmed: true, failed: true });
  });
});

describe("toggle", () => {
  it("shows each change at once and sends one request at a time, ending where the last change left it", async () => {
    const { sent, requests, turn, shown } = setUp();
    const first = turn(true);
    await vi.waitFor(() => expect(sent).toEqual([true]));
    const later = [turn(false), turn(true), turn(false)];
    await vi.waitFor(() => expect(shown()).toBe(false));
    expect(await Promise.all(later)).toEqual([false, false, false]);
    requests[0].resolve();
    await vi.waitFor(() => expect(sent).toEqual([true, false]));
    requests[1].resolve();
    expect(await first).toBe(false);
    expect(shown()).toBe(false);
  });

  it("puts back what was sent last when a request fails", async () => {
    const { sent, requests, turn, shown } = setUp();
    const first = turn(true);
    await vi.waitFor(() => expect(sent).toEqual([true]));
    requests[0].reject(new Error("refused"));
    await expect(first).rejects.toThrow("refused");
    expect(shown()).toBe(false);
  });

  it("keeps a change on its way on top of what is loaded meanwhile", async () => {
    const { queryKey, sent, requests, turn } = setUp();
    const first = turn(true);
    await vi.waitFor(() => expect(sent).toEqual([true]));
    expect(withUnsent<Thing>(queryKey, { on: false })).toEqual({ on: true });
    requests[0].resolve();
    expect(await first).toBe(true);
    expect(withUnsent<Thing>(queryKey, { on: false })).toEqual({ on: false });
  });
});

describe("inOrder", () => {
  it("runs each after the one before is done, failed or not", async () => {
    const ran: string[] = [];
    const first = deferred();
    const one = inOrder("pull", async () => {
      await first.promise;
      ran.push("one");
    });
    const two = inOrder("pull", async () => void ran.push("two"));
    const elsewhere = inOrder("other", async () => void ran.push("elsewhere"));
    await elsewhere;
    expect(ran).toEqual(["elsewhere"]);
    first.reject(new Error("refused"));
    await expect(one).rejects.toThrow("refused");
    await two;
    expect(ran).toEqual(["elsewhere", "two"]);
  });
});

describe("sendOptimistic", () => {
  interface Feed {
    items: { id: string; sending?: boolean }[];
  }

  it("shows immediately, stays overlaid during fetches, and clears cleanly once refresh lands", async () => {
    const client = new QueryClient();
    const queryKey = ["feed"];
    client.setQueryData<Feed>(queryKey, { items: [{ id: "1" }] });

    const request = deferred();
    const refresh = deferred();
    const done = sendOptimistic<Feed>(client, {
      queryKey,
      queue: "feed",
      id: "opt-1",
      apply: (feed) =>
        feed.items.some((item) => item.id === "opt-1")
          ? feed
          : { items: [...feed.items, { id: "opt-1", sending: true }] },
      remove: (feed) => ({ items: feed.items.filter((item) => item.id !== "opt-1") }),
      send: () => request.promise,
      refresh: () => refresh.promise,
    });

    // Visible synchronously before the request settles.
    expect(client.getQueryData<Feed>(queryKey)).toEqual({
      items: [{ id: "1" }, { id: "opt-1", sending: true }],
    });
    // Preserved across intermediate refetches via withUnsent.
    expect(withUnsent<Feed>(queryKey, { items: [{ id: "1" }] })).toEqual({
      items: [{ id: "1" }, { id: "opt-1", sending: true }],
    });

    // Once the POST finishes, the overlay drops before refresh so fresh server data replaces it without duplicates,
    // while the cached UI keeps showing the optimistic entry until refresh swaps in the confirmed data.
    request.resolve();
    await vi.waitFor(() => expect(withUnsent<Feed>(queryKey, { items: [{ id: "1" }, { id: "2" }] })).toEqual({
      items: [{ id: "1" }, { id: "2" }],
    }));
    expect(client.getQueryData<Feed>(queryKey)).toEqual({
      items: [{ id: "1" }, { id: "opt-1", sending: true }],
    });

    client.setQueryData<Feed>(queryKey, withUnsent<Feed>(queryKey, { items: [{ id: "1" }, { id: "2" }] }));
    refresh.resolve();
    await done;
    expect(client.getQueryData<Feed>(queryKey)).toEqual({ items: [{ id: "1" }, { id: "2" }] });
  });

  it("removes the optimistic entry and drops its overlay when the request fails", async () => {
    const client = new QueryClient();
    const queryKey = ["feed-fail"];
    client.setQueryData<Feed>(queryKey, { items: [{ id: "1" }] });

    const request = deferred();
    const done = sendOptimistic<Feed>(client, {
      queryKey,
      queue: "feed-fail",
      id: "opt-fail",
      apply: (feed) => ({ items: [...feed.items, { id: "opt-fail", sending: true }] }),
      remove: (feed) => ({ items: feed.items.filter((item) => item.id !== "opt-fail") }),
      send: () => request.promise,
      refresh: async () => {},
    });

    expect(client.getQueryData<Feed>(queryKey)?.items.map((item) => item.id)).toEqual(["1", "opt-fail"]);

    request.reject(new Error("boom"));
    await expect(done).rejects.toThrow("boom");
    expect(client.getQueryData<Feed>(queryKey)).toEqual({ items: [{ id: "1" }] });
    expect(withUnsent<Feed>(queryKey, { items: [{ id: "1" }] })).toEqual({ items: [{ id: "1" }] });
  });
});

describe("optimisticBodyHTML", () => {
  it("escapes raw HTML and preserves paragraphs, line breaks, inline code, and fenced blocks", () => {
    const html = optimisticBodyHTML("Hello <script>alert(1)</script> & `foo`\nline 2\n\n```ts\nconst x = 1 < 2;\n```");
    expect(html).toBe(
      "<p>Hello &lt;script&gt;alert(1)&lt;/script&gt; &amp; <code>foo</code><br />line 2</p>" +
        "<pre><code>const x = 1 &lt; 2;</code></pre>",
    );
  });
});
