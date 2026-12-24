import { describe, expect, it } from "vitest";

import { botReviewStatus } from "../review";
import { botDisplayName, CODEX_LOGIN, GREPTILE_LOGIN, summarizeBots, type BotPost } from "./bots";

const post = (login: string, body: string, extra: Partial<BotPost> = {}): BotPost => ({
  id: `${login}:${extra.at ?? "1"}`,
  login,
  avatarUrl: null,
  body,
  url: "https://github.com/o/r/pull/1#issuecomment-1",
  at: "2026-11-20T00:00:00Z",
  ...extra,
});

const vercel = (projects: object[]) =>
  `[vc]: #abc=:${btoa(JSON.stringify({ isMonorepo: true, projects }))}\nThe latest updates on your projects.\n\n| Project | Deployment |`;

const one = (posts: BotPost[], openCodexFindings = 0) => {
  const { bots } = summarizeBots(posts, openCodexFindings);
  expect(bots).toHaveLength(1);
  const [{ status, text, links }] = bots;
  return { status, text, links };
};

describe("Vercel", () => {
  it("names the ready deployment, links its preview, and counts the skipped ones", () => {
    const body = vercel([
      { name: "web", nextCommitStatus: "DEPLOYED", previewUrl: "web-git-x.vercel.app", inspectorUrl: "https://vercel.com/i/1" },
      { name: "admin", nextCommitStatus: "SKIPPED", previewUrl: "" },
      { name: "api", nextCommitStatus: "SKIPPED", previewUrl: "" },
    ]);
    expect(one([post("vercel", body)])).toEqual({
      status: "success",
      text: "web ready · 2 skipped",
      links: [{ label: "Preview", url: "https://web-git-x.vercel.app" }],
    });
  });

  it("links the build logs of a failed deployment", () => {
    const body = vercel([
      { name: "web", nextCommitStatus: "FAILED", previewUrl: "web.vercel.app", inspectorUrl: "https://vercel.com/i/2" },
      { name: "docs", nextCommitStatus: "DEPLOYED", previewUrl: "docs.vercel.app" },
    ]);
    expect(one([post("vercel", body)])).toEqual({
      status: "failure",
      text: "web failed · docs ready",
      links: [
        { label: "web logs", url: "https://vercel.com/i/2" },
        { label: "docs", url: "https://docs.vercel.app" },
      ],
    });
    expect(summarizeBots([post("vercel", body)], 0).previews).toEqual([
      { name: "web", url: "https://web.vercel.app" },
      { name: "docs", url: "https://docs.vercel.app" },
    ]);
  });

  it("offers a deployment still building as a preview, but doesn't link it yet", () => {
    const { bots, previews } = summarizeBots(
      [post("vercel", vercel([{ name: "web", nextCommitStatus: "BUILDING", previewUrl: "web-git-x.vercel.app" }]))],
      0,
    );
    expect(bots[0].links).toEqual([]);
    expect(previews).toEqual([{ name: "web", url: "https://web-git-x.vercel.app" }]);
  });

  it("counts ready deployments rather than naming them all", () => {
    const ready = (name: string) => ({ name, nextCommitStatus: "DEPLOYED", previewUrl: `${name}.vercel.app` });
    expect(one([post("vercel", vercel([ready("web"), ready("docs"), ready("api")]))]).text).toBe(
      "3 deployments ready",
    );
    expect(
      one([post("vercel", vercel([ready("web"), ready("docs"), { name: "api", nextCommitStatus: "QUEUED" }]))]).text,
    ).toBe("api building · 2 ready");
  });

  it("dates each deployment from the table's Updated column", () => {
    const row = (name: string, at: string) =>
      `| <a href="https://vercel.com/o/${name}"><img src="x" /></a> [${name}](https://vercel.com/o/${name}) | [Ready](https://vercel.com/o/${name}/1) | | <relative-time datetime="${at}">then</relative-time> |`;
    const body = [
      vercel([
        { name: "web", nextCommitStatus: "DEPLOYED", previewUrl: "web.vercel.app" },
        { name: "docs", nextCommitStatus: "DEPLOYED", previewUrl: "docs.vercel.app" },
      ]),
      row("web", "2026-11-19T10:00:00.000Z"),
      row("docs", "2026-11-18T09:00:00.000Z"),
    ].join("\n");
    expect(one([post("vercel", body)]).links).toEqual([
      { label: "web", url: "https://web.vercel.app", at: "2026-11-19T10:00:00.000Z" },
      { label: "docs", url: "https://docs.vercel.app", at: "2026-11-18T09:00:00.000Z" },
    ]);
  });

  it("treats other states as a build in progress", () => {
    expect(one([post("vercel", vercel([{ name: "web", nextCommitStatus: "BUILDING" }]))]).status).toBe("pending");
  });

  it("says when every deployment was skipped", () => {
    expect(one([post("vercel", vercel([{ name: "web", nextCommitStatus: "SKIPPED" }]))]).text).toBe(
      "All deployments skipped",
    );
  });

  it("exposes deployment and logs URLs for each active project", () => {
    const row = (name: string, at: string) =>
      `| <a href="https://vercel.com/o/${name}"><img src="x" /></a> [${name}](https://vercel.com/o/${name}) | [Ready](https://vercel.com/o/${name}/1) | | <relative-time datetime="${at}">then</relative-time> |`;
    const body = [
      vercel([
        {
          name: "web",
          nextCommitStatus: "DEPLOYED",
          previewUrl: "web-git-x.vercel.app",
          inspectorUrl: "https://vercel.com/o/web/1",
        },
        {
          name: "docs",
          nextCommitStatus: "BUILDING",
          previewUrl: "docs-git-x.vercel.app",
          inspectorUrl: "https://vercel.com/o/docs/2",
        },
        {
          name: "api",
          nextCommitStatus: "FAILED",
          inspectorUrl: "https://vercel.com/o/api/3",
        },
        { name: "admin", nextCommitStatus: "SKIPPED", previewUrl: "" },
      ]),
      row("web", "2026-11-19T10:00:00.000Z"),
      row("docs", "2026-11-19T10:01:00Z"),
    ].join("\n");
    const { bots } = summarizeBots([post("vercel", body)], 0);
    expect(bots[0].projects).toEqual([
      {
        name: "web",
        status: "success",
        deploymentUrl: "https://web-git-x.vercel.app",
        logsUrl: "https://vercel.com/o/web/1/logs",
        at: "2026-11-19T10:00:00.000Z",
      },
      {
        name: "docs",
        status: "pending",
        deploymentUrl: "https://docs-git-x.vercel.app",
        logsUrl: "https://vercel.com/o/docs/2/logs",
        at: "2026-11-19T10:01:00Z",
      },
      {
        name: "api",
        status: "failure",
        logsUrl: "https://vercel.com/o/api/3/logs",
      },
    ]);
  });

  it("leaves a comment without the hidden data alone", () => {
    expect(summarizeBots([post("vercel", "Thanks for the PR!")], 0).bots).toEqual([]);
  });
});

