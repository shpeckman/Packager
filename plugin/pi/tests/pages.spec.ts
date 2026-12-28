import { describe, expect, test } from "bun:test";
import type {
  PanelPage,
  PanelView,
  Project,
  Workflow,
} from "../../claude/types";
import {
  confirmRows,
  type PanelEvent,
  pageOf,
  reduce,
  releaseRows,
  workflowRows,
} from "../../shared/pages";
import type { Choice } from "../../shared/rows";

type Ready = Extract<Project, { state: "ready" }>;

const workflow = (name: string, more: Partial<Workflow> = {}): Workflow =>
  ({
    name,
    description: "",
    needs: [],
    matrix: {},
    secrets: [],
    inputs: {},
    ...more,
  }) as Workflow;

const PROJECT = {
  state: "ready",
  manifest: { path: "/work/app/packager.json" },
  workflows: [
    workflow("publish", {
      inputs: { channel: { description: "Where to", default: null } },
      secrets: ["TOKEN"],
    }),
    workflow("ship", {
      needs: ["publish"],
      inputs: { note: { description: null, default: "none" } },
      matrix: { arch: ["x64", "arm64"] },
    }),
  ],
  unset: ["TOKEN"],
  suggestions: [],
} as unknown as Ready;

const HOME: PanelView = { cwd: "/w", clean: false, page: { kind: "home" } };

/** Applies *events* one after another and returns the last step. */
function play(events: PanelEvent[], view = HOME, project = PROJECT) {
  let step: ReturnType<typeof reduce> = { view };
  for (const event of events) step = reduce(step.view, event, project);
  return step;
}

const OPEN: PanelEvent = { kind: "open", workflow: "ship" };
const input = (name: string, value: string): PanelEvent => ({
  kind: "edit",
  ref: { input: name },
  value,
});
const option = (
  name: "revision" | "container" | "jobs" | "schedule" | "branches",
  value: string,
): PanelEvent => ({ kind: "edit", ref: { option: name }, value });
const argsOf = (events: PanelEvent[]) => {
  const { effect } = play([
    OPEN,
    input("channel", "beta"),
    ...events,
    { kind: "start" },
  ]);
  return effect?.kind === "run" ? effect.args : undefined;
};
const RUN = ["run", "ship", "/w", "--input", "channel=beta"];

test("a start without a required value of the plan is a problem", () => {
  const { view, effect, problem } = play([OPEN, { kind: "start" }]);
  expect(effect).toBeUndefined();
  expect(problem).toContain("channel");
  expect(view.page.kind).toBe("workflow");
});

test("a start runs with the given values and returns to the first page", () => {
  const { view, effect } = play([
    OPEN,
    input("channel", "beta"),
    { kind: "start" },
  ]);
  expect(effect).toEqual({ kind: "run", args: RUN });
  expect(view.page).toEqual({ kind: "home" });
});

test("an emptied value is empty, an untouched one is not given", () => {
  expect(argsOf([input("note", "")])).toEqual(RUN);
  expect(argsOf([input("note", "x"), input("note", "")])).toContain("note=");
  expect(
    argsOf([input("note", "x"), { kind: "unset", input: "note" }]),
  ).toEqual(RUN);
});

test("a revision replaces the clean checkout", () => {
  expect(argsOf([{ kind: "clean" }])).toContain("--clean");
  const args = argsOf([{ kind: "clean" }, option("revision", " v1 ")]);
  expect(args).toContain("v1");
  expect(args).not.toContain("--clean");
});

test("a job count that is no number is a problem", () => {
  const { effect, problem } = play([
    OPEN,
    input("channel", "beta"),
    option("jobs", "many"),
    { kind: "start" },
  ]);
  expect(effect).toBeUndefined();
  expect(problem).toBeTruthy();
});

test("a dry run shows its output and back keeps the values", () => {
  const started = play([OPEN, input("channel", "beta"), { kind: "dry-run" }]);
  expect(started.effect).toEqual({
    kind: "print",
    args: [...RUN, "--dry-run"],
  });

  const printed: PanelEvent = {
    kind: "printed",
    args: [...RUN, "--dry-run"],
    ok: true,
    text: "one\ntwo\n",
  };
  const shown = play([printed], started.view);
  expect(shown.view.page).toMatchObject({
    status: "passed",
    lines: ["one", "two"],
  });
  expect(play([{ kind: "back" }], shown.view).view.page).toMatchObject({
    kind: "workflow",
    draft: { inputs: { channel: "beta" } },
  });

  // Output that arrives after the user left changes nothing.
  const left = play([{ kind: "back" }], started.view).view;
  expect(play([printed], left).view).toEqual(left);
});

