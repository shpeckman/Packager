// Reads a project through the packager binary. Each host passes its own way to start a
// process; the data types live in the Claude mod's state contract, which may import nothing.

import type {
  Hook,
  Manifest,
  PreCommitHook,
  Project,
  Runner,
  Timer,
  UserConfig,
  Workflow,
} from "../claude/types";
import { suggest } from "./suggestions";

export type {
  Hook,
  Manifest,
  PreCommitHook,
  Project,
  Runner,
  Timer,
  UserConfig,
  Workflow,
} from "../claude/types";

/** A project whose manifest was read. */
export type Ready = Extract<Project, { state: "ready" }>;

export const BINARY = "packager";

export type Output = { exitCode: number; stdout: string; stderr: string };

/** Runs `packager ARGS` to its end. Rejects when the binary cannot be started. */
export type Exec = (args: readonly string[]) => Promise<Output>;

/** What reading a project needs from the host. */
export type Host = {
  exec: Exec;
  /** Returns those of *names* that are unset or empty in the environment. Values never leave the host. */
  unset: (names: readonly string[]) => Promise<string[]>;
  /** The names of the files in the folder. */
  files: (folder: string) => Promise<string[]>;
};

const INSTALL =
  "curl -fsSL https://raw.githubusercontent.com/shpeckman/Packager/main/install.sh | sh";
const MISSING = `packager was not found on PATH. Install it with: ${INSTALL}`;
const TOO_OLD = `The installed packager is too old for this plugin. Upgrade it with: ${INSTALL} -s -- --force`;

const MANIFEST = /(^|\/)packager\.(json|ya?ml)$/;

export function isManifest(path: string): boolean {
  return MANIFEST.test(path);
}

export function folderOf(path: string): string {
  return path.slice(0, Math.max(path.lastIndexOf("/"), 1));
}

/** The error text of a failed call, without the program's name. */
export function errorOf(output: Output): string {
  const text = output.stderr.trim() || output.stdout.trim();
  return (
    text.replace(/^packager: /, "") ||
    `packager exited with status ${output.exitCode}`
  );
}

async function json<T>(exec: Exec, args: readonly string[]): Promise<T> {
  const output = await exec(args);
  if (output.exitCode !== 0) throw new Error(errorOf(output));
  return JSON.parse(output.stdout) as T;
}

async function unsetSecrets(
  host: Host,
  manifest: Manifest,
  workflows: readonly Workflow[],
): Promise<string[]> {
  const names = [
    ...new Set([
      ...workflows.flatMap((workflow) => workflow.secrets),
      ...packageSecrets(manifest),
    ]),
  ];
  if (names.length === 0) return [];
  // Only a warning depends on this, and packager checks again before the first step.
  const unset = await host.unset(names).catch(() => []);
  if (unset.length === 0) return [];
  // A packager without stored secrets does not know the command.
  const stored = await json<{ names?: string[] }>(host.exec, [
    "secret",
    "list",
    folderOf(manifest.path),
    "--json",
  ])
    .then(({ names: known }) => known ?? [])
    .catch((): string[] => []);
  return unset.filter((name) => !stored.includes(name));
}

/** The names of the secrets that the packaging actions and a release need. */
export const packageSecrets = (manifest: Manifest): readonly string[] =>
  manifest.package?.secrets ?? [];

/** The user's command that releases a project; null when there is none. */
export function releaseCommand(
  config: Ready["config"],
): readonly string[] | null {
  return config === "unknown" || "problem" in config
    ? null
    : (config.package?.command ?? null);
}

/** How the user stores a secret. The value is asked for, so it is never part of a command line. */
export const storeHint = (names: readonly string[]): string =>
  `store with: packager secret set ${names.length === 1 ? names[0] : "NAME"}`;

