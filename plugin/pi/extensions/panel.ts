// The panel beside the chat: the rows of `shared/panel.ts` in a frame, with a cursor.

import type { Theme } from "@earendil-works/pi-coding-agent";
import {
  Input,
  matchesKey,
  truncateToWidth,
  visibleWidth,
  wrapTextWithAnsi,
  type Component,
  type TUI,
  type TuiMouseEvent,
  type TuiMouseEventResult,
} from "@earendil-works/pi-tui";

import type { PanelEvent } from "../../shared/pages";
import {
  fit,
  panelRows,
  type PanelView,
  type Row,
  type Span,
} from "../../shared/panel";
import type { FieldRef } from "../../shared/rows";
import type { Project } from "../../shared/packager";
import type { Run } from "../../shared/run";

export const SHORTCUT = "alt+k";

const HEIGHT = 0.8;
const MIN_LOG_ROWS = 5;
const PAGE = 5;

export type Content = {
  project: Project;
  run: Run | null;
  history: readonly Run[];
  view: PanelView;
};
export type Actions = {
  act(event: PanelEvent): void;
  refresh(): void;
  focusChat(): void;
  close(): void;
};
type Keybindings = { matches(data: string, id: never): boolean };
type Edit = { key: string; ref: FieldRef; input: Input };
type Screen = Pick<TUI, "requestRender"> & { terminal: { rows: number } };

const canPress = (row: Row): boolean =>
  row.action !== undefined || row.field !== undefined;

export class PackagerPanel implements Component {
  /** Whether the panel has the keyboard. The owner keeps it up to date. */
  isFocused = true;

  private readonly tui: Screen;
  private readonly theme: Theme;
  private readonly keys: Keybindings;
  private readonly content: () => Content;
  private readonly actions: Actions;
  private cursor = "";
  private top = 0;
  private page: PanelView["page"]["kind"] = "home";
  // The field being typed in. It gets every key until enter or esc.
  private edit: Edit | undefined;
  // The row behind each line of the last render, for the mouse.
  private shown: Row[] = [];

  constructor(
    tui: Screen,
    theme: Theme,
    keys: Keybindings,
    content: () => Content,
    actions: Actions,
  ) {
    this.tui = tui;
    this.theme = theme;
    this.keys = keys;
    this.content = content;
    this.actions = actions;
  }

  invalidate(): void {}

  render(width: number): string[] {
    const inner = Math.max(1, width - 4);
    const room = this.room();
    const rows = this.rows();
    const current = this.selected(rows);
    const { page } = this.content().view;
    if (page.kind !== this.page) {
      this.page = page.kind;
      this.top = 0;
    }
    const lines = rows.flatMap((row) =>
      this.draw(row, inner).map((text) => ({ row, text })),
    );

    const first = lines.findIndex(({ row }) => row === current);
    // On the last action, everything below it is wanted in view as well.
    const isLast = rows.findLast(canPress) === current;
    const last = isLast ? lines.length - 1 : first;
    // Output and past runs are scrolled by line; elsewhere the lines follow the cursor.
    if (page.kind !== "output" && page.kind !== "run") {
      if (last >= this.top + room) this.top = last - room + 1;
      if (first >= 0 && first < this.top) this.top = first;
    }
    this.top = Math.max(0, Math.min(this.top, lines.length - room));
    const visible = lines.slice(this.top, this.top + room);
    this.shown = visible.map(({ row }) => row);

    const edge = (text: string) =>
      this.theme.fg(this.isFocused ? "borderAccent" : "borderMuted", text);
    const rule = (left: string, label: string, right: string) => {
      const cut = truncateToWidth(label, Math.max(0, width - 6));
      return `${edge(`${left}─`)} ${cut} ${edge("─".repeat(Math.max(0, width - 5 - visibleWidth(cut))) + right)}`;
    };
    const hint = this.isFocused ? this.hint() : `${SHORTCUT} to focus`;
    return [
      rule("╭", this.theme.bold("Packager"), "╮"),
      ...visible.map(({ row, text }) => {
        const cut = truncateToWidth(text, inner);
        const padded = cut + " ".repeat(Math.max(0, inner - visibleWidth(cut)));
        return `${edge("│")} ${this.isFocused && row === current ? this.theme.bg("selectedBg", padded) : padded} ${edge("│")}`;
      }),
      rule("╰", this.theme.fg("dim", hint), "╯"),
    ].map((text) => truncateToWidth(text, width));
  }

  handleInput(data: string): void {
    if (matchesKey(data, SHORTCUT)) return this.actions.close();
    if (this.editing(this.rows()) !== undefined) {
      this.edit?.input.handleInput(data);
      this.tui.requestRender();
      return;
    }
    const isKey = (id: string) => this.keys.matches(data, id as never);
    if (isKey("tui.select.up") || data === "k") this.move(-1);
    else if (isKey("tui.select.down") || data === "j") this.move(1);
    else if (isKey("tui.select.pageUp")) this.move(-PAGE);
    else if (isKey("tui.select.pageDown")) this.move(PAGE);
    else if (matchesKey(data, "home")) this.move(-Infinity);
    else if (matchesKey(data, "end")) this.move(Infinity);
    else if (isKey("tui.select.confirm"))
      this.press(this.selected(this.rows()));
    else if (matchesKey(data, "tab")) this.actions.focusChat();
    else if (data === "r") this.actions.refresh();
    else if (data === "q") this.actions.close();
    else if (isKey("tui.select.cancel")) this.leave();
  }

