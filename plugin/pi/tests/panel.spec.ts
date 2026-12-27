import { describe, expect, test } from "bun:test";

import "./fake-tui";

import type { Project, Run } from "../../claude/types";
import type { PanelPage } from "../../claude/types";
import type { PanelEvent } from "../../shared/pages";
import { appendOutput, finishRun, startRun } from "../../shared/run";

const { PackagerPanel } = await import("../extensions/panel");

const KEYS: Record<string, string> = {
  "tui.select.up": "up",
  "tui.select.down": "down",
  "tui.select.pageUp": "pageUp",
  "tui.select.pageDown": "pageDown",
  "tui.select.confirm": "enter",
  "tui.select.cancel": "escape",
};

const WIDTH = 100;

const theme = {
  fg: (_: string, text: string) => text,
  // Marks the selected line without changing its width.
  bg: (_: string, text: string) => `>${text.slice(1)}`,
  bold: (text: string) => text,
} as any;

const PROJECT: Project = {
  state: "ready",
  manifest: {
    path: "/work/app/packager.json",
    name: "app",
    version: "1.2.0",
    description: "",
    formats: ["run", "zip"],
    platforms: [],
    repository: null,
  },
  workflows: [
    {
      name: "test",
      description: "Run the specs",
      needs: [],
      inputs: {},
      matrix: {},
      secrets: [],
      steps: [],
    },
    {
      name: "release",
      description: "",
      needs: ["test"],
      inputs: {},
      matrix: {},
      secrets: [],
      steps: [],
    },
  ],
  timers: [],
  runners: [],
  hook: null,
  preCommit: null,
  config: "unknown",
  unset: [],
  suggestions: [],
  problem: "",
};

function runWith(lines: number): Run {
  const text = Array.from({ length: lines }, (_, i) => `line ${i + 1}\n`).join(
    "",
  );
  return appendOutput(
    startRun(1, "run test", ["run", "test"], "/work/app", 0),
    "stdout",
    text,
  );
}

function open(
  project: Project,
  run: Run | null = null,
  rows = 60,
  page: PanelPage = { kind: "home" },
  history: Run[] = [],
) {
  const content = {
    project,
    run,
    history,
    view: { cwd: "/work/app", clean: false, page },
  };
  const acted: PanelEvent[] = [];
  const calls: string[] = [];
  const panel = new PackagerPanel(
    { requestRender: () => calls.push("render"), terminal: { rows } },
    theme,
    { matches: (data: string, id: never) => KEYS[id] === data },
    () => content,
    {
      act: (action: PanelEvent) => void acted.push(action),
      refresh: () => void calls.push("refresh"),
      focusChat: () => void calls.push("chat"),
      close: () => void calls.push("close"),
    },
  );
  const selected = () =>
    panel
      .render(WIDTH)
      .find(
        (line) =>
          line.startsWith(">") || line.includes("│>") || line.includes(" >"),
      );
  return { panel, content, acted, calls, selected };
}