describe("Supabase", () => {
  it("reads why the pull request was ignored", () => {
    expect(
      one([
        post(
          "supabase",
          "[supa]:abc\nThis pull request has been ignored for the connected project `abc` because there are no changes detected in `supabase` directory.",
        ),
      ]),
    ).toEqual({ status: "neutral", text: "Skipped: no changes to the supabase directory", links: [] });
    expect(
      one([
        post(
          "supabase",
          "[supa]:abc\nThis pull request has been ignored for the connected project `abc` due to reaching the limit of concurrent preview branches.",
        ),
      ]).status,
    ).toBe("warning");
  });

  const branch = (migrations: string) => `[supa]:xyz
**Updates to [Preview Branch (feature/x) ↗︎](https://supabase.com/dashboard/project/xyz)**

| Deployments | Status                      | Updated                   |
| ----------- | --------------------------- | ------------------------- |
| Database    | ✅ | Sun, 22 Nov 2026 04:00:24 UTC |
| APIs        | ✅      | Sun, 22 Nov 2026 04:00:24 UTC      |

| Tasks          | Status                       | Updated                    |
| -------------- | ---------------------------- | -------------------------- |
| Migrations     | ${migrations} | Sun, 22 Nov 2026 04:00:24 UTC |
| Seeding        | ✅   | Sun, 22 Nov 2026 04:00:25 UTC   |`;

  it("summarizes the preview branch's status tables", () => {
    const links = [{ label: "feature/x", url: "https://supabase.com/dashboard/project/xyz" }];
    expect(one([post("supabase", branch("✅"))])).toEqual({ status: "success", text: "Preview branch ready", links });
    expect(one([post("supabase", branch("⚠️"))])).toEqual({
      status: "warning",
      text: "Preview branch has warnings: Migrations",
      links,
    });
    expect(one([post("supabase", branch("❌"))])).toEqual({
      status: "failure",
      text: "Preview branch failed: Migrations",
      links,
    });
    expect(one([post("supabase", branch("⏳"))]).status).toBe("pending");
  });
});

