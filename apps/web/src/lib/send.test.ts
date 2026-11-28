import { QueryClient } from "@tanstack/react-query";
import { describe, expect, it, vi } from "vitest";

import { inOrder, sendLatest, toggle, withUnsent } from "./send";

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