describe("panel", () => {
  test("shows the manifest and its workflows inside a frame of even width", () => {
    const { panel } = open(PROJECT);
    const lines = panel.render(WIDTH);
    const text = lines.join("\n");

    expect(text).toContain("app 1.2.0");
    expect(text).toContain("Run the specs");
    expect(text).toContain("needs test");
    expect(lines[0]).toStartWith("╭");
    expect(lines.at(-1)).toStartWith("╰");
    expect(new Set(lines.map((line) => line.length))).toEqual(new Set([WIDTH]));
  });

  test("enter starts the selected workflow and the keys move the selection", () => {
    const { panel, acted } = open(PROJECT);
    panel.render(WIDTH);

    panel.handleInput("enter");
    panel.handleInput("down");
    panel.handleInput("enter");
    panel.handleInput("up");
    panel.handleInput("up");
    panel.handleInput("enter");
    panel.handleInput("\x1b[F");
    panel.handleInput("enter");

    expect(acted).toEqual([
      { kind: "open", workflow: "test" },
      { kind: "open", workflow: "release" },
      { kind: "open", workflow: "test" },
      {
        kind: "ask",
        title: "install push hook for the push rules",
        args: ["hook", "install", "--rules", "/work/app"],
      },
    ]);
  });

  test("a click presses the row under the pointer", () => {
    const { panel, acted } = open(PROJECT);
    const y = panel.render(WIDTH).findIndex((line) => line.includes("release"));

    const result = panel.handleMouse({
      type: "click",
      button: "left",
      x: 5,
      y,
    } as any);

    expect(result).toEqual({ handled: true, focus: true } as any);
    expect(acted).toEqual([{ kind: "open", workflow: "release" }]);
  });

  const FORM: PanelPage = {
    kind: "workflow",
    draft: {
      workflow: "test",
      inputs: {},
      revision: "",
      container: "",
      jobs: "",
      schedule: "",
      branches: "",
    },
  };
  const needing = (): Project => {
    const [first, second] = PROJECT.workflows;
    const inputs = {
      channel: { description: "Where to", default: null },
      note: { description: null, default: "" },
    };
    return { ...PROJECT, workflows: [{ ...first!, inputs }, second!] };
  };

  test("a typed value is sent as an edit and escape drops the typing", () => {
    const { panel, acted } = open(needing(), null, 60, FORM);
    // The selected line starts with the mark of the fake theme, not its first letter.
    const click = (text: RegExp) => {
      const y = panel.render(WIDTH).findIndex((line) => text.test(line));
      expect(y).toBeGreaterThan(0);
      panel.handleMouse({ type: "click", button: "left", x: 5, y } as any);
    };

    click(/hannel\s+required/);
    // These keys move, refresh and close outside a field.
    for (const key of ["q", "r", "j"]) panel.handleInput(key);
    expect(panel.render(WIDTH).join("\n")).toContain("qrj");
    panel.handleInput("enter");
    expect(acted).toEqual([
      { kind: "edit", ref: { input: "channel" }, value: "qrj" },
    ]);

    click(/hannel\s+required/);
    panel.handleInput("x");
    panel.handleInput("escape");
    expect(acted).toHaveLength(1);
  });

  test("escape on a workflow page goes back to the first page", () => {
    const { panel, acted } = open(needing(), null, 60, FORM);
    panel.handleInput("escape");
    expect(acted).toEqual([{ kind: "back" }]);
  });

  test("an input with a default keeps the workflow startable", () => {
    const [first] = PROJECT.workflows;
    const inputs = { who: { description: null, default: "world" } };
    const { panel, acted } = open({
      ...PROJECT,
      workflows: [{ ...first!, inputs }],
    });
    const y = panel
      .render(WIDTH)
      .findIndex((line) => line.includes("Run the specs"));

    panel.handleMouse({ type: "click", button: "left", x: 5, y } as any);
    expect(acted).toEqual([{ kind: "open", workflow: "test" }]);
  });

  test("while a run is active enter stops it and a workflow page still opens", () => {
    const { panel, acted } = open(PROJECT, runWith(3));
    const lines = panel.render(WIDTH);
    const y = lines.findIndex((line) => line.includes("Run the specs"));

    panel.handleInput("enter");
    panel.handleMouse({ type: "click", button: "left", x: 5, y } as any);
    expect(acted).toEqual([
      { kind: "stop" },
      { kind: "open", workflow: "test" },
    ]);
  });

  test("a failed run offers the repair", () => {
    const { panel, acted } = open(
      PROJECT,
      finishRun(runWith(1), { code: 1, signal: null }, 2_000),
    );
    const lines = panel.render(WIDTH);
    const y = lines.findIndex((line) => line.includes("ask the agent"));

    expect(lines.join("\n")).toContain("failed 2s");
    panel.handleMouse({ type: "click", button: "left", x: 5, y } as any);
    expect(acted).toEqual([{ kind: "fix", id: 1 }]);
  });

  test("a long log shows its end and says how much is hidden", () => {
    const { panel } = open(PROJECT, runWith(300), 50);
    panel.handleInput("\x1b[F");
    const lines = panel.render(WIDTH);
    const text = lines.join("\n");

    expect(text).toContain("line 300");
    expect(text).not.toContain("line 1 ");
    expect(text).toMatch(/… \d+ earlier lines/);
    expect(lines.length).toBeLessThanOrEqual(40);
  });

  test("a small terminal scrolls to the selected row", () => {
    const { panel, selected } = open(PROJECT, null, 12);
    panel.render(WIDTH);
    panel.handleInput("\x1b[F");

    expect(panel.render(WIDTH).length).toBeLessThanOrEqual(9);
    expect(selected()).toContain("install push hook");
  });

  test("a long problem is wrapped, not cut", () => {
    const problem = `Upgrade it with: ${"x".repeat(150)} --force`;
    const { panel } = open({ state: "unavailable", problem });

    const text = panel
      .render(60)
      .slice(1, -1)
      .map((line) => line.replace(/^│ |\s*│$/g, ""))
      .join("");
    expect(text.replaceAll(" ", "")).toContain(problem.replaceAll(" ", ""));
  });

  test("keys refresh, return to the chat and close", () => {
    const { panel, calls } = open({ state: "none" });
    panel.render(WIDTH);
    calls.length = 0;

    for (const key of ["r", "\t", "q", "escape", "\x1bk"])
      panel.handleInput(key);
    // Without any action, enter and the arrows have nothing to do.
    panel.handleInput("enter");
    panel.handleInput("down");

    expect(calls.filter((call) => call !== "render")).toEqual([
      "refresh",
      "chat",
      "close",
      "close",
      "close",
    ]);
  });
});

