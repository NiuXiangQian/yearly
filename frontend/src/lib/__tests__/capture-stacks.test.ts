import { expect, it } from "vitest";
import { captureStacks } from "../capture-stacks";

it("folds only groups of three on a long day and preserves every original", () => {
  const items = Array.from({length: 10}, (_, id) => ({ id, capture_stack: id < 3 ? "a" : id < 5 ? "b" : undefined }));
  const folded = captureStacks(items, true, new Set(), {a:2});
  expect(folded.display.map(m => m.id)).toEqual([2,3,4,5,6,7,8,9]);
  expect(folded.stacks.size).toBe(1);
  expect(captureStacks(items, true, new Set(["a"]), {}).display).toEqual(items);
  expect(captureStacks(items, false, new Set(), {}).display).toEqual(items);
  expect(captureStacks(items.slice(0,8), true, new Set(), {}).display).toHaveLength(8);
  expect(items).toHaveLength(10);
});
