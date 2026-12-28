import type { EngineInterface, On, Register } from "claude-code";

import { WATCH_INTERVAL } from "../../shared/failures";
import {
  describe,
  errorOf,
  folderOf,
  isManifest,
  messageOf,
} from "../../shared/packager";
import { report } from "../../shared/run";
import {
  argsFor,
  type Effect,
  isPrinting,
  NEEDS_SHELL,
  TOOLS,
} from "../../shared/tools";
import { cli } from "./cli";
import { registerPanel, toggle } from "./panel";
import { follow, launch, settle, showAgain, start, stop } from "./runs";
import { folder, refresh, showFolder, watch } from "./state";

// The engine spells a plugin's tool `mcp__PLUGIN__NAME`.
const OWN_TOOL = /^mcp__packager__(.+)$/;
// What the engine is told about a tool, by its effect.
const EFFECTS = {
  reads: { isReadOnly: true, isConcurrencySafe: true },
  writes: {},
  runs: { runsCode: true },
} as const satisfies Record<Effect, object>;

// A failing hook must not take the command, prompt or tool call down with it.
function passOn<E, R>(
  _$: EngineInterface,
  e: E,
  next: { (e: E): R; called: boolean },
): R {
  return next(e);
}

async function stopRun($: EngineInterface): Promise<string> {
  return (await stop($))
    ? "Stopping. Packager cleans up first."
    : "Nothing is running.";
}

/**
 * Commands that run at once while Claude works. Markdown commands always wait for the turn to end,
 * and a registered name cannot hold a colon, so these stand beside `/packager:panel` and `/packager:stop`.
 */
const IMMEDIATE = [
  {
    name: "packager-panel",
    description: "Open or close the Packager panel, also while Claude works",
  },
  {
    name: "packager-stop",
    description: "Stop the active Packager run, also while Claude works",
  },
];

async function addCommands($: EngineInterface): Promise<void> {
  for (const { name, description } of IMMEDIATE) {
    try {
      await $.command.register({ name, description, immediate: true });
    } catch (error) {
      await $.ui.toast(
        `packager: /${name} is not available: ${messageOf(error)}`,
      );
    }
  }
}

function registerCommands(on: On): void {
  on("command.run", { command: "packager-panel" }, async ($) => ({
    text: await toggle($),
  })).catch(passOn);
  on("command.run", { command: "packager-stop" }, async ($) => ({
    text: await stopRun($),
  })).catch(passOn);

  on("command.run", { command: "packager:help" }, async ($, e, next) => {
    const help = /```text\n([\s\S]*?)\n```/.exec(
      await $.fs.read(`${$.plugin.root}/claude/commands/help.md`),
    )?.[1];
    return help === undefined
      ? next(e)
      : { text: help, isTextDisplayOnly: true };
  }).catch(passOn);

  on("command.run", { command: "packager:check" }, async ($, e, next) =>
    e.args.trim() === "" ? { text: describe(await refresh($)) } : next(e),
  ).catch(passOn);

  on("command.run", { command: "packager:stop" }, async ($) => ({
    text: await stopRun($),
  })).catch(passOn);

  for (const name of [
    "run",
    "build",
    "ci",
    "package",
    "inspect",
    "verify",
    "merge",
  ] as const) {
    on("command.run", { command: `packager:${name}` }, async ($, e, next) => {
      // Quoting is the shell's business: the markdown command handles it.
      if (NEEDS_SHELL.test(e.args)) return next(e);
      const given = e.args.split(/\s+/).filter((word) => word !== "");
      const args = [
        name,
        ...(name === "run" && given.length === 0 ? ["--list"] : given),
      ];
      const cwd = await folder($);
      if (isPrinting(args)) {
        const output = await cli($, args, cwd);
        return {
          text:
            output.exitCode === 0 ? output.stdout.trimEnd() : errorOf(output),
          exitCode: output.exitCode,
        };
      }
      const started = await start($, args, cwd);
      return "problem" in started
        ? { text: started.problem, exitCode: 1 }
        : {
            text: `Started packager ${args.join(" ")}. /packager-panel shows the output, /packager-stop ends it.`,
          };
    }).catch(passOn);
  }
}

