// The tools both hosts offer the model. Each one is a packager command line; the hosts add
// the prefix their tool names carry, run it, and return its output.

import { messageOf } from "./packager";

export type Input = Readonly<Record<string, unknown>>;

/**
 * What a call does: `reads` changes nothing, `writes` changes files without running code from
 * the project, and `runs` runs such code, so it goes through the session's one visible run.
 */
export type Effect = "reads" | "writes" | "runs";

export type ToolSpec = {
  name: string;
  title: string;
  description: string;
  /** JSON Schema of the input. */
  schema: {
    type: "object";
    properties: Record<string, unknown>;
    required?: string[];
    additionalProperties: false;
  };
  effect: Effect;
  /** The command line after `packager`. Throws on input that the schema cannot rule out. */
  args: (input: Input, cwd: string) => string[];
};

const text = (description: string) => ({
  type: "string",
  minLength: 1,
  description,
});
const texts = (description: string) => ({
  type: "array",
  items: { type: "string", minLength: 1 },
  description,
});
const flag = (description: string) => ({ type: "boolean", description });

const PROJECT = text("Project folder. Default: the working folder.");
const CONFIG = text(
  "Manifest file, when it is not packager.json or packager.yml in the project folder.",
);

// A value that starts with a dash would be read as an option.
export function value(input: Input, key: string): string | undefined {
  const given = input[key];
  if (given === undefined || given === null || given === "") return undefined;
  if (typeof given !== "string") throw new Error(`${key} must be a string`);
  if (given.startsWith("-"))
    throw new Error(`${key} must not start with a dash`);
  return given;
}

export function required(input: Input, key: string): string {
  const given = value(input, key);
  if (given === undefined) throw new Error(`${key} is required`);
  return given;
}

function values(input: Input, key: string): string[] {
  const given = input[key] ?? [];
  if (!Array.isArray(given))
    throw new Error(`${key} must be a list of strings`);
  return given.map((item) => required({ [key]: item }, key));
}

function artifacts(input: Input): string[] {
  const given = values(input, "artifacts");
  if (given.length === 0)
    throw new Error("artifacts must name at least one file");
  return given;
}

export function option(input: Input, key: string, name = `--${key}`): string[] {
  const given = value(input, key);
  return given === undefined ? [] : [name, given];
}

export function jobs(input: Input): string[] {
  const given = input["jobs"];
  if (given === undefined) return [];
  if (!(Number.isInteger(given) && (given as number) > 0))
    throw new Error("jobs must be a whole number above 0");
  return ["--jobs", String(given)];
}

// The workflow's inputs as `--input NAME=VALUE`. A value may be empty or start with a dash,
// since it is never an argument of its own.
export function inputs(input: Input): string[] {
  const given = input["inputs"] ?? {};
  if (typeof given !== "object" || Array.isArray(given))
    throw new Error("inputs must be an object of strings");
  return Object.entries(given).flatMap(([name, content]) => {
    if (name === "" || name.includes("="))
      throw new Error(`"${name}" is not an input name`);
    if (typeof content !== "string")
      throw new Error(`input ${name} must be a string`);
    return ["--input", `${name}=${content}`];
  });
}

const project = (input: Input, cwd: string) => value(input, "project") ?? cwd;

