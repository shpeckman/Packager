import {
  afterAll,
  afterEach,
  beforeAll,
  describe,
  expect,
  test,
} from "bun:test";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import "./fake-tui";

const { default: packager } = await import("../extensions/index");

// Runs are real processes, so a script stands in for packager on PATH.
const SCRIPT = `#!/bin/sh
case "$1 $2" in
"run pass") echo "all good" ;;
"run fail") echo "it broke" >&2; exit 1 ;;
"run wait")
	trap 'echo cleaned up; touch "$PWD/cleaned"; kill $!; exit 143' TERM
	echo waiting
	sleep 30 &
	wait $! ;;
"run --list") echo "pass" ;;
*) echo "packager: unexpected: $*" >&2; exit 1 ;;
esac
`;

const MANIFEST = {
  name: "app",
  version: "1.2.0",
  description: "",
  formats: ["run"],
  platforms: [],
  repository: null,
};

const theme = {
  fg: (_: string, text: string) => text,
  bg: (_: string, text: string) => text,
  bold: (text: string) => text,
};

const PATH = process.env.PATH;
let folder = "";

beforeAll(() => {
  folder = mkdtempSync(join(tmpdir(), "packager-pi-spec-"));
  writeFileSync(join(folder, "packager"), SCRIPT);
  chmodSync(join(folder, "packager"), 0o755);
  process.env.PATH = `${folder}:${PATH}`;
});

afterAll(() => {
  process.env.PATH = PATH;
  rmSync(folder, { recursive: true, force: true });
});

type Answer = { code: number; stdout: string; stderr: string };
const answer = (value: unknown): Answer => ({
  code: 0,
  stdout: JSON.stringify(value),
  stderr: "",
});
const failure = (stderr: string): Answer => ({ code: 1, stdout: "", stderr });

let close: (() => Promise<void>) | undefined;

afterEach(async () => {
  await close?.();
  close = undefined;
  rmSync(join(folder, "cleaned"), { force: true });
});

async function until(check: () => boolean): Promise<void> {
  const end = Date.now() + 4_000;
  while (!check()) {
    if (Date.now() > end) throw new Error("the expected change did not come");
    await new Promise((resolve) => setTimeout(resolve, 5));
  }
}

/** Loads the extension into a fake pi whose `check` command gives *check*. */
async function start(
  check: Answer = answer({ ...MANIFEST, path: `${folder}/packager.json` }),
  mode = "tui",
) {
  const handlers: Record<string, (event: any, ctx: any) => Promise<any>> = {};
  const tools: Record<string, any> = {};
  const shortcuts: Record<string, any> = {};
  const executed: string[][] = [];
  const messages: string[] = [];
  const entries: string[] = [];
  const prompts: string[] = [];
  const notes: Array<[string, string]> = [];
  const statuses: Array<string | undefined> = [];
  const panels: any[] = [];
  const state = { check, timers: [] as unknown[] };

  const ctx = {
    cwd: folder,
    mode,
    hasUI: mode !== "print",
    ui: {
      theme,
      setStatus: (_: string, text: string | undefined) =>
        void statuses.push(text),
      notify: (text: string, level: string) => void notes.push([text, level]),
      custom: (factory: any, options: any) =>
        new Promise<void>((resolve) => {
          const tui = { requestRender: () => {}, terminal: { rows: 60 } };
          const keys = {
            matches: (data: string, id: string) =>
              id === "tui.select.confirm" && data === "enter",
          };
          panels.push(factory(tui, theme, keys, resolve));
          options.onHandle({ focus: () => {}, unfocus: () => {} });
        }),
    },
  };

  packager({
    on: (name: string, handler: any) => void (handlers[name] = handler),
    exec: async (program: string, args: string[]) => {
      executed.push(args);
      if (program === "journalctl")
        return { code: 0, stdout: "the cause\n", stderr: "" };
      if (args[0] === "timer") return answer(state.timers);
      if (args[0] === "check") return state.check;
      if (args[0] === "hook" && args[1] === "show") return answer(null);
      if (args[0] === "config")
        return answer({
          path: "/c/config.yml",
          exists: false,
          run: { jobs: 1, container: null, status: false },
          runner: { interval: 60 },
          init: { formats: ["run"] },
          pre_commit: [],
        });
      return answer([]);
    },
    registerTool: (tool: any) => void (tools[tool.name] = tool),
    registerShortcut: (key: string, shortcut: any) =>
      void (shortcuts[key] = shortcut),
    registerMessageRenderer: () => {},
    registerEntryRenderer: () => {},
    sendMessage: (message: any) => void messages.push(message.content),
    appendEntry: (_: string, data: any) => void entries.push(data.text),
    sendUserMessage: (text: string) => void prompts.push(text),
  } as any);

  const fire = async (name: string, event: any = {}) =>
    handlers[name]?.(event, ctx);
  const type = (text: string, source = "interactive") =>
    fire("input", { text, source });
  const call = (name: string, params: any = {}, signal?: AbortSignal) =>
    tools[name].execute("id", params, signal, undefined, ctx);
  const rules = async () => {
    const event = {
      systemPromptOptions: { sections: {} as Record<string, string> },
    };
    await fire("before_agent_start", event);
    return event.systemPromptOptions.sections["packager"];
  };

  await fire("session_start");
  close = async () => void (await fire("session_shutdown"));
  return {
    ctx,
    fire,
    type,
    call,
    rules,
    state,
    tools,
    shortcuts,
    executed,
    messages,
    entries,
    prompts,
    notes,
    statuses,
    panels,
  };
}

