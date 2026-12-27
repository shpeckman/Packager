// What the panel shows, as rows of toned text. Both hosts only draw the rows and carry out
// the action of the one that is pressed.

import type { PanelView, Project, Run, Runner, Timer } from '../claude/types'
import { requiredInputs } from './packager'
import { duration, isActive } from './run'

export type { PanelView } from '../claude/types'

export type Tone = 'title' | 'text' | 'dim' | 'accent' | 'success' | 'warning' | 'error'
export type Span = { text: string; tone: Tone }
export type Action =
  | { kind: 'run'; workflow: string }
  | { kind: 'build' }
  | { kind: 'ci' }
  | { kind: 'clean' }
  | { kind: 'stop' }
  | { kind: 'fix' }
/** *key* is unique in the panel and stays the same while the panel changes. */
export type Row = { key: string; spans: Span[]; action?: Action }

const RUN_TONES = { running: 'accent', stopping: 'warning', passed: 'success', failed: 'error', stopped: 'warning' } as const
const TIMER_TONES = { unknown: 'dim', running: 'accent', passed: 'success', failed: 'error' } as const

const WIDE =
  /[\u1100-\u115f\u2e80-\u303e\u3041-\u33ff\u3400-\u4dbf\u4e00-\u9fff\ua000-\ua4cf\uac00-\ud7a3\uf900-\ufaff\ufe30-\ufe6f\uff00-\uff60\uffe0-\uffe6\u{1f300}-\u{1faff}\u{20000}-\u{3fffd}]/u
const ZERO = /[\p{Mn}\p{Me}\p{Cf}]/u

const span = (text: string, tone: Tone = 'text'): Span => ({ text, tone })

function columnsOf(char: string): number {
  return ZERO.test(char) ? 0 : WIDE.test(char) ? 2 : 1
}

/** Cuts *spans* to *width* terminal columns, ending in `…` when something was cut. */
export function fit(spans: readonly Span[], width: number): Span[] {
  const total = spans.reduce((sum, { text }) => sum + [...text].reduce((n, char) => n + columnsOf(char), 0), 0)
  if (total <= width) return [...spans]

  const kept: Span[] = []
  let left = width - 1
  for (const { text, tone } of spans) {
    let part = ''
    for (const char of text) {
      left -= columnsOf(char)
      if (left < 0) return [...kept, { text: `${part}…`, tone }]
      part += char
    }
    kept.push({ text: part, tone })
  }
  return kept
}

function header(project: Project): Row[] {
  switch (project.state) {
    case 'none':
      return [
        { key: 'none', spans: [span('No packager.json or packager.yml here.', 'dim')] },
        { key: 'none:hint', spans: [span('/packager:init creates one.', 'dim')] },
      ]
    case 'unavailable':
      return [{ key: 'problem', spans: [span(project.problem, 'warning')] }]
    case 'broken':
      return [
        { key: 'broken', spans: [span('Invalid manifest', 'error')] },
        ...project.problem.split('\n').map((line, i) => ({ key: `problem:${i}`, spans: [span(line)] })),
      ]
    case 'ready': {
      const { name, version, formats, platforms } = project.manifest
      const details = [formats.join(' '), platforms.join(' ')].filter(part => part !== '').join(' · ')
      return [{ key: 'manifest', spans: [span(name, 'title'), span(` ${version}`, 'accent'), span(details && `  ${details}`, 'dim')] }]
    }
  }
}

function runRows(run: Run, logRows: number): Row[] {
  const time = duration(run)
  const rows: Row[] = [
    { key: 'gap:run', spans: [span('')] },
    { key: 'run', spans: [span(run.title, 'title'), span(` ${run.status}`, RUN_TONES[run.status]), span(time && ` ${time}`, 'dim')] },
  ]
  if (run.status === 'running') rows.push({ key: 'stop', spans: [span('stop', 'warning')], action: { kind: 'stop' } })
  if (run.status === 'failed') {
    rows.push({ key: 'fix', spans: [span('fix', 'accent'), span('  ask the agent to repair it', 'dim')], action: { kind: 'fix' } })
  }
  const lines = run.lines.slice(-logRows)
  const hidden = run.dropped + run.lines.length - lines.length
  if (hidden > 0) rows.push({ key: 'log:hidden', spans: [span(`… ${hidden} earlier lines`, 'dim')] })
  const first = hidden
  return [...rows, ...lines.map((line, i) => ({ key: `log:${first + i}`, spans: [span(line || ' ', 'dim')] }))]
}

