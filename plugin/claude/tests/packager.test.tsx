import type { On } from "claude-code";
import { expect, mock, test } from "claude-code/testing";

const MANIFEST = {
  path: "/w/packager.json",
  name: "demo",
  version: "1.2.3",
  description: "",
  formats: ["run", "zip"],
  platforms: [],
  repository: null,
};
const WORKFLOWS = [
  {
    name: "test",
    description: "Run the specs",
    needs: [],
    matrix: {},
    secrets: [],
    steps: [{ name: "specs", run: ["make", "test"] }],
  },
];

const CONFIG = {
  path: "/c/config.yml",
  exists: true,
  run: { jobs: 1, container: null, status: false },
  runner: { interval: 60 },
  init: { formats: ["run"] },
  pre_commit: [["make", "format"]],
};

const PANE = {
  plugin: "packager",
  component: "Pane",
  requestId: "packager",
  surface: "terminal",
  props: {
    title: "Packager",
    isFocused: true,
    bodyColumns: 76,
    placement: "dock",
    scroll: { offset: 0, bodyRows: 24 },
    view: {},
  },
} as const;

const typed = (name: string, args = "") =>
  ({
    command: `packager:${name}`,
    args,
    origin: { kind: "composer" },
    presentation: { isFullscreen: true, columns: 160 },
  }) as const;

type Piece =
  | { stream: "stdout" | "stderr"; text: string }
  | { exit: { code: number | null; signal: string | null } };
type Setup = {
  isPlaced?: boolean;
  checkError?: string;
  isMissing?: boolean;
  isNameTaken?: boolean;
  pieces?: Piece[];
  workflows?: object[];
};

// `publish` cannot start without a value; `ship` needs it, `greet` has a default.
const WITH_INPUTS = [
  {
    ...WORKFLOWS[0],
    name: "publish",
    inputs: { channel: { description: "Where to", default: null } },
  },
  { ...WORKFLOWS[0], name: "ship", needs: ["publish"], inputs: {} },
  {
    ...WORKFLOWS[0],
    name: "greet",
    inputs: { who: { description: null, default: "world" } },
  },
];

// Answers the engine beneath the plugin. A run gives `pieces`, then waits for a signal.
function engine(
  on: On,
  {
    isPlaced = true,
    checkError = "",
    isMissing = false,
    isNameTaken = false,
    pieces = [],
    workflows = WORKFLOWS,
  }: Setup = {},
) {
  const answers: Record<string, unknown> = {
    check: MANIFEST,
    run: workflows,
    hook: null,
    config: CONFIG,
  };
  const clock = mock.clock(on);
  const ran: string[][] = [];
  const opened: string[][] = [];
  const signals: string[] = [];
  const toasts: string[] = [];
  const tools: string[] = [];
  const commands: object[] = [];
  const open: string[] = [];
  const queue = [...pieces];
  let release: (() => void) | undefined;

  on("fs.read", (_, e) => ({
    value: e.path.endsWith(".run.sha256")
      ? `${"ab".repeat(32)}  demo-1.2.3.run\n`
      : "# Packager\n\n```text\nhelp text\n```\n",
  }));
  on("session.start", (_, e) => ({ cwd: e.cwd }));
  on("session.end", (_, e) => ({ sessionId: e.sessionId }));
  on("session.cwd", () => ({ value: "/w" }));
  on("command.register", (_, e) => {
    if (isNameTaken) return { deny: "the name is taken" };
    commands.push({ name: e.name, immediate: e.immediate });
    return { value: { command: e.name } } as never;
  });
  on("tool.register", (_, e) => {
    tools.push(
      `${e.name}${e.runsCode === true ? " runs code" : ""}${e.isReadOnly === true ? " reads" : ""}`,
    );
    return { value: undefined } as never;
  });
  on("ui.toast", (_, e) => {
    toasts.push(JSON.stringify(e));
    return { value: undefined } as never;
  });
  on("process.run", (_, e) => {
    if (isMissing) throw new Error("ENOENT");
    const args = e.argv.slice(1);
    ran.push([...args]);
    const isFailed = args[0] === "check" && checkError !== "";
    const command = args[0] ?? "";
    // The only shell script prints which of the names after it are unset: here, all.
    const stdout =
      e.argv[0] === "sh"
        ? args.slice(3).join("\n")
        : JSON.stringify(command in answers ? answers[command] : []);
    return {
      value: {
        exitCode: isFailed ? 1 : 0,
        stdout: isFailed ? "" : stdout,
        stderr: isFailed ? `packager: ${checkError}\n` : "",
        isStdoutTruncated: false,
        isStderrTruncated: false,
      },
    };
  });
  on("process.open", (_, e) => {
    // The launcher and its scripts come first.
    opened.push(e.argv.slice(5));
    return { value: { token: "t1", pid: 7 } } as never;
  });
  on("process.end", () => ({ value: undefined }) as never);
  on("process.close", () => ({ value: undefined }) as never);
  on("process.signal", (_, e) => {
    signals.push(`${e.signal} ${e.to}`);
    release?.();
    return { value: undefined } as never;
  });
  on("process.read", async () => {
    const piece = queue.shift();
    if (piece !== undefined) return { value: piece } as never;
    await new Promise<void>((resolve) => {
      release = resolve;
    });
    return { value: { exit: { code: 143, signal: null } } } as never;
  });
  on("ui.panes", () => ({
    value: open.map((id) => ({
      id,
      title: id,
      isShown: true,
      isFocused: true,
      isPlaced,
    })),
  }));
  on("ui.open", (_, e) => {
    open.push(e.id);
    return {
      value: isPlaced ? { isPlaced } : { isPlaced, reason: "no-surface" },
    };
  });
  on("ui.close", (_, e) => {
    open.splice(open.indexOf(e.id), 1);
    return { value: undefined };
  });
  on("tool.call", () => ({ result: {} }));
  on("command.run", () => ({ text: "markdown command" }));
  return {
    answers,
    clock,
    commands,
    ran,
    opened,
    signals,
    toasts,
    tools,
    open,
  };
}