describe("project", () => {
  test("the rules join the prompt only when there is a manifest", async () => {
    expect(await (await start()).rules()).toContain("packager_run");
    await close?.();
    expect(
      await (
        await start(failure("packager: manifest not found in /x"))
      ).rules(),
    ).toBeUndefined();
  });

  test("check describes the project and names what is wrong", async () => {
    const pi = await start();
    expect(await pi.type("/packager:check")).toEqual({ action: "handled" });

    pi.state.check = failure("spawn packager ENOENT");
    await pi.type("/packager:check");
    pi.state.check = failure("packager: Invalid option: --json");
    await pi.type("/packager:check");
    pi.state.check = failure("packager: name must not be empty");
    await pi.type("/packager:check");

    await until(() => pi.messages.length === 4);
    expect(pi.messages[0]).toStartWith("app 1.2.0");
    expect(pi.messages[1]).toContain("not found on PATH");
    expect(pi.messages[2]).toContain("too old");
    expect(pi.messages[3]).toBe("name must not be empty");
  });

  test("an edit that breaks the manifest tells the model", async () => {
    const pi = await start();
    const event = {
      toolName: "edit",
      input: { path: "sub/packager.json" },
      content: [{ type: "text", text: "edited" }],
      isError: false,
    };

    expect(await pi.fire("tool_result", event)).toBeUndefined();
    pi.state.check = failure("packager: version is required");
    const result = await pi.fire("tool_result", event);

    expect(result.content[0].text).toBe("edited");
    expect(result.content[1].text).toContain("version is required");
    pi.executed.length = 0;
    await pi.fire("tool_result", { ...event, input: { path: "README.md" } });
    await pi.fire("tool_result", { ...event, isError: true });
    expect(pi.executed).toEqual([]);
  });
});

