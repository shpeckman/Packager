import type { EngineInterface } from "claude-code";

import { BINARY } from "../../shared/packager";
import type { Host, Output } from "../../shared/packager";

// Prints the names among its arguments that are unset or empty. The values stay in that process.
const UNSET =
  'for name; do [ -n "$(printenv "$name")" ] || printf "%s\\n" "$name"; done';

/** Runs a program that only reads, to its end. */
export async function execute(
  $: EngineInterface,
  command: readonly string[],
  cwd?: string,
): Promise<Output> {
  const { exitCode, stdout, stderr } = await $.process.run(
    [...command],
    cwd === undefined ? {} : { cwd },
  );
  return { exitCode, stdout, stderr };
}

/** Runs a packager command that only reads, to its end. */
export function cli(
  $: EngineInterface,
  args: readonly string[],
  cwd?: string,
): Promise<Output> {
  return execute($, [BINARY, ...args], cwd);
}

/** Returns what reading a project needs from the session. */
export function host($: EngineInterface): Host {
  return {
    exec: (args) => cli($, args),
    unset: async (names) => {
      if (names.length === 0) return [];
      const { stdout } = await $.process.run(
        ["sh", "-c", UNSET, "sh", ...names],
        {},
      );
      return stdout.split("\n").filter((name) => name !== "");
    },
    files: async (folder) =>
      (await $.fs.list(folder)).map((entry) => entry.name),
  };
}