describe("TesterArmy", () => {
  const MARKER = "<!-- ta:6ab618a3:exploration -->";
  const DASHBOARD = "https://tester.army/dashboard/92f5/projects/6ab6/results?run=0f72";
  const RECORDING = "https://tester.army/api/shared-runs/74zd/recording";
  const run = (verdict: string, rest: string) => `[TesterArmy](https://tester.army/) is running exploration tests on this Pull Request.

| Result | Dashboard | Duration | Commit | Updated (UTC) |
| --- | --- | --- | --- | --- |
| ${verdict} | [Open](${DASHBOARD}) | 48s | a839fb8 | Nov 12, 2026 4:41am |

${rest}

<details>
<summary><strong>Recording (1)</strong></summary>

[![Test Recording](https://tester.army/recording-poster.png)](${RECORDING})

</details>

${MARKER}`;
  const links = [
    { label: "Results", url: DASHBOARD },
    { label: "Recording", url: RECORDING },
  ];

  it("counts the steps of a passing run", () => {
    const body = run("✅", "### Summary\nAll 4 steps passed.\n\n### Planned Steps (4/4 completed)");
    expect(one([post("testerarmy", body)])).toEqual({ status: "success", text: "Passed all 4 steps", links });
  });

  it("names the step a failing run stopped at", () => {
    const body = run(
      "❌",
      "### Summary\nNavigation failed.\n\n### Planned Steps (2/4 completed)\n\n**Step 2: Navigate to /pipes**\n> 404",
    );
    expect(one([post("testerarmy", body)])).toEqual({
      status: "failure",
      text: "Failed at step 2 of 4: Navigate to /pipes",
      links,
    });
  });

  it("warns of runs blocked by the environment, and of an exhausted quota", () => {
    expect(one([post("testerarmy", run("🚧", "### 🚧 Blocked by environment\nNot a product failure."))])).toEqual({
      status: "warning",
      text: "Blocked by the environment",
      links,
    });
    const quota = `Your team has run out of test runs for this month (250/250).\n\n${MARKER}`;
    expect(one([post("testerarmy", quota)])).toEqual({
      status: "warning",
      text: "Skipped: out of test runs this month",
      links: [],
    });
  });

  it("gives the reason for skipping", () => {
    const body = `[TesterArmy](https://tester.army/) skipped tests on this Pull Request.

| Result | Dashboard | Commit | Updated (UTC) |
| --- | --- | --- | --- |
| ⏭️ Skipped | [Open](${DASHBOARD}) | 30ee309 | Nov 11, 2026 5:09pm |

### Why tests were skipped
The change to \`validation.yml\` does not affect the deployed web app.

${MARKER}`;
    expect(one([post("testerarmy", body)])).toEqual({
      status: "neutral",
      text: "Skipped: The change to validation.yml does not affect the deployed web app",
      links: [{ label: "Results", url: DASHBOARD }],
    });
  });

  it("treats a run without a verdict as in progress", () => {
    expect(one([post("testerarmy", run("⏳", ""))]).status).toBe("pending");
  });
});

