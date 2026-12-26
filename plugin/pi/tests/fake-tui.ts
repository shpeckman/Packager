// Stands in for pi's terminal library, which is only installed beside pi itself.
// Import this before the extension.

import { mock } from "bun:test";

const KEYS: Record<string, string> = { tab: "\t", "alt+k": "\x1bk", home: "\x1b[H", end: "\x1b[F" };

class Box {
	children: unknown[] = [];

	addChild(child: unknown): void {
		this.children.push(child);
	}
}

class Text {
	text: string;

	constructor(text: string) {
		this.text = text;
	}
}

mock.module("@earendil-works/pi-tui", () => ({
	Box,
	Text,
	matchesKey: (data: string, key: string) => data === (KEYS[key] ?? key),
	truncateToWidth: (text: string, width: number) => text.slice(0, width),
	visibleWidth: (text: string) => text.length,
	wrapTextWithAnsi: (text: string, width: number) => text.match(new RegExp(`.{1,${width}}`, "g")) ?? [""],
}));
