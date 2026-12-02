import { it, expect, vi } from "vitest";
import { directUpload } from "../upload";
import { fingerprints } from "../metadata";
vi.mock("../api", () => ({ api: vi.fn(), post: vi.fn() }));
import { api, post } from "../api";
it("retries a failed part and skips existing parts when resuming", async () => {
  const file = new File(["abcdefghijk"], "movie.mp4");
  const hash = await fingerprints(file);
  vi.mocked(api).mockResolvedValue({
    status: "uploading",
    parts: [{ number: 1, size: 4 }],
  });
  vi.mocked(post).mockImplementation(async (path) =>
    path.includes("/sign")
      ? { url: "https://private.invalid/part", headers: {} }
      : { status: "complete" },
  );
  const sent: number[] = [];
  let attempts = 0;
  class XHR {
    status = 200;
    timeout = 0;
    upload: any = {};
    onload: any;
    onerror: any;
    ontimeout: any;
    open() {}
    send(block: Blob) {
      sent.push(block.size);
      queueMicrotask(() => {
        attempts++;
        if (attempts === 1) this.onerror();
        else {
          this.upload.onprogress({
            lengthComputable: true,
            loaded: block.size,
          });
          this.onload();
        }
      });
    }
  }
  vi.stubGlobal("XMLHttpRequest", XHR);
  vi.useFakeTimers();
  const run = directUpload(
    { id: "task", sha256: hash.sha256, file_size: file.size, part_size: 4 },
    { file, hash } as any,
    () => {},
  );
  await vi.runAllTimersAsync();
  await run;
  expect(sent).toEqual([4, 4, 3]);
  expect(
    vi.mocked(post).mock.calls.filter(([p]) => p.includes("/complete")).length,
  ).toBe(1);
  vi.useRealTimers();
  vi.unstubAllGlobals();
});
it("rejects a changed source before uploading a resumed task", async () => {
  const file = new File(["original"], "photo.jpg");
  const hash = await fingerprints(file);
  await expect(
    directUpload(
      { id: "task", sha256: "different", file_size: file.size },
      { file, hash } as any,
      () => {},
    ),
  ).rejects.toThrow("SHA-256");
});


it("sends the entire small original with signed headers and verifies after an overwrite conflict", async () => {
  const file = new File(["original"], "photo.jpg", { type: "image/jpeg" });
  const hash = await fingerprints(file);
  const task = { id: "direct", sha256: hash.sha256, file_size: file.size, part_size: 0 };
  vi.mocked(api).mockResolvedValue({ status: "uploading", parts: [], uploaded: false });
  vi.mocked(post).mockClear();
  vi.mocked(post).mockImplementation(async (path) =>
    path.includes("/sign")
      ? { url: "https://private.invalid/object", headers: { "Content-Type": file.type } }
      : { status: "complete" },
  );
  const send = vi.fn();
  const setRequestHeader = vi.fn();
  vi.stubGlobal("XMLHttpRequest", class {
    status = 409;
    upload = {};
    onload!: () => void;
    open() {}
    setRequestHeader = setRequestHeader;
    send(body: Blob) { send(body); this.onload(); }
  });
  const progress = vi.fn();
  try {
    await directUpload(task, { file, hash } as any, progress);
    expect(send).toHaveBeenCalledExactlyOnceWith(file);
    expect(setRequestHeader).toHaveBeenCalledWith("Content-Type", file.type);
    expect(vi.mocked(post).mock.calls.map(([path]) => path)).toEqual([
      "/uploads/direct/sign?number=1",
      "/uploads/direct/complete",
    ]);
    expect(progress.mock.lastCall).toEqual([100]);

    vi.mocked(api).mockResolvedValue({ status: "uploading", parts: [], uploaded: true });
    vi.mocked(post).mockClear();
    send.mockClear();
    await directUpload(task, { file, hash } as any, progress);
    expect(send).not.toHaveBeenCalled();
    expect(post).toHaveBeenCalledExactlyOnceWith("/uploads/direct/complete");
  } finally {
    vi.unstubAllGlobals();
  }
});
