// The pages behind the panel's first one, and what each action does to the panel. Nothing here
// touches a host: `reduce` returns the next view and the effect that the host carries out.

import type { PanelPage, PanelView, Project, Run, RunDraft, Workflow } from '../claude/types'
import { planOf, requiredInputs, secretsOf } from './packager'
import { endedRows, runSpans, section, span } from './rows'
import type { Action, FieldRef, Row } from './rows'
import { argsFor, TOOLS } from './tools'

const RUN = TOOLS.find(tool => tool.name === 'run')!

type Ready = Extract<Project, { state: 'ready' }>
type OutputPage = Extract<PanelPage, { kind: 'output' }>

/** What the host does after an action. `print` runs a short command and answers with a `printed` event. */
export type PanelEffect =
  // Without *cwd* the run starts in the folder of the view.
  | { kind: 'run'; args: string[]; cwd?: string }
  | { kind: 'print'; args: string[] }
  | { kind: 'stop' }
  | { kind: 'fix'; id: number }

/** An action of the user, or the result of a `print` effect. */
export type PanelEvent = Action | { kind: 'printed'; args: string[]; ok: boolean; text: string }

const HOME: PanelPage = { kind: 'home' }
const OUTPUT_TONES = { running: 'accent', passed: 'success', failed: 'error' } as const

const isGiven = (draft: RunDraft, input: string): boolean => Object.hasOwn(draft.inputs, input)

function missingInputs(project: Ready, draft: RunDraft): string[] {
  const workflow = project.workflows.find(({ name }) => name === draft.workflow)
  return workflow === undefined ? [] : requiredInputs(workflow, project.workflows).filter(name => !isGiven(draft, name))
}

/** The page to show for *page*: the first one when its workflow is not in *project*. */
export function pageOf(page: PanelPage, project: Project): PanelPage {
  if (page.kind !== 'workflow') return page
  const isKnown = project.state === 'ready' && project.workflows.some(({ name }) => name === page.draft.workflow)
  return isKnown ? page : HOME
}

function inputRows(workflow: Workflow, project: Ready, draft: RunDraft): Row[] {
  // A workflow and one it needs may declare the same input; the nearest declaration describes it.
  const inputs = new Map<string, Workflow['inputs'][string]>()
  for (const each of planOf(workflow, project.workflows)) {
    for (const [name, input] of Object.entries(each.inputs)) if (!inputs.has(name)) inputs.set(name, input)
  }
  const required = requiredInputs(workflow, project.workflows)
  const width = Math.max(0, ...[...inputs.keys()].map(name => name.length))

  return [...inputs].flatMap(([name, input]) => {
    const given = isGiven(draft, name)
    const isRequired = required.includes(name)
    const placeholder = given ? 'empty' : isRequired ? 'required' : `default "${input.default ?? ''}"`
    const rows: Row[] = [
      {
        key: `form:input:${name}`,
        spans: [span(`${name.padEnd(width)}  `, isRequired && !given ? 'warning' : 'text')],
        field: { ref: { input: name }, value: draft.inputs[name] ?? '', placeholder },
      },
    ]
    if (input.description) rows.push({ key: `form:about:${name}`, spans: [span(`  ${input.description}`, 'dim')] })
    if (given && !isRequired) {
      rows.push({
        key: `form:unset:${name}`,
        spans: [span(`  use the default "${input.default ?? ''}"`, 'accent')],
        action: { kind: 'unset', input: name },
      })
    }
    return rows
  })
}

function matrixRows(plan: readonly Workflow[]): Row[] {
  return plan.flatMap(({ name, matrix }) =>
    Object.entries(matrix).map(([axis, values]) => ({
      key: `form:matrix:${name}:${axis}`,
      spans: [span(axis), span(`  ${values.join(', ')}`, 'dim'), span(plan.length > 1 ? `  in ${name}` : '', 'dim')],
    })),
  )
}

