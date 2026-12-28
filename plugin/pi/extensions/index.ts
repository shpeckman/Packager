// Packager in pi: a panel, live runs, tools for the model and a check after manifest edits.

import { readdirSync, readFileSync, statSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { basename, join, resolve } from "node:path";

import type {
  ExtensionAPI,
  ExtensionContext,
  Theme,
} from "@earendil-works/pi-coding-agent";
import { Box, Text, type OverlayHandle } from "@earendil-works/pi-tui";

import { artifactsOf } from "../../shared/artifacts";
import {
  type Failure,
  failureNotice,
  failurePrompt,
  hasAutomation,
  newFailures,
  WATCH_INTERVAL,
} from "../../shared/failures";
import { reduce, type PanelEvent } from "../../shared/pages";
import type { PanelView } from "../../shared/panel";
import {
  BINARY,
  describe,
  errorOf,
  folderOf,
  isManifest,
  messageOf,
  readProject,
  type Host,
  type Output,
  type Project,
} from "../../shared/packager";
import {
  fixPrompt,
  isActive,
  lastLine,
  remember,
  report,
  summary,
  type Run,
} from "../../shared/run";
import {
  argsFor,
  isPrinting,
  NEEDS_SHELL,
  TOOLS,
  type ToolSpec,
} from "../../shared/tools";
import { PackagerPanel, SHORTCUT } from "./panel";
import { Runs } from "./runs";

const NAME = "packager";
const READ_TIMEOUT = 30_000;
// How long a closing session waits for Packager to remove its checkouts and containers.
const CLEANUP_TIMEOUT = 10_000;

const readText = (path: string): string =>
  readFileSync(new URL(path, import.meta.url), "utf8");

function card(text: string, theme: Theme): Box {
  const box = new Box(1, 1, (line) => theme.bg("customMessageBg", line));
  box.addChild(new Text(text, 0, 0));
  return box;
}

/** The names of the files in a folder; none when the folder cannot be read. */
function filesIn(folder: string): string[] {
  try {
    return readdirSync(folder);
  } catch {
    return [];
  }
}

/** The built packages in a folder; none when the folder cannot be read. */
function artifactsIn(folder: string) {
  const entries = filesIn(folder).map((name) => ({
    name,
    size: statSync(join(folder, name), { throwIfNoEntry: false })?.size ?? 0,
  }));
  return artifactsOf(entries, (name) => readFile(join(folder, name), "utf8"));
}

const answer = (text: string, isError = false) => ({
  content: [{ type: "text" as const, text }],
  details: {},
  isError,
});

export default function packager(pi: ExtensionAPI): void {
  const ended = new AbortController();
  let context: ExtensionContext | undefined;
  let project: Project = { state: "none" };
  let view: PanelView = { cwd: "", clean: false, page: { kind: "home" } };
  let hasManifest = false;
  let loaded: Promise<void> = Promise.resolve();
  let reads = 0;
  let watch: ReturnType<typeof setInterval> | undefined;
  let history: Run[] = [];
  // The run and status that were announced last.
  let announced = "";
  let panel: PackagerPanel | undefined;
  let handle: OverlayHandle | undefined;
  let closePanel: (() => void) | undefined;
  let redraw: (() => void) | undefined;

  const runs = new Runs((run) => {
    redraw?.();
    const state = `${run.id} ${run.status}`;
    if (state === announced || ended.signal.aborted) return;
    announced = state;
    const ui = context?.ui;
    // Typed as boolean, because the guard would leave no type for a finished run.
    const active: boolean = isActive(run);
    ui?.setStatus(NAME, active ? `${summary(run)} (${SHORTCUT})` : undefined);
    if (active) return;
    history = remember(history, run);
    redraw?.();
    ui?.notify(summary(run), run.status === "failed" ? "error" : "info");
    void refresh();
  });

  async function execute(
    [program = "", ...args]: readonly string[],
    cwd: string,
    signal: AbortSignal = ended.signal,
  ): Promise<Output> {
    const { code, stdout, stderr } = await pi.exec(program, args, {
      cwd,
      timeout: READ_TIMEOUT,
      signal,
    });
    // pi reports a program that it cannot start as one that failed.
    if (code !== 0 && /^spawn \S+ E[A-Z]+/.test(stderr))
      throw new Error(stderr.trim());
    return { exitCode: code, stdout, stderr };
  }

  const read = (args: readonly string[], cwd: string, signal?: AbortSignal) =>
    execute([BINARY, ...args], cwd, signal);

  async function refresh(): Promise<void> {
    const { cwd } = view;
    const turn = ++reads;
    const host: Host = {
      exec: (args) => read(args, cwd),
      unset: async (names) => names.filter((name) => !process.env[name]),
      files: async (folder) => filesIn(folder),
    };
    const next = await readProject(host, cwd);
    if (turn !== reads || ended.signal.aborted) return;
    const failures = newFailures(project, next);
    project = next;
    redraw?.();
    for (const failure of failures)
      context?.ui.notify(failureNotice(failure), "error");
  }

  function act(event: PanelEvent): void {
    const step = reduce(view, event, project);
    view = step.view;
    if (step.problem !== undefined) context?.ui.notify(step.problem, "warning");
    const { effect } = step;
    if (effect?.kind === "stop") {
      runs.stop();
    } else if (effect?.kind === "fix") {
      const run = [runs.current, ...history].find(
        (each) => each?.id === effect.id,
      );
      if (run) pi.sendUserMessage(fixPrompt(run), { deliverAs: "followUp" });
      focus(false);
    } else if (effect?.kind === "repair") {
      void repair(effect.failure);
      focus(false);
    } else if (effect?.kind === "prompt") {
      pi.sendUserMessage(effect.text, { deliverAs: "followUp" });
      focus(false);
    } else if (effect?.kind === "run") {
      const started = runs.launch(effect.args, effect.cwd ?? view.cwd);
      if ("problem" in started) context?.ui.notify(started.problem, "warning");
    } else if (effect?.kind === "print") {
      void printed(effect.args, view.cwd).then(act);
    } else if (effect?.kind === "refresh") {
      void refresh();
    } else if (effect?.kind === "list") {
      const { folder } = effect;
      void artifactsIn(folder).then((files) =>
        act({ kind: "listed", folder, files }),
      );
    }
    redraw?.();
  }

  async function repair(failure: Failure): Promise<void> {
    const text = await failurePrompt(failure, (command) =>
      execute(command, view.cwd),
    );
    if (!ended.signal.aborted)
      pi.sendUserMessage(text, { deliverAs: "followUp" });
  }

  /** The result of a command that only prints, for the page that shows it. */
  async function printed(args: string[], cwd: string): Promise<PanelEvent> {
    try {
      const output = await read(args, cwd);
      const ok = output.exitCode === 0;
      return {
        kind: "printed",
        args,
        ok,
        text: ok ? output.stdout : errorOf(output),
      };
    } catch (error) {
      return { kind: "printed", args, ok: false, text: messageOf(error) };
    }
  }

  function focus(isFocused: boolean): void {
    if (panel === undefined || handle === undefined) return;
    panel.isFocused = isFocused;
    if (isFocused) handle.focus();
    else handle.unfocus();
    redraw?.();
  }

  function openPanel(ctx: ExtensionContext): void {
    view = { ...view, page: { kind: "home" } };
    void refresh();
    void ctx.ui
      .custom<void>(
        (tui, theme, keys, done) => {
          closePanel = () => done();
          redraw = () => tui.requestRender();
          panel = new PackagerPanel(
            tui,
            theme,
            keys,
            () => ({ project, run: runs.current, history, view }),
            {
              act,
              refresh: () => void refresh(),
              focusChat: () => focus(false),
              close: () => done(),
            },
          );
          return panel;
        },
        {
          overlay: true,
          overlayOptions: {
            anchor: "top-right",
            width: "50%",
            minWidth: 60,
            margin: 1,
          },
          onHandle: (opened) => (handle = opened),
        },
      )
      .finally(() => {
        panel = handle = closePanel = redraw = undefined;
      });
  }

  /** Opens the panel, or closes it. The shortcut first gives an unfocused panel the keyboard. */
  function togglePanel(ctx: ExtensionContext, isCommand: boolean): void {
    if (panel === undefined) openPanel(ctx);
    else if (isCommand || panel.isFocused) closePanel?.();
    else focus(true);
  }

  function show(text: string): void {
    pi.sendMessage(
      { customType: NAME, content: text, display: true },
      { triggerTurn: false },
    );
  }

  async function print(args: readonly string[]): Promise<void> {
    let text: string;
    try {
      const output = await read(args, view.cwd);
      text = output.exitCode === 0 ? output.stdout.trimEnd() : errorOf(output);
    } catch (error) {
      text = messageOf(error);
    }
    if (!ended.signal.aborted) show(text);
  }

  async function showProject(): Promise<void> {
    await refresh();
    if (!ended.signal.aborted) show(describe(project));
  }

  /** Carries out `/packager:NAME ARGUMENTS`. Returns false to leave it to the prompt template. */
  async function command(
    name: string,
    text: string,
    ctx: ExtensionContext,
  ): Promise<boolean> {
    if (NEEDS_SHELL.test(text)) return false;
    const words = text.split(/\s+/).filter((word) => word !== "");
    switch (name) {
      case "help": {
        const help = /```text\n([\s\S]*?)\n```/.exec(
          readText("../commands/packager:help.md"),
        )?.[1];
        if (help === undefined) return false;
        pi.appendEntry(NAME, { text: help });
        return true;
      }
      case "panel":
        if (ctx.mode === "tui") togglePanel(ctx, true);
        else await showProject();
        return true;
      case "check":
        if (words.length === 0) await showProject();
        else await print(["check", ...words]);
        return true;
      case "stop":
        ctx.ui.notify(
          runs.stop()
            ? "Stopping. Packager cleans up first."
            : "Nothing is running.",
          "info",
        );
        return true;
      case "run":
      case "build":
      case "ci":
      case "package":
      case "inspect":
      case "verify":
      case "merge": {
        const args =
          name === "run" && words.length === 0
            ? ["run", "--list"]
            : [name, ...words];
        if (isPrinting(args)) {
          await print(args);
          return true;
        }
        const started = runs.launch(args, view.cwd);
        if ("problem" in started) ctx.ui.notify(started.problem, "warning");
        else
          ctx.ui.notify(
            `Started packager ${args.join(" ")}. ${SHORTCUT} shows the output, /packager:stop ends it.`,
            "info",
          );
        return true;
      }
      default:
        return false;
    }
  }

  async function runTool(
    args: readonly string[],
    cwd: string,
    signal: AbortSignal | undefined,
    onOutput: (run: Run) => void,
  ) {
    if (signal?.aborted)
      return answer("the call was cancelled before the run started", true);
    const started = runs.launch(args, cwd);
    if ("problem" in started) return answer(started.problem, true);

    const stop = () => void runs.stop();
    signal?.addEventListener("abort", stop, { once: true });
    const timer = setInterval(
      () => runs.current !== null && onOutput(runs.current),
      500,
    );
    try {
      const run = await started.done;
      return answer(report(run), run.status !== "passed");
    } finally {
      clearInterval(timer);
      signal?.removeEventListener("abort", stop);
    }
  }

  function addTool(tool: ToolSpec): void {
    pi.registerTool({
      name: `${NAME}_${tool.name}`,
      label: tool.title,
      description: tool.description,
      promptSnippet: tool.description.split(". ", 1)[0] ?? tool.title,
      // Plain JSON Schema, which is what pi's schema type stands for.
      parameters: tool.schema as never,
      annotations: { readOnlyHint: tool.effect === "reads" },
      renderCall(params, theme) {
        const made = argsFor(tool, params as Record<string, unknown>, ".");
        const text =
          "args" in made
            ? `${NAME} ${made.args.join(" ")}`
            : `${NAME} ${tool.name}`;
        return new Text(theme.bold(text), 0, 0);
      },
      async execute(_id, params, signal, onUpdate, ctx) {
        const made = argsFor(tool, params as Record<string, unknown>, ctx.cwd);
        if ("problem" in made) return answer(made.problem, true);
        if (tool.effect === "runs" && !isPrinting(made.args)) {
          return runTool(made.args, ctx.cwd, signal, (run) =>
            onUpdate?.(answer(`${summary(run)}\n${lastLine(run)}`)),
          );
        }
        try {
          const output = await read(made.args, ctx.cwd, signal);
          return output.exitCode === 0
            ? answer(output.stdout.trimEnd())
            : answer(errorOf(output), true);
        } catch (error) {
          return answer(messageOf(error), true);
        }
      },
    });
  }

  for (const tool of TOOLS) addTool(tool);

  pi.registerMessageRenderer(NAME, (message, _options, theme) =>
    card(String(message.content), theme),
  );
  pi.registerEntryRenderer<{ text: string }>(NAME, (entry, _options, theme) =>
    card(entry.data?.text ?? "", theme),
  );
  pi.registerShortcut(SHORTCUT, {
    description: "Open, focus or close the Packager panel",
    handler: (ctx) => togglePanel(ctx, false),
  });

  pi.on("session_start", async (_event, ctx) => {
    context = ctx;
    view = { cwd: ctx.cwd, clean: false, page: { kind: "home" } };
    loaded = refresh().then(() => {
      hasManifest = project.state === "ready" || project.state === "broken";
    });
    clearInterval(watch);
    watch = setInterval(() => {
      if (hasAutomation(project)) void refresh();
    }, WATCH_INTERVAL);
    watch.unref();
  });

  pi.on("session_shutdown", async () => {
    ended.abort();
    clearInterval(watch);
    closePanel?.();
    await runs.end(CLEANUP_TIMEOUT);
  });

  pi.on("before_agent_start", async (event) => {
    await loaded;
    if (hasManifest)
      event.systemPromptOptions.sections[NAME] = readText("../rules.md");
  });

  pi.on("input", async (event, ctx) => {
    const [, name, text] =
      /^\/packager:([a-z]+)(?:\s+([\s\S]*))?$/.exec(event.text.trim()) ?? [];
    if (name === undefined || event.source === "extension" || !ctx.hasUI)
      return { action: "continue" };
    return {
      action: (await command(name, text ?? "", ctx)) ? "handled" : "continue",
    };
  });

  pi.on("tool_result", async (event, ctx) => {
    if (
      (event.toolName !== "edit" && event.toolName !== "write") ||
      event.isError
    )
      return undefined;
    const given = event.input["path"];
    if (typeof given !== "string" || !isManifest(given)) return undefined;

    const path = resolve(ctx.cwd, given);
    let problem: string | undefined;
    try {
      const output = await read(
        ["check", folderOf(path), "--config", basename(path)],
        ctx.cwd,
      );
      if (output.exitCode !== 0)
        problem = `packager check rejects ${path}: ${errorOf(output)}`;
    } catch (error) {
      problem = `packager check did not run: ${messageOf(error)}`;
    }
    void refresh();
    return problem === undefined
      ? undefined
      : { content: [...event.content, { type: "text", text: problem }] };
  });
}
