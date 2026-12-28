// What the panel shows, as rows of toned text. Both hosts only draw the rows and carry out
// the action of the one that is pressed.

import type {
  PanelView,
  Project,
  Run,
  Runner,
  Suggestion,
  Timer,
} from "../claude/types";
import { installRules, preCommitArgs, uninstallArgs } from "./automation";
import { type Failure, runnerFailure, timerFailure } from "./failures";
import {
  describeConfig,
  describeHook,
  describePreCommit,
  folderOf,
  preCommitCommands,
  releaseCommand,
  requiredInputs,
  type Ready,
} from "./packager";
import {
  artifactRows,
  buildRows,
  confirmRows,
  outputRows,
  pageOf,
  pastRunRows,
  releaseRows,
  workflowRows,
} from "./pages";
import { endedRows, runSpans, section, span } from "./rows";
import type { Action, Row } from "./rows";
import { isActive } from "./run";
import { suggestionTitle } from "./suggestions";

export type { PanelView } from "../claude/types";
export { reduce } from "./pages";
export type { PanelEffect, PanelEvent } from "./pages";
export { fit } from "./rows";
export type { Action, Field, Row, Span, Tone } from "./rows";

const TIMER_TONES = {
  unknown: "dim",
  running: "accent",
  passed: "success",
  failed: "error",
} as const;

function header(project: Project): Row[] {
  switch (project.state) {
    case "none":
      return [
        {
          key: "none",
          spans: [span("No packager.json or packager.yml here.", "dim")],
        },
        {
          key: "none:hint",
          spans: [span("/packager:init creates one.", "dim")],
        },
      ];
    case "unavailable":
      return [{ key: "problem", spans: [span(project.problem, "warning")] }];
    case "broken":
      return [
        { key: "broken", spans: [span("Invalid manifest", "error")] },
        ...project.problem
          .split("\n")
          .map((line, i) => ({ key: `problem:${i}`, spans: [span(line)] })),
      ];
    case "ready": {
      const { name, version, formats, platforms } = project.manifest;
      const details = [formats.join(" "), platforms.join(" ")]
        .filter((part) => part !== "")
        .join(" · ");
      return [
        {
          key: "manifest",
          spans: [
            span(name, "title"),
            span(` ${version}`, "accent"),
            span(details && `  ${details}`, "dim"),
          ],
        },
      ];
    }
  }
}

function runRows(run: Run, logRows: number): Row[] {
  const rows: Row[] = [
    { key: "gap:run", spans: [span("")] },
    { key: "run", spans: runSpans(run) },
  ];
  if (run.status === "running")
    rows.push({
      key: "stop",
      spans: [span("stop", "warning")],
      action: { kind: "stop" },
    });
  if (!isActive(run)) rows.push(...endedRows(run, false));
  const lines = run.lines.slice(-logRows);
  const hidden = run.dropped + run.lines.length - lines.length;
  if (hidden > 0)
    rows.push({
      key: "log:hidden",
      spans: [span(`… ${hidden} earlier lines`, "dim")],
    });
  const first = hidden;
  return [
    ...rows,
    ...lines.map((line, i) => ({
      key: `log:${first + i}`,
      spans: [span(line || " ", "dim")],
    })),
  ];
}

function timerRow(timer: Timer): Row {
  return {
    key: `timer:${timer.unit}`,
    spans: [
      span(timer.workflow),
      span(`  ${timer.schedule}`, "dim"),
      span(
        `  ${timer.last_run === "unknown" ? "no run yet" : timer.last_run}`,
        TIMER_TONES[timer.last_run],
      ),
      span(timer.next_run === null ? "" : `  next ${timer.next_run}`, "dim"),
      span(timer.changed ? "  changed by hand" : "", "warning"),
    ],
  };
}

function repairRows(key: string, failure: Failure | undefined): Row[] {
  if (failure === undefined) return [];
  const spans = [
    span("  fix", "accent"),
    span("  give its log to the agent", "dim"),
  ];
  return [{ key: `${key}:fix`, spans, action: { kind: "repair", failure } }];
}