/** The page of one workflow: its inputs, secrets, matrix and run options, with *draft* filled in. */
export function workflowRows(project: Ready, draft: RunDraft, clean: boolean, isBusy: boolean): Row[] {
  const workflow = project.workflows.find(({ name }) => name === draft.workflow)
  if (workflow === undefined) return []

  const missing = missingInputs(project, draft)
  const secrets = secretsOf(workflow, project.workflows)
  const unset = secrets.filter(name => project.unset.includes(name))
  const plan = planOf(workflow, project.workflows)
  const hint = isBusy
    ? 'another run is active'
    : missing.length > 0
      ? `needs ${missing.join(', ')}`
      : unset.length > 0
        ? `will be refused, not set: ${unset.join(', ')}`
        : ''
  const option = (name: 'revision' | 'container' | 'jobs', placeholder: string): Row => ({
    key: `form:${name}`,
    spans: [span(`${name.padEnd(9)}  `)],
    field: { ref: { option: name }, value: draft[name], placeholder },
  })

  return [
    { key: 'form:title', spans: [span(workflow.name, 'title'), span(workflow.description && `  ${workflow.description}`, 'dim')] },
    ...(plan.length > 1
      ? [{ key: 'form:needs', spans: [span(`also runs ${plan.slice(1).map(({ name }) => name).join(', ')}`, 'dim')] }]
      : []),
    { key: 'form:gap', spans: [span('')] },
    {
      key: 'form:start',
      spans: [span('start', isBusy ? 'dim' : 'accent'), span(hint && `    ${hint}`, 'warning')],
      ...(isBusy ? {} : { action: { kind: 'start' } as const }),
    },
    {
      key: 'form:dry-run',
      spans: [span('dry run', 'accent'), span('  show the plan, run nothing', 'dim')],
      action: { kind: 'dry-run' },
    },
    ...section('Inputs', inputRows(workflow, project, draft)),
    ...section(
      'Secrets',
      secrets.map(name => ({
        key: `form:secret:${name}`,
        spans: [span(name), unset.includes(name) ? span('  not set in this session', 'warning') : span('  set', 'success')],
      })),
    ),
    ...section('Matrix', matrixRows(plan)),
    ...section('Options', [
      draft.revision === ''
        ? {
            key: 'form:clean',
            spans: [span(clean ? '[x]' : '[ ]', 'accent'), span(' run in a clean checkout of the last commit', 'dim')],
            action: { kind: 'clean' },
          }
        : { key: 'form:clean', spans: [span('runs in a clean checkout of the revision', 'dim')] },
      option('revision', 'commit, branch or tag'),
      option('container', 'image; needs a clean checkout or a revision'),
      option('jobs', 'jobs at the same time'),
    ]),
    { key: 'form:end', spans: [span('')] },
    { key: 'form:back', spans: [span('back', 'accent')], action: { kind: 'back' } },
  ]
}

/** The page with the output of a short command. */
export function outputRows(page: OutputPage): Row[] {
  return [
    { key: 'output:title', spans: [span(page.title, 'title'), span(` ${page.status}`, OUTPUT_TONES[page.status])] },
    { key: 'output:back', spans: [span('back', 'accent')], action: { kind: 'back' } },
    { key: 'output:gap', spans: [span('')] },
    ...page.lines.map((line, i) => ({ key: `output:${i}`, spans: [span(line || ' ')] })),
  ]
}

/** The page of a run from the history. */
export function pastRunRows(run: Run, isBusy: boolean): Row[] {
  return [
    { key: 'past:title', spans: runSpans(run) },
    { key: 'past:folder', spans: [span(`in ${run.cwd}`, 'dim')] },
    { key: 'past:gap', spans: [span('')] },
    ...endedRows(run, isBusy).map(row => ({ ...row, key: `past:${row.key}` })),
    { key: 'past:back', spans: [span('back', 'accent')], action: { kind: 'back' } },
    { key: 'past:end', spans: [span('')] },
    ...(run.dropped > 0 ? [{ key: 'past:hidden', spans: [span(`… ${run.dropped} earlier lines`, 'dim')] }] : []),
    ...run.lines.map((line, i) => ({ key: `past:log:${i}`, spans: [span(line || ' ', 'dim')] })),
  ]
}

