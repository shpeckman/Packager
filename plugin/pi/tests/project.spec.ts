import { describe, expect, test } from "bun:test";

import type {
  Hook,
  PreCommitHook,
  UserConfig,
  Workflow,
} from "../../claude/types";
import {
  describe as describeProject,
  type Host,
  planOf,
  readProject,
  secretsOf,
} from "../../shared/packager";

const MANIFEST = {
  path: "/w/packager.json",
  name: "app",
  version: "1",
  description: "",
  formats: [],
  platforms: [],
  repository: null,
};

const workflow = (
  name: string,
  needs: string[],
  secrets: string[],
): Workflow => ({
  name,
  description: "",
  needs,
  inputs: {},
  matrix: {},
  secrets,
  steps: [],
});

const WORKFLOWS = [
  workflow("release", ["test"], ["TOKEN"]),
  workflow("test", [], ["TOKEN", "KEY"]),
];

const HOOK: Hook = {
  path: "/w/.git/hooks/pre-push",
  origin: "packager",
  workflow: "test",
  project: "/w",
};

const CONFIG: UserConfig = {
  path: "/home/u/.config/packager/config.yml",
  exists: true,
  run: { jobs: 4, container: null, status: true },
  runner: { interval: 60 },
  init: { formats: ["run"] },
  pre_commit: [["make", "format"]],
};

/** `failure` is what packager prints when it refuses both the pre-commit and the config command. */
type Setup = {
  hook?: Hook | null | "fails";
  workflows?: Workflow[];
  unset?: Host["unset"];
  preCommit?: PreCommitHook | null;
  config?: UserConfig;
  failure?: string;
  stored?: string[];
};

function host(setup: Setup = {}): Host {
  const {
    hook = null,
    workflows = WORKFLOWS,
    preCommit = null,
    config = CONFIG,
    failure,
  } = setup;
  const answers: Record<string, unknown> = {
    check: MANIFEST,
    run: workflows,
    hook,
    config,
    secret: { project: "/w", names: setup.stored ?? [] },
  };
  const refuse = (stderr: string) => ({ exitCode: 1, stdout: "", stderr });
  return {
    unset: setup.unset ?? (async (names) => [...names]),
    files: async () => [],
    exec: async (args) => {
      const [command = ""] = args;
      const isPreCommit = args.includes("--pre-commit");
      if (failure !== undefined && (isPreCommit || command === "config"))
        return refuse(failure);
      if (command === "hook" && !isPreCommit && hook === "fails")
        return refuse("packager: unknown hook command: show\n");
      const value = isPreCommit
        ? preCommit
        : command in answers
          ? answers[command]
          : [];
      return { exitCode: 0, stdout: JSON.stringify(value), stderr: "" };
    },
  };
}

describe("reading a project", () => {
  test("takes the push hook as packager reports it", async () => {
    expect(await readProject(host({ hook: HOOK }), "/w")).toMatchObject({
      state: "ready",
      hook: HOOK,
    });
    expect(await readProject(host(), "/w")).toMatchObject({
      state: "ready",
      hook: null,
    });
  });

  test("a packager without `hook show` is no problem of the project", async () => {
    expect(await readProject(host({ hook: "fails" }), "/w")).toMatchObject({
      state: "ready",
      hook: "unknown",
      problem: "",
    });
  });

  test("asks for each secret name once and keeps the unset ones", async () => {
    const asked: string[][] = [];
    const unset: Host["unset"] = async (names) => {
      asked.push([...names]);
      return ["KEY"];
    };
    expect(await readProject(host({ unset }), "/w")).toMatchObject({
      unset: ["KEY"],
    });
    expect(asked).toEqual([["TOKEN", "KEY"]]);
  });

  test("a stored secret counts as set", async () => {
    expect(await readProject(host({ stored: ["KEY"] }), "/w")).toMatchObject({
      unset: ["TOKEN"],
    });
  });

  test("does not ask without secrets, and survives a failed check", async () => {
    const fails: Host["unset"] = async () => {
      throw new Error("no shell");
    };
    expect(await readProject(host({ unset: fails }), "/w")).toMatchObject({
      state: "ready",
      unset: [],
    });
    const workflows = [workflow("test", [], [])];
    const asked: unknown[] = [];
    const unset: Host["unset"] = async (names) => {
      asked.push(names);
      return [];
    };
    await readProject(host({ workflows, unset }), "/w");
    expect(asked).toEqual([]);
  });
});

describe("the user configuration and the pre-commit hook", () => {
  const PRE_COMMIT: PreCommitHook = {
    path: "/w/.git/hooks/pre-commit",
    origin: "packager",
  };

  test("are read as packager reports them", async () => {
    expect(
      await readProject(host({ preCommit: PRE_COMMIT }), "/w"),
    ).toMatchObject({
      state: "ready",
      preCommit: PRE_COMMIT,
      config: CONFIG,
      problem: "",
    });
  });

  test.each([
    'packager: unknown command "config"; run `packager --help`\n',
    "packager: Invalid option: --pre-commit\n",
  ])(
    "a packager without them is no problem of the project %#",
    async (failure) => {
      expect(await readProject(host({ failure }), "/w")).toMatchObject({
        state: "ready",
        preCommit: "unknown",
        config: "unknown",
        problem: "",
      });
    },
  );

  test("an invalid file is reported beside a usable project", async () => {
    const failure =
      'packager: invalid configuration /c/packager/config.yml:\n  - /run/jbos: Property "jbos" is not allowed\n';
    const project = await readProject(host({ failure }), "/w");
    expect(project).toMatchObject({
      state: "ready",
      config: { problem: expect.stringContaining("/run/jbos") },
    });
  });

  test("are described to the agent", async () => {
    const text = describeProject(
      await readProject(host({ preCommit: PRE_COMMIT }), "/w"),
    );
    expect(text).toContain("pre-commit hook: runs your pre_commit commands");
    expect(text).toContain("jobs 4");
    expect(text).toContain("clean runs set a commit status");
    expect(text).toContain("make format");
    expect(text).toContain("runner interval 60s, init formats run");
  });
});

describe("a plan", () => {
  test("holds the needed workflows and their secrets once", () => {
    expect(planOf(WORKFLOWS[0]!, WORKFLOWS).map(({ name }) => name)).toEqual([
      "release",
      "test",
    ]);
    expect(secretsOf(WORKFLOWS[0]!, WORKFLOWS)).toEqual(["TOKEN", "KEY"]);
    expect(secretsOf(WORKFLOWS[1]!, WORKFLOWS)).toEqual(["TOKEN", "KEY"]);
  });
});

describe("the project description", () => {
  const text = async (hook: Hook | null | "fails") =>
    describeProject(await readProject(host({ hook }), "/w"));

  test.each([
    [HOOK, "push hook: runs test"],
    [{ ...HOOK, workflow: null }, "push hook: follows the push rules"],
    [{ ...HOOK, project: "/other" }, "push hook: runs test of /other"],
    [
      { ...HOOK, origin: "foreign", workflow: null, project: null },
      "push hook: not written by packager",
    ],
    [
      { ...HOOK, origin: "changed", workflow: null, project: null },
      "push hook: changed by hand",
    ],
  ] as [Hook, string][])("names the hook %#", async (hook, line) => {
    expect(await text(hook)).toContain(line);
  });

  test("leaves out a missing or unknown hook and names unset secrets", async () => {
    expect(await text(null)).not.toContain("push hook");
    expect(await text("fails")).not.toContain("push hook");
    expect(await text(null)).toContain(
      "secrets not set: TOKEN, KEY",
    );
  });
});
