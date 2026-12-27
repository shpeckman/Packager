import type { EngineInterface, On, ThemeKey } from "claude-code";

import { artifactsOf } from "../../shared/artifacts";
import { failurePrompt } from "../../shared/failures";
import { describe } from "../../shared/packager";
import { fit, panelRows } from "../../shared/panel";
import type { PanelEvent } from "../../shared/pages";
import type { Artifact } from "../types";
import type { Row, Tone } from "../../shared/panel";
import { fixPrompt, isActive, lastLine } from "../../shared/run";
import { cli, execute } from "./cli";
import { errorOf, messageOf } from "../../shared/packager";
import { showAgain, start, stop } from "./runs";
import {
  applyEvent,
  PANE,
  refresh,
  showHome,
  shownHistory,
  shownProject,
  shownRun,
  shownView,
} from "./state";

const LOG_ROWS = 30;

const TONES: Record<Tone, { color?: ThemeKey; bold?: true; dimColor?: true }> =
  {
    title: { bold: true },
    text: {},
    dim: { dimColor: true },
    accent: { color: "suggestion" },
    success: { color: "success" },
    warning: { color: "warning" },
    error: { color: "error" },
  };

const pressedFix = (title: string) =>
  `The user pressed "fix" on the failed ${title}`;

function submit($: EngineInterface, text: string, consent: string): void {
  // Not awaited: it resolves only once the session is idle.
  void $.prompt.submit({ text, consent }).catch(() => {});
}

async function act($: EngineInterface, event: PanelEvent): Promise<void> {
  const { view, effect, problem } = await applyEvent($, event);
  if (problem !== undefined) $.ui.toast(problem);
  switch (effect?.kind) {
    case "run": {
      const started = await start($, effect.args, effect.cwd ?? view.cwd);
      if ("problem" in started) $.ui.toast(started.problem);
      return;
    }
    case "list":
      return act($, {
        kind: "listed",
        folder: effect.folder,
        files: await artifactsIn($, effect.folder),
      });
    case "print":
      return act($, {
        kind: "printed",
        args: effect.args,
        ...(await printed($, effect.args, view.cwd)),
      });
    case "refresh":
      await refresh($);
      return;
    case "stop":
      await stop($);
      return;
    case "fix": {
      const run = [await shownRun($), ...(await shownHistory($))].find(
        (each) => each?.id === effect.id,
      );
      if (run) submit($, fixPrompt(run), pressedFix(run.title));
      return;
    }
    case "repair":
      submit(
        $,
        await failurePrompt(effect.failure, (command) => execute($, command)),
        pressedFix(effect.failure.title),
      );
      return;
    case "prompt":
      submit($, effect.text, `The user pressed "${effect.title}"`);
  }
}

/** What a command prints, or why it failed. */
async function printed(
  $: EngineInterface,
  args: string[],
  cwd: string,
): Promise<{ ok: boolean; text: string }> {
  try {
    const output = await cli($, args, cwd);
    return output.exitCode === 0
      ? { ok: true, text: output.stdout }
      : { ok: false, text: errorOf(output) };
  } catch (error) {
    return { ok: false, text: messageOf(error) };
  }
}

/** The built packages in a folder; none when the folder cannot be read. */
async function artifactsIn(
  $: EngineInterface,
  folder: string,
): Promise<Artifact[]> {
  try {
    return await artifactsOf(await $.fs.list(folder), async (name) =>
      $.fs.read(`${folder}/${name}`),
    );
  } catch {
    return [];
  }
}

/** Opens the panel, or closes it when it is open. Answers with text where no panel can be shown. */
export async function toggle($: EngineInterface): Promise<string> {
  if ((await $.ui.panes()).some((pane) => pane.id === PANE)) {
    await $.ui.close({ id: PANE });
    return "Packager panel closed.";
  }
  await showAgain($);
  await showHome($);
  // Open on the last known project: reading it again takes a moment, and redraws the pane.
  const { isPlaced } = await $.ui.open({
    id: PANE,
    title: "Packager",
    focus: true,
    columns: 76,
    rows: 24,
  });
  const project = await refresh($);
  if (isPlaced) return "Packager panel opened.";
  await $.ui.close({ id: PANE });
  return describe(project);
}

export function registerPanel(on: On): void {
  on("command.run", { command: "packager:panel" }, async ($, e, next) =>
    e.args.trim() === "" ? { text: await toggle($) } : next(e),
  ).catch((_$, e, next) => next(e));

  on("ui.render", { component: "Pane", requestId: PANE }, async ($, e) => {
    const { Box, Button, Input, Text } = $.ui.resolve(e);
    const width = Math.max(20, e.props.bodyColumns);
    const rows = panelRows(
      await shownProject($),
      await shownRun($),
      await shownHistory($),
      await shownView($),
      LOG_ROWS,
    );
    const first = rows.find((row) => row.action !== undefined)?.key;
    const line = (row: Row) =>
      fit(row.spans, width).map((part, i) => (
        <Text key={String(i)} {...TONES[part.tone]}>
          {part.text || " "}
        </Text>
      ));

    return (
      <Box flexDirection="column" mono>
        <Box columnGap={1} flexWrap="wrap">
          <Button
            key="refresh"
            label="refresh"
            hotkey="r"
            plain
            dimColor
            onPress={async () => void (await refresh($))}
          />
          <Button
            key="close"
            label="close"
            hotkey="q"
            plain
            dimColor
            role="dismiss"
            onPress={() => $.ui.close({ id: PANE })}
          />
        </Box>
        {rows.map((row) => {
          const { action, field } = row;
          if (field !== undefined) {
            // Every change is kept, so text is not lost when Enter is never pressed.
            const edit = (value: string) =>
              void act($, { kind: "edit", ref: field.ref, value });
            return (
              <Box key={`${row.key}:line`} columnGap={1}>
                {line(row)}
                <Input
                  key={row.key}
                  value={field.value}
                  placeholder={field.placeholder}
                  onInput={edit}
                  onSubmit={edit}
                />
              </Box>
            );
          }
          return action === undefined ? (
            <Box key={row.key}>{line(row)}</Box>
          ) : (
            <Button
              key={row.key}
              label={row.spans
                .map((part) => part.text)
                .join("")
                .trim()}
              plain
              autoFocus={row.key === first ? true : undefined}
              onPress={() => act($, action)}
            >
              {line(row)}
            </Button>
          );
        })}
      </Box>
    );
  });

  on("ui.render", { component: "AbovePrompt" }, async ($, e, next) => {
    const run = await shownRun($);
    if (e.props.hasSurvey || !isActive(run)) return next(e);
    const { Box, Button, Text } = $.ui.resolve(e);
    return (
      <Box flexDirection="column">
        {await next(e)}
        <Box columnGap={1}>
          <Text color="suggestion">packager {run.title}</Text>
          <Text dimColor>{run.status}</Text>
          {run.status === "running" ? (
            <Button
              key="stop"
              label="stop"
              plain
              onPress={async () => void (await stop($))}
            />
          ) : null}
          <Text dimColor wrap="truncate-end">
            {lastLine(run)}
          </Text>
        </Box>
      </Box>
    );
  });
}