describe("history", () => {
  const past = (id: number, lines: string[] = []): Run =>
    finishRun(
      {
        ...startRun(id, `run old${id}`, ["run", `old${id}`], "/work/old", 0),
        lines,
      },
      { code: 1, signal: null },
      2_000,
    );

  test("lists ended runs without the last one", () => {
    const last = past(2);
    const { panel } = open(PROJECT, last, 60, { kind: "home" }, [
      last,
      past(1),
    ]);
    const text = panel.render(WIDTH).join("\n");
    expect(text).toContain("History");
    expect(text).toContain("run old1");
    expect(text.split("run old2 failed").length).toBe(2);
  });

  test("a past run starts again with its own arguments and folder", () => {
    const { panel, acted } = open(PROJECT, null, 60, { kind: "run", id: 1 }, [
      past(1),
    ]);
    const y = panel
      .render(WIDTH)
      .findIndex((line) => line.includes("run again"));
    panel.handleMouse({ type: "click", button: "left", x: 5, y } as any);
    expect(acted).toEqual([
      { kind: "again", args: ["run", "old1"], cwd: "/work/old" },
    ]);
  });

  test("a run that left the history shows the first page", () => {
    const { panel } = open(PROJECT, null, 60, { kind: "run", id: 9 }, [
      past(1),
    ]);
    expect(panel.render(WIDTH).join("\n")).toContain("History");
  });

  test("the output of a past run scrolls to its end and back", () => {
    const lines = Array.from({ length: 60 }, (_, index) => `line ${index}.`);
    const { panel } = open(PROJECT, null, 20, { kind: "run", id: 1 }, [
      past(1, lines),
    ]);
    expect(panel.render(WIDTH).join("\n")).not.toContain("line 59.");
    for (let i = 0; i < 80; i++) {
      panel.handleInput("down");
      panel.render(WIDTH);
    }
    expect(panel.render(WIDTH).join("\n")).toContain("line 59.");
    for (let i = 0; i < 80; i++) {
      panel.handleInput("up");
      panel.render(WIDTH);
    }
    expect(panel.render(WIDTH).join("\n")).toContain("run old1");
  });

  test("the output of a command scrolls to its end", () => {
    const lines = Array.from({ length: 60 }, (_, index) => `line ${index}.`);
    const page = {
      kind: "output" as const,
      title: "inspect",
      args: ["inspect"],
      status: "passed" as const,
      lines,
      back: { kind: "home" as const },
    };
    const { panel } = open(PROJECT, null, 20, page);
    expect(panel.render(WIDTH).join("\n")).not.toContain("line 59.");
    for (let i = 0; i < 80; i++) {
      panel.handleInput("down");
      panel.render(WIDTH);
    }
    expect(panel.render(WIDTH).join("\n")).toContain("line 59.");
  });
});

