// @vitest-environment happy-dom
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { createApp, h, nextTick, ref } from "vue";
import MediaViewer from "../../components/MediaViewer.vue";
import ImageViewer from "../../components/ImageViewer.vue";
import VideoPlayer from "../../components/VideoPlayer.vue";
import { mediaResource } from "../media-resource";
import { heicPreview } from "../heic";
import { post } from "../api";
vi.mock("../api", async (importOriginal) => ({ ...await importOriginal<typeof import("../api")>(), post: vi.fn() }));
vi.mock("../media-resource", () => ({ mediaResource: vi.fn(), releaseMediaResource: vi.fn() }));
vi.mock("../heic", () => ({ heicPreview: vi.fn() }));
const applications: ReturnType<typeof createApp>[] = [];
beforeEach(() => {
  vi.mocked(post).mockResolvedValue({ visit_count: 1 });
});
afterEach(() => {
  applications.forEach((app) => app.unmount());
  applications.length = 0;
  document.body.innerHTML = "";
  vi.clearAllMocks();
  vi.restoreAllMocks();
});
function render(component: any, props: any) {
  const host = document.createElement("div");
  document.body.append(host);
  const app = createApp(component, props);
  applications.push(app);
  app.mount(host);
  return host;
}
const photo = {
  id: 1,
  media_type: "photo",
  files: [
    {
      id: 2,
      file_role: "original",
      mime_type: "image/heic",
      original_filename: "photo.heic",
      file_size: 3000000,
    },
  ],
};
it("counts the visible image once, after decoding, even when the preview display changes", async () => {
  vi.mocked(mediaResource).mockResolvedValue({ url: "/preview.webp", status: "ready" });
  const media = ref(photo);
  const host = render({ setup: () => () => h(MediaViewer, { media: media.value }) }, {});
  await vi.waitFor(() => expect(host.querySelector("img")).not.toBeNull());
  expect(post).not.toHaveBeenCalled();
  host.querySelector("img")!.dispatchEvent(new Event("load"));
  host.querySelector("img")!.dispatchEvent(new Event("load"));
  expect(post).toHaveBeenCalledExactlyOnceWith("/media/1/visits", {}, { invalidateLists: false, keepalive: true });
  host.querySelector<HTMLButtonElement>(".viewer-toolbar button")!.click();
  await nextTick();
  expect(post).toHaveBeenCalledTimes(1);
  media.value = { ...photo, id: 2 };
  await nextTick();
  await vi.waitFor(() => expect(host.querySelector("img")).not.toBeNull());
  host.querySelector("img")!.dispatchEvent(new Event("load"));
  expect(post).toHaveBeenLastCalledWith("/media/2/visits", {}, { invalidateLists: false, keepalive: true });
  expect(post).toHaveBeenCalledTimes(2);
});
it("keeps failed photos unread and refreshes the resource before retrying", async () => {
  vi.mocked(mediaResource).mockResolvedValueOnce({ url: "/broken.webp", status: "ready" })
    .mockResolvedValueOnce({ url: "/fresh.webp", status: "ready" });
  const viewed = vi.fn();
  const host = render(MediaViewer, { media: photo, onViewed: viewed });
  await vi.waitFor(() => expect(host.querySelector("img")).not.toBeNull());
  host.querySelector("img")!.dispatchEvent(new Event("error"));
  await nextTick();
  expect(viewed).not.toHaveBeenCalled();
  expect(post).not.toHaveBeenCalled();
  host.querySelector<HTMLButtonElement>(".viewer-status button")!.click();
  await vi.waitFor(() => expect(host.querySelector("img")?.getAttribute("src")).toBe("/fresh.webp"));
  expect(mediaResource).toHaveBeenLastCalledWith(1, 2, "preview", true);
  expect(viewed).not.toHaveBeenCalled();
  host.querySelector("img")!.dispatchEvent(new Event("load"));
  expect(viewed).toHaveBeenCalledExactlyOnceWith(1);
});
it("counts a visible video poster or first frame, never the URL or metadata", async () => {
  vi.mocked(mediaResource).mockImplementation(async (_mid, _fid, purpose) =>
    ({ url: purpose === "thumbnail" ? "/poster.jpg" : "/video.mp4", status: "ready" }));
  const viewed = vi.fn();
  const host = render(MediaViewer, { media: { ...photo, media_type: "video" }, onViewed: viewed });
  await vi.waitFor(() => expect(host.querySelector(".player-poster")).not.toBeNull());
  host.querySelector("video")!.dispatchEvent(new Event("loadedmetadata"));
  expect(viewed).not.toHaveBeenCalled();
  host.querySelector(".player-poster")!.dispatchEvent(new Event("load"));
  host.querySelector("video")!.dispatchEvent(new Event("loadeddata"));
  expect(viewed).toHaveBeenCalledExactlyOnceWith(1);
});
it("shows archived originals and requests restoration before refreshing their status", async () => {
  let requested = false;
  vi.mocked(mediaResource).mockImplementation(async (_mid, _fid, purpose) =>
    purpose === "original"
      ? { url: null, status: requested ? "restoring" : "archived", message: "解冻通常需要48小时" }
      : { url: "/preview.webp", status: "ready" },
  );
  vi.mocked(post).mockImplementation(async (path) => {
    if (path.endsWith("/restore")) requested = true;
    return { status: "restoring" };
  });
  const host = render(MediaViewer, { media: photo });
  await vi.waitFor(() => expect(host.querySelector("img")).not.toBeNull());
  (host.querySelector(".viewer-toolbar button") as HTMLButtonElement).click();
  await vi.waitFor(() => expect(host.textContent).toContain("原件已深度归档"));
  const restore = [...host.querySelectorAll("button")].find(b => b.textContent?.includes("申请解冻"))!;
  restore.click();
  await vi.waitFor(() => expect(post).toHaveBeenCalledWith("/media/1/files/2/restore"));
  await vi.waitFor(() => expect(host.textContent).toContain("原件正在解冻"));
  expect(host.textContent).toContain("刷新解冻状态");
  expect(host.querySelector("img")).toBeNull();
});
it("plays the paired motion preview from LIVE and returns to the still photo", async () => {
  vi.mocked(mediaResource).mockImplementation(async (_mid, fid, purpose) => ({
    url: fid === 3 && purpose === "preview" ? "/motion.mp4" : "/still.jpg",
    status: "ready",
  }));
  const play = vi.spyOn(HTMLMediaElement.prototype, "play").mockResolvedValue();
  const host = render(MediaViewer, { media: {
    ...photo, media_type: "live_photo",
    files: [...photo.files, { id: 3, file_role: "live_video", mime_type: "video/quicktime", file_size: 5000 }],
  } });
  await vi.waitFor(() => expect(host.querySelector("img")?.getAttribute("src")).toBe("/still.jpg"));
  expect(play).not.toHaveBeenCalled();
  (host.querySelector(".live-photo-badge") as HTMLButtonElement).click();
  await vi.waitFor(() => expect(play).toHaveBeenCalledOnce());
  expect(host.querySelector("video")?.muted).toBe(false);
  expect(host.querySelector("video")?.getAttribute("src")).toBe("/motion.mp4");
  expect(mediaResource).not.toHaveBeenCalledWith(1, 3, "original");
  expect(host.querySelector(".live-photo-img")).not.toBeNull();
  (host.querySelector(".viewer-live-tabs button") as HTMLButtonElement).click();
  await vi.waitFor(() => expect(host.querySelector("img")?.getAttribute("src")).toBe("/still.jpg"));
  expect(host.querySelector("video")).toBeNull();
});
it("loads compressed HEIC previews without downloading or decoding the original; original is opt in", async () => {
  vi.mocked(mediaResource).mockImplementation(async (_mid, _fid, purpose) => ({
    url: `/${purpose}.webp`,
    status: "ready",
  }));
  vi.mocked(heicPreview).mockResolvedValue(new Blob(["jpeg"]));
  vi.spyOn(URL, "createObjectURL").mockReturnValue("blob:original");
  const host = render(MediaViewer, { media: photo });
  await vi.waitFor(() =>
    expect(host.querySelector("img")?.getAttribute("src")).toBe(
      "/preview.webp",
    ),
  );
  expect(heicPreview).not.toHaveBeenCalled();
  expect(mediaResource).not.toHaveBeenCalledWith(1, 2, "original");
  (host.querySelector(".viewer-toolbar button") as HTMLButtonElement).click();
  await vi.waitFor(() => expect(heicPreview).toHaveBeenCalledOnce());
  expect(mediaResource).toHaveBeenCalledWith(1, 2, "original");
});
it("pending videos keep their poster without falling back to original", async () => {
  vi.mocked(mediaResource).mockImplementation(async (_mid, _fid, purpose) =>
    purpose === "thumbnail"
      ? { url: "/poster.jpg", status: "ready" }
      : { url: null, status: "pending" },
  );
  const host = render(MediaViewer, {
    media: {
      ...photo,
      media_type: "video",
      files: [{ ...photo.files[0], mime_type: "video/quicktime" }],
    },
  });
  await vi.waitFor(() =>
    expect(host.textContent).toContain("视频预览正在准备"),
  );
  expect(host.querySelector("video")).toBeNull();
  expect(host.querySelector("img")?.getAttribute("src")).toBe("/poster.jpg");
  expect(mediaResource).not.toHaveBeenCalledWith(1, 2, "original");
});
it("zooms and restores image fit", async () => {
  const host = render(ImageViewer, { src: "/preview.webp" });
  (host.querySelector('[aria-label="放大"]') as HTMLButtonElement).click();
  await nextTick();
  expect(host.textContent).toContain("125%");
  expect(host.querySelector("img")?.style.transform).toContain("scale(1.25)");
  (host.querySelector('[aria-label="适应窗口"]') as HTMLButtonElement).click();
  await nextTick();
  expect(host.textContent).toContain("100%");
});
it("does not load video until play and exposes speed and seek controls", async () => {
  const loadSource = vi.fn().mockResolvedValue("/compressed.mp4");
  const play = vi.spyOn(HTMLMediaElement.prototype, "play").mockResolvedValue();
  const host = render(VideoPlayer, { loadSource, poster: "/poster.jpg" });
  expect(host.querySelector("video")?.hasAttribute("src")).toBe(false);
  expect(host.querySelector("video")?.preload).toBe("none");
  expect(loadSource).not.toHaveBeenCalled();
  (host.querySelector('[aria-label="播放视频"]') as HTMLButtonElement).click();
  await vi.waitFor(() => expect(play).toHaveBeenCalledOnce());
  expect(host.querySelector("video")?.getAttribute("src")).toBe(
    "/compressed.mp4",
  );
  const rate = host.querySelector("select")!;
  rate.value = "1.5";
  rate.dispatchEvent(new Event("change"));
  expect(host.querySelector("video")?.playbackRate).toBe(1.5);
  expect(host.querySelector('[aria-label="播放进度"]')).not.toBeNull();
});

