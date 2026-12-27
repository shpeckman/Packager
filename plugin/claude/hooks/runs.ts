// The session's one Packager run. The process is held open so that it may outlast the
// ten minutes of `$.process.run`, and stopped with SIGTERM so that Packager removes its
// checkouts and containers.

import type { EngineInterface } from "claude-code";

import { BINARY, messageOf } from "../../shared/packager";
import {
  appendOutput,
  breakRun,
  finishRun,
  isActive,
  nextRunId,
  remember,
  startRun,
  stopRun,
  summary,
} from "../../shared/run";
import type { Run } from "../../shared/run";
import { runTitle } from "../../shared/tools";
import { detached } from "./launcher";
import { refresh, showHistory, shownHistory, shownRun, showRun } from "./state";

type Child = Awaited<ReturnType<EngineInterface["process"]["open"]>>["token"];

let current: Run | null = null;
// The ended runs, kept here as well because `/clear` empties the state.
let history: Run[] = [];
let child: Child | undefined;
// Set before the first await, so that of two calls at once only one starts.
let isLaunching = false;
let publishing: Promise<void> | undefined;
let isStale = false;

// Output can arrive faster than the state is written, so pieces share a write.
function publish($: EngineInterface): Promise<void> {
  isStale = true;
  publishing ??= (async () => {
    while (isStale) {
      isStale = false;
      await showRun($, current);
    }
  })().finally(() => {
    publishing = undefined;
  });
  return publishing;
}

/** Shows how the run ended and adds it to the history. */
async function conclude($: EngineInterface, run: Run): Promise<void> {
  history = remember(history, run);
  await publish($);
  await showHistory($, history);
}

/** Starts `packager ARGS`, or tells why it cannot. `follow` must be called after it. */
export async function launch(
  $: EngineInterface,
  args: readonly string[],
  cwd: string,
): Promise<{ run: Run } | { problem: string }> {
  if (isActive(current))
    return { problem: `${summary(current)}; stop it or wait for it first` };
  if (isLaunching)
    return { problem: "another run is starting; wait for it first" };
  isLaunching = true;
  try {
    return await open($, args, cwd);
  } finally {
    isLaunching = false;
  }
}

async function open(
  $: EngineInterface,
  args: readonly string[],
  cwd: string,
): Promise<{ run: Run } | { problem: string }> {
  const now = await $.clock.now();
  const run = startRun(
    nextRunId(current ?? history[0] ?? null, now),
    runTitle(args),
    args,
    cwd,
    now,
  );
  current = run;
  try {
    const { token } = await $.process.open({
      argv: detached([BINARY, ...args]),
      cwd,
    });
    child = token;
    await $.process.end({ token });
  } catch (error) {
    current = breakRun(
      run,
      `packager could not be started: ${messageOf(error)}`,
      now,
    );
    // Closing ends a process that was opened but cannot be followed.
    if (child !== undefined)
      await $.process.close({ token: child }).catch(() => {});
    child = undefined;
    await conclude($, current);
    return { problem: current.lines.at(-1) ?? "" };
  }
  await publish($);
  return { run };
}

/** Reads the started run to its end. When *signal* aborts, the run is stopped and still read to its end. */
export async function follow(
  $: EngineInterface,
  signal?: AbortSignal,
): Promise<Run> {
  const token = child;
  if (token === undefined || current === null)
    throw new Error("no run was started");
  try {
    while (true) {
      const piece = await $.process.read({ token });
      if ("exit" in piece) {
        current = finishRun(current, piece.exit, await $.clock.now());
        break;
      }
      if ("text" in piece)
        current = appendOutput(current, piece.stream, piece.text);
      void publish($).catch(() => {});
    }
  } catch (error) {
    if (signal?.aborted) {
      // The turn is over but the process is not: end it outside of this dispatch.
      $.clock.after(0, () => {
        void stop($)
          .then(() => follow($))
          .catch(() => {});
      });
      return current;
    }
    current = breakRun(
      current,
      `the output could not be read: ${messageOf(error)}`,
      await $.clock.now(),
    );
  }
  child = undefined;
  await $.process.close({ token }).catch(() => {});
  await conclude($, current);
  $.ui.toast(summary(current));
  void refresh($).catch(() => {});
  return current;
}

/** Starts a run that outlives the dispatch it was asked for in. */
export async function start(
  $: EngineInterface,
  args: readonly string[],
  cwd: string,
): Promise<{ run: Run } | { problem: string }> {
  const launched = await launch($, args, cwd);
  if ("run" in launched) {
    $.clock.after(0, () => {
      void follow($).catch(() => {});
    });
  }
  return launched;
}

/** Asks the active run to stop; false when there is none. */
export async function stop($: EngineInterface): Promise<boolean> {
  if (child === undefined || !isActive(current)) return false;
  // A second signal could disturb the cleanup.
  if (current.status !== "running") return true;
  current = stopRun(current);
  await $.process.signal({ token: child, signal: "SIGTERM", to: "child" });
  await publish($);
  return true;
}

/** Shows the runs again after `/clear`, which empties the state while the process goes on. */
export async function showAgain($: EngineInterface): Promise<void> {
  if (current !== null) await publish($);
  if (history.length > 0) await showHistory($, history);
}

/** A reload ends the process but keeps the state, which would show a run that is gone. */
export async function settle($: EngineInterface): Promise<void> {
  if (history.length === 0) history = await shownHistory($);
  const shown = await shownRun($);
  if (child !== undefined || !isActive(shown)) return;
  current = breakRun(
    stopRun(shown),
    "the session ended this run",
    await $.clock.now(),
  );
  await conclude($, current);
}
