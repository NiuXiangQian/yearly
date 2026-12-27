// A typed album name can be empty or shared by several confirmations.
export function uploadId(): string {
  if (crypto.randomUUID) return crypto.randomUUID();
  // Local HTTP sites can use getRandomValues even without randomUUID.
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  bytes[6] = (bytes[6] & 15) | 64;
  bytes[8] = (bytes[8] & 63) | 128;
  const hex = Array.from(bytes, v => v.toString(16).padStart(2, "0")).join("");
  return [hex.slice(0,8), hex.slice(8,12), hex.slice(12,16), hex.slice(16,20), hex.slice(20)].join("-");
}

export function validBatchId(value: unknown): string | undefined {
  return typeof value === "string" && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/.test(value) ? value : undefined;
}

export function inboxRoute(batch: unknown, login = false) {
  const batch_id = validBatchId(batch);
  return { path: login ? "/login" : "/family", query: { inbox: login ? "1" : undefined, batch_id } };
}

export class UploadConfirmation {
  readonly group: { id: string; size: number };
  private remaining: Set<string>;
  private completed = 0;

  constructor(readonly ids: readonly string[], readonly order: number) {
    this.group = { id: uploadId(), size: ids.length };
    this.remaining = new Set(ids);
  }

  // The final original automatically closes a full group on the server.
  settle(id: string, added: boolean): number | undefined {
    if (!this.remaining.delete(id)) return;
    if (added) this.completed++;
    if (!this.remaining.size && this.completed > 0 && this.completed < this.group.size) return this.completed;
  }
}

type UploadRow = {
  id: string; status: string; media_id?: number; duplicate?: boolean;
  confirmation?: Pick<UploadConfirmation, "group" | "ids" | "order">;
};

// Retrying a failed item can run alongside a new confirmation. Never merge their receipts.
export function uploadResults(queue: UploadRow[], batches: string[]) {
  const groups = new Map<string, NonNullable<UploadRow["confirmation"]>>();
  const complete = new Map<string, number>();
  for (const item of queue) {
    if (!item.confirmation) continue;
    groups.set(item.confirmation.group.id, item.confirmation);
    if (item.status === "complete" && item.media_id && !item.duplicate) complete.set(item.id, item.media_id);
  }
  return batches.flatMap(id => {
    const group = groups.get(id);
    if (!group) return [];
    const ids = [...new Set(group.ids.flatMap(key => complete.has(key) ? [complete.get(key)!] : []))];
    return ids.length ? [{ id, ids, order: group.order }] : [];
  }).sort((a, b) => b.order - a.order);
}
