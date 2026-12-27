import { expect, test } from "bun:test";
import type { PanelPage, PanelView, Project, Workflow } from "../../claude/types";
import { type PanelEvent, pageOf, reduce, workflowRows } from "../../shared/pages";

type Ready = Extract<Project, { state: "ready" }>;

const workflow = (name: string, more: Partial<Workflow> = {}): Workflow => ({
	name,
	description: "",
	needs: [],
	matrix: {},
	secrets: [],
	inputs: {},
	...more,
}) as Workflow;

const PROJECT = {
	state: "ready",
	workflows: [
		workflow("publish", { inputs: { channel: { description: "Where to", default: null } }, secrets: ["TOKEN"] }),
		workflow("ship", { needs: ["publish"], inputs: { note: { description: null, default: "none" } }, matrix: { arch: ["x64", "arm64"] } }),
	],
	unset: ["TOKEN"],
} as unknown as Ready;

const HOME: PanelView = { cwd: "/w", clean: false, page: { kind: "home" } };

/** Applies *events* one after another and returns the last step. */
function play(events: PanelEvent[], view = HOME) {
	let step: ReturnType<typeof reduce> = { view };
	for (const event of events) step = reduce(step.view, event, PROJECT);
	return step;
}

const OPEN: PanelEvent = { kind: "open", workflow: "ship" };
const input = (name: string, value: string): PanelEvent => ({ kind: "edit", ref: { input: name }, value });
const option = (name: "revision" | "container" | "jobs", value: string): PanelEvent => ({ kind: "edit", ref: { option: name }, value });
const argsOf = (events: PanelEvent[]) => {
	const { effect } = play([OPEN, input("channel", "beta"), ...events, { kind: "start" }]);
	return effect?.kind === "run" ? effect.args : undefined;
};
const RUN = ["run", "ship", "/w", "--input", "channel=beta"];

test("a start without a required value of the plan is a problem", () => {
	const { view, effect, problem } = play([OPEN, { kind: "start" }]);
	expect(effect).toBeUndefined();
	expect(problem).toContain("channel");
	expect(view.page.kind).toBe("workflow");
});

test("a start runs with the given values and returns to the first page", () => {
	const { view, effect } = play([OPEN, input("channel", "beta"), { kind: "start" }]);
	expect(effect).toEqual({ kind: "run", args: RUN });
	expect(view.page).toEqual({ kind: "home" });
});

test("an emptied value is empty, an untouched one is not given", () => {
	expect(argsOf([input("note", "")])).toEqual(RUN);
	expect(argsOf([input("note", "x"), input("note", "")])).toContain("note=");
	expect(argsOf([input("note", "x"), { kind: "unset", input: "note" }])).toEqual(RUN);
});

test("a revision replaces the clean checkout", () => {
	expect(argsOf([{ kind: "clean" }])).toContain("--clean");
	const args = argsOf([{ kind: "clean" }, option("revision", " v1 ")]);
	expect(args).toContain("v1");
	expect(args).not.toContain("--clean");
});

test("a job count that is no number is a problem", () => {
	const { effect, problem } = play([OPEN, input("channel", "beta"), option("jobs", "many"), { kind: "start" }]);
	expect(effect).toBeUndefined();
	expect(problem).toBeTruthy();
});

test("a dry run shows its output and back keeps the values", () => {
	const started = play([OPEN, input("channel", "beta"), { kind: "dry-run" }]);
	expect(started.effect).toEqual({ kind: "print", args: [...RUN, "--dry-run"] });

	const printed: PanelEvent = { kind: "printed", args: [...RUN, "--dry-run"], ok: true, text: "one\ntwo\n" };
	const shown = play([printed], started.view);
	expect(shown.view.page).toMatchObject({ status: "passed", lines: ["one", "two"] });
	expect(play([{ kind: "back" }], shown.view).view.page).toMatchObject({ kind: "workflow", draft: { inputs: { channel: "beta" } } });

	// Output that arrives after the user left changes nothing.
	const left = play([{ kind: "back" }], started.view).view;
	expect(play([printed], left).view).toEqual(left);
});

test("the page shows secrets, matrix and the needed workflows", () => {
	const draft = { workflow: "ship", inputs: { channel: "beta" }, revision: "", container: "", jobs: "" };
	const text = (isBusy: boolean) => workflowRows(PROJECT, draft, false, isBusy).map((row) => row.spans.map((each) => each.text).join("")).join("\n");
	expect(text(false)).toContain("also runs publish");
	expect(text(false)).toContain("TOKEN  not set in this session");
	expect(text(false)).toContain("arch  x64, arm64");
	expect(workflowRows(PROJECT, draft, false, true).find((row) => row.key === "form:start")?.action).toBeUndefined();
});

test("the page of a workflow that is gone is the first page", () => {
	const page: PanelPage = { kind: "workflow", draft: { workflow: "old", inputs: {}, revision: "", container: "", jobs: "" } };
	expect(pageOf(page, PROJECT)).toEqual({ kind: "home" });
});
