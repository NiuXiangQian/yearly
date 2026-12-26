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

  constructor(ids: string[]) {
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
