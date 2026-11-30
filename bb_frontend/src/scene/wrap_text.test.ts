import { describe, expect, test } from "bun:test";
import { fitWrappedText, wrapPlainText } from "./wrap_text.ts";

const unit = (text: string) => text.length;

describe("wrapPlainText", () => {
  test("keeps a short phrase on one line", () => {
    const lines = wrapPlainText(unit, "bioBox / FOLD", 20, 2);
    expect(lines).toEqual([{ text: "bioBox / FOLD", width: 13 }]);
  });

  test("wraps on slash or space when the box is too narrow", () => {
    const lines = wrapPlainText(unit, "bioBox / FOLD DISPATCH", 10, 3);
    expect(lines.length).toBeGreaterThan(1);
    expect(lines.every((line) => line.width <= 10)).toBe(true);
    expect(lines.map((line) => line.text).join("")).toContain("bioBox");
    expect(lines.map((line) => line.text).join("")).toContain("DISPATCH");
  });

  test("splits a long token that has no break mark", () => {
    const lines = wrapPlainText(unit, "ABCDEFGHIJKLMNOP", 5, 4);
    expect(lines.length).toBeGreaterThan(1);
    expect(lines.every((line) => line.width <= 5)).toBe(true);
  });
});

describe("fitWrappedText", () => {
  test("shrinks the font before giving up when two lines still overflow", () => {
    const fitted = fitWrappedText((size, text) => text.length * size * 0.6, "protenix / sample_0.cif", { width: 80, height: 36 }, {
      maxFont: 16,
      minFont: 9,
      lineHeight: 1.2,
      maxLines: 2,
    });
    expect(fitted.fontSize).toBeLessThanOrEqual(16);
    expect(fitted.lines.length).toBeGreaterThanOrEqual(1);
    expect(fitted.lines.every((line) => line.width <= 80.5)).toBe(true);
  });

  test("uses a smaller type on a narrow box instead of a fixed width rule", () => {
    const wide = fitWrappedText((size, text) => text.length * size * 0.55, "bioBox / FOLD DISPATCH", { width: 420, height: 44 }, {
      maxFont: 32,
      minFont: 16,
      lineHeight: 1.15,
      maxLines: 2,
    });
    const narrow = fitWrappedText((size, text) => text.length * size * 0.55, "bioBox / FOLD DISPATCH", { width: 160, height: 52 }, {
      maxFont: 32,
      minFont: 16,
      lineHeight: 1.15,
      maxLines: 2,
    });
    expect(wide.lines.length).toBe(1);
    expect(narrow.lines.length).toBeGreaterThan(1);
  });
});