it("expands within the window when native fullscreen is unavailable and exits without interrupting playback", async () => {
  const host = render(VideoPlayer, {
    loadSource: vi.fn().mockResolvedValue("/compressed.mp4"),
  });
  (host.querySelector('[aria-label="全屏"]') as HTMLButtonElement).click();
  await nextTick();
  expect(host.querySelector(".yearly-player.expanded")).not.toBeNull();
  expect(host.querySelector(".player-error")).toBeNull();
  (host.querySelector('[aria-label="退出全屏"]') as HTMLButtonElement).click();
  await nextTick();
  expect(host.querySelector(".yearly-player.expanded")).toBeNull();
});

it("offers fullscreen for photos and restores the page on Escape", async () => {
  vi.mocked(mediaResource).mockResolvedValue({ url: "/preview.jpg", status: "ready" });
  const host = render(MediaViewer, { media: photo });
  await nextTick();
  (host.querySelector('[aria-label="全屏预览"]') as HTMLButtonElement).click();
  await nextTick();
  expect(document.body.querySelector(".media-viewer-shell.expanded")).not.toBeNull();
  expect(document.body.style.overflow).toBe("hidden");
  window.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape" }));
  await nextTick();
  expect(document.body.querySelector(".media-viewer-shell.expanded")).toBeNull();
  expect(host.querySelector(".media-viewer-shell")).not.toBeNull();
  expect(document.body.style.overflow).toBe("");
});

