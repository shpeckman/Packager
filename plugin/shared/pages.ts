// The pages behind the panel's first one, and what each action does to the panel. Nothing here
// touches a host: `reduce` returns the next view and the effect that the host carries out.

import type { Failure } from "./failures";
import type {
  Artifact,
  BuildDraft,
  PanelPage,
  PanelView,
  Project,
  ReleaseDraft,
  ReleaseLevel,
  Run,
  RunDraft,
  Workflow,
} from "../claude/types";
import { artifactNote } from "./artifacts";
import { installArgs, isAutomation, type Installation } from "./automation";
import {
  folderOf,
  packageSecrets,
  planOf,
  releaseCommand,
  requiredInputs,
  secretsOf,
  storeHint,
  type Ready,
} from "./packager";
import { endedRows, runSpans, section, span } from "./rows";
import type { Action, Choice, FieldRef, Row, RunOption } from "./rows";
import { suggestionPrompt, suggestionTitle } from "./suggestions";
import { argsFor, TOOLS, type ToolSpec } from "./tools";

const [RUN, BUILD, INSPECT, VERIFY, MERGE] = [
  "run",
  "build",
  "inspect",
  "verify",
  "merge",
].map((name) => TOOLS.find((tool) => tool.name === name)!) as [
  ToolSpec,
  ToolSpec,
  ToolSpec,
  ToolSpec,
  ToolSpec,
];

type OutputPage = Extract<PanelPage, { kind: "output" }>;

/** What the host does after an action. `print` runs a short command and answers with a `printed` event. */
export type PanelEffect =
  // Without *cwd* the run starts in the folder of the view.
  | { kind: "run"; args: string[]; cwd?: string }
  | { kind: "print"; args: string[] }
  | { kind: "list"; folder: string }
  | { kind: "refresh" }
  | { kind: "stop" }
  | { kind: "fix"; id: number }
  | { kind: "repair"; failure: Failure }
  | { kind: "prompt"; text: string; title: string };

/** An action of the user, or the result of a `print` effect. */
export type PanelEvent =
  | Action
  | { kind: "printed"; args: string[]; ok: boolean; text: string }
  | { kind: "listed"; folder: string; files: Artifact[] };

const HOME: PanelPage = { kind: "home" };
const OUTPUT_TONES = {
  running: "accent",
  passed: "success",
  failed: "error",
} as const;

const isGiven = (draft: RunDraft, input: string): boolean =>
  Object.hasOwn(draft.inputs, input);

function missingInputs(project: Ready, draft: RunDraft): string[] {
  const workflow = project.workflows.find(
    ({ name }) => name === draft.workflow,
  );
  return workflow === undefined
    ? []
    : requiredInputs(workflow, project.workflows).filter(
        (name) => !isGiven(draft, name),
      );
}

/** The page to show for *page*: the first one when its workflow is not in *project*. */
export function pageOf(page: PanelPage, project: Project): PanelPage {
  if (page.kind === "build" || page.kind === "artifacts")
    return project.state === "ready" ? page : HOME;
  if (page.kind === "release")
    return project.state === "ready" && releaseCommand(project.config) !== null
      ? page
      : HOME;
  if (page.kind !== "workflow") return page;
  const isKnown =
    project.state === "ready" &&
    project.workflows.some(({ name }) => name === page.draft.workflow);
  return isKnown ? page : HOME;
}

function inputRows(workflow: Workflow, project: Ready, draft: RunDraft): Row[] {
  // A workflow and one it needs may declare the same input; the nearest declaration describes it.
  const inputs = new Map<string, Workflow["inputs"][string]>();
  for (const each of planOf(workflow, project.workflows)) {
    for (const [name, input] of Object.entries(each.inputs))
      if (!inputs.has(name)) inputs.set(name, input);
  }
  const required = requiredInputs(workflow, project.workflows);
  const width = Math.max(0, ...[...inputs.keys()].map((name) => name.length));

  return [...inputs].flatMap(([name, input]) => {
    const given = isGiven(draft, name);
    const isRequired = required.includes(name);
    const placeholder = given
      ? "empty"
      : isRequired
        ? "required"
        : `default "${input.default ?? ""}"`;
    const rows: Row[] = [
      {
        key: `form:input:${name}`,
        spans: [
          span(
            `${name.padEnd(width)}  `,
            isRequired && !given ? "warning" : "text",
          ),
        ],
        field: {
          ref: { input: name },
          value: draft.inputs[name] ?? "",
          placeholder,
        },
      },
    ];
    if (input.description)
      rows.push({
        key: `form:about:${name}`,
        spans: [span(`  ${input.description}`, "dim")],
      });
    if (given && !isRequired) {
      rows.push({
        key: `form:unset:${name}`,
        spans: [span(`  use the default "${input.default ?? ""}"`, "accent")],
        action: { kind: "unset", input: name },
      });
    }
    return rows;
  });
}

