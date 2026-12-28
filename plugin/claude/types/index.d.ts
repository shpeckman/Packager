/** What `packager check --json` prints; `path` is the manifest file. */
export type Manifest = {
  path: string;
  name: string;
  version: string;
  description: string;
  formats: string[];
  platforms: string[];
  repository: string | null;
  /** Missing before Packager 0.16.0. */
  package?: { release: boolean; secrets: string[] };
};

export type WorkflowStep = { name: string; run: string[] };

/** One entry of `packager run --list --json`. */
export type Workflow = {
  name: string;
  description: string;
  needs: string[];
  matrix: Record<string, string[]>;
  /** By name. An input whose default is null must be given. */
  inputs: Record<
    string,
    { description: string | null; default: string | null }
  >;
  secrets: string[];
  steps: WorkflowStep[];
};

/** One entry of `packager timer list --json`; `missing` marks a project folder that is gone. */
export type Timer = {
  unit: string;
  workflow: string;
  project: string;
  missing: boolean;
  schedule: string;
  next_run: string | null;
  last_run: "unknown" | "running" | "passed" | "failed";
  changed: boolean;
};

export type RunnerRun = {
  commit: string;
  result: "passed" | "failed";
  finished: string;
};

/** One entry of `packager runner list --json`; `runs` maps a branch to its last run. */
export type Runner = {
  unit: string;
  workflow: string;
  project: string;
  missing: boolean;
  remote: string;
  branches: string[];
  active: boolean;
  runs: Record<string, RunnerRun>;
  changed: boolean;
};

/**
 * What `packager hook show --json` prints for an installed push hook. `changed` marks a hook of
 * Packager that was edited by hand, `foreign` one that Packager did not write. The workflow and
 * the project are known only for `packager`; without a workflow the hook follows the push rules.
 */
export type Hook = {
  path: string;
  origin: "packager" | "changed" | "foreign";
  workflow: string | null;
  project: string | null;
};

/** What `packager hook show --pre-commit --json` prints for an installed pre-commit hook. */
export type PreCommitHook = Pick<Hook, "path" | "origin">;

/**
 * What `packager config --json` prints: the values in effect, defaults included. `exists` tells
 * whether the user has the file, `interval` is in seconds.
 */
export type UserConfig = {
  path: string;
  exists: boolean;
  run: { jobs: number; container: string | null; status: boolean };
  runner: { interval: number };
  init: { formats: string[] };
  pre_commit: string[][];
  /** What `packager package` starts. Missing before Packager 0.16.0. */
  package?: { command: string[] | null };
};

/**
 * A folder as Packager sees it. `unavailable` means that the binary is missing or too old,
 * `broken` that the manifest is invalid. `problem` in `ready` tells why timers or runners
 * could not be listed, and is empty otherwise. `hook` is null without a push hook and `unknown`
 * when it could not be read, and so is `preCommit`. `config` holds a `problem` when the user's
 * file is invalid, and is `unknown` for a packager without user configuration.
 * `unset` names the secrets that neither the session's environment nor Packager's store has.
 * `suggestions` are workflows the manifest could get.
 */
export type Project =
  | { state: "none" }
  | { state: "unavailable"; problem: string }
  | { state: "broken"; problem: string }
  | {
      state: "ready";
      manifest: Manifest;
      workflows: Workflow[];
      timers: Timer[];
      runners: Runner[];
      hook: Hook | "unknown" | null;
      preCommit: PreCommitHook | "unknown" | null;
      config: UserConfig | { problem: string } | "unknown";
      unset: string[];
      suggestions: Suggestion[];
      problem: string;
    };

/** A workflow the project lacks: *file* shows its toolchain and *command* is the usual command. */
export type Suggestion = {
  kind: "tests" | "format";
  file: string;
  command: string;
};

export type RunStatus =
  | "running"
  | "stopping"
  | "passed"
  | "failed"
  | "stopped";

/** One Packager run with the end of its output. Times are milliseconds since the epoch. */
export type Run = {
  id: number;
  title: string;
  args: string[];
  cwd: string;
  status: RunStatus;
  startedAt: number;
  endedAt: number | null;
  /** Complete lines, oldest first; `dropped` counts the older ones that were let go. */
  lines: string[];
  dropped: number;
  /** The unfinished last line of each stream. */
  partial: { stdout: string; stderr: string };
};

/** What the panel shows: the project's folder, whether runs use a clean checkout, and the last run. */
export type PanelView = { cwd: string; clean: boolean; page: PanelPage };

/** A built package in the output folder; *sha256* comes from the checksum file beside it. */
export type Artifact = { name: string; bytes: number; sha256: string | null };

/** One page of the panel. */
export type PanelPage =
  | { kind: "home" }
  | { kind: "workflow"; draft: RunDraft }
  | { kind: "run"; id: number }
  | { kind: "build"; draft: BuildDraft }
  | { kind: "release"; draft: ReleaseDraft }
  | {
      kind: "artifacts";
      isListed: boolean;
      files: Artifact[];
      chosen: string[];
    }
  /** Asks before a command that changes the user's machine. */
  | { kind: "confirm"; title: string; args: string[]; back: PanelPage }
  | {
      kind: "output";
      title: string;
      args: string[];
      status: "running" | "passed" | "failed";
      lines: string[];
      back: PanelPage;
    };

/** What the build page starts: the checked formats, platforms and checks. */
export type BuildDraft = {
  formats: string[];
  platforms: string[];
  verify: boolean;
  reproducible: boolean;
};

/** What the release page starts. Without a *level* the release command decides; *local* only builds. */
export type ReleaseDraft = {
  level: "" | ReleaseLevel;
  publish: boolean;
  local: boolean;
};

export type ReleaseLevel = "patch" | "minor" | "major";

/** What the user filled in for a run. *inputs* holds only given values: an empty text is a value, a missing name is not. */
export type RunDraft = {
  workflow: string;
  inputs: Record<string, string>;
  revision: string;
  container: string;
  jobs: string;
  /** When a timer for the workflow is to run. */
  schedule: string;
  /** The branches a runner is to watch, separated by spaces. */
  branches: string;
};

declare module "claude-code" {
  interface PluginState {
    packager: {
      project: Shaped<Project>;
      run: Shaped<Run | null>;
      history: Shaped<Run[]>;
      view: Shaped<PanelView>;
    };
  }
}