it("enables sound for original-motion autoplay as well as ordinary video", async () => {
  vi.spyOn(HTMLMediaElement.prototype, "play").mockResolvedValue();
  const host = render(VideoPlayer, { loadSource: async () => "/original.mov", autoplay: true });
  await vi.waitFor(() => expect(host.querySelector("video")?.getAttribute("src")).toBe("/original.mov"));
  expect(host.querySelector("video")?.muted).toBe(false);
});

it("autoplays a Live Photo once on fullscreen entry", async () => {
  vi.mocked(mediaResource).mockImplementation(async (_mid, fid) => ({
    url: fid === 3 ? "/motion.mp4" : "/still.jpg", status: "ready",
  }));
  const play = vi.spyOn(HTMLMediaElement.prototype, "play").mockResolvedValue();
  render(MediaViewer, { media: {
    ...photo, media_type: "live_photo",
    files: [...photo.files, { id: 3, file_role: "live_video", mime_type: "video/quicktime", file_size: 5000 }],
  } });
  await vi.waitFor(() => expect(document.querySelector(".live-photo-img")).not.toBeNull());
  expect(play).not.toHaveBeenCalled();
  (document.querySelector('[aria-label="全屏预览"]') as HTMLButtonElement).click();
  await vi.waitFor(() => expect(play).toHaveBeenCalledOnce());
  document.querySelector("video")!.dispatchEvent(new Event("ended"));
  await nextTick();
  expect(document.querySelector(".live-photo.is-playing")).toBeNull();
  expect(play).toHaveBeenCalledOnce();
});