test("/packager:panel opens a pane with the manifest and workflows, and closes it again", async ($, on) => {
  const { open } = engine(on);
  expect((await $.command.run(typed("panel"))).text).toMatch(/opened/);
  expect(open).toEqual(["packager"]);

  const ui = await $.ui.mount(PANE);
  expect((await ui.find({ key: "manifest" }))?.text).toMatch(/demo 1\.2\.3/);
  expect((await ui.find({ key: "workflow:test" }))?.text).toMatch(
    /Run the specs/,
  );
  await ui.unmount();

  expect((await $.command.run(typed("panel"))).text).toMatch(/closed/);
  expect(open).toEqual([]);
});

test("/packager:panel answers with text where no pane can be shown", async ($, on) => {
  engine(on, { isPlaced: false });
  expect((await $.command.run(typed("panel"))).text).toMatch(
    /demo 1\.2\.3[\s\S]*workflow test/,
  );
});

test("/packager-panel and /packager-stop are registered to run while Claude works", async ($, on) => {
  const { commands, open } = engine(on);
  await $.session.start({ source: "startup", cwd: "/w" } as never);
  expect(commands).toEqual([
    { name: "packager-panel", immediate: true },
    { name: "packager-stop", immediate: true },
  ]);

  const panel = { ...typed("panel"), command: "packager-panel" };
  expect((await $.command.run(panel)).text).toMatch(/opened/);
  expect(open).toHaveLength(1);
  expect((await $.command.run(panel)).text).toMatch(/closed/);
  expect(
    (await $.command.run({ ...typed("stop"), command: "packager-stop" })).text,
  ).toMatch(/Nothing/);
});

test("a taken command name does not keep the session from starting", async ($, on) => {
  const { toasts, tools } = engine(on, { isNameTaken: true });
  await $.session.start({ source: "startup", cwd: "/w" } as never);
  expect(
    toasts.filter((toast) =>
      /packager-(panel|stop) is not available/.test(toast),
    ),
  ).toHaveLength(2);
  expect(tools.length).toBeGreaterThan(0);
});

test("/packager:check tells that the binary is missing", async ($, on) => {
  engine(on, { isMissing: true });
  expect((await $.command.run(typed("check"))).text).toMatch(
    /not found on PATH/,
  );
});

