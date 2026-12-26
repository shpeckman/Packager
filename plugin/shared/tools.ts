// The tools both hosts offer the model. Each one is a packager command line; the hosts add
// the prefix their tool names carry, run it, and return its output.

import { messageOf } from './packager'

type Input = Readonly<Record<string, unknown>>

export type ToolSpec = {
  name: string
  title: string
  description: string
  /** JSON Schema of the input. */
  schema: { type: 'object'; properties: Record<string, unknown>; required?: string[]; additionalProperties: false }
  /** Runs code from the project, so it goes through the session's one visible run. */
  isRun: boolean
  /** The command line after `packager`. Throws on input that the schema cannot rule out. */
  args: (input: Input, cwd: string) => string[]
}

const text = (description: string) => ({ type: 'string', minLength: 1, description })
const texts = (description: string) => ({ type: 'array', items: { type: 'string', minLength: 1 }, description })
const flag = (description: string) => ({ type: 'boolean', description })

const PROJECT = text('Project folder. Default: the working folder.')
const CONFIG = text('Manifest file, when it is not packager.json or packager.yml in the project folder.')

// A value that starts with a dash would be read as an option.
function value(input: Input, key: string): string | undefined {
  const given = input[key]
  if (given === undefined || given === null || given === '') return undefined
  if (typeof given !== 'string') throw new Error(`${key} must be a string`)
  if (given.startsWith('-')) throw new Error(`${key} must not start with a dash`)
  return given
}

function required(input: Input, key: string): string {
  const given = value(input, key)
  if (given === undefined) throw new Error(`${key} is required`)
  return given
}

function values(input: Input, key: string): string[] {
  const given = input[key] ?? []
  if (!Array.isArray(given)) throw new Error(`${key} must be a list of strings`)
  return given.map(item => required({ [key]: item }, key))
}

function option(input: Input, key: string, name = `--${key}`): string[] {
  const given = value(input, key)
  return given === undefined ? [] : [name, given]
}

const project = (input: Input, cwd: string) => value(input, 'project') ?? cwd

export const TOOLS: readonly ToolSpec[] = [
  {
    name: 'check',
    title: 'Check manifest',
    description: 'Validate a Packager manifest without building. Returns the name, version, formats and platforms as JSON, or the error.',
    schema: { type: 'object', properties: { project: PROJECT, config: CONFIG }, additionalProperties: false },
    isRun: false,
    args: (input, cwd) => ['check', project(input, cwd), ...option(input, 'config'), '--json'],
  },
  {
    name: 'workflows',
    title: 'List workflows',
    description: 'List the named workflows of a Packager manifest as JSON: description, needs, matrix, secret names and steps.',
    schema: { type: 'object', properties: { project: PROJECT, config: CONFIG }, additionalProperties: false },
    isRun: false,
    args: (input, cwd) => ['run', '--list', '--json', ...option(input, 'config'), project(input, cwd)],
  },
  {
    name: 'inspect',
    title: 'Inspect artifact',
    description: 'List the contents, size and SHA-256 of a built artifact (.run, .tar.gz or .zip) as JSON.',
    schema: {
      type: 'object',
      properties: { artifact: text('Path of the artifact.') },
      required: ['artifact'],
      additionalProperties: false,
    },
    isRun: false,
    args: input => ['inspect', required(input, 'artifact'), '--json'],
  },
  {
    name: 'verify',
    title: 'Verify artifacts',
    description: 'Check the integrity of built artifacts and their SHA-256 sidecar files.',
    schema: {
      type: 'object',
      properties: {
        artifacts: { ...texts('Paths of the artifacts.'), minItems: 1 },
        require_checksum: flag('Fail when a sidecar file is missing.'),
      },
      required: ['artifacts'],
      additionalProperties: false,
    },
    isRun: false,
    args: input => {
      const artifacts = values(input, 'artifacts')
      if (artifacts.length === 0) throw new Error('artifacts must name at least one file')
      return ['verify', ...artifacts, ...(input['require_checksum'] === true ? ['--require-checksum'] : [])]
    },
  },
  {
    name: 'build',
    title: 'Build packages',
    description:
      "Build the project's packages into its output folder. This runs the manifest's packaging actions. " +
      'With verify, every artifact is checked before the post-packaging actions run (packager ci).',
    schema: {
      type: 'object',
      properties: {
        project: PROJECT,
        config: CONFIG,
        formats: texts('Formats to build, of run, tar.gz and zip. Default: those of the manifest.'),
        platforms: texts('Platforms to build. Default: those of the manifest.'),
        verify: flag('Verify every artifact.'),
        reproducible: flag('Build twice and compare the digests; implies verify.'),
      },
      additionalProperties: false,
    },
    isRun: true,
    args: (input, cwd) => {
      const isReproducible = input['reproducible'] === true
      return [
        input['verify'] === true || isReproducible ? 'ci' : 'build',
        project(input, cwd),
        ...option(input, 'config'),
        ...values(input, 'formats').flatMap(format => ['--format', format]),
        ...values(input, 'platforms').flatMap(platform => ['--platform', platform]),
        ...(isReproducible ? ['--reproducible'] : []),
      ]
    },
  },
  {
    name: 'run',
    title: 'Run workflow',
    description:
      'Run a named workflow of the manifest with the workflows it needs, and wait for the result. ' +
      'The user sees the output live. This runs the commands in the manifest.',
    schema: {
      type: 'object',
      properties: {
        workflow: text('Name of the workflow.'),
        project: PROJECT,
        config: CONFIG,
        clean: flag('Run in a temporary checkout of the last commit instead of the working tree.'),
        revision: text('Run in a temporary checkout of this commit, branch or tag.'),
        container: text('Podman image to run every step in; needs clean or revision.'),
        jobs: { type: 'integer', minimum: 1, description: 'Workflows to run at once. Default: 1.' },
      },
      required: ['workflow'],
      additionalProperties: false,
    },
    isRun: true,
    args: (input, cwd) => {
      const jobs = input['jobs']
      if (jobs !== undefined && !(Number.isInteger(jobs) && (jobs as number) > 0)) {
        throw new Error('jobs must be a whole number above 0')
      }
      return [
        'run',
        required(input, 'workflow'),
        project(input, cwd),
        ...option(input, 'config'),
        ...(input['clean'] === true ? ['--clean'] : []),
        ...option(input, 'revision'),
        ...option(input, 'container'),
        ...(jobs === undefined ? [] : ['--jobs', String(jobs)]),
      ]
    },
  },
]

/** The title of a run in the panel, such as `run test`. */
export function runTitle(args: readonly string[]): string {
  return args[0] === 'run' ? `run ${args[1]}` : (args[0] ?? '')
}

/** The command line for a call, or the reason why its input is refused. */
export function argsFor(tool: ToolSpec, input: Input, cwd: string): { args: string[] } | { problem: string } {
  try {
    return { args: tool.args(input, cwd) }
  } catch (error) {
    return { problem: messageOf(error) }
  }
}
