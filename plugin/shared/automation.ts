// The commands that install and remove timers, runners and the push hook. They change the
// user's machine, so only the panel offers them, after a confirmation, and never the model.

import {
  argsFor,
  inputs,
  jobs,
  option,
  required,
  value,
  type Input,
} from "./tools";

type Made = ReturnType<typeof argsFor>;

export type Installation = "timer" | "runner" | "hook";

const words = (text: string): string[] =>
  text.split(/[\s,]+/).filter((word) => word !== "");

const COMMON = (input: Input): string[] => [
  ...inputs(input),
  ...jobs(input),
  ...option(input, "container"),
];

// The options each kind takes beside the workflow and the project. A runner and the hook
// always run in a clean checkout, so they take no revision.
const OPTIONS: Readonly<Record<Installation, (input: Input) => string[]>> = {
  timer: (input) => [
    "--schedule",
    required(input, "schedule"),
    ...(input["clean"] === true ? ["--clean"] : []),
    ...option(input, "revision"),
    ...COMMON(input),
  ],
  runner: (input) => [
    ...words(value(input, "branches") ?? "").flatMap((branch) => [
      "--branch",
      required({ branch }, "branch"),
    ]),
    ...COMMON(input),
  ],
  hook: COMMON,
};

/** The command that installs *kind* for the workflow in *input*, for the project in *root*. */
export function installArgs(
  kind: Installation,
  input: Input,
  root: string,
): Made {
  const args = (given: Input) => [
    kind,
    "install",
    required(given, "workflow"),
    root,
    ...OPTIONS[kind](given),
  ];
  return argsFor({ args }, input, root);
}

/** The command that installs the push hook for the push rules of the manifest. */
export const installRules = (root: string): string[] => [
  "hook",
  "install",
  "--rules",
  root,
];

/** The command that installs or removes the hook for the user's `pre_commit` commands. */
export const preCommitArgs = (
  action: "install" | "uninstall",
  root: string,
): string[] => ["hook", action, "--pre-commit", root];

/** The command that removes the timer or runner of *workflow*, or the push hook. */
export const uninstallArgs = (
  kind: Installation,
  root: string,
  workflow?: string,
): string[] =>
  workflow === undefined
    ? [kind, "uninstall", root]
    : [kind, "uninstall", workflow, root];

/** Whether a command changes what is installed, so that the panel must read it again. */
export const isAutomation = (args: readonly string[]): boolean =>
  Object.hasOwn(OPTIONS, args[0] ?? "");