/** Which of the secrets *names* have a value. The values themselves are never read. */
function secretRows(
  page: string,
  names: readonly string[],
  project: Ready,
): Row[] {
  return section(
    "Secrets",
    names.map((name) => ({
      key: `${page}:secret:${name}`,
      spans: project.unset.includes(name)
        ? [
            span(name),
            span("  not set", "warning"),
            span(`  ${storeHint([name])}`, "dim"),
          ]
        : [span(name), span("  set", "success")],
    })),
  );
}

function matrixRows(plan: readonly Workflow[]): Row[] {
  return plan.flatMap(({ name, matrix }) =>
    Object.entries(matrix).map(([axis, values]) => ({
      key: `form:matrix:${name}:${axis}`,
      spans: [
        span(axis),
        span(`  ${values.join(", ")}`, "dim"),
        span(plan.length > 1 ? `  in ${name}` : "", "dim"),
      ],
    })),
  );
}

/** The page of one workflow: its inputs, secrets, matrix and run options, with *draft* filled in. */
export function workflowRows(
  project: Ready,
  draft: RunDraft,
  clean: boolean,
  isBusy: boolean,
): Row[] {
  const workflow = project.workflows.find(
    ({ name }) => name === draft.workflow,
  );
  if (workflow === undefined) return [];

  const missing = missingInputs(project, draft);
  const secrets = secretsOf(workflow, project.workflows);
  const unset = secrets.filter((name) => project.unset.includes(name));
  const plan = planOf(workflow, project.workflows);
  const hint = isBusy
    ? "another run is active"
    : missing.length > 0
      ? `needs ${missing.join(", ")}`
      : unset.length > 0
        ? `will be refused, not set: ${unset.join(", ")}`
        : "";
  const option = (name: RunOption, placeholder: string): Row => ({
    key: `form:${name}`,
    spans: [span(`${name.padEnd(9)}  `)],
    field: { ref: { option: name }, value: draft[name], placeholder },
  });
  const input = draftInput(draft, clean);
  const install = (kind: Installation, label: string): Row => {
    const made: Made =
      missing.length > 0
        ? { problem: `needs ${missing.join(", ")}` }
        : installArgs(kind, input, folderOf(project.manifest.path));
    const args = "problem" in made ? [] : made.args;
    return startRow(
      `form:install:${kind}`,
      label,
      { kind: "ask", title: `${label} for ${workflow.name}`, args },
      made,
    );
  };

  return [
    {
      key: "form:title",
      spans: [
        span(workflow.name, "title"),
        span(workflow.description && `  ${workflow.description}`, "dim"),
      ],
    },
    ...(plan.length > 1
      ? [
          {
            key: "form:needs",
            spans: [
              span(
                `also runs ${plan
                  .slice(1)
                  .map(({ name }) => name)
                  .join(", ")}`,
                "dim",
              ),
            ],
          },
        ]
      : []),
    { key: "form:gap", spans: [span("")] },
    {
      key: "form:start",
      spans: [
        span("start", isBusy ? "dim" : "accent"),
        span(hint && `    ${hint}`, "warning"),
      ],
      ...(isBusy ? {} : { action: { kind: "start" } as const }),
    },
    {
      key: "form:dry-run",
      spans: [
        span("dry run", "accent"),
        span("  show the plan, run nothing", "dim"),
      ],
      action: { kind: "dry-run" },
    },
    ...section("Inputs", inputRows(workflow, project, draft)),
    ...secretRows("form", secrets, project),
    ...section("Matrix", matrixRows(plan)),
    ...section("Options", [
      draft.revision === ""
        ? {
            key: "form:clean",
            spans: [
              span(clean ? "[x]" : "[ ]", "accent"),
              span(" run in a clean checkout of the last commit", "dim"),
            ],
            action: { kind: "clean" },
          }
        : {
            key: "form:clean",
            spans: [span("runs in a clean checkout of the revision", "dim")],
          },
      option("revision", "commit, branch or tag"),
      option("container", "image; needs a clean checkout or a revision"),
      option("jobs", "jobs at the same time"),
    ]),
    ...section("Automation", [
      option("schedule", "for a timer, such as daily or Mon 09:00"),
      install("timer", "install timer"),
      option("branches", "for a runner; default: the default branch"),
      install("runner", "install runner"),
      install("hook", "install push hook"),
    ]),
    { key: "form:end", spans: [span("")] },
    {
      key: "form:back",
      spans: [span("back", "accent")],
      action: { kind: "back" },
    },
  ];
}

