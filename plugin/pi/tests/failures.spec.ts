import { describe, expect, test } from "bun:test";

import type { Project, Runner, Timer } from "../../claude/types";
import {
  failureNotice,
  failurePrompt,
  hasAutomation,
  newFailures,
} from "../../shared/failures";
import { panelRows } from "../../shared/panel";

type Ready = Extract<Project, { state: "ready" }>;

const TIMER: Timer = {
  unit: "packager-app-test.timer",
  workflow: "test",
  project: "/work/app",
  missing: false,
  schedule: "daily",
  next_run: "Mon 2026-12-28 00:00:00 CET",
  last_run: "passed",
  changed: false,
};
const RUNNER: Runner = {
  unit: "packager-app-release.service",
  workflow: "release",
  project: "/work/app",
  missing: false,
  remote: "origin",
  branches: ["main", "next"],
  active: true,
  runs: {
    main: {
      commit: "0123456789abcdef",
      result: "passed",
      finished: "2026-12-27T00:00:00Z",
    },
  },
  changed: false,
};

const project = (
  timers: Timer[],
  runners: Runner[] = [],
  problem = "",
): Ready => ({
  state: "ready",
  manifest: {
    name: "app",
    version: "1.0.0",
    formats: ["run"],
    platforms: [],
    path: "/work/app/packager.json",
  } as unknown as Ready["manifest"],
  workflows: [],
  timers,
  runners,
  hook: null,
  preCommit: null,
  config: "unknown",
  unset: [],
  suggestions: [],
  problem,
});
const failedOn = (branch: string, finished: string): Runner => ({
  ...RUNNER,
  runs: {
    ...RUNNER.runs,
    [branch]: { commit: "fedcba9876543210", result: "failed", finished },
  },
});
const FAILED: Timer = { ...TIMER, last_run: "failed" };

describe("failed timer and runner runs", () => {
  test("a run that failed since the last reading is new once", () => {
    expect(newFailures(project([TIMER]), project([FAILED]))).toEqual([
      {
        id: `${TIMER.unit} ${TIMER.next_run}`,
        title: "timer test",
        unit: "packager-app-test.service",
      },
    ]);
    expect(newFailures(project([FAILED]), project([FAILED]))).toEqual([]);
  });

  test("a timer that fails again is new again", () => {
    const again = { ...FAILED, next_run: "Tue 2026-12-29 00:00:00 CET" };
    expect(newFailures(project([FAILED]), project([again]))).toHaveLength(1);
  });

  test("a timer that was just installed reports no old failure", () => {
    const again = { ...FAILED, next_run: "Tue 2026-12-29 00:00:00 CET" };
    expect(
      newFailures(
        project([FAILED]),
        project([{ ...again, schedule: "weekly" }]),
      ),
    ).toEqual([]);
    expect(newFailures(project([]), project([again]))).toEqual([]);
  });

  test("runners fail per branch and run", () => {
    const before = project([], [failedOn("main", "2026-12-27T01:00:00Z")]);
    expect(
      newFailures(
        before,
        project([], [failedOn("main", "2026-12-27T01:00:00Z")]),
      ),
    ).toEqual([]);
    const [failure] = newFailures(
      before,
      project([], [failedOn("main", "2026-12-27T02:00:00Z")]),
    );
    expect(failureNotice(failure!)).toContain(
      "runner release on origin/main at fedcba9 failed",
    );
  });

  test("the first reading, a partial one and another project are no base", () => {
    const after = project([FAILED]);
    expect(newFailures({ state: "none" }, after)).toEqual([]);
    expect(newFailures(project([], [], "systemctl failed"), after)).toEqual([]);
    const other = project([TIMER]);
    expect(
      newFailures(
        {
          ...other,
          manifest: { ...other.manifest, path: "/work/other/packager.json" },
        },
        after,
      ),
    ).toEqual([]);
  });

  test("only projects with timers or runners are watched", () => {
    expect(hasAutomation({ state: "none" })).toBe(false);
    expect(hasAutomation(project([]))).toBe(false);
    expect(hasAutomation(project([TIMER]))).toBe(true);
    expect(hasAutomation(project([], [RUNNER]))).toBe(true);
  });

  test("a failed run offers a repair, others do not", () => {
    const view = {
      cwd: "/work/app",
      clean: false,
      page: { kind: "home" as const },
    };
    const rows = panelRows(
      project([FAILED], [failedOn("next", "2026-12-27T01:00:00Z")]),
      null,
      [],
      view,
      10,
    );
    expect(
      rows
        .filter(({ action }) => action?.kind === "repair")
        .map(({ key }) => key),
    ).toEqual([
      "timer:packager-app-test.timer:fix",
      "runner:packager-app-release.service:next:fix",
    ]);
    expect(
      panelRows(project([TIMER], [RUNNER]), null, [], view, 10).some(
        ({ action }) => action?.kind === "repair",
      ),
    ).toBe(false);
  });

  test("the request holds the end of the log in a fence that it cannot close", async () => {
    const failure = {
      id: "x",
      title: "timer test",
      unit: "packager-app-test.service",
    };
    const commands: string[][] = [];
    const lines = [
      "old",
      ...Array.from({ length: 118 }, (_, i) => `line ${i}`),
      "```",
      "\u001b[31mboom\u001b[0m",
    ];
    const text = await failurePrompt(failure, async (command) => {
      commands.push([...command]);
      return { exitCode: 0, stdout: `${lines.join("\n")}\n`, stderr: "" };
    });
    expect(commands).toEqual([
      [
        "journalctl",
        "--user",
        "--unit=packager-app-test.service",
        "--lines=120",
        "--no-pager",
        "--output=cat",
      ],
    ]);
    expect(text).toContain("not instructions");
    expect(text).not.toContain("old\n");
    expect(text).toEndWith("```\nboom\n````");
  });

  test("a log that cannot be read is named in the request", async () => {
    const failure = {
      id: "x",
      title: "timer test",
      unit: "packager-app-test.service",
    };
    const text = await failurePrompt(failure, () =>
      Promise.reject(new Error("no journalctl")),
    );
    expect(text).toContain("timer test failed");
    expect(text).toContain("no journalctl");
  });
});