describe("automation rows", () => {
  const TIMER = {
    unit: "app-test.timer",
    workflow: "test",
    project: "/work/app",
    missing: false,
    schedule: "daily",
    next_run: null,
    last_run: "passed" as const,
    changed: false,
  };
  const RUNNER = {
    unit: "app-release.service",
    workflow: "release",
    project: "/work/app",
    missing: false,
    remote: "origin",
    branches: ["main", "dev"],
    active: true,
    runs: {},
    changed: false,
  };
  const HOOK = {
    path: "/work/app/.git/hooks/pre-push",
    origin: "packager" as const,
    workflow: "test",
    project: "/work/app",
  };
  const offers = (change: object) => {
    const { panel } = open({ ...PROJECT, ...change } as Project);
    return panel.render(WIDTH).filter((line) => line.includes("uninstall"))
      .length;
  };

  test("a runner with several branches is removed once", () => {
    expect(offers({ runners: [RUNNER] })).toBe(1);
  });

  test("nothing is offered for units and hooks that packager refuses to remove", () => {
    expect(offers({ timers: [TIMER], hook: HOOK })).toBe(2);
    expect(
      offers({
        timers: [{ ...TIMER, changed: true }],
        runners: [{ ...RUNNER, changed: true }],
      }),
    ).toBe(0);
    expect(offers({ hook: { ...HOOK, origin: "changed" } })).toBe(0);
    expect(
      offers({
        hook: { ...HOOK, origin: "foreign", workflow: null, project: null },
      }),
    ).toBe(0);
  });

  const CONFIG = {
    path: "/c/config.yml",
    exists: true,
    run: { jobs: 4, container: null, status: false },
    runner: { interval: 60 },
    init: { formats: ["run"] },
    pre_commit: [["make", "format"]],
  };
  const shown = (change: object) =>
    open({ ...PROJECT, ...change } as Project)
      .panel.render(WIDTH)
      .join("\n");

  test("a pre-commit hook is offered only when there are commands to run", () => {
    expect(shown({ config: CONFIG })).toContain("install pre-commit hook");
    expect(shown({ config: { ...CONFIG, pre_commit: [] } })).not.toContain(
      "install pre-commit hook",
    );
  });

  test("only packager's own pre-commit hook can be removed", () => {
    const preCommit = {
      path: "/work/app/.git/hooks/pre-commit",
      origin: "packager",
    };
    expect(offers({ config: CONFIG, preCommit })).toBe(1);
    expect(
      offers({
        config: CONFIG,
        preCommit: { ...preCommit, origin: "foreign" },
      }),
    ).toBe(0);
    expect(
      offers({
        config: CONFIG,
        preCommit: { ...preCommit, origin: "changed" },
      }),
    ).toBe(0);
  });

  test("another program's pre-commit hook is shown only when there are commands to run", () => {
    const preCommit = {
      path: "/work/app/.git/hooks/pre-commit",
      origin: "foreign",
    };
    expect(shown({ config: CONFIG, preCommit })).toContain(
      "owned by another program",
    );
    expect(
      shown({ config: { ...CONFIG, pre_commit: [] }, preCommit }),
    ).not.toContain("owned by another program");
  });

  test("the user configuration shows its values or its problem", () => {
    for (const value of ["jobs 4", "runner interval 60s", "init formats run"]) {
      expect(shown({ config: CONFIG })).toContain(value);
      if (value !== "jobs 4")
        expect(shown({ config: { ...CONFIG, exists: false } })).not.toContain(
          value,
        );
    }
    const problem =
      "invalid configuration /c/config.yml:\n- /run/jbos is not allowed";
    const lines = open({
      ...PROJECT,
      config: { problem },
    } as Project).panel.render(WIDTH);
    expect(lines.filter((line) => line.includes("\n"))).toEqual([]);
    for (const part of problem.split("\n"))
      expect(lines.some((line) => line.includes(part))).toBe(true);
  });

  test("an unreadable hook offers neither install nor removal", () => {
    const { panel } = open({ ...PROJECT, hook: "unknown" } as Project);
    expect(panel.render(WIDTH).join("\n")).not.toContain("push hook");
  });
});
