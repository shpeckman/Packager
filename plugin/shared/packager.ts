// Reads a project through the packager binary. Each host passes its own way to start a
// process; the data types live in the Claude mod's state contract, which may import nothing.

import type { Manifest, Project, Runner, Timer, Workflow } from '../claude/types'

export type { Manifest, Project, Runner, Timer, Workflow } from '../claude/types'

export const BINARY = 'packager'

export type Output = { exitCode: number; stdout: string; stderr: string }

/** Runs `packager ARGS` to its end. Rejects when the binary cannot be started. */
export type Exec = (args: readonly string[]) => Promise<Output>

const INSTALL = 'curl -fsSL https://raw.githubusercontent.com/shpeckman/Packager/main/install.sh | sh'
const MISSING = `packager was not found on PATH. Install it with: ${INSTALL}`
const TOO_OLD = `The installed packager is too old for this plugin. Upgrade it with: ${INSTALL} -s -- --force`

const MANIFEST = /(^|\/)packager\.(json|ya?ml)$/

export function isManifest(path: string): boolean {
  return MANIFEST.test(path)
}

export function folderOf(path: string): string {
  return path.slice(0, Math.max(path.lastIndexOf('/'), 1))
}

/** The error text of a failed call, without the program's name. */
export function errorOf(output: Output): string {
  const text = output.stderr.trim() || output.stdout.trim()
  return text.replace(/^packager: /, '') || `packager exited with status ${output.exitCode}`
}

async function list<T>(exec: Exec, args: readonly string[]): Promise<T[]> {
  const output = await exec(args)
  if (output.exitCode !== 0) throw new Error(errorOf(output))
  return JSON.parse(output.stdout) as T[]
}

/** Reads the project in *folder*. Never rejects: every failure is a state of its own. */
export async function readProject(exec: Exec, folder: string): Promise<Project> {
  let check: Output
  try {
    check = await exec(['check', folder, '--json'])
  } catch {
    return { state: 'unavailable', problem: MISSING }
  }
  if (check.exitCode !== 0) {
    const problem = errorOf(check)
    if (/invalid option: --json/i.test(problem)) return { state: 'unavailable', problem: TOO_OLD }
    if (problem.startsWith('manifest not found')) return { state: 'none' }
    return { state: 'broken', problem }
  }

  try {
    const manifest = JSON.parse(check.stdout) as Manifest
    const root = folderOf(manifest.path)
    const [workflows, timers, runners] = await Promise.allSettled([
      list<Workflow>(exec, ['run', '--list', '--json', folder]),
      list<Timer>(exec, ['timer', 'list', '--json']),
      list<Runner>(exec, ['runner', 'list', '--json']),
    ])
    if (workflows.status === 'rejected') throw workflows.reason
    const failed = [timers, runners].find(result => result.status === 'rejected')
    return {
      state: 'ready',
      manifest,
      // A packager before 0.13.0 lists no inputs.
      workflows: workflows.value.map(workflow => ({ ...workflow, inputs: workflow.inputs ?? {} })),
      timers: timers.status === 'fulfilled' ? timers.value.filter(timer => timer.project === root) : [],
      runners: runners.status === 'fulfilled' ? runners.value.filter(runner => runner.project === root) : [],
      problem: failed === undefined ? '' : messageOf((failed as PromiseRejectedResult).reason),
    }
  } catch (error) {
    return { state: 'broken', problem: messageOf(error) }
  }
}

export function messageOf(error: unknown): string {
  return error instanceof Error ? error.message : String(error)
}

/** The names of the inputs without a default that *workflow* and those it needs declare. */
export function requiredInputs(workflow: Workflow, workflows: readonly Workflow[]): string[] {
  const plan = new Set([workflow])
  // A set visits what is added while it is walked, and each workflow once.
  for (const { needs } of plan) {
    for (const other of workflows) if (needs.includes(other.name)) plan.add(other)
  }
  const names = [...plan].flatMap(({ inputs }) => Object.keys(inputs).filter(name => inputs[name]?.default === null))
  return [...new Set(names)]
}

function inputLine(name: string, input: Workflow['inputs'][string]): string {
  const about = input.description ? `: ${input.description}` : ''
  return `  input ${name}${about} (${input.default === null ? 'required' : `default "${input.default}"`})`
}

/** The project as plain text, for hosts without a panel and for the model. */
export function describe(project: Project): string {
  switch (project.state) {
    case 'none':
      return 'No packager.json or packager.yml here. /packager:init creates one.'
    case 'unavailable':
    case 'broken':
      return project.problem
    case 'ready': {
      const { manifest, workflows, timers, runners, problem } = project
      const lines = [`${manifest.name} ${manifest.version}`, `manifest: ${manifest.path}`]
      if (manifest.formats.length > 0) lines.push(`formats: ${manifest.formats.join(', ')}`)
      if (manifest.platforms.length > 0) lines.push(`platforms: ${manifest.platforms.join(', ')}`)
      for (const workflow of workflows) {
        lines.push(`workflow ${workflow.name}${workflow.description && `: ${workflow.description}`}`)
        for (const [name, input] of Object.entries(workflow.inputs)) lines.push(inputLine(name, input))
      }
      for (const timer of timers) lines.push(`timer ${timer.workflow}: ${timer.schedule}, last run ${timer.last_run}`)
      for (const runner of runners) {
        lines.push(`runner ${runner.workflow}: ${runner.remote} ${runner.branches.join(', ')}, ${runner.active ? 'active' : 'stopped'}`)
      }
      if (problem !== '') lines.push(`timers or runners could not be listed: ${problem}`)
      return lines.join('\n')
    }
  }
}