/** A build of everything in the manifest, without checks. */
function newBuild({ manifest }: Ready): BuildDraft {
  return {
    formats: [...manifest.formats],
    platforms: [...manifest.platforms],
    verify: false,
    reproducible: false,
  };
}

/** The folder a build writes to when no other one is given. */
function outputFolder({ manifest }: Ready): string {
  return `${folderOf(manifest.path)}/dist`;
}

function toggled(names: readonly string[], name: string): string[] {
  return names.includes(name)
    ? names.filter((other) => other !== name)
    : [...names, name];
}

/** A local build takes neither a level nor a published release. */
function toggledRelease(draft: ReleaseDraft, choice: Choice): ReleaseDraft {
  if (choice.kind === "level")
    return {
      ...draft,
      level: draft.level === choice.name ? "" : choice.name,
      local: false,
    };
  if (choice.kind !== "release") return draft;
  return choice.name === "local"
    ? { level: "", publish: false, local: !draft.local }
    : { ...draft, publish: !draft.publish, local: false };
}

/** The page after a checkbox was pressed; a checkbox of another page changes nothing. */
function toggle(page: PanelPage, choice: Choice): PanelPage {
  if (page.kind === "artifacts" && choice.kind === "artifact")
    return { ...page, chosen: toggled(page.chosen, choice.name) };
  if (page.kind === "release")
    return { ...page, draft: toggledRelease(page.draft, choice) };
  if (page.kind !== "build") return page;
  const { draft } = page;
  switch (choice.kind) {
    case "format":
      return {
        ...page,
        draft: { ...draft, formats: toggled(draft.formats, choice.name) },
      };
    case "platform":
      return {
        ...page,
        draft: { ...draft, platforms: toggled(draft.platforms, choice.name) },
      };
    case "check":
      return {
        ...page,
        draft: { ...draft, [choice.name]: !draft[choice.name] },
      };
    default:
      return page;
  }
}

type Made = ReturnType<typeof argsFor>;

const LEVELS: readonly ReleaseLevel[] = ["patch", "minor", "major"];

/** Whether a command line releases the project, which others can see and which cannot be taken back. */
export const isRelease = (args: readonly string[]): boolean =>
  args[0] === "package" && !args.includes("--local");

function releaseArgs(project: Ready, draft: ReleaseDraft): Made {
  const missing = packageSecrets(project.manifest).filter((name) =>
    project.unset.includes(name),
  );
  if (missing.length > 0) return { problem: `not set: ${missing.join(", ")}` };
  const root = folderOf(project.manifest.path);
  if (draft.local) return { args: ["package", root, "--local"] };
  return {
    args: [
      "package",
      root,
      ...(draft.level === "" ? [] : ["--level", draft.level]),
      draft.publish ? "--release" : "--no-release",
    ],
  };
}

const releaseTitle = (name: string, args: readonly string[]): string =>
  isRelease(args) ? `release ${name}` : `build ${name} without a release`;