test("the page shows secrets, matrix and the needed workflows", () => {
  const draft = {
    workflow: "ship",
    inputs: { channel: "beta" },
    revision: "",
    container: "",
    jobs: "",
    schedule: "",
    branches: "",
  };
  const text = (isBusy: boolean) =>
    workflowRows(PROJECT, draft, false, isBusy)
      .map((row) => row.spans.map((each) => each.text).join(""))
      .join("\n");
  expect(text(false)).toContain("also runs publish");
  expect(text(false)).toContain(
    "TOKEN  not set  store with: packager secret set TOKEN",
  );
  expect(text(false)).toContain("arch  x64, arm64");
  expect(
    workflowRows(PROJECT, draft, false, true).find(
      (row) => row.key === "form:start",
    )?.action,
  ).toBeUndefined();
});

test("the page of a workflow that is gone is the first page", () => {
  const page: PanelPage = {
    kind: "workflow",
    draft: {
      workflow: "old",
      inputs: {},
      revision: "",
      container: "",
      jobs: "",
      schedule: "",
      branches: "",
    },
  };
  expect(pageOf(page, PROJECT)).toEqual({ kind: "home" });
});

const PACKAGED = {
  ...PROJECT,
  manifest: {
    name: "app",
    version: "1.0.0",
    description: "",
    path: "/work/app/packager.json",
    formats: ["run", "zip"],
    platforms: ["linux-x64", "linux-arm64"],
    repository: null,
  },
} as unknown as Ready;

const packaged = (events: PanelEvent[], view = HOME) =>
  play(events, view, PACKAGED);
const toggle = (
  kind: "format" | "platform" | "artifact" | "check",
  name: string,
) => ({ kind: "toggle", choice: { kind, name } }) as PanelEvent;

describe("build page", () => {
  const build = (...events: PanelEvent[]) =>
    packaged([{ kind: "open-build" }, ...events, { kind: "build" }]);
  const argsAfter = (...events: PanelEvent[]) => {
    const { effect } = build(...events);
    return effect?.kind === "run" ? effect.args : undefined;
  };

  test("everything chosen is a plain build", () => {
    expect(argsAfter()).toEqual(["build", "/w"]);
    expect(argsAfter(toggle("format", "run"), toggle("format", "run"))).toEqual(
      ["build", "/w"],
    );
    expect(build().view.page).toEqual({ kind: "home" });
  });

  test("a part of the formats and platforms is passed on", () => {
    const args = argsAfter(
      toggle("format", "zip"),
      toggle("platform", "linux-x64"),
      toggle("check", "verify"),
      toggle("check", "reproducible"),
    )!;
    const text = args.join(" ");
    expect(text).toMatch(/--format[ =]run\b/);
    expect(text).toMatch(/--platform[ =]linux-arm64\b/);
    expect(text).not.toContain("zip");
    expect(text).not.toContain("linux-x64");
    expect(args[0]).toBe("ci");
    expect(args).toContain("--reproducible");
  });

  test("nothing chosen is a problem", () => {
    const { effect, problem, view } = build(
      toggle("format", "run"),
      toggle("format", "zip"),
    );
    expect(effect).toBeUndefined();
    expect(problem).toContain("formats");
    expect(view.page.kind).toBe("build");
  });
});

