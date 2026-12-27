import { describe, expect, test } from "bun:test";

import type { Workflow } from "../../claude/types";
import {
  describe as describeProject,
  requiredInputs,
} from "../../shared/packager";
import { argsFor, isPrinting, NEEDS_SHELL, TOOLS } from "../../shared/tools";

const call = (name: string, input: Record<string, unknown>) =>
  argsFor(TOOLS.find((tool) => tool.name === name)!, input, "/w");

const workflow = (
  name: string,
  needs: string[],
  inputs: Workflow["inputs"] = {},
): Workflow => ({
  name,
  description: "",
  needs,
  inputs,
  matrix: {},
  secrets: [],
  steps: [],
});

describe("tool arguments", () => {
  test("inputs keep empty values, dashes and equals signs", () => {
    expect(
      call("run", {
        workflow: "test",
        inputs: { a: "", b: "-1", c: "x=y" },
        clean: true,
      }),
    ).toEqual({
      args: [
        "run",
        "test",
        "/w",
        "--input",
        "a=",
        "--input",
        "b=-1",
        "--input",
        "c=x=y",
        "--clean",
      ],
    });
  });

  test("the user configuration is overridden only on request", () => {
    expect(
      call("run", {
        workflow: "test",
        clean: true,
        no_container: true,
        no_status: true,
        no_user_config: true,
      }),
    ).toEqual({
      args: [
        "run",
        "test",
        "/w",
        "--clean",
        "--no-container",
        "--no-status",
        "--no-user-config",
      ],
    });
    expect(call("run", { workflow: "test", no_status: false })).toEqual({
      args: ["run", "test", "/w"],
    });
  });

  test.each([
    [{ "a=b": "1" }, '"a=b" is not an input name'],
    [{ "": "1" }, '"" is not an input name'],
    [{ a: 1 }, "input a must be a string"],
    [["a=1"], "inputs must be an object of strings"],
  ])("inputs %p are refused", (inputs, problem) => {
    expect(call("run", { workflow: "test", inputs })).toEqual({ problem });
  });

  test("merge takes the project as an option", () => {
    expect(
      call("merge", { artifacts: ["a.zip"], project: "app", config: "p.yml" }),
    ).toEqual({
      args: [
        "merge",
        "a.zip",
        "--project",
        "app",
        "--config",
        "p.yml",
        "--json",
      ],
    });
  });

  test("merge needs artifacts and refuses options among them", () => {
    expect(call("merge", {})).toEqual({
      problem: "artifacts must name at least one file",
    });
    expect(call("merge", { artifacts: [] })).toEqual({
      problem: "artifacts must name at least one file",
    });
    expect(call("merge", { artifacts: ["--json"] })).toHaveProperty("problem");
  });
});

describe("required inputs", () => {
  const value = { description: null, default: null };
  const optional = { description: null, default: "" };

  test("include those of needed workflows once, also in a cycle", () => {
    const all = [
      workflow("a", ["b", "gone"], { x: value, o: optional }),
      workflow("b", ["c"], { x: value }),
      workflow("c", ["a"], { y: value }),
    ];
    expect(requiredInputs(all[0]!, all).sort()).toEqual(["x", "y"]);
  });

  test("are named in the project description", () => {
    const text = describeProject({
      state: "ready",
      manifest: {
        path: "/w/packager.json",
        name: "app",
        version: "1",
        description: "",
        formats: [],
        platforms: [],
        repository: null,
      },
      workflows: [
        workflow("a", [], {
          x: value,
          o: { description: "Greeting", default: "hi" },
        }),
      ],
      timers: [],
      runners: [],
      hook: null,
      preCommit: null,
      config: "unknown",
      unset: [],
      suggestions: [],
      problem: "",
    });
    expect(text).toContain("input x (required)");
    expect(text).toContain('input o: Greeting (default "hi")');
  });
});

describe("printing runs", () => {
  test("a dry run adds the option and counts as printing", () => {
    expect(call("run", { workflow: "test", dry_run: true })).toEqual({
      args: ["run", "test", "/w", "--dry-run"],
    });
    expect(isPrinting(["run", "test", "/w", "--dry-run"])).toBe(true);
    expect(isPrinting(["run", "test", "/w"])).toBe(false);
    for (const name of ["inspect", "verify", "merge"])
      expect(isPrinting([name, "dist/a.run"])).toBe(true);
    expect(isPrinting(["build", "/w"])).toBe(false);
  });

  test("command text with shell syntax goes to the agent", () => {
    for (const text of [
      "dist/*",
      "~/a",
      "'a b'",
      '"a"',
      "$X",
      "a?.zip",
      "{a,b}",
    ])
      expect(NEEDS_SHELL.test(text)).toBe(true);
    expect(NEEDS_SHELL.test("dist/a.zip --json")).toBe(false);
  });
});