/** Reads the project in *folder*. Never rejects: every failure is a state of its own. */
export async function readProject(
  host: Host,
  folder: string,
): Promise<Project> {
  const { exec } = host;
  let check: Output;
  try {
    check = await exec(["check", folder, "--json"]);
  } catch {
    return { state: "unavailable", problem: MISSING };
  }
  if (check.exitCode !== 0) {
    const problem = errorOf(check);
    if (/invalid option: --json/i.test(problem))
      return { state: "unavailable", problem: TOO_OLD };
    if (problem.startsWith("manifest not found")) return { state: "none" };
    return { state: "broken", problem };
  }

  try {
    const manifest = JSON.parse(check.stdout) as Manifest;
    const root = folderOf(manifest.path);
    const [workflows, timers, runners, hook, preCommit, config] =
      await Promise.allSettled([
        json<Workflow[]>(exec, ["run", "--list", "--json", folder]),
        json<Timer[]>(exec, ["timer", "list", "--json"]),
        json<Runner[]>(exec, ["runner", "list", "--json"]),
        json<Hook | null>(exec, ["hook", "show", folder, "--json"]),
        json<PreCommitHook | null>(exec, [
          "hook",
          "show",
          folder,
          "--pre-commit",
          "--json",
        ]),
        json<UserConfig>(exec, ["config", "--json"]),
      ]);
    if (workflows.status === "rejected") throw workflows.reason;
    const failed = [timers, runners].find(
      (result) => result.status === "rejected",
    );
    return {
      state: "ready",
      manifest,
      // A packager before 0.13.0 lists no inputs.
      workflows: workflows.value.map((workflow) => ({
        ...workflow,
        inputs: workflow.inputs ?? {},
      })),
      timers:
        timers.status === "fulfilled"
          ? timers.value.filter((timer) => timer.project === root)
          : [],
      runners:
        runners.status === "fulfilled"
          ? runners.value.filter((runner) => runner.project === root)
          : [],
      // A packager without `hook show` fails here, which is no problem of the project.
      hook: hook.status === "fulfilled" ? hook.value : "unknown",
      preCommit: preCommit.status === "fulfilled" ? preCommit.value : "unknown",
      config:
        config.status === "fulfilled"
          ? config.value
          : configProblem(messageOf(config.reason)),
      unset: await unsetSecrets(host, manifest, workflows.value),
      suggestions: suggest(
        workflows.value,
        await host.files(root).catch(() => []),
      ),
      problem:
        failed === undefined
          ? ""
          : messageOf((failed as PromiseRejectedResult).reason),
    };
  } catch (error) {
    return { state: "broken", problem: messageOf(error) };
  }
}

// A packager without user configuration does not know the command, which is no problem either.
function configProblem(problem: string): { problem: string } | "unknown" {
  return /configuration|config\.yml/.test(problem) ? { problem } : "unknown";
}

