// The built packages in an output folder. The hosts supply the folder's entries and read the files.

import type { Artifact } from "../claude/types";

const ARTIFACT = /\.(run|tar\.gz|zip)$/;
const CHECKSUM = /^[0-9a-f]{64}(?=\s|$)/i;
const UNITS = ["bytes", "KiB", "MiB", "GiB"] as const;

export type FolderEntry = { name: string; size: number };

/** The packages among *entries*, by name, each with the checksum from the file that Packager writes beside it. */
export async function artifactsOf(
  entries: readonly FolderEntry[],
  read: (name: string) => Promise<string>,
): Promise<Artifact[]> {
  const names = new Set(entries.map(({ name }) => name));
  const checksum = async (name: string): Promise<string | null> => {
    const file = `${name}.sha256`;
    if (!names.has(file)) return null;
    const text = await read(file).catch(() => "");
    return CHECKSUM.exec(text)?.[0].toLowerCase() ?? null;
  };
  const packages = entries
    .filter(({ name }) => ARTIFACT.test(name))
    .sort((a, b) => (a.name < b.name ? -1 : 1));
  return Promise.all(
    packages.map(async ({ name, size }) => ({
      name,
      bytes: size,
      sha256: await checksum(name),
    })),
  );
}

function readableSize(bytes: number): string {
  let [value, unit] = [bytes, 0];
  while (value >= 1024 && unit < UNITS.length - 1)
    [value, unit] = [value / 1024, unit + 1];
  return `${unit === 0 ? value : value.toFixed(1)} ${UNITS[unit]}`;
}

/** The size and the start of the checksum, for one row of the list. */
export function artifactNote({ bytes, sha256 }: Artifact): string {
  return `${readableSize(bytes)}  ${sha256 === null ? "no checksum" : `sha256 ${sha256.slice(0, 12)}…`}`;
}