test("/packager:check asks for an upgrade of a binary without --json", async ($, on) => {
  engine(on, { checkError: "Invalid option: --json" });
  expect((await $.command.run(typed("check"))).text).toMatch(/too old/);
});

test("/packager:check shows the error of a broken manifest", async ($, on) => {
  engine(on, { checkError: "name is required" });
  expect((await $.command.run(typed("check"))).text).toBe("name is required");
});

test("/packager:help prints the text block of its command file", async ($, on) => {
  engine(on);
  expect((await $.command.run(typed("help"))).text).toBe("help text");
});

test("arguments with shell quoting go to the markdown command", async ($, on) => {
  const { opened } = engine(on);
  expect((await $.command.run(typed("run", 'test "a b"'))).text).toBe(
    "markdown command",
  );
  expect(opened).toEqual([]);
});

test("a pressed workflow runs, and a failed run offers a fix", async ($, on) => {
  const { clock, opened } = engine(on, {
    pieces: [
      { stream: "stdout", text: "one\ntwo" },
      { stream: "stderr", text: "boom\n" },
      { exit: { code: 1, signal: null } },
    ],
  });
  await $.command.run(typed("panel"));
  const ui = await $.ui.mount(PANE);
  await ui.press({ key: "workflow:test" });
  await ui.press({ key: "form:start" });
  expect(opened).toEqual([["packager", "run", "test", "/w"]]);
  await clock.settle();
  expect((await ui.find({ key: "run" }))?.text).toMatch(/run test failed/);
  expect(await ui.find({ key: "fix" })).toBeDefined();
  await ui.unmount();
});

test("the clean checkbox adds --clean to a run", async ($, on) => {
  const { opened } = engine(on, {
    pieces: [{ exit: { code: 0, signal: null } }],
  });
  await $.command.run(typed("panel"));
  const ui = await $.ui.mount(PANE);
  await ui.press({ key: "workflow:test" });
  await ui.press({ key: "form:clean" });
  await ui.press({ key: "form:start" });
  expect(opened).toEqual([["packager", "run", "test", "/w", "--clean"]]);
  await ui.unmount();
});

test("/packager:stop sends SIGTERM to the child alone, and a second run is refused meanwhile", async ($, on) => {
  const { signals, opened } = engine(on);
  expect((await $.command.run(typed("stop"))).text).toMatch(/Nothing/);
  expect((await $.command.run(typed("run", "test"))).text).toMatch(
    /Started packager run test/,
  );
  expect((await $.command.run(typed("build"))).text).toMatch(/is running/);
  expect(opened.length).toBe(1);
  expect((await $.command.run(typed("stop"))).text).toMatch(/Stopping/);
  expect(signals).toEqual(["SIGTERM child"]);
});

test("a run that outlives /clear is shown again", async ($, on) => {
  const { clock } = engine(on);
  let shown = 0;
  on("state.set", { plugin: "packager", key: "run" }, (_, e, next) => {
    shown += 1;
    return next(e);
  });
  await $.command.run(typed("run", "test"));
  await clock.settle();
  shown = 0;
  await $.session.end({ reason: "other", sessionId: "s" } as never);
  await clock.settle();
  expect(shown).toBe(0);
  await $.session.end({ reason: "clear", sessionId: "s" } as never);
  await clock.settle();
  expect(shown).toBe(1);
  await $.command.run(typed("stop"));
});

test("ended runs stay in the history and can be started again", async ($, on) => {
  const { clock, opened } = engine(on, {
    pieces: [
      { stream: "stderr", text: "boom\n" },
      { exit: { code: 1, signal: null } },
      { exit: { code: 0, signal: null } },
      { exit: { code: 0, signal: null } },
    ],
  });
  let kept: number[] = [];
  on("state.set", { plugin: "packager", key: "history" }, (_, e, next) => {
    kept = (e.value as unknown as { value: { id: number }[] }).value.map(
      ({ id }) => id,
    );
    return next(e);
  });
  await $.command.run(typed("run", "test"));
  await clock.settle();
  await $.command.run(typed("build"));
  await clock.settle();
  expect(opened.length).toBe(2);
  await $.command.run(typed("panel"));
  const ui = await $.ui.mount(PANE);
  const [last, older] = kept;
  expect(await ui.find({ key: `history:${last}` })).toBeUndefined();
  await ui.press({ key: `history:${older}` });
  expect((await ui.find({ key: "past:title" }))?.text).toMatch(
    /run test failed/,
  );
  expect((await ui.find({ key: "past:log:0" }))?.text).toMatch(/boom/);
  expect(await ui.find({ key: "past:fix" })).toBeDefined();
  await ui.press({ key: "past:again" });
  await clock.settle();
  expect(opened[2]).toEqual(opened[0]);
  expect(kept.length).toBe(3);
  expect(kept.slice(1)).toEqual([last, older]);
  await ui.unmount();
});

