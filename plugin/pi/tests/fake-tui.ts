// Stands in for pi's terminal library, which is only installed beside pi itself.
// Import this before the extension.

import { mock } from "bun:test";

const KEYS: Record<string, string> = {
  tab: "\t",
  "alt+k": "\x1bk",
  home: "\x1b[H",
  end: "\x1b[F",
};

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

class Input {
  focused = false;
  onSubmit?: (value: string) => void;
  onEscape?: () => void;
  private value = "";

  getValue(): string {
    return this.value;
  }

  setValue(value: string): void {
    this.value = value;
  }

  handleInput(key: string): void {
    if (key === "enter") this.onSubmit?.(this.value);
    else if (key === "escape") this.onEscape?.();
    else if (key === "backspace") this.value = this.value.slice(0, -1);
    else this.value += key;
  }

  render(width: number): string[] {
    return [`> ${this.value}`.slice(0, width)];
  }
}

mock.module("@earendil-works/pi-tui", () => ({
  Box,
  Input,
  Text,
  matchesKey: (data: string, key: string) => data === (KEYS[key] ?? key),
  truncateToWidth: (text: string, width: number) => text.slice(0, width),
  visibleWidth: (text: string) => text.length,
  wrapTextWithAnsi: (text: string, width: number) =>
    text.match(new RegExp(`.{1,${width}}`, "g")) ?? [""],
}));
