import { describe, expect, test } from "bun:test";

import "./fake-tui";

import type { Project, Run } from "../../claude/types";
import type { Action } from "../../shared/panel";
import { appendOutput, finishRun, startRun } from "../../shared/run";

const { PackagerPanel } = await import("../extensions/panel");

const KEYS: Record<string, string> = {
	"tui.select.up": "up",
	"tui.select.down": "down",
	"tui.select.pageUp": "pageUp",
	"tui.select.pageDown": "pageDown",
	"tui.select.confirm": "enter",
	"tui.select.cancel": "escape",
};

const WIDTH = 100;

const theme = {
	fg: (_: string, text: string) => text,
	// Marks the selected line without changing its width.
	bg: (_: string, text: string) => `>${text.slice(1)}`,
	bold: (text: string) => text,
} as any;

const PROJECT: Project = {
	state: "ready",
	manifest: {
		path: "/work/app/packager.json",
		name: "app",
		version: "1.2.0",
		description: "",
		formats: ["run", "zip"],
		platforms: [],
		repository: null,
	},
	workflows: [
		{ name: "test", description: "Run the specs", needs: [], matrix: {}, secrets: [], steps: [] },
		{ name: "release", description: "", needs: ["test"], matrix: {}, secrets: [], steps: [] },
	],
	timers: [],
	runners: [],
	problem: "",
};

function runWith(lines: number): Run {
	const text = Array.from({ length: lines }, (_, i) => `line ${i + 1}\n`).join("");
	return appendOutput(startRun(1, "run test", ["run", "test"], "/work/app", 0), "stdout", text);
}

function open(project: Project, run: Run | null = null, rows = 60) {
	const content = { project, run, view: { cwd: "/work/app", clean: false } };
	const acted: Action[] = [];
	const calls: string[] = [];
	const panel = new PackagerPanel(
		{ requestRender: () => calls.push("render"), terminal: { rows } },
		theme,
		{ matches: (data: string, id: never) => KEYS[id] === data },
		() => content,
		{
			act: (action: Action) => void acted.push(action),
			refresh: () => void calls.push("refresh"),
			focusChat: () => void calls.push("chat"),
			close: () => void calls.push("close"),
		},
	);
	const selected = () => panel.render(WIDTH).find((line) => line.startsWith(">") || line.includes("│>") || line.includes(" >"));
	return { panel, content, acted, calls, selected };
}

describe("panel", () => {
	test("shows the manifest and its workflows inside a frame of even width", () => {
		const { panel } = open(PROJECT);
		const lines = panel.render(WIDTH);
		const text = lines.join("\n");

		expect(text).toContain("app 1.2.0");
		expect(text).toContain("Run the specs");
		expect(text).toContain("needs test");
		expect(lines[0]).toStartWith("╭");
		expect(lines.at(-1)).toStartWith("╰");
		expect(new Set(lines.map((line) => line.length))).toEqual(new Set([WIDTH]));
	});

	test("enter starts the selected workflow and the keys move the selection", () => {
		const { panel, acted } = open(PROJECT);
		panel.render(WIDTH);

		panel.handleInput("enter");
		panel.handleInput("down");
		panel.handleInput("enter");
		panel.handleInput("up");
		panel.handleInput("up");
		panel.handleInput("enter");
		panel.handleInput("\x1b[F");
		panel.handleInput("enter");

		expect(acted).toEqual([
			{ kind: "run", workflow: "test" },
			{ kind: "run", workflow: "release" },
			{ kind: "run", workflow: "test" },
			{ kind: "ci" },
		]);
	});

	test("a click presses the row under the pointer", () => {
		const { panel, acted } = open(PROJECT);
		const y = panel.render(WIDTH).findIndex((line) => line.includes("release"));

		const result = panel.handleMouse({ type: "click", button: "left", x: 5, y } as any);

		expect(result).toEqual({ handled: true, focus: true } as any);
		expect(acted).toEqual([{ kind: "run", workflow: "release" }]);
	});

	test("while a run is active only stop and the checkout choice can be pressed", () => {
		const { panel, acted } = open(PROJECT, runWith(3));
		const lines = panel.render(WIDTH);
		const y = lines.findIndex((line) => line.includes("Run the specs"));

		panel.handleMouse({ type: "click", button: "left", x: 5, y } as any);
		expect(acted).toEqual([]);

		panel.handleInput("enter");
		expect(acted).toEqual([{ kind: "stop" }]);
	});

	test("a failed run offers the repair", () => {
		const { panel, acted } = open(PROJECT, finishRun(runWith(1), { code: 1, signal: null }, 2_000));
		const lines = panel.render(WIDTH);
		const y = lines.findIndex((line) => line.includes("ask the agent"));

		expect(lines.join("\n")).toContain("failed 2s");
		panel.handleMouse({ type: "click", button: "left", x: 5, y } as any);
		expect(acted).toEqual([{ kind: "fix" }]);
	});

	test("a long log shows its end and says how much is hidden", () => {
		const { panel } = open(PROJECT, runWith(300), 50);
		panel.handleInput("\x1b[F");
		const lines = panel.render(WIDTH);
		const text = lines.join("\n");

		expect(text).toContain("line 300");
		expect(text).not.toContain("line 1 ");
		expect(text).toMatch(/… \d+ earlier lines/);
		expect(lines.length).toBeLessThanOrEqual(40);
	});

	test("a small terminal scrolls to the selected row", () => {
		const { panel, selected } = open(PROJECT, null, 12);
		panel.render(WIDTH);
		panel.handleInput("\x1b[F");

		expect(panel.render(WIDTH).length).toBeLessThanOrEqual(9);
		expect(selected()).toContain("build and verify");
	});

	test("a long problem is wrapped, not cut", () => {
		const problem = `Upgrade it with: ${"x".repeat(150)} --force`;
		const { panel } = open({ state: "unavailable", problem });

		const text = panel
			.render(60)
			.slice(1, -1)
			.map((line) => line.replace(/^│ |\s*│$/g, ""))
			.join("");
		expect(text.replaceAll(" ", "")).toContain(problem.replaceAll(" ", ""));
	});

	test("keys refresh, return to the chat and close", () => {
		const { panel, calls } = open({ state: "none" });
		panel.render(WIDTH);
		calls.length = 0;

		for (const key of ["r", "\t", "q", "escape", "\x1bk"]) panel.handleInput(key);
		// Without any action, enter and the arrows have nothing to do.
		panel.handleInput("enter");
		panel.handleInput("down");

		expect(calls.filter((call) => call !== "render")).toEqual(["refresh", "chat", "close", "close", "close"]);
	});
});