/** The command of a build. A list with everything checked is left to the manifest. */
function buildArgs({ manifest }: Ready, draft: BuildDraft, cwd: string): Made {
  const input: Record<string, unknown> = {
    verify: draft.verify,
    reproducible: draft.reproducible,
  };
  for (const list of ["formats", "platforms"] as const) {
    const chosen = manifest[list].filter((name) => draft[list].includes(name));
    if (chosen.length === manifest[list].length) continue;
    if (chosen.length === 0)
      return { problem: `Choose at least one of the ${list}.` };
    input[list] = chosen;
  }
  return argsFor(BUILD, input, cwd);
}

/** The command for the chosen artifacts. */
function artifactArgs(
  kind: "inspect" | "verify" | "merge",
  project: Ready,
  chosen: readonly string[],
  cwd: string,
): Made {
  const paths = chosen.map((file) => `${outputFolder(project)}/${file}`);
  if (paths.length === 0) return { problem: "Choose an artifact first." };
  if (kind === "verify") return argsFor(VERIFY, { artifacts: paths }, cwd);
  if (kind === "merge") return argsFor(MERGE, { artifacts: paths }, cwd);
  return paths.length === 1
    ? argsFor(INSPECT, { artifact: paths[0] }, cwd)
    : { problem: "Choose one artifact to inspect." };
}

/** The lines of a finished short command; the JSON of `inspect` as a readable list. */
function outputLines({
  args,
  ok,
  text,
}: {
  args: string[];
  ok: boolean;
  text: string;
}): string[] {
  const lines = text.trimEnd().split("\n");
  if (!ok || args[0] !== "inspect") return lines;
  try {
    const { path, bytes, sha256, entries } = JSON.parse(text) as {
      path: string;
      bytes: number;
      sha256: string;
      entries: string[];
    };
    return [
      path,
      `${bytes} bytes`,
      `sha256 ${sha256}`,
      `${entries.length} entries`,
      ...entries.map((entry) => `  ${entry}`),
    ];
  } catch {
    return lines;
  }
}

function checkbox(key: string, isOn: boolean, choice: Choice, hint = ""): Row {
  const spans = [span(isOn ? "[x]" : "[ ]", "accent"), span(` ${choice.name}`)];
  return {
    key,
    spans: hint === "" ? spans : [...spans, span(`  ${hint}`, "dim")],
    action: { kind: "toggle", choice },
  };
}

/** A row that starts something, or says why it cannot. */
function startRow(
  key: string,
  label: string,
  action: Action,
  made: Made,
  isBusy = false,
): Row {
  if ("problem" in made)
    return {
      key,
      spans: [span(label, "dim"), span(`  ${made.problem}`, "dim")],
    };
  if (isBusy)
    return {
      key,
      spans: [span(label, "dim"), span("  another run is active", "dim")],
    };
  return {
    key,
    spans: [
      span(label, "accent"),
      span(`  packager ${made.args.join(" ")}`, "dim"),
    ],
    action,
  };
}

/** The page that chooses what a build makes. */
export function buildRows(
  project: Ready,
  draft: BuildDraft,
  cwd: string,
  isBusy: boolean,
): Row[] {
  const { formats, platforms } = project.manifest;
  return [
    startRow(
      "build:start",
      "start build",
      { kind: "build" },
      buildArgs(project, draft, cwd),
      isBusy,
    ),
    ...section(
      "Formats",
      formats.map((name) =>
        checkbox(`build:format:${name}`, draft.formats.includes(name), {
          kind: "format",
          name,
        }),
      ),
    ),
    ...section(
      "Platforms",
      platforms.map((name) =>
        checkbox(`build:platform:${name}`, draft.platforms.includes(name), {
          kind: "platform",
          name,
        }),
      ),
    ),
    ...section("Checks", [
      checkbox(
        "build:verify",
        draft.verify || draft.reproducible,
        { kind: "check", name: "verify" },
        "check the finished packages",
      ),
      checkbox(
        "build:reproducible",
        draft.reproducible,
        { kind: "check", name: "reproducible" },
        "build twice and compare, includes verify",
      ),
    ]),
    { key: "build:gap", spans: [span("")] },
    {
      key: "build:back",
      spans: [span("back", "accent")],
      action: { kind: "back" },
    },
  ];
}