describe("Codex", () => {
  const summary = (codeReview: object, securityReview: object = { status: null }) =>
    `<!-- codex-pull-request-review-summary -->\n<!-- codex-review-state:v1 ${JSON.stringify({
      code_review: { commit_sha: "665d4b0", ...codeReview },
      security_review: { commit_sha: null, has_any_findings: null, has_unresolved_findings: null, ...securityReview },
    })} -->\n\n<details>\n<summary><strong>Codex Review Summary</strong>: ✅ Completed</summary>`;
  const done = (any: boolean, unresolved: boolean) => ({
    status: "completed",
    has_any_findings: any,
    has_unresolved_findings: unresolved,
  });

  it("counts the open findings from the review state", () => {
    expect(one([post(CODEX_LOGIN, summary(done(true, true)))], 2)).toEqual({
      status: "warning",
      text: "Code review: 2 open findings",
      links: [],
    });
    const resolved = one([post(CODEX_LOGIN, summary(done(true, false)))]);
    expect(resolved.text).toBe("Code review: findings resolved");
    expect(resolved.status).toBe("neutral");
    const clean = one([post(CODEX_LOGIN, summary(done(false, false)))]);
    expect(clean.text).toBe("Code review: no major issues");
    expect(clean.status).toBe("success");
    const unknown = one([
      post(CODEX_LOGIN, summary({ status: "completed", has_any_findings: null, has_unresolved_findings: null })),
    ]);
    expect(unknown.text).toBe("Code review: completed");
    expect(unknown.status).toBe("neutral");
    expect(one([post(CODEX_LOGIN, summary({ status: "in_progress" }))]).status).toBe("pending");
  });

  it("adds the security review when there is one", () => {
    expect(one([post(CODEX_LOGIN, summary(done(false, false), done(true, true)))]).text).toBe(
      "Code review: no major issues · Security review: open findings",
    );
    const mixedResolved = one([post(CODEX_LOGIN, summary(done(false, false), done(true, false)))]);
    expect(mixedResolved.text).toBe("Code review: no major issues · Security review: findings resolved");
    expect(mixedResolved.status).toBe("neutral");
    expect(one([post(CODEX_LOGIN, summary(done(false, false), done(false, false)))]).status).toBe("success");
  });

  it("prefers the review state to receipts and keeps receipts in the timeline", () => {
    const receipt = "<!-- codex-review-receipt:v1 -->\n\nCodex Review: Didn't find any major issues. :rocket:";
    const statePost = post(CODEX_LOGIN, summary(done(true, true)), { at: "2026-11-20T00:00:00Z" });
    const receiptPost = post(CODEX_LOGIN, receipt, { at: "2026-11-21T00:00:00Z" });
    const { bots, handled } = summarizeBots([statePost, receiptPost], 1);
    expect(bots.map((b) => b.text)).toEqual(["Code review: 1 open finding"]);
    expect([...handled]).toEqual([statePost.id]);
  });

  const head = "35552481ce762d3b34231c029e77d1700e50cd6c";
  const cleanReceipt = post(
    CODEX_LOGIN,
    "<!-- codex-review-receipt:v1 -->\n\nCodex Review: Didn't find any major issues. Nice work!\n\n**Reviewed commit:** `35552481ce`",
    { at: "2026-12-12T01:00:32Z" },
  );
  const resolvedCode = { ...done(true, false), commit_sha: head };

  it("recognizes a clean re-review when the newer summary retains resolved findings", () => {
    const state = post(CODEX_LOGIN, summary(resolvedCode), { at: "2026-12-12T01:00:35Z" });
    const old = post(CODEX_LOGIN, "<!-- codex-review-receipt:v1 -->\n### 💡 Codex Review", {
      commitOid: "149c39e8a2",
    });
    const { bots, handled } = summarizeBots([state, cleanReceipt, old], 0);
    expect(bots[0]).toMatchObject({
      id: state.id,
      status: "success",
      text: "Code review: no major issues",
      reviewedOids: [head],
    });
    expect(botReviewStatus(bots[0], head)).toBe("success");
    expect(botReviewStatus(bots[0], "149c39e8a2")).toBe("neutral");
    expect([...handled]).toEqual([state.id]);
    expect(botReviewStatus(summarizeBots([cleanReceipt], 0).bots[0], head)).toBe("success");
  });

  it("only uses a matching clean receipt for completed code reviews without open findings", () => {
    const status = (code: object, security?: object, open = 0) =>
      one([cleanReceipt, post(CODEX_LOGIN, summary(code, security))], open).status;
    expect(status(done(true, false))).toBe("neutral");
    expect(status(resolvedCode, undefined, 1)).toBe("neutral");
    expect(one([cleanReceipt], 1).status).toBe("warning");
    const noSha = { ...cleanReceipt, body: cleanReceipt.body.split("**Reviewed commit:**")[0] };
    expect(one([noSha, post(CODEX_LOGIN, summary(resolvedCode))]).status).toBe("neutral");
    expect(status({ ...resolvedCode, has_unresolved_findings: true })).toBe("warning");
    expect(status({ ...resolvedCode, status: "in_progress" })).toBe("pending");
    expect(status({ ...resolvedCode, status: "failed" })).toBe("failure");
    expect(status(resolvedCode, resolvedCode)).toBe("neutral");
    expect(status(resolvedCode, { status: "in_progress" })).toBe("pending");
    const newer = post(CODEX_LOGIN, "<!-- codex-review-receipt:v1 -->\n### 💡 Codex Review", {
      commitOid: head,
      at: "2026-12-12T01:01:00Z",
    });
    expect(one([newer, cleanReceipt, post(CODEX_LOGIN, summary(resolvedCode))]).status).toBe("neutral");
  });

  it("reads receipts on their own, latest first, without hiding them", () => {
    const clean = "<!-- codex-review-receipt:v1 -->\n\nCodex Review: Didn't find any major issues. Delightful!";
    const suggestions = "<!-- codex-review-receipt:v1 -->\n\n### 💡 Codex Review\n\nHere are some automated review suggestions for this pull request.";
    const result = summarizeBots(
      [
        post(CODEX_LOGIN, suggestions, { at: "2026-11-20T00:00:00Z" }),
        post(CODEX_LOGIN, clean, { at: "2026-11-21T00:00:00Z" }),
      ],
      0,
    );
    expect(result.bots.map((b) => b.text)).toEqual(["Code review: no major issues"]);
    expect(result.bots.map((b) => b.status)).toEqual(["success"]);
    expect(result.handled.size).toBe(0);
    expect(one([post(CODEX_LOGIN, suggestions)], 3).text).toBe("Code review: 3 open findings");
    const resolvedReceipt = one([post(CODEX_LOGIN, suggestions)], 0);
    expect(resolvedReceipt.text).toBe("Code review: findings resolved");
    expect(resolvedReceipt.status).toBe("neutral");
  });

  it("records reviewed commit SHAs from review state and review receipts", () => {
    const stateResult = summarizeBots([post(CODEX_LOGIN, summary(done(false, false)))], 0);
    expect(stateResult.bots[0]?.reviewedOids).toEqual(["665d4b0"]);

    const bothResult = summarizeBots(
      [post(CODEX_LOGIN, summary(done(false, false), { ...done(false, false), commit_sha: "999eeee" }))],
      0,
    );
    expect(bothResult.bots[0]?.reviewedOids).toEqual(["665d4b0", "999eeee"]);

    const receiptResult = summarizeBots(
      [
        post(
          CODEX_LOGIN,
          "<!-- codex-review-receipt:v1 -->\n\nCodex Review: Didn't find any major issues. :rocket:",
          { commitOid: "abcdef1234567890" },
        ),
      ],
      0,
    );
    expect(receiptResult.bots[0]?.reviewedOids).toEqual(["abcdef1234567890"]);
  });

  it("leaves Codex's other comments, such as task replies, in the timeline", () => {
    expect(summarizeBots([post(CODEX_LOGIN, "I've updated the PR to address the feedback.")], 0).handled.size).toBe(0);
  });
});

