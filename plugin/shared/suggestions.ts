// Workflows a project lacks. The plugin only finds them; the agent writes them into the manifest.

import type { Suggestion, Workflow } from "../claude/types";

export type { Suggestion } from "../claude/types";

type Kind = Suggestion["kind"];

/** What each kind is called, and the words that show that a workflow already covers it. */
const KINDS: Record<Kind, { title: string; known: RegExp }> = {
  tests: {
    title: "run the tests",
    known: /(?<![a-z])(?:py|c)?tests?(?![a-z])|(?<![a-z])specs?(?![a-z])/i,
  },
  // Not `--format`, which picks a package format.
  format: {
    title: "check the formatting",
    known:
      /(?<!--|[a-z])format(?:ting)?(?![a-z])|(?<![a-z])(?:go|rust)?fmt(?![a-z])|prettier/i,
  },
};

/** The usual commands of a project that has the file. The first file found counts. */
const TOOLCHAINS: readonly ({ file: string } & Partial<
  Record<Kind, string>
>)[] = [
  {
    file: "shard.yml",
    tests: "crystal spec",
    format: "crystal tool format --check",
  },
  { file: "Cargo.toml", tests: "cargo test", format: "cargo fmt --check" },
  { file: "go.mod", tests: "go test ./..." },
  {
    file: "mix.exs",
    tests: "mix test",
    format: "mix format --check-formatted",
  },
  { file: "build.zig", tests: "zig build test", format: "zig fmt --check ." },
  { file: "deno.json", tests: "deno test", format: "deno fmt --check" },
  { file: "pyproject.toml", tests: "python3 -m pytest" },
  { file: "package.json", tests: "npm test" },
  { file: "CMakeLists.txt", tests: "ctest --test-dir build" },
];

/** The workflows that the project could use, judged by the files in its root. */
export function suggest(
  workflows: readonly Workflow[],
  files: readonly string[],
): Suggestion[] {
  const words = workflows.flatMap((workflow) => [
    workflow.name,
    ...workflow.steps.flatMap((step) => [step.name, step.run.join(" ")]),
  ]);
  return (Object.keys(KINDS) as Kind[]).flatMap((kind) => {
    if (words.some((text) => KINDS[kind].known.test(text))) return [];
    const found = TOOLCHAINS.find(
      (entry) => entry[kind] !== undefined && files.includes(entry.file),
    );
    return found === undefined
      ? []
      : [{ kind, file: found.file, command: found[kind]! }];
  });
}

export function suggestionTitle(suggestion: Suggestion): string {
  return `add a workflow to ${KINDS[suggestion.kind].title}`;
}

/** The prompt that asks the agent to add the workflow. */
export function suggestionPrompt(
  suggestion: Suggestion,
  manifest: string,
): string {
  return [
    `Add a workflow to ${manifest} to ${KINDS[suggestion.kind].title}.`,
    `The project has a ${suggestion.file}, so \`${suggestion.command}\` is the likely command; use what the project really uses if that differs.`,
    "Follow the packager skill for the manifest format, keep the rest of the manifest as it is, and check the manifest afterwards.",
  ].join("\n");
}