/** The page that starts the user's release command. */
export function releaseRows(
  project: Ready,
  draft: ReleaseDraft,
  isBusy: boolean,
): Row[] {
  const { manifest } = project;
  const made = releaseArgs(project, draft);
  const args = "problem" in made ? [] : made.args;
  const label = draft.local ? "build only" : "release";
  return [
    startRow(
      "release:start",
      label,
      { kind: "ask", title: releaseTitle(manifest.name, args), args },
      made,
      isBusy,
    ),
    {
      key: "release:command",
      spans: [
        span(
          `starts ${(releaseCommand(project.config) ?? []).join(" ")}`,
          "dim",
        ),
      ],
    },
    ...section(
      "Level",
      LEVELS.map((name) =>
        checkbox(
          `release:level:${name}`,
          draft.level === name,
          { kind: "level", name },
          draft.level === "" && name === "patch"
            ? "none chosen: the release command decides"
            : "",
        ),
      ),
    ),
    ...section("Options", [
      checkbox(
        "release:publish",
        draft.publish,
        { kind: "release", name: "publish" },
        "also publish a release with the packages",
      ),
      checkbox(
        "release:local",
        draft.local,
        { kind: "release", name: "local" },
        "only build the packages, release nothing",
      ),
    ]),
    ...secretRows("release", packageSecrets(manifest), project),
    { key: "release:gap", spans: [span("")] },
    {
      key: "release:back",
      spans: [span("back", "accent")],
      action: { kind: "back" },
    },
  ];
}

/** The page with the built packages and what can be done with them. */
export function artifactRows(
  project: Ready,
  page: Extract<PanelPage, { kind: "artifacts" }>,
  cwd: string,
): Row[] {
  const made = (kind: "inspect" | "verify" | "merge") =>
    artifactArgs(kind, project, page.chosen, cwd);
  const empty = page.isListed ? "nothing built yet" : "reading the folder…";
  return [
    ...section(
      `Artifacts in ${outputFolder(project)}`,
      page.files.length === 0
        ? [{ key: "artifacts:empty", spans: [span(empty, "dim")] }]
        : page.files.map((file) => {
            const { name } = file;
            return checkbox(
              `artifacts:file:${name}`,
              page.chosen.includes(name),
              { kind: "artifact", name },
              artifactNote(file),
            );
          }),
    ),
    ...section("With the chosen ones", [
      startRow(
        "artifacts:inspect",
        "inspect",
        { kind: "inspect" },
        made("inspect"),
      ),
      startRow(
        "artifacts:verify",
        "verify ",
        { kind: "verify" },
        made("verify"),
      ),
      startRow("artifacts:merge", "merge  ", { kind: "merge" }, made("merge")),
    ]),
    { key: "artifacts:gap", spans: [span("")] },
    {
      key: "artifacts:back",
      spans: [span("back", "accent")],
      action: { kind: "back" },
    },
  ];
}

/** The page that shows a command with lasting effects, before it runs. Cancel comes first, so it has the focus. */
export function confirmRows({
  title,
  args,
}: Extract<PanelPage, { kind: "confirm" }>): Row[] {
  return [
    { key: "confirm:title", spans: [span(title, "title")] },
    { key: "confirm:command", spans: [span(`packager ${args.join(" ")}`)] },
    {
      key: "confirm:note",
      spans: [
        isRelease(args)
          ? span(
              "This commits, tags and pushes. Others can see it, and it cannot be taken back.",
              "warning",
            )
          : args[0] === "package"
            ? span("This only builds packages.", "dim")
            : span(
                "This changes what is installed on this machine.",
                "warning",
              ),
      ],
    },
    { key: "confirm:gap", spans: [span("")] },
    {
      key: "confirm:cancel",
      spans: [span("cancel", "accent")],
      action: { kind: "back" },
    },
    {
      key: "confirm:run",
      spans: [span("confirm", "accent")],
      action: { kind: "confirm" },
    },
  ];
}

/** The page with the output of a short command. */
export function outputRows(page: OutputPage): Row[] {
  return [
    {
      key: "output:title",
      spans: [
        span(page.title, "title"),
        span(` ${page.status}`, OUTPUT_TONES[page.status]),
      ],
    },
    {
      key: "output:back",
      spans: [span("back", "accent")],
      action: { kind: "back" },
    },
    { key: "output:gap", spans: [span("")] },
    ...page.lines.map((line, i) => ({
      key: `output:${i}`,
      spans: [span(line || " ")],
    })),
  ];
}