test("the history is shown again after /clear", async ($, on) => {
  const { clock } = engine(on, {
    pieces: [{ exit: { code: 0, signal: null } }],
  });
  let kept: number[] = [];
  on("state.set", { plugin: "packager", key: "history" }, (_, e, next) => {
    kept = (e.value as unknown as { value: { id: number }[] }).value.map(
      ({ id }) => id,
    );
    return next(e);
  });
  await $.command.run(typed("run", "test"));
  await clock.settle();
  expect(kept.length).toBe(1);
  const before = kept;
  kept = [];
  await $.session.end({ reason: "clear", sessionId: "s" } as never);
  await clock.settle();
  expect(kept).toEqual(before);
});

test("an edit that breaks the manifest carries the error of packager check", async ($, on) => {
  const { clock, ran } = engine(on, { checkError: "name is required" });
  const broken = await $.tool.call({
    tool: "Edit",
    file_path: "/w/packager.json",
    old_string: "a",
    new_string: "b",
  });
  expect(JSON.stringify(broken.context)).toMatch(
    /rejects \/w\/packager\.json: name is required/,
  );
  await clock.settle();
  const calls = ran.length;
  const other = await $.tool.call({
    tool: "Edit",
    file_path: "/w/readme.md",
    old_string: "a",
    new_string: "b",
  });
  expect(other.context).toBeUndefined();
  expect(ran.length).toBe(calls);
});

test("/packager:check points to /packager:init without a manifest", async ($, on) => {
  engine(on, { checkError: "manifest not found: /w/packager.json" });
  expect((await $.command.run(typed("check"))).text).toMatch(/\/packager:init/);
});

test("a session registers every tool, and only build and run as running code", async ($, on) => {
  const { tools } = engine(on);
  await $.session.start({ source: "startup", cwd: "/w" } as never);
  expect(tools).toEqual([
    "check reads",
    "workflows reads",
    "inspect reads",
    "verify reads",
    "merge",
    "build runs code",
    "run runs code",
  ]);
});

test("of two runs started at once only one opens a process", async ($, on) => {
  const { opened } = engine(on);
  const answers = await Promise.all([
    $.command.run(typed("build")),
    $.command.run(typed("ci")),
  ]);
  expect(opened.length).toBe(1);
  expect(
    answers.filter((answer) => /Started/.test(answer.text ?? "")).length,
  ).toBe(1);
});

test("a reading tool answers with the output of packager", async ($, on) => {
  const { ran, opened } = engine(on);
  const answer = await $.tool.run({
    tool: "mcp__packager__workflows",
  } as never);
  expect(JSON.stringify(answer)).toMatch(/Run the specs/);
  expect(ran).toEqual([["run", "--list", "--json", "/w"]]);
  expect(opened).toEqual([]);
});

test("a tool refuses a value that packager would read as an option", async ($, on) => {
  const { ran, opened } = engine(on);
  const answer = await $.tool.run({
    tool: "mcp__packager__run",
    workflow: "--status",
  } as never);
  expect(answer.deny).toMatch(/workflow must not start with a dash/);
  expect([...ran, ...opened]).toEqual([]);
});

test("the run tool waits for the run and answers with its output", async ($, on) => {
  const { opened } = engine(on, {
    pieces: [
      { stream: "stdout", text: "all good\n" },
      { exit: { code: 0, signal: null } },
    ],
  });
  const answer = await $.tool.run({
    tool: "mcp__packager__run",
    workflow: "test",
    clean: true,
  } as never);
  expect(opened).toEqual([["packager", "run", "test", "/w", "--clean"]]);
  expect(String(answer.result)).toMatch(/run test passed[\s\S]*all good/);
});