function registerTools(on: On): void {
  on("tool.run", { tool: OWN_TOOL }, async ($, e, next) => {
    const name = OWN_TOOL.exec(e.tool)?.[1];
    const tool = TOOLS.find((candidate) => candidate.name === name);
    if (tool === undefined) return next(e);

    const cwd = await folder($);
    const made = argsFor(tool, e as unknown as Record<string, unknown>, cwd);
    if ("problem" in made) return { deny: made.problem };
    if (tool.effect !== "runs" || isPrinting(made.args)) {
      const output = await cli($, made.args, cwd);
      return output.exitCode === 0
        ? { result: output.stdout.trimEnd() }
        : { deny: errorOf(output) };
    }
    const launched = await launch($, made.args, cwd);
    if ("problem" in launched) return { deny: launched.problem };
    const run = await follow($, next.signal);
    return run.status === "passed"
      ? { result: report(run) }
      : { deny: report(run) };
  }).catch((_$, e) => ({ deny: `${e.tool} failed inside the plugin` }));
}

async function addTools($: EngineInterface): Promise<void> {
  for (const tool of TOOLS) {
    await $.tool.register({
      name: tool.name,
      title: `Packager: ${tool.title}`,
      description: tool.description,
      inputSchema: tool.schema,
      searchHint: `packager ${tool.title.toLowerCase()}`,
      ...EFFECTS[tool.effect],
    });
  }
}

export const register: Register = (on) => {
  let rules: Promise<string> | undefined;
  // Fixed for the session, so that the system prompt stays the same.
  let hasManifest = false;
  let isWatching = false;

  registerPanel(on);
  registerCommands(on);
  registerTools(on);

  on("session.start", async ($, e, next) => {
    await showFolder($, e.cwd);
    await addCommands($);
    await settle($).catch((error) =>
      $.ui.toast(`packager: ${messageOf(error)}`),
    );
    await addTools($);
    const project = await refresh($);
    hasManifest = project.state === "ready" || project.state === "broken";
    if (!isWatching) {
      isWatching = true;
      $.clock.every(WATCH_INTERVAL, () => {
        void watch($).catch(() => {});
      });
    }
    return next(e);
  }).catch(passOn);

  // No `session.start` follows a `/clear`.
  on("session.end", async ($, e, next) => {
    const ended = await next(e);
    if (e.reason === "clear") {
      $.clock.after(0, () => {
        void showAgain($).catch(() => {});
      });
    }
    return ended;
  }).catch(passOn);

  on("prompt.compose", async ($, e, next) => {
    const composed = await next(e);
    if (!hasManifest || e.traits.includes("bare")) return composed;
    rules ??= $.fs.read(`${$.plugin.root}/claude/rules.md`);
    return {
      ...composed,
      sections: [
        ...composed.sections,
        { id: "packager:rules", text: await rules, scope: "session" as const },
      ],
    };
  }).catch(passOn);

  // A broken manifest is reported with the edit that broke it.
  on("tool.call", { tool: ["Edit", "Write"] }, async ($, e, next) => {
    const ran = await next(e);
    const path =
      "file_path" in e && typeof e.file_path === "string" ? e.file_path : "";
    if (!isManifest(path) || ran.deny !== undefined || ran.isError === true)
      return ran;
    try {
      const output = await cli($, [
        "check",
        folderOf(path),
        "--config",
        path.slice(path.lastIndexOf("/") + 1),
      ]);
      void refresh($).catch(() => {});
      if (output.exitCode === 0) return ran;
      return {
        ...ran,
        context: [
          ...(ran.context ?? []),
          `packager check rejects ${path}: ${errorOf(output)}`,
        ],
      };
    } catch (error) {
      $.ui.toast(`packager check did not run: ${messageOf(error)}`);
      return ran;
    }
  }).catch(passOn);
};
