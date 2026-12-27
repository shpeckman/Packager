// Starts Packager runs, one at a time, and keeps the state of the last one.
// `pi.exec` returns output only at the end, so a run has a process of its own.

import { spawn } from "node:child_process";

import { BINARY, messageOf } from "../../shared/packager";
import {
  appendOutput,
  breakRun,
  finishRun,
  isActive,
  nextRunId,
  startRun,
  stopRun,
  summary,
  type Exit,
  type Run,
} from "../../shared/run";
import { runTitle } from "../../shared/tools";

// A program that a step left behind can hold the output open after Packager has ended.
const OUTPUT_GRACE = 1_000;

type Active = { child: ReturnType<typeof open>; done: Promise<Run> };

function open(args: readonly string[], cwd: string) {
  return spawn(BINARY, [...args], { cwd, stdio: ["ignore", "pipe", "pipe"] });
}

export class Runs {
  private run: Run | null = null;
  private active: Active | undefined;
  private readonly onChange: (run: Run) => void;

  /** *onChange* hears of every piece of output and every new status. */
  constructor(onChange: (run: Run) => void) {
    this.onChange = onChange;
  }

  get current(): Run | null {
    return this.run;
  }

  /** Starts `packager ARGS` in *cwd*, unless another run is active. `done` never rejects. */
  launch(
    args: readonly string[],
    cwd: string,
  ): { done: Promise<Run> } | { problem: string } {
    if (isActive(this.run))
      return { problem: `${summary(this.run)}; stop it or wait for it first` };

    const now = Date.now();
    const run = startRun(
      nextRunId(this.run, now),
      runTitle(args),
      args,
      cwd,
      now,
    );
    let child: Active["child"];
    try {
      child = open(args, cwd);
    } catch (error) {
      const problem = `packager could not be started: ${messageOf(error)}`;
      this.change(breakRun(run, problem, Date.now()));
      return { problem };
    }
    const done = this.follow(child, run);
    this.active = { child, done };
    this.change(run);
    return { done };
  }

  /** Asks the active run to end; Packager cleans up first. Returns false when nothing runs. */
  stop(): boolean {
    if (!isActive(this.run)) return false;
    if (this.run.status === "running") {
      // Only Packager gets the signal, and only once: it ends the steps and removes its checkouts.
      this.active?.child.kill("SIGTERM");
      this.change(stopRun(this.run));
    }
    return true;
  }

  /** Stops the active run and waits for its cleanup, at most *limit* milliseconds. */
  async end(limit: number): Promise<void> {
    const done = this.active?.done;
    if (!this.stop() || done === undefined) return;
    let timer: ReturnType<typeof setTimeout> | undefined;
    await Promise.race([
      done,
      new Promise((resolve) => (timer = setTimeout(resolve, limit))),
    ]);
    clearTimeout(timer);
  }

  private change(run: Run): void {
    this.run = run;
    this.onChange(run);
  }

  private follow(child: Active["child"], started: Run): Promise<Run> {
    return new Promise((resolve) => {
      let isEnded = false;
      let grace: ReturnType<typeof setTimeout> | undefined;
      const latest = () => this.run ?? started;
      const end = (last: Run) => {
        isEnded = true;
        clearTimeout(grace);
        child.stdout.destroy();
        child.stderr.destroy();
        this.active = undefined;
        this.change(last);
        resolve(last);
      };
      const finish = (exit: Exit) => {
        if (!isEnded) end(finishRun(latest(), exit, Date.now()));
      };

      for (const stream of ["stdout", "stderr"] as const) {
        child[stream].setEncoding("utf8");
        child[stream].on("data", (text: string) => {
          if (!isEnded) this.change(appendOutput(latest(), stream, text));
        });
      }
      child.on("error", (error) => {
        // With a pid the process runs, and only a signal could not be sent.
        if (isEnded || child.pid !== undefined) return;
        end(
          breakRun(
            latest(),
            `packager could not be started: ${messageOf(error)}`,
            Date.now(),
          ),
        );
      });
      child.on("exit", (code, signal) => {
        if (!isEnded)
          grace = setTimeout(() => finish({ code, signal }), OUTPUT_GRACE);
      });
      child.on("close", (code, signal) => finish({ code, signal }));
    });
  }
}