describe("artifacts page", () => {
  const DIST = "/work/app/dist";
  const listed: PanelEvent = {
    kind: "listed",
    folder: DIST,
    files: ["a.run", "b.zip", "c.tar.gz"].map((name) => ({
      name,
      bytes: 1,
      sha256: null,
    })),
  };
  const open = () => packaged([{ kind: "open-artifacts" }, listed]).view;

  test("lists the packages of the output folder", () => {
    expect(packaged([{ kind: "open-artifacts" }]).effect).toEqual({
      kind: "list",
      folder: DIST,
    });
    expect(open().page).toMatchObject({
      kind: "artifacts",
      isListed: true,
      files: [{ name: "a.run" }, { name: "b.zip" }, { name: "c.tar.gz" }],
      chosen: [],
    });
    const other = packaged([
      { kind: "open-artifacts" },
      { ...listed, folder: "/other/dist" } as PanelEvent,
    ]).view;
    expect(other.page).toMatchObject({ isListed: false, files: [] });
  });

  test("the commands get the chosen artifacts", () => {
    const both = [toggle("artifact", "a.run"), toggle("artifact", "b.zip")];
    for (const kind of ["verify", "merge"] as const) {
      const { effect } = packaged([...both, { kind }], open());
      expect(effect).toMatchObject({ kind: "print" });
      const args = effect?.kind === "print" ? effect.args : [];
      expect(args.slice(0, 3)).toEqual([
        kind,
        `${DIST}/a.run`,
        `${DIST}/b.zip`,
      ]);
    }
  });

  test("a missing or an ambiguous choice is a problem", () => {
    for (const kind of ["inspect", "verify", "merge"] as const) {
      const { effect, problem } = packaged([{ kind }], open());
      expect(effect).toBeUndefined();
      expect(problem).toBeTruthy();
    }
    const { effect, problem } = packaged(
      [
        toggle("artifact", "a.run"),
        toggle("artifact", "b.zip"),
        { kind: "inspect" },
      ],
      open(),
    );
    expect(effect).toBeUndefined();
    expect(problem).toContain("one artifact");
  });

  test("inspect shows a readable list and leads back to the choice", () => {
    const step = packaged(
      [toggle("artifact", "a.run"), { kind: "inspect" }],
      open(),
    );
    const args = step.effect?.kind === "print" ? step.effect.args : [];
    const text = JSON.stringify({
      path: `${DIST}/a.run`,
      bytes: 12,
      sha256: "abc",
      entries: ["bin/app", "README"],
    });
    const shown = packaged(
      [{ kind: "printed", args, ok: true, text }],
      step.view,
    );
    const lines =
      shown.view.page.kind === "output" ? shown.view.page.lines.join("\n") : "";
    expect(lines).toContain("12 bytes");
    expect(lines).toContain("sha256 abc");
    expect(lines).toContain("bin/app");
    expect(lines).not.toContain("{");
    expect(packaged([{ kind: "back" }], shown.view).view.page).toMatchObject({
      kind: "artifacts",
      chosen: ["a.run"],
    });

    const failed = packaged(
      [{ kind: "printed", args, ok: false, text: "packager: no such file" }],
      step.view,
    );
    expect(failed.view.page).toMatchObject({
      status: "failed",
      lines: ["packager: no such file"],
    });
  });
});

describe("automation", () => {
  const installs = (...events: PanelEvent[]) => {
    const { page, clean } = packaged([OPEN, ...events]).view;
    if (page.kind !== "workflow")
      throw new Error(`unexpected page ${page.kind}`);
    const actionOf = (kind: string) =>
      workflowRows(PACKAGED, page.draft, clean, false).find(
        (row) => row.key === `form:install:${kind}`,
      )?.action;
    const argsFrom = (kind: string) => {
      const action = actionOf(kind);
      return action?.kind === "ask" ? action.args : undefined;
    };
    return {
      timer: argsFrom("timer"),
      runner: argsFrom("runner"),
      hook: argsFrom("hook"),
    };
  };
  const BETA = input("channel", "beta");
  const GIVEN = ["--input", "channel=beta"];

  test("nothing can be installed without the required inputs", () => {
    expect(installs(option("schedule", "daily"))).toEqual({
      timer: undefined,
      runner: undefined,
      hook: undefined,
    });
  });

  test("a timer needs a schedule and takes the clean checkout", () => {
    expect(installs(BETA).timer).toBeUndefined();
    expect(installs(BETA, option("schedule", "daily")).timer).toEqual([
      "timer",
      "install",
      "ship",
      "/work/app",
      "--schedule",
      "daily",
      ...GIVEN,
    ]);
    expect(
      installs(BETA, option("schedule", "daily"), { kind: "clean" }).timer,
    ).toContain("--clean");
  });

  test("a runner takes its branches, and neither it nor the hook a checkout option", () => {
    const { runner, hook } = installs(BETA, option("branches", "main, dev"), {
      kind: "clean",
    });
    expect(runner).toEqual([
      "runner",
      "install",
      "ship",
      "/work/app",
      "--branch",
      "main",
      "--branch",
      "dev",
      ...GIVEN,
    ]);
    expect(hook).toEqual(["hook", "install", "ship", "/work/app", ...GIVEN]);
  });

  const args = ["timer", "uninstall", "ship", "/work/app"];
  const ASK: PanelEvent = { kind: "ask", title: "uninstall timer ship", args };

  test("a change is shown first, with cancel in focus", () => {
    const { view, effect } = packaged([ASK]);
    expect(effect).toBeUndefined();
    if (view.page.kind !== "confirm")
      throw new Error(`unexpected page ${view.page.kind}`);
    const rows = confirmRows(view.page);
    expect(rows.flatMap((row) => row.spans.map((each) => each.text))).toContain(
      "packager timer uninstall ship /work/app",
    );
    expect(
      rows.flatMap((row) =>
        row.action === undefined ? [] : [row.action.kind],
      ),
    ).toEqual(["back", "confirm"]);

    const left = packaged([{ kind: "back" }], view);
    expect(left.effect).toBeUndefined();
    expect(left.view.page).toEqual({ kind: "home" });
  });

  test("a confirmed change runs, then the panel reads the project again", () => {
    const confirmed = packaged([ASK, { kind: "confirm" }]);
    expect(confirmed.effect).toEqual({ kind: "print", args });

    const printed: PanelEvent = {
      kind: "printed",
      args,
      ok: true,
      text: "done\n",
    };
    expect(packaged([printed], confirmed.view).effect).toEqual({
      kind: "refresh",
    });
    expect(
      packaged([{ kind: "back" }, printed], confirmed.view).effect,
    ).toEqual({ kind: "refresh" });
  });
});

