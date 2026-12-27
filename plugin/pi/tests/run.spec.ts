import { describe, expect, test } from "bun:test";
import { finishRun, remember, startRun } from "../../shared/run";
import type { Run } from "../../claude/types";

const ended = (id: number, lines: string[] = []): Run =>
  finishRun(
    { ...startRun(id, `run ${id}`, ["run", `${id}`], "/work/app", 0), lines },
    { code: 0, signal: null },
    1_000,
  );

describe("remember", () => {
  test("keeps the newest run first", () => {
    expect(
      remember(remember([], ended(1)), ended(2)).map(({ id }) => id),
    ).toEqual([2, 1]);
  });

  test("keeps each run once", () => {
    const history = remember([], ended(1));
    expect(remember(history, ended(1))).toEqual(history);
  });

  test("leaves out a run that has not ended", () => {
    expect(
      remember([], startRun(1, "run 1", ["run", "1"], "/work/app", 0)),
    ).toEqual([]);
  });

  test("keeps ten runs", () => {
    let history: Run[] = [];
    for (let id = 1; id <= 12; id++) history = remember(history, ended(id));
    expect(history.map(({ id }) => id)).toEqual([
      12, 11, 10, 9, 8, 7, 6, 5, 4, 3,
    ]);
  });

  test("keeps the last hundred lines and counts the dropped ones", () => {
    const lines = Array.from({ length: 130 }, (_, index) => `line ${index}`);
    const [run] = remember([], { ...ended(1, lines), dropped: 5 });
    expect(run?.lines.length).toBe(100);
    expect(run?.lines[0]).toBe("line 30");
    expect(run?.dropped).toBe(35);
  });
});