test("a failed run is an error that carries only the end of a long output", async ($, on) => {
  const text = Array.from({ length: 700 }, (_, i) => `line ${i}\n`).join("");
  engine(on, {
    pieces: [{ stream: "stdout", text }, { exit: { code: 1, signal: null } }],
  });
  const answer = await $.tool.run({
    tool: "mcp__packager__run",
    workflow: "test",
  } as never);
  expect(answer.deny).toMatch(
    /run test failed[\s\S]*\(580 earlier lines left out\)\nline 580\n[\s\S]*line 699$/,
  );
});

test("the run tool passes inputs as they are, also empty ones and ones with a dash", async ($, on) => {
  const { opened } = engine(on, {
    pieces: [{ exit: { code: 0, signal: null } }],
  });
  await $.tool.run({
    tool: "mcp__packager__run",
    workflow: "test",
    inputs: { channel: "a=b c", note: "", level: "-1" },
  } as never);
  expect(opened).toEqual([
    [
      "packager",
      "run",
      "test",
      "/w",
      "--input",
      "channel=a=b c",
      "--input",
      "note=",
      "--input",
      "level=-1",
    ],
  ]);
});

test("a dry run asked by the agent prints without opening a run", async ($, on) => {
  const { ran, opened } = engine(on);
  const answer = await $.tool.run({
    tool: "mcp__packager__run",
    workflow: "test",
    dry_run: true,
  } as never);
  expect(answer.deny).toBeUndefined();
  expect(ran).toEqual([["run", "test", "/w", "--dry-run"]]);
  expect(opened).toEqual([]);
});

test("the merge tool answers without opening a run", async ($, on) => {
  const { ran, opened } = engine(on);
  const answer = await $.tool.run({
    tool: "mcp__packager__merge",
    artifacts: ["dist/a.zip", "dist/b.zip"],
  } as never);
  expect(answer.deny).toBe(undefined);
  expect(ran).toEqual([
    ["merge", "dist/a.zip", "dist/b.zip", "--project", "/w", "--json"],
  ]);
  expect(opened).toEqual([]);
});

test("the workflow page asks for a missing input and passes the typed value", async ($, on) => {
  const { opened, toasts } = engine(on, { workflows: WITH_INPUTS });
  await $.command.run(typed("panel"));
  const ui = await $.ui.mount(PANE);
  // Needs `publish`, so it asks for the input of `publish`.
  await ui.press({ key: "workflow:ship" });
  await ui.press({ key: "form:start" });
  expect(opened).toEqual([]);
  expect(toasts.join()).toMatch(/channel/);

  await ui.input({ key: "form:input:channel", text: "beta" });
  await ui.press({ key: "form:start" });
  expect(opened).toEqual([
    ["packager", "run", "ship", "/w", "--input", "channel=beta"],
  ]);
  await ui.unmount();
});

test("a workflow with defaults starts without a value", async ($, on) => {
  const { opened } = engine(on, { workflows: WITH_INPUTS });
  await $.command.run(typed("panel"));
  const ui = await $.ui.mount(PANE);
  await ui.press({ key: "workflow:greet" });
  await ui.press({ key: "form:start" });
  expect(opened).toEqual([["packager", "run", "greet", "/w"]]);
  await ui.unmount();
});

test("a dry run shows its output in the panel and starts no run", async ($, on) => {
  const { opened, ran } = engine(on, {});
  await $.command.run(typed("panel"));
  const ui = await $.ui.mount(PANE);
  await ui.press({ key: "workflow:test" });
  await ui.press({ key: "form:dry-run" });
  expect(opened).toEqual([]);
  expect(JSON.stringify(ran)).toMatch(/--dry-run/);
  expect((await ui.find({ key: "output:title" }))?.text).toMatch(
    /dry run of test passed/,
  );
  await ui.press({ key: "output:back" });
  expect((await ui.find({ key: "form:title" }))?.text).toMatch(/test/);
  await ui.unmount();
});

