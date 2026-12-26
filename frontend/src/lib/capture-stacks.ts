/** Reversible day-level grouping. Selection, reordering and data always use all entries. */
export function captureStacks<T extends { id: number; capture_stack?: string }>(
  rows: T[], enabled: boolean, expanded: Set<string>, covers: Record<string, number>,
) {
  const stacks = new Map<string, T[]>();
  if (enabled && rows.length > 8) {
    for (const row of rows) {
      const key = row.capture_stack;
      if (!key) continue;
      if (!stacks.has(key)) stacks.set(key, []);
      stacks.get(key)!.push(row);
    }
    for (const [key, shots] of stacks) if (shots.length < 3) stacks.delete(key);
  }
  const display: T[] = [];
  for (const row of rows) {
    const key = row.capture_stack;
    const shots = key && stacks.get(key);
    if (!key || !shots || expanded.has(key)) display.push(row);
    else if (shots[0] === row) display.push(shots.find(m => m.id === covers[key]) ?? row);
  }
  return { stacks, display };
}