/** The page of a run from the history. */
export function pastRunRows(run: Run, isBusy: boolean): Row[] {
  return [
    { key: "past:title", spans: runSpans(run) },
    { key: "past:folder", spans: [span(`in ${run.cwd}`, "dim")] },
    { key: "past:gap", spans: [span("")] },
    ...endedRows(run, isBusy).map((row) => ({
      ...row,
      key: `past:${row.key}`,
    })),
    {
      key: "past:back",
      spans: [span("back", "accent")],
      action: { kind: "back" },
    },
    { key: "past:end", spans: [span("")] },
    ...(run.dropped > 0
      ? [
          {
            key: "past:hidden",
            spans: [span(`… ${run.dropped} earlier lines`, "dim")],
          },
        ]
      : []),
    ...run.lines.map((line, i) => ({
      key: `past:log:${i}`,
      spans: [span(line || " ", "dim")],
    })),
  ];
}

function edited(draft: RunDraft, ref: FieldRef, value: string): RunDraft {
  if ("option" in ref) return { ...draft, [ref.option]: value.trim() };
  // Leaving an untouched field empty gives no value; emptying one that had a value does.
  if (value === "" && !isGiven(draft, ref.input)) return draft;
  return { ...draft, inputs: { ...draft.inputs, [ref.input]: value } };
}

function withoutInput(draft: RunDraft, input: string): RunDraft {
  const { [input]: _, ...inputs } = draft.inputs;
  return { ...draft, inputs };
}

/** What *draft* gives to a command, without the options left empty. */
function draftInput(draft: RunDraft, clean: boolean): Record<string, unknown> {
  const { workflow, inputs, revision, container, jobs, schedule, branches } =
    draft;
  return {
    workflow,
    inputs,
    // A revision is checked out cleanly anyway.
    ...(clean && revision === "" ? { clean: true } : {}),
    ...(revision === "" ? {} : { revision }),
    ...(container === "" ? {} : { container }),
    ...(jobs === "" ? {} : { jobs: Number(jobs) }),
    ...(schedule === "" ? {} : { schedule }),
    ...(branches === "" ? {} : { branches }),
  };
}

function runArgs(draft: RunDraft, view: PanelView, isDry: boolean): Made {
  return argsFor(
    RUN,
    { ...draftInput(draft, view.clean), ...(isDry ? { dry_run: true } : {}) },
    view.cwd,
  );
}

/**
 * The view after *event*, and what the host has to do. A *problem* is for the user: the event
 * could not be carried out.
 */
