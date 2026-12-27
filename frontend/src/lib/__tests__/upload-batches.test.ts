import { expect, it, vi } from "vitest";
import { readFileSync } from "node:fs";
import { runInNewContext } from "node:vm";
import { inboxRoute, UploadConfirmation, uploadResults, validBatchId } from "../upload-batches";

const first = "98913888-c68a-4da8-a41e-4931b690e7d8";
const second = "7a194ce5-f045-4856-802c-8e6e81db5795";

it("retains the confirmation through retry and settles each item once", () => {
  const batch = new UploadConfirmation(["1", "2", "3"], 1);
  expect(validBatchId(batch.group.id)).toEqual(batch.group.id);
  expect(batch.settle("1", true)).toBeUndefined();
  expect(batch.settle("1", true)).toBeUndefined();
  expect(batch.settle("2", false)).toBeUndefined();
  expect(batch.settle("3", true)).toBe(2);
  expect(batch.settle("3", true)).toBeUndefined();
  expect(new UploadConfirmation(["1"], 1).settle("1", true)).toBeUndefined();
  expect(new UploadConfirmation(["1"], 1).settle("1", false)).toBeUndefined();
});

it("preserves the target batch through sign-in without accepting a URL", () => {
  const login = inboxRoute(first, true);
  expect(login).toEqual({ path: "/login", query: { inbox: "1", batch_id: first } });
  expect(inboxRoute(login.query.batch_id).query.batch_id).toBe(first);
  expect(inboxRoute(first + "&before=1").query.batch_id).toBeUndefined();
  expect(inboxRoute("https://example.invalid").path).toBe("/family");
});

it("shows each batch once with its own private destination and count", async () => {
  const listeners: Record<string, (event: unknown) => void> = {};
  const showNotification = vi.fn();
  const openWindow = vi.fn();
  const source = readFileSync(new URL("../../../public/family-sw.js", import.meta.url), "utf8");
  runInNewContext(source, { URL, self: {
    navigator: { language: "zh-CN" },
    addEventListener: (name: string, handler: (event: unknown) => void) => { listeners[name] = handler; },
    registration: { scope: "https://home.invalid/album/", showNotification },
    clients: { matchAll: async () => [], openWindow },
  }});
  let pending: Promise<unknown> = Promise.resolve();
  const waitUntil = (promise: Promise<unknown>) => { pending = promise; };
  listeners.push({ data: { json: () => ({ kind: "family-upload", batches: [
    { batch_id: first, uploader: "糖果的爸爸", photos: 30, videos: 0 },
    { batch_id: second, uploader: "妈妈", photos: 0, videos: 1 },
  ] }) }, waitUntil });
  await pending;
  expect(showNotification.mock.calls.map(([title]) => title)).toEqual(["糖果的爸爸上传了 30 张照片", "妈妈上传了 1 个视频"]);
  const entries = showNotification.mock.calls.map(([, options]) => options);
  expect(entries[0].tag).not.toBe(entries[1].tag);
  for (const entry of entries) {
    listeners.notificationclick({ notification: { ...entry, close: vi.fn() }, waitUntil });
    await pending;
  }
  expect(openWindow.mock.calls).toEqual([[first], [second]].map(([id]) => ["https://home.invalid/album/family?batch_id=" + id]));
});

it("keeps new uploads separate from retries in the original confirmation order", () => {
  const first = new UploadConfirmation(["a", "b", "d", "e"], 1);
  const next = new UploadConfirmation(["c"], 2);
  const rows = [
    { id: "c", status: "complete", confirmation: next, media_id: 103 },
    { id: "b", status: "failed", confirmation: first, media_id: 102 },
    { id: "a", status: "complete", confirmation: first, media_id: 101 },
    { id: "d", status: "complete", confirmation: first, media_id: 104, duplicate: true },
    { id: "e", status: "complete", confirmation: first, media_id: 101 },
  ];
  const current = { id: next.group.id, ids: [103], order: 2 };
  expect(uploadResults(rows, [next.group.id])).toEqual([current]);
  expect(uploadResults(rows, [first.group.id])).toEqual([{ id: first.group.id, ids: [101], order: 1 }]);
  rows[1].status = "complete";
  expect(uploadResults(rows, [first.group.id, next.group.id])).toEqual([
    current, { id: first.group.id, ids: [101, 102], order: 1 },
  ]);
});
