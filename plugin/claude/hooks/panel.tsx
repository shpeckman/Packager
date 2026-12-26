import type { EngineInterface, On, ThemeKey } from 'claude-code'

import { describe } from '../../shared/packager'
import { actionArgs, fit, panelRows } from '../../shared/panel'
import type { Action, Row, Tone } from '../../shared/panel'
import { fixPrompt, isActive, lastLine } from '../../shared/run'
import { showAgain, start, stop } from './runs'
import { PANE, refresh, shownProject, shownRun, shownView, toggleClean } from './state'

const LOG_ROWS = 30

const TONES: Record<Tone, { color?: ThemeKey; bold?: true; dimColor?: true }> = {
  title: { bold: true },
  text: {},
  dim: { dimColor: true },
  accent: { color: 'suggestion' },
  success: { color: 'success' },
  warning: { color: 'warning' },
  error: { color: 'error' },
}

async function act($: EngineInterface, action: Action): Promise<void> {
  const view = await shownView($)
  const args = actionArgs(action, view)
  if (args !== undefined) {
    const started = await start($, args, view.cwd)
    if ('problem' in started) $.ui.toast(started.problem)
    return
  }
  if (action.kind === 'clean') await toggleClean($)
  if (action.kind === 'stop') await stop($)
  if (action.kind === 'fix') {
    const run = await shownRun($)
    if (run === null) return
    // Waits until the session is idle, which must not hold up the press.
    void $.prompt.submit({ text: fixPrompt(run), consent: `The user pressed "fix" on the failed ${run.title}` }).catch(() => {})
  }
}

/** Opens the panel, or closes it when it is open. Answers with text where no panel can be shown. */
async function toggle($: EngineInterface): Promise<string> {
  if ((await $.ui.panes()).some(pane => pane.id === PANE)) {
    await $.ui.close({ id: PANE })
    return 'Packager panel closed.'
  }
  await showAgain($)
  const project = await refresh($)
  const { isPlaced } = await $.ui.open({ id: PANE, title: 'Packager', focus: true, columns: 76, rows: 24 })
  if (isPlaced) return 'Packager panel opened.'
  await $.ui.close({ id: PANE })
  return describe(project)
}

export function registerPanel(on: On): void {
  on('command.run', { command: 'packager:panel' }, async ($, e, next) =>
    e.args.trim() === '' ? { text: await toggle($) } : next(e),
  ).catch((_$, e, next) => next(e))

  on('ui.render', { component: 'Pane', requestId: PANE }, async ($, e) => {
    const { Box, Button, Text } = $.ui.resolve(e)
    const width = Math.max(20, e.props.bodyColumns)
    const rows = panelRows(await shownProject($), await shownRun($), await shownView($), LOG_ROWS)
    const first = rows.find(row => row.action !== undefined)?.key
    const line = (row: Row) =>
      fit(row.spans, width).map((part, i) => (
        <Text key={String(i)} {...TONES[part.tone]}>
          {part.text || ' '}
        </Text>
      ))

    return (
      <Box flexDirection="column" mono>
        <Box columnGap={1} flexWrap="wrap">
          <Button key="refresh" label="refresh" hotkey="r" plain dimColor onPress={async () => void (await refresh($))} />
          <Button key="close" label="close" hotkey="q" plain dimColor role="dismiss" onPress={() => $.ui.close({ id: PANE })} />
        </Box>
        {rows.map(row => {
          const { action } = row
          return action === undefined ? (
            <Box key={row.key}>{line(row)}</Box>
          ) : (
            <Button
              key={row.key}
              label={row.spans.map(part => part.text).join('').trim()}
              plain
              autoFocus={row.key === first ? true : undefined}
              onPress={() => act($, action)}
            >
              {line(row)}
            </Button>
          )
        })}
      </Box>
    )
  })

  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    const run = await shownRun($)
    if (e.props.hasSurvey || !isActive(run)) return next(e)
    const { Box, Button, Text } = $.ui.resolve(e)
    return (
      <Box flexDirection="column">
        {await next(e)}
        <Box columnGap={1}>
          <Text color="suggestion">packager {run.title}</Text>
          <Text dimColor>{run.status}</Text>
          {run.status === 'running' ? <Button key="stop" label="stop" plain onPress={async () => void (await stop($))} /> : null}
          <Text dimColor wrap="truncate-end">
            {lastLine(run)}
          </Text>
        </Box>
      </Box>
    )
  })
}