export function reduce(
  view: PanelView,
  event: PanelEvent,
  project: Project,
): { view: PanelView; effect?: PanelEffect; problem?: string } {
  const page = pageOf(view.page, project);
  const show = (next: PanelPage): PanelView => ({ ...view, page: next });

  switch (event.kind) {
    case "open":
      return {
        view: show({
          kind: "workflow",
          draft: {
            workflow: event.workflow,
            inputs: {},
            revision: "",
            container: "",
            jobs: "",
            schedule: "",
            branches: "",
          },
        }),
      };
    case "ask":
      return {
        view: show({
          kind: "confirm",
          title: event.title,
          args: event.args,
          back: page,
        }),
      };
    case "confirm": {
      if (page.kind !== "confirm") return { view };
      const { title, args, back } = page;
      // It takes long, so its output belongs to the run that can be stopped.
      if (args[0] === "package")
        return { view: show(HOME), effect: { kind: "run", args } };
      return {
        view: show({
          kind: "output",
          title,
          args,
          status: "running",
          lines: [],
          back,
        }),
        effect: { kind: "print", args },
      };
    }
    case "back":
      return {
        view: show(
          page.kind === "output" || page.kind === "confirm"
            ? pageOf(page.back, project)
            : HOME,
        ),
      };
    case "edit":
      return page.kind === "workflow"
        ? {
            view: show({
              ...page,
              draft: edited(page.draft, event.ref, event.value),
            }),
          }
        : { view };
    case "unset":
      return page.kind === "workflow"
        ? {
            view: show({
              ...page,
              draft: withoutInput(page.draft, event.input),
            }),
          }
        : { view };
    case "start":
    case "dry-run": {
      if (page.kind !== "workflow" || project.state !== "ready")
        return { view };
      const missing = missingInputs(project, page.draft);
      if (missing.length > 0)
        return {
          view,
          problem: `Give a value for ${missing.join(", ")} first.`,
        };
      const isDry = event.kind === "dry-run";
      const made = runArgs(page.draft, view, isDry);
      if ("problem" in made) return { view, problem: made.problem };
      const { args } = made;
      if (!isDry) return { view: show(HOME), effect: { kind: "run", args } };
      const output: OutputPage = {
        kind: "output",
        title: `dry run of ${page.draft.workflow}`,
        args,
        status: "running",
        lines: [],
        back: page,
      };
      return { view: show(output), effect: { kind: "print", args } };
    }
    case "printed": {
      const after: { effect?: PanelEffect } = isAutomation(event.args)
        ? { effect: { kind: "refresh" } }
        : {};
      // The user may have left the page, or opened another, before the command ended.
      if (
        page.kind !== "output" ||
        page.status !== "running" ||
        page.args.join("\0") !== event.args.join("\0")
      )
        return { view, ...after };
      return {
        view: show({
          ...page,
          status: event.ok ? "passed" : "failed",
          lines: outputLines(event),
        }),
        ...after,
      };
    }
    case "clean":
      return { view: { ...view, clean: !view.clean } };
    case "open-build":
      return project.state === "ready"
        ? { view: show({ kind: "build", draft: newBuild(project) }) }
        : { view };
    case "open-release":
      return project.state === "ready"
        ? {
            view: show({
              kind: "release",
              draft: {
                level: "",
                publish: project.manifest.package?.release ?? false,
                local: false,
              },
            }),
          }
        : { view };
    case "open-artifacts":
      if (project.state !== "ready") return { view };
      return {
        view: show({
          kind: "artifacts",
          isListed: false,
          files: [],
          chosen: [],
        }),
        effect: { kind: "list", folder: outputFolder(project) },
      };
    case "listed": {
      if (
        page.kind !== "artifacts" ||
        project.state !== "ready" ||
        event.folder !== outputFolder(project)
      )
        return { view };
      const { files } = event;
      const names = new Set(files.map(({ name }) => name));
      return {
        view: show({
          ...page,
          isListed: true,
          files,
          chosen: page.chosen.filter((name) => names.has(name)),
        }),
      };
    }
    case "toggle":
      return { view: show(toggle(page, event.choice)) };
    case "build": {
      if (page.kind !== "build" || project.state !== "ready") return { view };
      const made = buildArgs(project, page.draft, view.cwd);
      if ("problem" in made) return { view, problem: made.problem };
      return { view: show(HOME), effect: { kind: "run", args: made.args } };
    }
    case "inspect":
    case "verify":
    case "merge": {
      if (page.kind !== "artifacts" || project.state !== "ready")
        return { view };
      const made = artifactArgs(event.kind, project, page.chosen, view.cwd);
      if ("problem" in made) return { view, problem: made.problem };
      const output: OutputPage = {
        kind: "output",
        title: `${event.kind} ${page.chosen.join(" ")}`,
        args: made.args,
        status: "running",
        lines: [],
        back: page,
      };
      return { view: show(output), effect: { kind: "print", args: made.args } };
    }
    case "show-run":
      return { view: show({ kind: "run", id: event.id }) };
    case "again":
      if (isRelease(event.args))
        return {
          view: show({
            kind: "confirm",
            title: `release again in ${event.cwd}`,
            args: event.args,
            back: page,
          }),
        };
      return {
        view: show(HOME),
        effect: { kind: "run", args: event.args, cwd: event.cwd },
      };
    case "stop":
      return { view, effect: { kind: "stop" } };
    case "fix":
      return { view, effect: { kind: "fix", id: event.id } };
    case "repair":
      return { view, effect: { kind: "repair", failure: event.failure } };
    case "suggest":
      if (project.state !== "ready") return { view };
      return {
        view,
        effect: {
          kind: "prompt",
          text: suggestionPrompt(event.suggestion, project.manifest.path),
          title: suggestionTitle(event.suggestion),
        },
      };
  }
}