function edited(draft: RunDraft, ref: FieldRef, value: string): RunDraft {
  if ('option' in ref) return { ...draft, [ref.option]: value.trim() }
  // Leaving an untouched field empty gives no value; emptying one that had a value does.
  if (value === '' && !isGiven(draft, ref.input)) return draft
  return { ...draft, inputs: { ...draft.inputs, [ref.input]: value } }
}

function withoutInput(draft: RunDraft, input: string): RunDraft {
  const { [input]: _, ...inputs } = draft.inputs
  return { ...draft, inputs }
}

function runArgs(draft: RunDraft, view: PanelView, isDry: boolean): ReturnType<typeof argsFor> {
  const { workflow, inputs, revision, container, jobs } = draft
  const input = {
    workflow,
    inputs,
    // A revision is checked out cleanly anyway.
    ...(view.clean && revision === '' ? { clean: true } : {}),
    ...(revision === '' ? {} : { revision }),
    ...(container === '' ? {} : { container }),
    ...(jobs === '' ? {} : { jobs: Number(jobs) }),
    ...(isDry ? { dry_run: true } : {}),
  }
  return argsFor(RUN, input, view.cwd)
}

/**
 * The view after *event*, and what the host has to do. A *problem* is for the user: the event
 * could not be carried out.
 */
export function reduce(view: PanelView, event: PanelEvent, project: Project): { view: PanelView; effect?: PanelEffect; problem?: string } {
  const page = pageOf(view.page, project)
  const show = (next: PanelPage): PanelView => ({ ...view, page: next })

  switch (event.kind) {
    case 'open':
      return { view: show({ kind: 'workflow', draft: { workflow: event.workflow, inputs: {}, revision: '', container: '', jobs: '' } }) }
    case 'back':
      return { view: show(page.kind === 'output' ? pageOf(page.back, project) : HOME) }
    case 'edit':
      return page.kind === 'workflow' ? { view: show({ ...page, draft: edited(page.draft, event.ref, event.value) }) } : { view }
    case 'unset':
      return page.kind === 'workflow' ? { view: show({ ...page, draft: withoutInput(page.draft, event.input) }) } : { view }
    case 'start':
    case 'dry-run': {
      if (page.kind !== 'workflow' || project.state !== 'ready') return { view }
      const missing = missingInputs(project, page.draft)
      if (missing.length > 0) return { view, problem: `Give a value for ${missing.join(', ')} first.` }
      const isDry = event.kind === 'dry-run'
      const made = runArgs(page.draft, view, isDry)
      if ('problem' in made) return { view, problem: made.problem }
      const { args } = made
      if (!isDry) return { view: show(HOME), effect: { kind: 'run', args } }
      const output: OutputPage = { kind: 'output', title: `dry run of ${page.draft.workflow}`, args, status: 'running', lines: [], back: page }
      return { view: show(output), effect: { kind: 'print', args } }
    }
    case 'printed': {
      // The user may have left the page, or opened another, before the command ended.
      if (page.kind !== 'output' || page.status !== 'running' || page.args.join('\0') !== event.args.join('\0')) return { view }
      return { view: show({ ...page, status: event.ok ? 'passed' : 'failed', lines: event.text.trimEnd().split('\n') }) }
    }
    case 'clean':
      return { view: { ...view, clean: !view.clean } }
    case 'build':
    case 'ci':
      return { view, effect: { kind: 'run', args: [event.kind, view.cwd] } }
    case 'show-run':
      return { view: show({ kind: 'run', id: event.id }) }
    case 'again':
      return { view: show(HOME), effect: { kind: 'run', args: event.args, cwd: event.cwd } }
    case 'stop':
      return { view, effect: { kind: 'stop' } }
    case 'fix':
      return { view, effect: { kind: 'fix', id: event.id } }
  }
}
