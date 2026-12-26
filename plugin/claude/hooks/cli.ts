import type { EngineInterface } from 'claude-code'

import { BINARY } from '../../shared/packager'
import type { Output } from '../../shared/packager'

/** Runs a packager command that only reads, to its end. */
export async function cli($: EngineInterface, args: readonly string[], cwd?: string): Promise<Output> {
  const { exitCode, stdout, stderr } = await $.process.run([BINARY, ...args], cwd === undefined ? {} : { cwd })
  return { exitCode, stdout, stderr }
}