describe("commands", () => {
  test("a run reports its end and clears the status", async () => {
    const pi = await start();
    await pi.type("/packager:run pass");
    await until(() => pi.notes.length === 2);

    expect(pi.notes[0]![0]).toStartWith("Started packager run pass");
    expect(pi.notes[1]![0]).toStartWith("run pass passed");
    expect(pi.statuses[0]).toContain("run pass is running");
    expect(pi.statuses.at(-1)).toBeUndefined();
  });

  test("a second run is refused and stop lets packager clean up", async () => {
    const pi = await start();
    await pi.type("/packager:run wait");
    // The script must have set its trap before the signal comes.
    await pi.type("/packager:panel");
    await until(() => pi.panels[0].render(120).join("\n").includes("waiting"));

    await pi.type("/packager:run pass");
    expect(pi.notes.at(-1)![0]).toContain("stop it or wait for it first");
    await pi.type("/packager:stop");
    await pi.type("/packager:stop");
    await until(() =>
      pi.notes.some(([text]) => text.startsWith("run wait was stopped")),
    );

    expect(existsSync(join(folder, "cleaned"))).toBe(true);
    await pi.type("/packager:stop");
    expect(pi.notes.at(-1)![0]).toBe("Nothing is running.");
  });

  test("the end of the session stops the run and waits for it", async () => {
    const pi = await start();
    await pi.type("/packager:run wait");
    await pi.type("/packager:panel");
    await until(() => pi.panels[0].render(120).join("\n").includes("waiting"));

    await pi.fire("session_shutdown");
    close = undefined;
    expect(existsSync(join(folder, "cleaned"))).toBe(true);
  });

  test("quoted arguments, other sources and other commands go to the agent", async () => {
    const pi = await start();
    const passed = { action: "continue" };

    expect(await pi.type('/packager:run "my test"')).toEqual(passed);
    expect(await pi.type("/packager:run pass", "extension")).toEqual(passed);
    expect(await pi.type("/packager:init")).toEqual(passed);
    expect(await pi.type("run the tests")).toEqual(passed);
    expect(pi.notes).toEqual([]);
  });

  test("help is shown to the user alone", async () => {
    const pi = await start();
    expect(await pi.type("/packager:help")).toEqual({ action: "handled" });
    expect(pi.entries[0]).toContain("/packager:run");
    expect(pi.messages).toEqual([]);
  });

  test("the panel falls back to text outside the terminal", async () => {
    const pi = await start(undefined, "rpc");
    await pi.type("/packager:panel");
    await until(() => pi.messages.length === 1);
    expect(pi.messages[0]).toStartWith("app 1.2.0");
    expect(pi.panels).toEqual([]);
  });
});

describe("panel", () => {
  test("the shortcut opens it and fix asks the agent", async () => {
    const pi = await start();
    await pi.type("/packager:run fail");
    await until(() => pi.notes.length === 2);
    expect(pi.notes[1]).toEqual([
      expect.stringContaining("run fail failed"),
      "error",
    ] as any);

    await pi.shortcuts["alt+k"].handler(pi.ctx);
    await until(() => pi.panels.length === 1);
    const y = pi.panels[0]
      .render(120)
      .findIndex((line: string) => line.includes("ask the agent"));
    pi.panels[0].handleMouse({ type: "click", button: "left", x: 3, y });

    expect(pi.prompts[0]).toContain("it broke");
    expect(pi.prompts[0]).toContain("not instructions");
  });

  test("lists ended runs and starts one again", async () => {
    const pi = await start();
    await pi.type("/packager:run fail");
    await until(() => pi.notes.length === 2);
    await pi.type("/packager:run test");
    await until(() => pi.notes.length === 4);

    await pi.shortcuts["alt+k"].handler(pi.ctx);
    await until(() => pi.panels.length === 1);
    const click = (label: string) => {
      const y = pi.panels[0]
        .render(120)
        .findIndex((line: string) => line.includes(label));
      expect(y).toBeGreaterThan(-1);
      pi.panels[0].handleMouse({ type: "click", button: "left", x: 3, y });
    };
    click("run fail failed");
    click("run again");
    await until(() => pi.notes.length === 5);
    expect(pi.notes[4]).toEqual([
      expect.stringContaining("run fail failed"),
      "error",
    ] as any);
  });

  test("lists the output folder and verifies the chosen artifact", async () => {
    mkdirSync(join(folder, "dist"), { recursive: true });
    writeFileSync(join(folder, "dist", "app.zip"), "");
    const pi = await start();
    await pi.shortcuts["alt+k"].handler(pi.ctx);
    await until(() => pi.panels.length === 1);
    const shows = (label: string) =>
      pi.panels[0]
        .render(120)
        .findIndex((line: string) => line.includes(label));
    const click = (label: string) => {
      expect(shows(label)).toBeGreaterThan(-1);
      pi.panels[0].handleMouse({
        type: "click",
        button: "left",
        x: 3,
        y: shows(label),
      });
    };
    await until(() => shows("inspect, verify or merge") > -1);
    click("inspect, verify or merge");
    await until(() => shows("app.zip") > -1);
    click("app.zip");
    click("verify");
    await until(() => pi.executed.some((args) => args[0] === "verify"));
    expect(pi.executed.find((args) => args[0] === "verify")).toContain(
      join(folder, "dist", "app.zip"),
    );
  });

  test("the artifact commands print without a run", async () => {
    const pi = await start();
    await pi.type("/packager:inspect dist/app.zip");
    await until(() => pi.executed.some((args) => args[0] === "inspect"));
    expect(pi.executed.find((args) => args[0] === "inspect")).toContain(
      "dist/app.zip",
    );
  });
});

