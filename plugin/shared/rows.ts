// The building blocks of the panel: rows of toned text, and what a row can do.

import type {
  ReleaseLevel,
  Run,
  RunStatus,
  Suggestion,
} from "../claude/types";
import type { Failure } from "./failures";
import { duration } from "./run";

export type Tone =
  | "title"
  | "text"
  | "dim"
  | "accent"
  | "success"
  | "warning"
  | "error";
export type Span = { text: string; tone: Tone };

/** The options of a run or an installation that are typed in. */
export type RunOption =
  | "revision"
  | "container"
  | "jobs"
  | "schedule"
  | "branches";

/** What a text field sets: an input of the workflow, or an option. */
export type FieldRef = { input: string } | { option: RunOption };
/** A text field at the end of a row. *placeholder* stands in for an empty *value*. */
export type Field = { ref: FieldRef; value: string; placeholder: string };

export type Action =
  | { kind: "open"; workflow: string }
  | { kind: "back" }
  | { kind: "start" }
  | { kind: "dry-run" }
  | { kind: "edit"; ref: FieldRef; value: string }
  | { kind: "unset"; input: string }
  | { kind: "clean" }
  | { kind: "open-build" }
  | { kind: "toggle"; choice: Choice }
  | { kind: "build" }
  | { kind: "open-release" }
  | { kind: "open-artifacts" }
  | { kind: "inspect" }
  | { kind: "verify" }
  | { kind: "merge" }
  | { kind: "stop" }
  | { kind: "ask"; title: string; args: string[] }
  | { kind: "confirm" }
  | { kind: "fix"; id: number }
  | { kind: "repair"; failure: Failure }
  | { kind: "suggest"; suggestion: Suggestion }
  | { kind: "show-run"; id: number }
  | { kind: "again"; args: string[]; cwd: string };

/** One checkbox of the build page, the release page or the artifacts page. */
export type Choice =
  | { kind: "format" | "platform" | "artifact"; name: string }
  | { kind: "check"; name: "verify" | "reproducible" }
  | { kind: "level"; name: ReleaseLevel }
  | { kind: "release"; name: "publish" | "local" };

/** *key* is unique in the panel and stays the same while the panel changes. A row has an action, a field or neither. */
export type Row = {
  key: string;
  spans: Span[];
  action?: Action;
  field?: Field;
};

const WIDE =
  /[\u1100-\u115f\u2e80-\u303e\u3041-\u33ff\u3400-\u4dbf\u4e00-\u9fff\ua000-\ua4cf\uac00-\ud7a3\uf900-\ufaff\ufe30-\ufe6f\uff00-\uff60\uffe0-\uffe6\u{1f300}-\u{1faff}\u{20000}-\u{3fffd}]/u;
const ZERO = /[\p{Mn}\p{Me}\p{Cf}]/u;

/** A piece of a row in one tone. */
export const span = (text: string, tone: Tone = "text"): Span => ({
  text,
  tone,
});

function columnsOf(char: string): number {
  return ZERO.test(char) ? 0 : WIDE.test(char) ? 2 : 1;
}

/** Cuts *spans* to *width* terminal columns, ending in `…` when something was cut. */
export function fit(spans: readonly Span[], width: number): Span[] {
  const total = spans.reduce(
    (sum, { text }) =>
      sum + [...text].reduce((n, char) => n + columnsOf(char), 0),
    0,
  );
  if (total <= width) return [...spans];

  const kept: Span[] = [];
  let left = width - 1;
  for (const { text, tone } of spans) {
    let part = "";
    for (const char of text) {
      left -= columnsOf(char);
      if (left < 0) return [...kept, { text: `${part}…`, tone }];
      part += char;
    }
    kept.push({ text: part, tone });
  }
  return kept;
}

const RUN_TONES: Record<RunStatus, Tone> = {
  running: "accent",
  stopping: "warning",
  passed: "success",
  failed: "error",
  stopped: "warning",
};

/** The title, status and duration of *run*. */
export function runSpans(run: Run, titleTone: Tone = "title"): Span[] {
  const time = duration(run);
  return [
    span(run.title, titleTone),
    span(` ${run.status}`, RUN_TONES[run.status]),
    span(time && ` ${time}`, "dim"),
  ];
}

/** What can be done about an ended run: ask for a repair when it failed, and start it again unless *isBusy*. */
export function endedRows(run: Run, isBusy: boolean): Row[] {
  const rows: Row[] = [];
  if (run.status === "failed") {
    rows.push({
      key: "fix",
      spans: [
        span("fix", "accent"),
        span("  ask the agent to repair it", "dim"),
      ],
      action: { kind: "fix", id: run.id },
    });
  }
  rows.push({
    key: "again",
    spans: [
      span("run again", isBusy ? "dim" : "accent"),
      span(`  packager ${run.args.join(" ")}`, "dim"),
    ],
    ...(isBusy
      ? {}
      : { action: { kind: "again", args: run.args, cwd: run.cwd } as const }),
  });
  return rows;
}

/** *rows* under a title, or nothing when there are none. */
export function section(title: string, rows: readonly Row[]): Row[] {
  if (rows.length === 0) return [];
  return [
    { key: `gap:${title}`, spans: [span("")] },
    { key: `title:${title}`, spans: [span(title, "title")] },
    ...rows,
  ];
}