function timerRow(timer: Timer): Row {
  return {
    key: `timer:${timer.unit}`,
    spans: [
      span(timer.workflow),
      span(`  ${timer.schedule}`, 'dim'),
      span(`  ${timer.last_run === 'unknown' ? 'no run yet' : timer.last_run}`, TIMER_TONES[timer.last_run]),
      span(timer.next_run === null ? '' : `  next ${timer.next_run}`, 'dim'),
      span(timer.changed ? '  changed by hand' : '', 'warning'),
    ],
  }
}

function runnerRows(runner: Runner): Row[] {
  return runner.branches.map(branch => {
    const run = runner.runs[branch]
    return {
      key: `runner:${runner.unit}:${branch}`,
      spans: [
        span(runner.workflow),
        span(`  ${runner.remote}/${branch}`, 'dim'),
        run === undefined
          ? span('  no run yet', 'dim')
          : span(`  ${run.result} ${run.commit.slice(0, 7)}`, run.result === 'passed' ? 'success' : 'error'),
        span(runner.active ? '' : '  stopped', 'warning'),
        span(runner.changed ? '  changed by hand' : '', 'warning'),
      ],
    }
  })
}

function section(title: string, rows: readonly Row[]): Row[] {
  if (rows.length === 0) return []
  return [{ key: `gap:${title}`, spans: [span('')] }, { key: `title:${title}`, spans: [span(title, 'title')] }, ...rows]
}

/**
 * The rows of the panel, top to bottom. While a run is active, nothing else can be started,
 * so the rows that start one carry no action. Neither does a workflow with an input that must
 * be given; the row below it shows the command to type. *logRows* limits the output lines shown.
 */
export function panelRows(project: Project, run: Run | null, view: PanelView, logRows: number): Row[] {
  const rows = header(project)
  const isBusy = isActive(run)
  if (project.state === 'ready') {
    const start = (action: Action) => (isBusy ? {} : { action })
    const width = Math.max(5, ...project.workflows.map(workflow => workflow.name.length))
    const workflows: Row[] = project.workflows.flatMap(workflow => {
      const missing = requiredInputs(workflow, project.workflows)
      const optional = Object.keys(workflow.inputs).filter(name => !missing.includes(name))
      const isBlocked = missing.length > 0
      const row: Row = {
        key: `workflow:${workflow.name}`,
        spans: [
          span(workflow.name.padEnd(width), isBusy || isBlocked ? 'dim' : 'text'),
          span(workflow.description && `  ${workflow.description}`, 'dim'),
          span(workflow.needs.length > 0 ? `  needs ${workflow.needs.join(', ')}` : '', 'dim'),
          span(optional.length > 0 ? `  takes ${optional.join(', ')}` : '', 'dim'),
        ],
        ...(isBlocked ? {} : start({ kind: 'run', workflow: workflow.name })),
      }
      if (!isBlocked) return [row]
      const given = [...missing.map(name => ` --input ${name}=…`), ...(view.clean ? [' --clean'] : [])].join('')
      return [row, { key: `inputs:${workflow.name}`, spans: [span(`  /packager:run ${workflow.name}${given}`, 'accent')] }]
    })
    if (workflows.length > 0) {
      workflows.push({
        key: 'clean',
        spans: [span(view.clean ? '[x]' : '[ ]', 'accent'), span(' run in a clean checkout of the last commit', 'dim')],
        action: { kind: 'clean' },
      })
    }
    rows.push(
      ...section('Workflows', workflows),
      ...section('Packages', [
        { key: 'build', spans: [span('build', isBusy ? 'dim' : 'text'), span('  build all formats', 'dim')], ...start({ kind: 'build' }) },
        { key: 'ci', spans: [span('ci   ', isBusy ? 'dim' : 'text'), span('  build and verify', 'dim')], ...start({ kind: 'ci' }) },
      ]),
      ...section('Timers', project.timers.map(timerRow)),
      ...section('Runners', project.runners.flatMap(runnerRows)),
    )
    if (project.problem !== '') {
      rows.push(...section('Not listed', [{ key: 'unlisted', spans: [span(`timers or runners: ${project.problem}`, 'warning')] }]))
    }
  }
  if (run !== null) rows.push(...runRows(run, logRows))
  // Empty spans only ever carry nothing; a row keeps at least one.
  return rows.map(row => ({ ...row, spans: row.spans.filter((part, i) => part.text !== '' || (i === 0 && row.spans.length === 1)) }))
}

/** The command line that an action starts, or undefined when it starts none. */
export function actionArgs(action: Action, view: PanelView): string[] | undefined {
  switch (action.kind) {
    case 'run':
      return ['run', action.workflow, view.cwd, ...(view.clean ? ['--clean'] : [])]
    case 'build':
    case 'ci':
      return [action.kind, view.cwd]
    default:
      return undefined
  }
}
