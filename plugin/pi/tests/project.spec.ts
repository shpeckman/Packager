import { describe, expect, test } from "bun:test";

import type { Hook, Workflow } from "../../claude/types";
import { describe as describeProject, type Host, planOf, readProject, secretsOf } from "../../shared/packager";

const MANIFEST = {
	path: "/w/packager.json",
	name: "app",
	version: "1",
	description: "",
	formats: [],
	platforms: [],
	repository: null,
};

const workflow = (name: string, needs: string[], secrets: string[]): Workflow => ({
	name,
	description: "",
	needs,
	inputs: {},
	matrix: {},
	secrets,
	steps: [],
});

const WORKFLOWS = [workflow("release", ["test"], ["TOKEN"]), workflow("test", [], ["TOKEN", "KEY"])];

const HOOK: Hook = { path: "/w/.git/hooks/pre-push", origin: "packager", workflow: "test", project: "/w" };

type Setup = { hook?: Hook | null | "fails"; workflows?: Workflow[]; unset?: Host["unset"] };

function host({ hook = null, workflows = WORKFLOWS, unset = async (names) => [...names] }: Setup = {}): Host {
	const answers: Record<string, unknown> = { check: MANIFEST, run: workflows, hook };
	return {
		unset,
		files: async () => [],
		exec: async ([command = ""]) =>
			command === "hook" && hook === "fails"
				? { exitCode: 1, stdout: "", stderr: "packager: unknown hook command: show\n" }
				: { exitCode: 0, stdout: JSON.stringify(command in answers ? answers[command] : []), stderr: "" },
	};
}

describe("reading a project", () => {
	test("takes the push hook as packager reports it", async () => {
		expect(await readProject(host({ hook: HOOK }), "/w")).toMatchObject({ state: "ready", hook: HOOK });
		expect(await readProject(host(), "/w")).toMatchObject({ state: "ready", hook: null });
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
		expect(await readProject(host({ unset }), "/w")).toMatchObject({ unset: ["KEY"] });
		expect(asked).toEqual([["TOKEN", "KEY"]]);
	});

	test("does not ask without secrets, and survives a failed check", async () => {
		const fails: Host["unset"] = async () => {
			throw new Error("no shell");
		};
		expect(await readProject(host({ unset: fails }), "/w")).toMatchObject({ state: "ready", unset: [] });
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

describe("a plan", () => {
	test("holds the needed workflows and their secrets once", () => {
		expect(planOf(WORKFLOWS[0]!, WORKFLOWS).map(({ name }) => name)).toEqual(["release", "test"]);
		expect(secretsOf(WORKFLOWS[0]!, WORKFLOWS)).toEqual(["TOKEN", "KEY"]);
		expect(secretsOf(WORKFLOWS[1]!, WORKFLOWS)).toEqual(["TOKEN", "KEY"]);
	});
});

describe("the project description", () => {
	const text = async (hook: Hook | null | "fails") => describeProject(await readProject(host({ hook }), "/w"));

	test.each([
		[HOOK, "push hook: runs test"],
		[{ ...HOOK, workflow: null }, "push hook: follows the push rules"],
		[{ ...HOOK, project: "/other" }, "push hook: runs test of /other"],
		[{ ...HOOK, origin: "foreign", workflow: null, project: null }, "push hook: not written by packager"],
		[{ ...HOOK, origin: "changed", workflow: null, project: null }, "push hook: changed by hand"],
	] as [Hook, string][])("names the hook %#", async (hook, line) => {
		expect(await text(hook)).toContain(line);
	});

	test("leaves out a missing or unknown hook and names unset secrets", async () => {
		expect(await text(null)).not.toContain("push hook");
		expect(await text("fails")).not.toContain("push hook");
		expect(await text(null)).toContain("secrets not set in this session: TOKEN, KEY");
	});
});