function runnerRows(runner: Runner): Row[] {
  return runner.branches.flatMap((branch) => {
    const run = runner.runs[branch];
    const row: Row = {
      key: `runner:${runner.unit}:${branch}`,
      spans: [
        span(runner.workflow),
        span(`  ${runner.remote}/${branch}`, "dim"),
        run === undefined
          ? span("  no run yet", "dim")
          : span(
              `  ${run.result} ${run.commit.slice(0, 7)}`,
              run.result === "passed" ? "success" : "error",
            ),
        span(runner.active ? "" : "  stopped", "warning"),
        span(runner.changed ? "  changed by hand" : "", "warning"),
      ],
    };
    return [row, ...repairRows(row.key, runnerFailure(runner, branch))];
  });
}

// Packager refuses to remove what was changed by hand, so those rows offer nothing.
function uninstall(
  kind: "timer" | "runner",
  { unit, workflow, project, changed }: Timer | Runner,
): Row[] {
  if (changed) return [];
  const args = uninstallArgs(kind, project, workflow);
  return [
    askRow(`${kind}:${unit}:uninstall`, `uninstall ${kind} ${workflow}`, args),
  ];
}

function askRow(key: string, title: string, args: string[]): Row {
  return {
    key,
    spans: [span(`  ${title}`, "accent")],
    action: { kind: "ask", title, args },
  };
}

function suggestionRow(suggestion: Suggestion): Row {
  return {
    key: `suggest:${suggestion.kind}`,
    spans: [
      span(`  ${suggestionTitle(suggestion)}`, "accent"),
      span(`  ${suggestion.command}`, "dim"),
    ],
    action: { kind: "suggest", suggestion },
  };
}

// Without commands the hook would do nothing, so it is offered only when there are some.
function preCommitRows(
  { preCommit: hook, config }: Ready,
  root: string,
): Row[] {
  if (hook === "unknown") return [];
  if (hook === null) {
    if (preCommitCommands(config).length === 0) return [];
    return [
      askRow(
        "pre-commit:install",
        "install pre-commit hook for your commands",
        preCommitArgs("install", root),
      ),
    ];
  }
  const what = describePreCommit(hook, config);
  if (what === null) return [];
  const row: Row = {
    key: "pre-commit",
    spans: [span(what, hook.origin === "changed" ? "warning" : "text")],
  };
  if (hook.origin !== "packager") return [row];
  return [
    row,
    askRow(
      "pre-commit:uninstall",
      "uninstall pre-commit hook",
      preCommitArgs("uninstall", root),
    ),
  ];
}

function configRows(config: Ready["config"]): Row[] {
  if (config === "unknown") return [];
  if ("problem" in config) {
    return config.problem.split("\n").map((line, index) => ({
      key: `config:problem:${index}`,
      spans: [span(line, "warning")],
    }));
  }
  return describeConfig(config).map((setting, index) => ({
    key: `config:${index}`,
    spans: [span(setting, "text")],
  }));
}

function hookRows(hook: Ready["hook"], root: string): Row[] {
  if (hook === "unknown") return [];
  if (hook === null)
    return [
      askRow(
        "hook:install",
        "install push hook for the push rules",
        installRules(root),
      ),
    ];
  const row: Row = {
    key: "hook",
    spans: [
      span(
        describeHook(hook, root),
        hook.origin === "packager" ? "text" : "warning",
      ),
    ],
  };
  return hook.origin === "packager"
    ? [
        row,
        askRow(
          "hook:uninstall",
          "uninstall push hook",
          uninstallArgs("hook", root),
        ),
      ]
    : [row];
}