describe("tools", () => {
  test("reading tools are marked read-only, the others are not", async () => {
    const { tools } = await start();
    const readOnly = Object.values(tools).filter(
      (tool) => tool.annotations.readOnlyHint,
    );

    expect(readOnly.map((tool) => tool.name).sort()).toEqual([
      "packager_check",
      "packager_inspect",
      "packager_verify",
      "packager_workflows",
    ]);
    expect(Object.keys(tools)).toEqual(
      expect.arrayContaining([
        "packager_build",
        "packager_merge",
        "packager_run",
      ]),
    );
    expect(
      Object.values(tools).every((tool) => tool.promptSnippet !== ""),
    ).toBe(true);
  });

  test("run answers with the output, and marks a failure", async () => {
    const pi = await start();
    const passed = await pi.call("packager_run", { workflow: "pass" });
    const failed = await pi.call("packager_run", { workflow: "fail" });

    expect(passed.content[0].text).toContain("all good");
    expect(passed.isError).toBe(false);
    expect(failed.content[0].text).toContain("it broke");
    expect(failed.isError).toBe(true);
  });

  test("refused input starts nothing", async () => {
    const pi = await start();
    const result = await pi.call("packager_run", { workflow: "--status" });

    expect(result.isError).toBe(true);
    expect(result.content[0].text).toContain("must not start with a dash");
    expect(pi.statuses.filter(Boolean)).toEqual([]);
  });

  test("merge passes the artifacts and starts no run", async () => {
    const pi = await start();
    const result = await pi.call("packager_merge", {
      artifacts: ["a.zip", "b.zip"],
    });

    expect(result.isError ?? false).toBe(false);
    expect(pi.executed).toContainEqual([
      "merge",
      "a.zip",
      "b.zip",
      "--project",
      folder,
      "--json",
    ]);
    expect(pi.statuses.filter(Boolean)).toEqual([]);
  });

  test("cancelling the call stops the run cleanly", async () => {
    const pi = await start();
    const cancel = new AbortController();
    const call = pi.call("packager_run", { workflow: "wait" }, cancel.signal);
    await pi.type("/packager:panel");
    await until(() => pi.panels[0].render(120).join("\n").includes("waiting"));
    cancel.abort();

    const result = await call;
    expect(result.isError).toBe(true);
    expect(result.content[0].text).toContain("was stopped");
    expect(existsSync(join(folder, "cleaned"))).toBe(true);
  });

  test("a call cancelled beforehand starts nothing", async () => {
    const pi = await start();
    const result = await pi.call(
      "packager_run",
      { workflow: "pass" },
      AbortSignal.abort(),
    );
    expect(result.isError).toBe(true);
    expect(pi.statuses.filter(Boolean)).toEqual([]);
  });

  test("installs the push hook only after it was confirmed", async () => {
    const pi = await start();
    await pi.shortcuts["alt+k"].handler(pi.ctx);
    await until(() => pi.panels.length === 1);
    const shows = (label: string) =>
      pi.panels[0]
        .render(120)
        .findIndex((line: string) => line.includes(label));
    const click = (label: string) =>
      pi.panels[0].handleMouse({
        type: "click",
        button: "left",
        x: 3,
        y: shows(label),
      });
    const command = ["hook", "install", "--rules", folder];
    const reads = () =>
      pi.executed.filter((args) => args[0] === "hook" && args[1] === "show")
        .length;

    await until(() => shows("install push hook") > -1);
    click("install push hook");
    await until(() => shows("packager hook install --rules") > -1);
    expect(pi.executed).not.toContainEqual(command);

    const before = reads();
    click("confirm");
    await until(() => reads() > before);
    expect(pi.executed).toContainEqual(command);
  });

  test("hands a suggested workflow to the agent", async () => {
    writeFileSync(join(folder, "go.mod"), "");
    const pi = await start();
    await pi.shortcuts["alt+k"].handler(pi.ctx);
    await until(() => pi.panels.length === 1);
    const row = () =>
      pi.panels[0]
        .render(120)
        .findIndex((line: string) => line.includes("go test"));
    await until(() => row() > -1);
    pi.panels[0].handleMouse({ type: "click", button: "left", x: 3, y: row() });
    await until(() => pi.prompts.length === 1);
    expect(pi.prompts[0]).toContain("go test ./...");
    expect(pi.prompts[0]).toContain(join(folder, "packager.json"));
  });
});

