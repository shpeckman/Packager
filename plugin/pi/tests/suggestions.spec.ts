import { expect, test } from "bun:test";

import type { Workflow } from "../../claude/types";
import { suggest, suggestionPrompt } from "../../shared/suggestions";

const workflow = (name: string, ...run: string[]) =>
  ({ name, steps: [{ name: "step", run }] }) as unknown as Workflow;
const kinds = (workflows: Workflow[], files = ["shard.yml", "src"]) =>
  suggest(workflows, files).map(({ kind }) => kind);

test("suggests the usual commands of the toolchain", () => {
  expect(suggest([], ["src", "shard.yml", "package.json"])).toEqual([
    { kind: "tests", file: "shard.yml", command: "crystal spec" },
    {
      kind: "format",
      file: "shard.yml",
      command: "crystal tool format --check",
    },
  ]);
  expect(kinds([], ["go.mod"])).toEqual(["tests"]);
  expect(kinds([], ["README.md"])).toEqual([]);
});

test("leaves out what a workflow name or step already covers", () => {
  expect(kinds([workflow("check", "make", "test")])).toEqual(["format"]);
  expect(kinds([workflow("specs", "crystal", "spec")])).toEqual(["format"]);
  expect(kinds([workflow("format", "make", "tidy")])).toEqual(["tests"]);
  expect(kinds([workflow("style", "clang-format", "-n")])).toEqual(["tests"]);
  expect(
    kinds([workflow("all", "sh", "-c", "pytest && cargo fmt --check")]),
  ).toEqual([]);
});

test("ignores words that only look alike", () => {
  expect(
    kinds([workflow("latest", "packager", "build", "--format", "zip")]),
  ).toEqual(["tests", "format"]);
});

test("the prompt names the manifest and the command", () => {
  const text = suggestionPrompt(
    { kind: "tests", file: "go.mod", command: "go test ./..." },
    "/w/packager.yml",
  );
  expect(text).toContain("/w/packager.yml");
  expect(text).toContain("`go test ./...`");
});