  handleMouse(event: TuiMouseEvent): TuiMouseEventResult | undefined {
    if (event.type === "wheel") {
      this.move(Math.sign(event.wheelDelta ?? 0));
      return { handled: true };
    }
    if (event.type !== "click" || event.button !== "left") return undefined;
    this.press(this.shown[event.y - 1]);
    return { handled: true, focus: true };
  }

  private hint(): string {
    if (this.edit !== undefined) return "enter to set · esc to cancel";
    const isHome = this.content().view.page.kind === "home";
    return `↑↓ enter · r refresh · tab to chat · esc ${isHome ? "close" : "back"}`;
  }

  private leave(): void {
    if (this.content().view.page.kind === "home") return this.actions.close();
    this.actions.act({ kind: "back" });
    this.tui.requestRender();
  }

  // The open edit, dropped once its row is gone.
  private editing(rows: readonly Row[]): Edit | undefined {
    if (!rows.some((row) => row.key === this.edit?.key)) this.edit = undefined;
    return this.edit;
  }

  private startEdit(key: string, ref: FieldRef, value: string): void {
    const input = new Input();
    input.focused = true;
    input.setValue(value);
    input.onSubmit = () => this.commit();
    input.onEscape = () => {
      this.edit = undefined;
    };
    this.edit = { key, ref, input };
  }

  private commit(): void {
    if (this.edit === undefined) return;
    const { ref, input } = this.edit;
    this.edit = undefined;
    this.actions.act({ kind: "edit", ref, value: input.getValue() });
  }

  // Lines between the borders.
  private room(): number {
    return Math.max(3, Math.floor(this.tui.terminal.rows * HEIGHT) - 4);
  }

  private rows(): Row[] {
    const { project, run, history, view } = this.content();
    // The log gets the lines that the rest leaves over; one more tells how many are hidden.
    const others = panelRows(project, run, history, view, 1).filter(
      (row) => !row.key.startsWith("log:"),
    ).length;
    return panelRows(
      project,
      run,
      history,
      view,
      Math.max(MIN_LOG_ROWS, this.room() - others - 1),
    );
  }

  // The row under the cursor. While its row is gone or idle, such as a workflow during a
  // run, the row that acts on the run stands in for it.
  private selected(rows: readonly Row[]): Row | undefined {
    const able = rows.filter(canPress);
    return (
      able.find((row) => row.key === this.cursor) ??
      able.find((row) => row.key === "stop" || row.key === "fix") ??
      able[0]
    );
  }

  private move(steps: number): void {
    const { kind } = this.content().view.page;
    const rows = this.rows();
    const able = rows.filter(canPress);
    const current = this.selected(rows);
    // The log of a past run starts below its actions.
    const isInLog =
      kind === "run" && (steps > 0 ? current === able.at(-1) : this.top > 0);
    if (kind === "output" || isInLog) {
      // The next render keeps it within the output.
      this.top += steps;
      this.tui.requestRender();
      return;
    }
    if (current === undefined) return;
    const index = Math.max(
      0,
      Math.min(able.indexOf(current) + steps, able.length - 1),
    );
    this.cursor = able[index]?.key ?? "";
    this.tui.requestRender();
  }

  private press(row: Row | undefined): void {
    if (row === undefined || !canPress(row) || row.key === this.edit?.key)
      return;
    // A click elsewhere keeps what was typed.
    this.commit();
    this.cursor = row.key;
    if (row.field !== undefined)
      this.startEdit(row.key, row.field.ref, row.field.value);
    else if (row.action !== undefined) this.actions.act(row.action);
    this.tui.requestRender();
  }

  private draw(row: Row, width: number): string[] {
    // An error is of no use when it is cut off.
    if (row.key.startsWith("problem") || row.key === "unlisted") {
      return row.spans.flatMap((span) =>
        wrapTextWithAnsi(span.text, width).map((text) =>
          this.paint({ ...span, text }),
        ),
      );
    }
    if (row.field !== undefined) {
      const label = row.spans.map((span) => this.paint(span)).join("");
      const space = Math.max(1, width - visibleWidth(label) - 1);
      if (this.edit?.key === row.key)
        return [`${label} ${this.edit.input.render(space)[0] ?? ""}`];
      const { value, placeholder } = row.field;
      return [
        `${label} ${value === "" ? this.theme.fg("dim", placeholder) : this.theme.fg("text", value)}`,
      ];
    }
    return [
      fit(row.spans, width)
        .map((span) => this.paint(span))
        .join(""),
    ];
  }

  private paint({ text, tone }: Span): string {
    return tone === "title" ? this.theme.bold(text) : this.theme.fg(tone, text);
  }
}
