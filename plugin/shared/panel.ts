// What the panel shows, as rows of toned text. Both hosts only draw the rows and carry out
// the action of the one that is pressed.

import type { PanelView, Project, Run, Runner, Timer } from '../claude/types'
import { requiredInputs } from './packager'
import { outputRows, pageOf, workflowRows } from './pages'
import { section, span } from './rows'
import type { Action, Row } from './rows'
import { duration, isActive } from './run'

export type { PanelView } from '../claude/types'
export { reduce } from './pages'
export type { PanelEffect, PanelEvent } from './pages'
export { fit } from './rows'
export type { Action, Field, Row, Span, Tone } from './rows'

const RUN_TONES = { running: 'accent', stopping: 'warning', passed: 'success', failed: 'error', stopped: 'warning' } as const
const TIMER_TONES = { unknown: 'dim', running: 'accent', passed: 'success', failed: 'error' } as const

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

function homeRows(project: Project, run: Run | null, logRows: number): Row[] {
  const rows = header(project)
  const isBusy = isActive(run)
  if (project.state === 'ready') {
    const start = (action: Action) => (isBusy ? {} : { action })
    const width = Math.max(5, ...project.workflows.map(workflow => workflow.name.length))
    const workflows: Row[] = project.workflows.map(workflow => {
      const missing = requiredInputs(workflow, project.workflows)
      return {
        key: `workflow:${workflow.name}`,
        spans: [
          span(workflow.name.padEnd(width)),
          span(missing.length > 0 ? `  asks for ${missing.join(', ')}` : '', 'accent'),
          span(workflow.description && `  ${workflow.description}`, 'dim'),
          span(workflow.needs.length > 0 ? `  needs ${workflow.needs.join(', ')}` : '', 'dim'),
        ],
        action: { kind: 'open', workflow: workflow.name },
      }
    })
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
  return rows
}

function pageRows(project: Project, run: Run | null, view: PanelView, logRows: number): Row[] {
  const page = pageOf(view.page, project)
  if (page.kind === 'output') return outputRows(page)
  if (page.kind === 'workflow' && project.state === 'ready') return workflowRows(project, page.draft, view.clean, isActive(run))
  return homeRows(project, run, logRows)
}

/**
 * The rows of the panel's current page, top to bottom. While a run is active, nothing else can
 * be started, so the rows that start one carry no action. *logRows* limits the output lines of
 * the last run.
 */
export function panelRows(project: Project, run: Run | null, view: PanelView, logRows: number): Row[] {
  // Empty spans only ever carry nothing; a row keeps at least one.
  return pageRows(project, run, view, logRows).map(row => ({
    ...row,
    spans: row.spans.filter((part, i) => part.text !== '' || (i === 0 && row.spans.length === 1)),
  }))
}