export function messageOf(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

/** *workflow* and those it needs, directly or through others, each once. */
export function planOf(
  workflow: Workflow,
  workflows: readonly Workflow[],
): Workflow[] {
  const plan = new Set([workflow]);
  // A set visits what is added while it is walked, and each workflow once.
  for (const { needs } of plan) {
    for (const other of workflows)
      if (needs.includes(other.name)) plan.add(other);
  }
  return [...plan];
}

/** The names of the inputs without a default that *workflow* and those it needs declare. */
export function requiredInputs(
  workflow: Workflow,
  workflows: readonly Workflow[],
): string[] {
  const names = planOf(workflow, workflows).flatMap(({ inputs }) =>
    Object.keys(inputs).filter((name) => inputs[name]?.default === null),
  );
  return [...new Set(names)];
}

/** The names of the secrets that *workflow* and those it needs declare. */
export function secretsOf(
  workflow: Workflow,
  workflows: readonly Workflow[],
): string[] {
  return [
    ...new Set(planOf(workflow, workflows).flatMap(({ secrets }) => secrets)),
  ];
}

const ORIGINS = {
  foreign: "not written by packager",
  changed: "changed by hand",
} as const;

/** The user's pre-commit commands; none when the configuration cannot be read. */
export function preCommitCommands(
  config: Ready["config"],
): readonly string[][] {
  return config === "unknown" || "problem" in config ? [] : config.pre_commit;
}

/**
 * What the pre-commit hook does, in a few words. Null for another program's hook
 * when the user has no commands that it could run.
 */
export function describePreCommit(
  hook: PreCommitHook,
  config: Ready["config"],
): string | null {
  if (hook.origin === "packager") return "runs your pre_commit commands";
  if (hook.origin === "changed") return ORIGINS.changed;
  if (preCommitCommands(config).length === 0) return null;
  return "owned by another program; it runs your commands if it calls `packager hook pre-commit || exit $?`";
}

/** The settings of the user's file, each in a few words. */
export function describeConfig(config: UserConfig): string[] {
  const { run, runner, init, pre_commit: commands } = config;
  return [
    ...(run.jobs > 1 ? [`jobs ${run.jobs}`] : []),
    ...(run.container === null ? [] : [`clean runs in ${run.container}`]),
    ...(run.status ? ["clean runs set a commit status"] : []),
    ...(config.exists
      ? [
          `runner interval ${runner.interval}s`,
          `init formats ${init.formats.join(" ")}`,
        ]
      : []),
    ...(config.package?.command
      ? [`release: ${config.package.command.join(" ")}`]
      : []),
    ...commands.map((command) => `pre-commit: ${command.join(" ")}`),
  ];
}

/** What the push hook does, in a few words. */
export function describeHook(hook: Hook, root: string): string {
  if (hook.origin !== "packager") return ORIGINS[hook.origin];
  const what =
    hook.workflow === null ? "follows the push rules" : `runs ${hook.workflow}`;
  return hook.project === null || hook.project === root
    ? what
    : `${what} of ${hook.project}`;
}

function inputLine(name: string, input: Workflow["inputs"][string]): string {
  const about = input.description ? `: ${input.description}` : "";
  return `  input ${name}${about} (${input.default === null ? "required" : `default "${input.default}"`})`;
}

/** The project as plain text, for hosts without a panel and for the model. */
export function describe(project: Project): string {
  switch (project.state) {
    case "none":
      return "No packager.json or packager.yml here. /packager:init creates one.";
    case "unavailable":
    case "broken":
      return project.problem;
    case "ready": {
      const {
        manifest,
        workflows,
        timers,
        runners,
        hook,
        preCommit,
        config,
        unset,
        problem,
      } = project;
      const lines = [
        `${manifest.name} ${manifest.version}`,
        `manifest: ${manifest.path}`,
      ];
      if (manifest.formats.length > 0)
        lines.push(`formats: ${manifest.formats.join(", ")}`);
      if (manifest.platforms.length > 0)
        lines.push(`platforms: ${manifest.platforms.join(", ")}`);
      for (const workflow of workflows) {
        lines.push(
          `workflow ${workflow.name}${workflow.description && `: ${workflow.description}`}`,
        );
        for (const [name, input] of Object.entries(workflow.inputs))
          lines.push(inputLine(name, input));
      }
      for (const timer of timers)
        lines.push(
          `timer ${timer.workflow}: ${timer.schedule}, last run ${timer.last_run}`,
        );
      for (const runner of runners) {
        lines.push(
          `runner ${runner.workflow}: ${runner.remote} ${runner.branches.join(", ")}, ${runner.active ? "active" : "stopped"}`,
        );
      }
      if (hook !== null && hook !== "unknown")
        lines.push(`push hook: ${describeHook(hook, folderOf(manifest.path))}`);
      const commit =
        preCommit === null || preCommit === "unknown"
          ? null
          : describePreCommit(preCommit, config);
      if (commit !== null) lines.push(`pre-commit hook: ${commit}`);
      if (config !== "unknown") {
        const settings =
          "problem" in config ? [config.problem] : describeConfig(config);
        if (settings.length > 0)
          lines.push(`user configuration: ${settings.join(", ")}`);
      }
      if (unset.length > 0)
        lines.push(
          `secrets not set: ${unset.join(", ")} (${storeHint(unset)})`,
        );
      if (problem !== "")
        lines.push(`timers or runners could not be listed: ${problem}`);
      return lines.join("\n");
    }
  }
}