export const TOOLS: readonly ToolSpec[] = [
  {
    name: "check",
    title: "Check manifest",
    description:
      "Validate a Packager manifest without building. Returns the name, version, formats and platforms as JSON, or the error.",
    schema: {
      type: "object",
      properties: { project: PROJECT, config: CONFIG },
      additionalProperties: false,
    },
    effect: "reads",
    args: (input, cwd) => [
      "check",
      project(input, cwd),
      ...option(input, "config"),
      "--json",
    ],
  },
  {
    name: "workflows",
    title: "List workflows",
    description:
      "List the named workflows of a Packager manifest as JSON: description, needs, matrix, inputs, secret names and steps. " +
      "An input whose default is null must be given to run the workflow.",
    schema: {
      type: "object",
      properties: { project: PROJECT, config: CONFIG },
      additionalProperties: false,
    },
    effect: "reads",
    args: (input, cwd) => [
      "run",
      "--list",
      "--json",
      ...option(input, "config"),
      project(input, cwd),
    ],
  },
  {
    name: "inspect",
    title: "Inspect artifact",
    description:
      "List the contents, size and SHA-256 of a built artifact (.run, .tar.gz or .zip) as JSON.",
    schema: {
      type: "object",
      properties: { artifact: text("Path of the artifact.") },
      required: ["artifact"],
      additionalProperties: false,
    },
    effect: "reads",
    args: (input) => ["inspect", required(input, "artifact"), "--json"],
  },
  {
    name: "verify",
    title: "Verify artifacts",
    description:
      "Check the integrity of built artifacts and their SHA-256 sidecar files.",
    schema: {
      type: "object",
      properties: {
        artifacts: { ...texts("Paths of the artifacts."), minItems: 1 },
        require_checksum: flag("Fail when a sidecar file is missing."),
      },
      required: ["artifacts"],
      additionalProperties: false,
    },
    effect: "reads",
    args: (input) => [
      "verify",
      ...artifacts(input),
      ...(input["require_checksum"] === true ? ["--require-checksum"] : []),
    ],
  },
  {
    name: "merge",
    title: "Merge artifacts",
    description:
      "Verify artifacts that were built separately, such as one per platform, and write one SHA256SUMS beside them, " +
      "with an install.sh when the manifest names a repository. All artifacts must be in one folder with their sidecar files.",
    schema: {
      type: "object",
      properties: {
        artifacts: { ...texts("Paths of the artifacts."), minItems: 1 },
        project: PROJECT,
        config: CONFIG,
      },
      required: ["artifacts"],
      additionalProperties: false,
    },
    effect: "writes",
    args: (input, cwd) => [
      "merge",
      ...artifacts(input),
      "--project",
      project(input, cwd),
      ...option(input, "config"),
      "--json",
    ],
  },
  {
    name: "build",
    title: "Build packages",
    description:
      "Build the project's packages into its output folder. This runs the manifest's packaging actions. " +
      "With verify, every artifact is checked before the post-packaging actions run (packager ci).",
    schema: {
      type: "object",
      properties: {
        project: PROJECT,
        config: CONFIG,
        formats: texts(
          "Formats to build, of run, tar.gz and zip. Default: those of the manifest.",
        ),
        platforms: texts("Platforms to build. Default: those of the manifest."),
        verify: flag("Verify every artifact."),
        reproducible: flag(
          "Build twice and compare the digests; implies verify.",
        ),
      },
      additionalProperties: false,
    },
    effect: "runs",
    args: (input, cwd) => {
      const isReproducible = input["reproducible"] === true;
      return [
        input["verify"] === true || isReproducible ? "ci" : "build",
        project(input, cwd),
        ...option(input, "config"),
        ...values(input, "formats").flatMap((format) => ["--format", format]),
        ...values(input, "platforms").flatMap((platform) => [
          "--platform",
          platform,
        ]),
        ...(isReproducible ? ["--reproducible"] : []),
      ];
    },
  },
  {
    name: "run",
    title: "Run workflow",
    description:
      "Run a named workflow of the manifest with the workflows it needs, and wait for the result. " +
      "The user sees the output live. This runs the commands in the manifest.",
    schema: {
      type: "object",
      properties: {
        workflow: text("Name of the workflow."),
        inputs: {
          type: "object",
          additionalProperties: { type: "string" },
          description:
            "Values by name for the inputs that the workflow and those it needs declare.",
        },
        project: PROJECT,
        config: CONFIG,
        clean: flag(
          "Run in a temporary checkout of the last commit instead of the working tree.",
        ),
        revision: text(
          "Run in a temporary checkout of this commit, branch or tag.",
        ),
        container: text(
          "Podman image to run every step in; needs clean or revision.",
        ),
        jobs: {
          type: "integer",
          minimum: 1,
          description:
            "Workflows to run at once. Default: the user's setting, else 1.",
        },
        no_container: flag("Ignore the container of the user configuration."),
        no_status: flag(
          "Set no commit status, even if the user configuration asks for one.",
        ),
        no_user_config: flag("Ignore the user configuration."),
        dry_run: flag("Print the plan without running anything."),
      },
      required: ["workflow"],
      additionalProperties: false,
    },
    effect: "runs",
    args: (input, cwd) => [
      "run",
      required(input, "workflow"),
      project(input, cwd),
      ...option(input, "config"),
      ...inputs(input),
      ...(input["clean"] === true ? ["--clean"] : []),
      ...option(input, "revision"),
      ...option(input, "container"),
      ...jobs(input),
      ...(input["no_container"] === true ? ["--no-container"] : []),
      ...(input["no_status"] === true ? ["--no-status"] : []),
      ...(input["no_user_config"] === true ? ["--no-user-config"] : []),
      ...(input["dry_run"] === true ? ["--dry-run"] : []),
    ],
  },
];

/** Options that make Packager print something instead of running it. */
const PRINTING: ReadonlySet<string> = new Set([
  "--list",
  "--dry-run",
  "--help",
  "-h",
  "--json",
]);

/** Whether a command line only prints its answer, so that it needs no live output. */
export function isPrinting(args: readonly string[]): boolean {
  return (
    args.some((word) => PRINTING.has(word)) ||
    TOOLS.some(({ name, effect }) => name === args[0] && effect !== "runs")
  );
}

/** Matches text that only a shell reads correctly: quotes, variables and file patterns. */
export const NEEDS_SHELL = /["'\\$`*?[{~]/;

/** The title of a run in the panel, such as `run test`. */
export function runTitle(args: readonly string[]): string {
  return args[0] === "run" ? `run ${args[1]}` : (args[0] ?? "");
}

/** The command line for a call, or the reason why its input is refused. */
export function argsFor(
  tool: Pick<ToolSpec, "args">,
  input: Input,
  cwd: string,
): { args: string[] } | { problem: string } {
  try {
    return { args: tool.args(input, cwd) };
  } catch (error) {
    return { problem: messageOf(error) };
  }
}
