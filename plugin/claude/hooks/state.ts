// The panel's state. Claude Code only lets the file that defines an atom read and update
// it, so the other files go through the functions here.

import { atom, read, update } from 'claude-code'
import type { EngineInterface } from 'claude-code'

import { readProject } from '../../shared/packager'
import type { PanelView, Project, Run } from '../types'
import { cli } from './cli'

export const PANE = 'packager'

const NO_PROJECT: Project = { state: 'none' }
const NO_VIEW: PanelView = { cwd: '', clean: false }

const PROJECT = atom({ plugin: 'packager', key: 'project' } as const, NO_PROJECT, { shape: 'project-1' })
const RUN = atom({ plugin: 'packager', key: 'run' } as const, null as Run | null, { shape: 'run-1' })
const VIEW = atom({ plugin: 'packager', key: 'view' } as const, NO_VIEW, { shape: 'view-1' })

export async function shownProject($: EngineInterface): Promise<Project> {
  return read($, PROJECT)
}

export async function shownRun($: EngineInterface): Promise<Run | null> {
  return read($, RUN)
}

export async function showRun($: EngineInterface, run: Run | null): Promise<void> {
  await update($, RUN, () => run)
}

/** The view, with the session's folder when none was set yet. */
export async function shownView($: EngineInterface): Promise<PanelView> {
  const view = await read($, VIEW)
  return view.cwd === '' ? { ...view, cwd: await $.session.cwd() } : view
}

export async function showFolder($: EngineInterface, cwd: string): Promise<void> {
  await update($, VIEW, view => ({ ...view, cwd }))
}

export async function toggleClean($: EngineInterface): Promise<void> {
  await update($, VIEW, view => ({ ...view, clean: !view.clean }))
}

export async function folder($: EngineInterface): Promise<string> {
  return (await shownView($)).cwd
}

/** Reads the project again and shows it. */
export async function refresh($: EngineInterface): Promise<Project> {
  const project = await readProject(args => cli($, args), await folder($))
  await update($, PROJECT, () => project)
  return project
}
