// The panel's state. Claude Code only lets the file that defines an atom read and update
// it, so the other files go through the functions here.

import { atom, read, update } from "claude-code";
import type { EngineInterface } from "claude-code";

import {
  type Failure,
  failureNotice,
  hasAutomation,
  newFailures,
} from "../../shared/failures";
import { readProject } from "../../shared/packager";
import { reduce, type PanelEvent } from "../../shared/pages";
import type { PanelView, Project, Run } from "../types";
import { host } from "./cli";

export const PANE = "packager";

const NO_PROJECT: Project = { state: "none" };
const NO_VIEW: PanelView = { cwd: "", clean: false, page: { kind: "home" } };

const PROJECT = atom(
  { plugin: "packager", key: "project" } as const,
  NO_PROJECT,
  { shape: "project-5" },
);
const RUN = atom(
  { plugin: "packager", key: "run" } as const,
  null as Run | null,
  { shape: "run-1" },
);
const HISTORY = atom(
  { plugin: "packager", key: "history" } as const,
  [] as Run[],
  { shape: "history-1" },
);
const VIEW = atom({ plugin: "packager", key: "view" } as const, NO_VIEW, {
  shape: "view-6",
});

export async function shownProject($: EngineInterface): Promise<Project> {
  return read($, PROJECT);
}

export async function shownRun($: EngineInterface): Promise<Run | null> {
  return read($, RUN);
}

export async function showRun(
  $: EngineInterface,
  run: Run | null,
): Promise<void> {
  await update($, RUN, () => run);
}

export async function shownHistory($: EngineInterface): Promise<Run[]> {
  return read($, HISTORY);
}

export async function showHistory(
  $: EngineInterface,
  history: Run[],
): Promise<void> {
  await update($, HISTORY, () => history);
}

/** The view, with the session's folder when none was set yet. */
export async function shownView($: EngineInterface): Promise<PanelView> {
  const view = await read($, VIEW);
  return view.cwd === "" ? { ...view, cwd: await $.session.cwd() } : view;
}

export async function showFolder(
  $: EngineInterface,
  cwd: string,
): Promise<void> {
  await update($, VIEW, (view) => ({ ...view, cwd }));
}

/** Applies *event* to the view and returns the step with its effect or problem. */
export async function applyEvent(
  $: EngineInterface,
  event: PanelEvent,
): Promise<ReturnType<typeof reduce>> {
  const project = await shownProject($);
  let step = reduce(await shownView($), event, project);
  const { cwd } = step.view;
  await update($, VIEW, (view) => {
    step = reduce({ ...view, cwd }, event, project);
    return step.view;
  });
  return step;
}

/** Returns the panel to its first page. */
export async function showHome($: EngineInterface): Promise<void> {
  await update($, VIEW, (view) => ({
    ...view,
    page: { kind: "home" as const },
  }));
}

export async function folder($: EngineInterface): Promise<string> {
  return (await shownView($)).cwd;
}

/** Reads the project again, shows it and reports timer and runner runs that failed since. */
export async function refresh($: EngineInterface): Promise<Project> {
  const project = await readProject(host($), await folder($));
  let failures: Failure[] = [];
  await update($, PROJECT, (before) => {
    failures = newFailures(before, project);
    return project;
  });
  for (const failure of failures) $.ui.toast(failureNotice(failure));
  return project;
}

/** Reads the project again when it has timers or runners. */
export async function watch($: EngineInterface): Promise<void> {
  if (hasAutomation(await shownProject($))) await refresh($);
}