it("lists services in a fixed order and ignores people", () => {
  const vercelPost = post("vercel", vercel([{ name: "web", nextCommitStatus: "DEPLOYED" }]));
  const { bots, handled } = summarizeBots(
    [
      post(CODEX_LOGIN, "<!-- codex-review-receipt:v1 -->\nCodex Review: Didn't find any major issues."),
      post("someone", "[vc]: #x:e30=\nlooks good"),
      vercelPost,
    ],
    0,
  );
  expect(bots.map((b) => b.name)).toEqual(["Vercel", "Codex"]);
  expect([...handled]).toEqual([vercelPost.id]);
});

it("maps known bot logins to friendly display names", () => {
  expect(botDisplayName(CODEX_LOGIN)).toBe("Codex");
  expect(botDisplayName(GREPTILE_LOGIN)).toBe("Greptile");
  expect(botDisplayName("vercel")).toBe("Vercel");
  expect(botDisplayName("someone")).toBeNull();
});

describe("Greptile", () => {
  const greptileSummary = (score: number, sha = "3ebe815041b2b9b9b4dffed1a590ecd17cecf653") => `<!-- greptile_summary -->

<h2>Confidence Score: ${score}/5<a href="https://app.greptile.com/-/switch-tenant?tenant=regbase&amp;next=%2Fregbase%2Fregbase-research%2Fpull%2F1682"><picture><img alt="View in Greptile" src="https://example.com/badge.svg"></picture></a></h2>

**[Low impact]** This PR appears safe to merge.

<!-- greptile_confidence_score:${score} -->

<sub>Reviews (1) · Last reviewed commit: ["Remove unused dep"](https://github.com/regbase/regbase-research/commit/${sha}) · [Reviewed by Greptile v5](https://www.greptile.com/)</sub>`;

  it("reads confidence score, thumbs up, commit sha, and Greptile link", () => {
    const comment = post(GREPTILE_LOGIN, greptileSummary(5));
    const { bots, handled } = summarizeBots([comment], 0, {
      openGreptileFindings: 0,
      greptileApproved: false,
      greptileThumbsUp: true,
    });
    expect(bots).toHaveLength(1);
    expect(bots[0]).toMatchObject({
      name: "Greptile",
      status: "neutral",
      text: "👍 5/5 Confidence",
      reviewedOids: ["3ebe815041b2b9b9b4dffed1a590ecd17cecf653"],
      links: [
        {
          label: "View in Greptile",
          url: "https://app.greptile.com/-/switch-tenant?tenant=regbase&next=%2Fregbase%2Fregbase-research%2Fpull%2F1682",
        },
      ],
    });
    expect([...handled]).toEqual([]);

    const approved = summarizeBots([comment], 0, {
      openGreptileFindings: 0,
      greptileApproved: true,
      greptileThumbsUp: true,
    });
    expect(approved.bots[0]).toMatchObject({
      status: "success",
      text: "5/5 Confidence",
    });
  });

  it("warns on open findings or lower confidence scores", () => {
    const withFinding = summarizeBots([post(GREPTILE_LOGIN, greptileSummary(4))], 0, {
      openGreptileFindings: 1,
      greptileThumbsUp: true,
    });
    expect(withFinding.bots[0]).toMatchObject({
      status: "warning",
      text: "4/5 Confidence · 1 open finding",
    });

    const lowScore = summarizeBots([post(GREPTILE_LOGIN, greptileSummary(3))], 0, {
      openGreptileFindings: 0,
      greptileThumbsUp: false,
    });
    expect(lowScore.bots[0]).toMatchObject({
      status: "warning",
      text: "3/5 Confidence",
    });
  });

  it("synthesizes a Greptile reviewer entry when only the 👍 reaction exists", () => {
    const { bots } = summarizeBots([], 0, { openGreptileFindings: 0, greptileThumbsUp: true });
    expect(bots).toHaveLength(1);
    expect(bots[0]).toMatchObject({
      name: "Greptile",
      status: "neutral",
      text: "👍",
    });
  });
});