function homeRows(
  project: Project,
  run: Run | null,
  history: readonly Run[],
  logRows: number,
): Row[] {
  const rows = header(project);
  if (project.state === "ready") {
    const width = Math.max(
      5,
      ...project.workflows.map((workflow) => workflow.name.length),
    );
    const workflows: Row[] = project.workflows.map((workflow) => {
      const missing = requiredInputs(workflow, project.workflows);
      return {
        key: `workflow:${workflow.name}`,
        spans: [
          span(workflow.name.padEnd(width)),
          span(
            missing.length > 0 ? `  asks for ${missing.join(", ")}` : "",
            "accent",
          ),
          span(workflow.description && `  ${workflow.description}`, "dim"),
          span(
            workflow.needs.length > 0
              ? `  needs ${workflow.needs.join(", ")}`
              : "",
            "dim",
          ),
        ],
        action: { kind: "open", workflow: workflow.name },
      };
    });
    rows.push(
      ...section("Workflows", workflows),
      ...section("Suggestions", project.suggestions.map(suggestionRow)),
      ...section("Packages", [
        {
          key: "build",
          spans: [
            span("build"),
            span("      choose formats, platforms and checks", "dim"),
          ],
          action: { kind: "open-build" },
        },
        {
          key: "artifacts",
          spans: [
            span("artifacts"),
            span("  inspect, verify or merge built packages", "dim"),
          ],
          action: { kind: "open-artifacts" },
        },
        ...(releaseCommand(project.config) === null
          ? []
          : [
              {
                key: "release",
                spans: [
                  span("release"),
                  span("    start your release command", "dim"),
                ],
                action: { kind: "open-release" } as const,
              },
            ]),
      ]),
      ...section(
        "Timers",
        project.timers.flatMap((timer) => [
          timerRow(timer),
          ...repairRows(`timer:${timer.unit}`, timerFailure(timer)),
          ...uninstall("timer", timer),
        ]),
      ),
      ...section(
        "Runners",
        project.runners.flatMap((runner) => [
          ...runnerRows(runner),
          ...uninstall("runner", runner),
        ]),
      ),
      ...section(
        "Push hook",
        hookRows(project.hook, folderOf(project.manifest.path)),
      ),
      ...section(
        "Pre-commit hook",
        preCommitRows(project, folderOf(project.manifest.path)),
      ),
      ...section("User configuration", configRows(project.config)),
    );
    if (project.problem !== "") {
      rows.push(
        ...section("Not listed", [
          {
            key: "unlisted",
            spans: [span(`timers or runners: ${project.problem}`, "warning")],
          },
        ]),
      );
    }
  }
  // The last run has its own place below.
  const past = history.filter(({ id }) => id !== run?.id);
  rows.push(
    ...section(
      "History",
      past.map((each) => ({
        key: `history:${each.id}`,
        spans: runSpans(each, "text"),
        action: { kind: "show-run", id: each.id },
      })),
    ),
  );
  if (run !== null) rows.push(...runRows(run, logRows));
  return rows;
}

function pageRows(
  project: Project,
  run: Run | null,
  history: readonly Run[],
  view: PanelView,
  logRows: number,
): Row[] {
  const page = pageOf(view.page, project);
  if (page.kind === "output") return outputRows(page);
  if (page.kind === "confirm") return confirmRows(page);
  if (page.kind === "build" && project.state === "ready")
    return buildRows(project, page.draft, view.cwd, isActive(run));
  if (page.kind === "release" && project.state === "ready")
    return releaseRows(project, page.draft, isActive(run));
  if (page.kind === "artifacts" && project.state === "ready")
    return artifactRows(project, page, view.cwd);
  if (page.kind === "workflow" && project.state === "ready")
    return workflowRows(project, page.draft, view.clean, isActive(run));
  const past =
    page.kind === "run" ? history.find(({ id }) => id === page.id) : undefined;
  return past === undefined
    ? homeRows(project, run, history, logRows)
    : pastRunRows(past, isActive(run));
}

/**
 * The rows of the panel's current page, top to bottom. While a run is active, nothing else can
 * be started, so the rows that start one carry no action. *history* holds the ended runs, newest
 * first. *logRows* limits the output lines of the last run.
 */
export function panelRows(
  project: Project,
  run: Run | null,
  history: readonly Run[],
  view: PanelView,
  logRows: number,
): Row[] {
  // Empty spans only ever carry nothing; a row keeps at least one.
  return pageRows(project, run, history, view, logRows).map((row) => ({
    ...row,
    spans: row.spans.filter(
      (part, i) => part.text !== "" || (i === 0 && row.spans.length === 1),
    ),
  }));
}