describe("the release page", () => {
  const project = (more: object = {}, unset: string[] = []) =>
    ({
      ...PROJECT,
      manifest: {
        ...PROJECT.manifest,
        name: "app",
        package: { release: true, secrets: ["SIGN_KEY"] },
      },
      config: { package: { command: ["release-it"] } },
      unset,
      ...more,
    }) as unknown as Ready;
  const OPEN_RELEASE: PanelEvent = { kind: "open-release" };
  const start = (events: PanelEvent[], of = project()) => {
    const { view } = play([OPEN_RELEASE, ...events], HOME, of);
    if (view.page.kind !== "release") throw new Error(view.page.kind);
    return releaseRows(of, view.page.draft, false).find(
      ({ key }) => key === "release:start",
    )!;
  };
  const argsAfter = (events: PanelEvent[]) => {
    const { action } = start(events);
    return action?.kind === "ask" ? action.args : undefined;
  };
  const toggle = (choice: Choice): PanelEvent => ({ kind: "toggle", choice });

  test("takes the default of the manifest and the chosen options", () => {
    expect(argsAfter([])).toEqual(["package", "/work/app", "--release"]);
    expect(
      argsAfter([
        toggle({ kind: "level", name: "minor" }),
        toggle({ kind: "release", name: "publish" }),
      ]),
    ).toEqual(["package", "/work/app", "--level", "minor", "--no-release"]);
    expect(
      argsAfter([
        toggle({ kind: "level", name: "minor" }),
        toggle({ kind: "release", name: "local" }),
      ]),
    ).toEqual(["package", "/work/app", "--local"]);
  });

  test("starts nothing while a secret is missing", () => {
    const row = start([], project({}, ["SIGN_KEY"]));
    expect(row.action).toBeUndefined();
    expect(row.spans.map(({ text }) => text).join("")).toContain("SIGN_KEY");
  });

  test("is gone without a release command", () => {
    const { view } = play([OPEN_RELEASE], HOME, project());
    expect(pageOf(view.page, project({ config: "unknown" })).kind).toBe("home");
  });

  test("runs only after a confirmation, also when it is run again", () => {
    const args = ["package", "/work/app", "--release"];
    for (const event of [
      { kind: "ask", title: "release app", args },
      { kind: "again", args, cwd: "/work/app" },
    ] as PanelEvent[]) {
      const asked = play([event], HOME, project());
      expect(asked.effect).toBeUndefined();
      expect(asked.view.page.kind).toBe("confirm");
      const confirmed = play([{ kind: "confirm" }], asked.view, project());
      expect(confirmed.effect).toMatchObject({ kind: "run", args });
    }
  });
});