test("the build page passes on the chosen formats and verifies", async ($, on) => {
  const { opened } = engine(on);
  await $.command.run(typed("panel"));
  const ui = await $.ui.mount(PANE);
  await ui.press({ key: "build" });
  await ui.press({ key: "build:format:zip" });
  await ui.press({ key: "build:verify" });
  await ui.press({ key: "build:start" });
  expect(opened).toHaveLength(1);
  expect(opened[0]?.slice(0, 3)).toEqual(["packager", "ci", "/w"]);
  expect(opened[0]?.join(" ")).toMatch(/--format[ =]run$/);
  await ui.unmount();
});

test("the artifacts page lists the output folder and verifies the chosen artifact", async ($, on) => {
  const { opened, ran } = engine(on);
  const listed: string[] = [];
  on("fs.list", (_, e) => {
    listed.push(e.path);
    const names = ["demo-1.2.3.run", "demo-1.2.3.run.sha256", "demo-1.2.3.zip"];
    return {
      value: names.map((name) => ({ name, kind: "file", size: 1, mtimeMs: 0 })),
    } as never;
  });
  await $.command.run(typed("panel"));
  const ui = await $.ui.mount(PANE);
  await ui.press({ key: "artifacts" });
  expect(listed.at(-1)).toBe("/w/dist");
  expect(
    (await ui.find({ key: "artifacts:file:demo-1.2.3.run" }))?.text,
  ).toMatch(/1 bytes +sha256 abababababab/);
  expect(
    (await ui.find({ key: "artifacts:file:demo-1.2.3.zip" }))?.text,
  ).toMatch(/no checksum/);
  expect(await ui.find({ key: "artifacts:file:demo-1.2.3.zip" })).toBeDefined();
  expect(
    await ui.find({ key: "artifacts:file:demo-1.2.3.run.sha256" }),
  ).toBeUndefined();

  await ui.press({ key: "artifacts:file:demo-1.2.3.run" });
  await ui.press({ key: "artifacts:verify" });
  expect(ran.find((args) => args[0] === "verify")?.join(" ")).toMatch(
    /\/w\/dist\/demo-1\.2\.3\.run/,
  );
  expect(opened).toEqual([]);
  await ui.press({ key: "output:back" });
  expect(
    (await ui.find({ key: "artifacts:file:demo-1.2.3.run" }))?.text,
  ).toMatch(/\[x\]/);
  await ui.unmount();
});

test("an output folder that cannot be read counts as empty", async ($, on) => {
  engine(on);
  on("fs.list", () => {
    throw new Error("ENOENT");
  });
  await $.command.run(typed("panel"));
  const ui = await $.ui.mount(PANE);
  await ui.press({ key: "artifacts" });
  expect((await ui.find({ key: "artifacts:empty" }))?.text).toMatch(
    /nothing built yet/,
  );
  await ui.unmount();
});

test("/packager:inspect prints without opening a run", async ($, on) => {
  const { opened, ran } = engine(on);
  await $.command.run(typed("inspect", "dist/demo-1.2.3.run"));
  expect(ran.filter((args) => args[0] === "inspect")).toHaveLength(1);
  expect(opened).toEqual([]);
  expect((await $.command.run(typed("verify", "dist/*"))).text).toBe(
    "markdown command",
  );
});

test("the push hook is installed only after it was confirmed", async ($, on) => {
  const { opened, ran } = engine(on);
  const installs = () =>
    ran.filter((args) => args.join(" ").startsWith("hook install --rules /w"));
  const reads = () =>
    ran.filter((args) => args[0] === "hook" && args[1] === "show").length;
  await $.command.run(typed("panel"));
  const ui = await $.ui.mount(PANE);
  await ui.press({ key: "hook:install" });
  expect((await ui.find({ key: "confirm:command" }))?.text).toMatch(
    /packager hook install --rules/,
  );
  await ui.press({ key: "confirm:cancel" });
  expect(installs()).toHaveLength(0);

  await ui.press({ key: "hook:install" });
  const before = reads();
  await ui.press({ key: "confirm:run" });
  expect(installs()).toHaveLength(1);
  expect(reads()).toBeGreaterThan(before);
  expect(opened).toEqual([]);
  await ui.unmount();
});