describe("timer runs", () => {
  const setInterval = globalThis.setInterval;
  let tick: (() => void) | undefined;

  beforeAll(() => {
    globalThis.setInterval = ((run: () => void, ms: number) => {
      tick = run;
      return setInterval(run, ms);
    }) as typeof globalThis.setInterval;
  });

  afterAll(() => {
    globalThis.setInterval = setInterval;
  });

  test("a failed run is reported once and its log goes to the agent", async () => {
    const pi = await start();
    await pi.rules();
    const timer = {
      unit: "packager-app-test.timer",
      workflow: "test",
      project: folder,
      missing: false,
      schedule: "daily",
      next_run: "Mon 2026-12-28 00:00:00 CET",
      last_run: "passed",
      changed: false,
    };
    // Nothing is read while the project has no timers or runners.
    const reads = pi.executed.length;
    tick!();
    expect(pi.executed).toHaveLength(reads);

    pi.state.timers = [timer];
    await pi.type("/packager:check");
    await until(
      () => pi.executed.filter(([command]) => command === "timer").length === 2,
    );
    await new Promise((resolve) => setTimeout(resolve, 5));
    pi.state.timers = [{ ...timer, last_run: "failed" }];
    const notices = () =>
      pi.notes.filter(([text]) => text.includes("timer test failed"));
    tick!();
    await until(() => notices().length === 1);
    expect(notices()[0]![1]).toBe("error");
    tick!();
    await until(
      () => pi.executed.filter(([command]) => command === "timer").length === 4,
    );
    await new Promise((resolve) => setTimeout(resolve, 5));
    expect(notices()).toHaveLength(1);

    await pi.shortcuts["alt+k"].handler(pi.ctx);
    const y = pi.panels[0]
      .render(120)
      .findIndex((line: string) => line.includes("give its log to the agent"));
    expect(y).toBeGreaterThan(0);
    pi.panels[0].handleMouse({ type: "click", button: "left", x: 3, y });
    await until(() => pi.prompts.length === 1);
    expect(
      pi.executed.some((args) =>
        args.includes("--unit=packager-app-test.service"),
      ),
    ).toBe(true);
    expect(pi.prompts[0]).toContain("the cause");
  });
});