test("the pre-commit hook is installed only after it was confirmed", async ($, on) => {
  const { ran } = engine(on);
  const installs = () =>
    ran.filter((args) =>
      args.join(" ").startsWith("hook install --pre-commit /w"),
    );
  await $.command.run(typed("panel"));
  const ui = await $.ui.mount(PANE);
  await ui.press({ key: "pre-commit:install" });
  expect((await ui.find({ key: "confirm:command" }))?.text).toMatch(
    /packager hook install --pre-commit/,
  );
  await ui.press({ key: "confirm:cancel" });
  expect(installs()).toHaveLength(0);

  await ui.press({ key: "pre-commit:install" });
  await ui.press({ key: "confirm:run" });
  expect(installs()).toHaveLength(1);
  await ui.unmount();
});

test("a release starts only after it was confirmed, and not without its secrets", async ($, on) => {
  const { answers, opened, tools } = engine(on);
  answers["check"] = {
    ...MANIFEST,
    package: { release: true, secrets: ["DEMO_UNSET_KEY"] },
  };
  answers["config"] = { ...CONFIG, package: { command: ["release-it"] } };
  answers["secret"] = { project: "/w", names: [] };
  await $.command.run(typed("panel"));
  const ui = await $.ui.mount(PANE);
  await ui.press({ key: "release" });
  expect((await ui.find({ key: "release:start" }))?.text).toMatch(
    /DEMO_UNSET_KEY/,
  );
  await ui.unmount();

  answers["secret"] = { project: "/w", names: ["DEMO_UNSET_KEY"] };
  await $.command.run(typed("panel"));
  await $.command.run(typed("panel"));
  const again = await $.ui.mount(PANE);
  if ((await again.find({ key: "release:start" })) === undefined)
    await again.press({ key: "release" });
  await again.press({ key: "release:start" });
  expect((await again.find({ key: "confirm:command" }))?.text).toMatch(
    /packager package \/w --release/,
  );
  expect(opened).toEqual([]);
  await again.press({ key: "confirm:run" });
  expect(opened).toEqual([["packager", "package", "/w", "--release"]]);
  expect(tools.some((tool) => /package|release/.test(tool))).toBe(false);
  await again.unmount();
});

test("a failed timer run is reported once and its log goes to the agent", async ($, on) => {
  const { answers, clock, ran, toasts } = engine(on);
  const prompts: string[] = [];
  on("prompt.submit", (_, e) => {
    prompts.push(e.text);
    return { text: e.text };
  });
  const timer = {
    unit: "packager-demo-test.timer",
    workflow: "test",
    project: "/w",
    missing: false,
    schedule: "daily",
    next_run: "Mon 2026-12-28 00:00:00 CET",
    last_run: "passed",
    changed: false,
  };
  const notices = () =>
    toasts.filter((toast) => /timer test failed/.test(toast));
  answers["timer"] = [timer];
  answers["--user"] = "the cause";
  await $.session.start({ source: "startup", cwd: "/w" } as never);

  answers["timer"] = [{ ...timer, last_run: "failed" }];
  await clock.advance(60_000);
  await clock.settle();
  expect(notices()).toHaveLength(1);
  await clock.advance(60_000);
  await clock.settle();
  expect(notices()).toHaveLength(1);

  await $.command.run(typed("panel"));
  const ui = await $.ui.mount(PANE);
  await ui.press({ key: "timer:packager-demo-test.timer:fix" });
  await clock.settle();
  expect(
    ran.some((args) => args.includes("--unit=packager-demo-test.service")),
  ).toBe(true);
  expect(prompts).toHaveLength(1);
  expect(prompts[0]).toMatch(/the cause/);
  await ui.unmount();
});

test("a suggested workflow is handed to the agent", async ($, on) => {
  const { opened } = engine(on);
  const prompts: string[] = [];
  on("prompt.submit", (_, e) => {
    prompts.push(e.text);
    return { text: e.text };
  });
  on(
    "fs.list",
    () =>
      ({
        value: [{ name: "Cargo.toml", kind: "file", size: 1, mtimeMs: 0 }],
      }) as never,
  );
  await $.command.run(typed("panel"));
  const ui = await $.ui.mount(PANE);
  await ui.press({ key: "suggest:format" });
  expect(prompts).toHaveLength(1);
  expect(prompts[0]).toMatch(/cargo fmt --check/);
  expect(opened).toEqual([]);
  await ui.unmount();
});
