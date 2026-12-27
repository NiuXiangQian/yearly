// @vitest-environment happy-dom
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { createApp, nextTick } from "vue";
import SharedTimeline from "../../views/SharedTimeline.vue";
import { api, post } from "../api";
import { clearMediaResources } from "../media-resource";
import { setLocale } from "../i18n";
vi.mock("vue-router", () => ({
  useRoute: () => ({ params: { token: "virtual" } }),
}));
vi.mock("../api", () => ({ api: vi.fn(), post: vi.fn(), notify: vi.fn() }));
vi.mock("../../components/SharedThumbnail.vue", () => ({
  default: { template: '<span class="thumbnail" />' },
}));
vi.mock("element-plus/es/components/base/style/css", () => ({}));
vi.mock("element-plus/es/components/dialog/style/css", () => ({}));
let app: ReturnType<typeof createApp> | undefined, host: HTMLElement;
const observers = new Map<Element, (entries: { isIntersecting: boolean }[]) => void>();
function intersect(element: Element) {
  observers.get(element)!([{ isIntersecting: true }]);
}
const items: {
  id: number;
  kind: string;
  media_type: string;
  title: string;
  child_ages?: { name: string; age: string }[];
}[] = Array.from({ length: 12 }, (_, i) => ({
  id: i + 1,
  kind: "media",
  media_type: "photo",
  title: "Memory " + i,
}));
const childAges = [{ name: "小禾", age: "出生当天" }, { name: "小满", age: "2 个月" }];
function response() {
  return {
    dates: ["2024-01-01", "2024-01-02"],
    total: 13,
    media_counts: { "2024-01-01": 1, "2024-01-02": 12 },
    share: {
      title: "Family",
      profile_ids: [],
      has_avatar: false,
      start_date: "2024-01-01",
      end_date: "2024-01-02",
      expires_at: new Date(Date.now() + 3600000).toISOString(),
    },
    days: [
      { day: "2024-01-02", total: 12, items: items.slice(0, 8) },
      { day: "2024-01-01", total: 1, items: [items[0]] },
    ],
    next_before: null,
  };
}
async function mount() {
  host = document.createElement("div");
  document.body.append(host);
  app = createApp(SharedTimeline);
  app.mount(host);
  await vi.waitFor(() => expect(vi.mocked(api)).toHaveBeenCalled());
}
function button(text: string) {
  const buttons = [...host.querySelectorAll("button")];
  return (buttons.find((b) => b.textContent?.trim() === text) ||
    buttons.find((b) => b.textContent?.includes(text)))!;
}
beforeEach(() => {
  vi.mocked(post).mockResolvedValue({ ok: true });
  vi.stubGlobal("fetch", vi.fn().mockResolvedValue({ ok: false }));
  vi.stubGlobal("IntersectionObserver", class {
    target?: Element;
    constructor(private callback: (entries: { isIntersecting: boolean }[]) => void) {}
    observe(target: Element) { this.target = target; observers.set(target, this.callback); }
    disconnect() { if (this.target) observers.delete(this.target); }
  });
  vi.mocked(api).mockResolvedValue(response());
});
afterEach(() => {
  app?.unmount();
  clearMediaResources();
  document.body.innerHTML = "";
  vi.clearAllMocks();
  localStorage.clear();
  observers.clear();
  vi.unstubAllGlobals();
});
it("keeps the share title when changing language and restores page metadata on exit", async () => {
  document.title = "Site title";
  const meta = document.createElement("meta");
  meta.setAttribute("property", "og:title");
  meta.content = "Site metadata";
  document.head.append(meta);
  await mount();
  await vi.waitFor(() => expect(document.title).toBe("Family"));
  expect(meta.content).toBe("Family");
  setLocale("en");
  await nextTick();
  expect(document.title).toBe("Family");
  expect(meta.content).toBe("Family");
  app?.unmount();
  app = undefined;
  expect(document.title).toBe("Site title");
  expect(meta.content).toBe("Site metadata");
  meta.remove();
  setLocale("zh-CN");
});
it("uses the Yearly cover when a share has no selected people", async () => {
  const data = response();
  data.share.title = "";
  vi.mocked(api).mockResolvedValue(data);
  await mount();
  await vi.waitFor(() => expect(document.title).toBe("我们的家庭时光"));
  expect(host.querySelector(".shared-brand img")?.getAttribute("src")).toBe("/yearly-icon.png");
  expect(host.querySelector(".shared-avatar.group-avatar")?.getAttribute("src")).toBe("/share-logo.png");
});
it.each([
  { scope: "date_range", profiles: [1, 2], alt: "分享人物头像" },
  { scope: "batch", profiles: [1], alt: "批次分享封面" },
])("shows a square cover for $scope shares", async ({ scope, profiles, alt }) => {
  const data = response();
  vi.mocked(api).mockResolvedValue({
    ...data, share: { ...data.share, scope, profile_ids: profiles, has_avatar: true },
  });
  await mount();
  await vi.waitFor(() => {
    const avatar = host.querySelector(".shared-avatar.group-avatar");
    expect(avatar?.getAttribute("src")).toBe("/api/public/shares/virtual/avatar");
    expect(avatar?.getAttribute("alt")).toBe(alt);
  });
});
it("shows each child's localized age below an untitled shared Live Photo", async () => {
  const data = response();
  data.days[0]!.items[0] = {
    ...items[0]!, title: "", media_type: "live_photo", child_ages: childAges,
  };
  vi.mocked(api).mockResolvedValue(data);
  await mount();
  const captions = () => [...host.querySelectorAll(".shared-child-ages > span")].map(el => el.textContent?.trim());
  try {
    await vi.waitFor(() => expect(captions()).toEqual(["小禾 · 出生当天", "小满 · 2 个月"]));
    setLocale("en");
    await nextTick();
    expect(captions()).toEqual(["小禾 · Day of birth", "小满 · 2mo"]);
  } finally {
    setLocale("zh-CN");
  }
});
it("shows the selected person's title and avatar and updates the expiry countdown", async () => {
  const timestamp = Date.now();
  const date = vi.spyOn(Date, "now").mockReturnValue(timestamp);
  const data = response();
  const share = { ...data.share, card_title: "小禾的时光", profile_name: "小禾", profile_ids: [1], has_avatar: true,
    expires_at: new Date(timestamp + 7200000).toISOString() };
  vi.mocked(api).mockResolvedValue({ ...data, share });
  try {
    await mount();
    await vi.waitFor(() => expect(host.querySelector("h1")?.textContent).toBe("小禾的时光"));
    expect(document.title).toBe("小禾的时光");
    expect(host.querySelector(".shared-avatar")?.getAttribute("src")).toBe("/api/public/shares/virtual/avatar");
    expect(host.querySelector(".share-countdown time")?.textContent).toBe("02:00:00");
    date.mockReturnValue(timestamp + 1000);
    await vi.waitFor(() => expect(host.querySelector(".share-countdown time")?.textContent).toBe("01:59:59"), { timeout: 2000 });
  } finally {
    date.mockRestore();
  }
});
it.each([
  [7 * 86400 + 3723, "7 天 01:02:03", "7d 01:02:03"],
  [86400, "1 天 00:00:00", "1d 00:00:00"],
  [86399, "23:59:59", "23:59:59"],
  [59, "00:00:59", "00:00:59"],
])("formats %i seconds of share validity with days when needed", async (seconds, chinese, english) => {
  const timestamp = Date.now();
  const date = vi.spyOn(Date, "now").mockReturnValue(timestamp);
  const data = response();
  data.share.expires_at = new Date(timestamp + Number(seconds) * 1000).toISOString();
  vi.mocked(api).mockResolvedValue(data);
  try {
    await mount();
    await vi.waitFor(() => expect(host.querySelector(".share-countdown time")?.textContent).toBe(chinese));
    setLocale("en");
    await nextTick();
    expect(host.querySelector(".share-countdown time")?.textContent).toBe(english);
  } finally {
    setLocale("zh-CN");
    date.mockRestore();
  }
});
it("automatically fills a day at its end without a manual expand button", async () => {
  await mount();
  await vi.waitFor(() => expect(host.querySelectorAll(".shared-card")).toHaveLength(9));
  expect(host.textContent).not.toContain("展开更多");
  vi.mocked(api).mockResolvedValueOnce({ items: items.slice(8), total: 12 });
  intersect(host.querySelector(".shared-day .scroll-loader")!);
  await vi.waitFor(() => expect(host.querySelectorAll(".shared-card")).toHaveLength(9));
  expect(vi.mocked(api)).toHaveBeenLastCalledWith(
    "/public/shares/virtual/days/2024-01-02?offset=8&order=desc",
  );
  await vi.waitFor(() => expect(button("展开其余 4 项")).toBeDefined());
  button("展开其余 4 项").click();
  await nextTick();
  expect(host.querySelectorAll(".shared-card")).toHaveLength(13);
  expect(host.querySelector(".shared-day .scroll-loader")).toBeNull();
  expect(post).toHaveBeenCalledExactlyOnceWith("/public/shares/virtual/visits");
});

it("keeps loading while the day end stays visible and stops at its total", async () => {
  await mount();
  await vi.waitFor(() => expect(host.querySelectorAll(".shared-card")).toHaveLength(9));
  vi.mocked(api)
    .mockResolvedValueOnce({ items: items.slice(8, 10), total: 12 })
    .mockResolvedValueOnce({ items: items.slice(10), total: 12 });
  intersect(host.querySelector(".shared-day .scroll-loader")!);
  await vi.waitFor(() => expect(host.querySelectorAll(".shared-card")).toHaveLength(9));
  await vi.waitFor(() => expect(api).toHaveBeenCalledWith("/public/shares/virtual/days/2024-01-02?offset=10&order=desc"));
  await nextTick();
  expect(api).toHaveBeenCalledTimes(4);
});

it("preserves cards on a failed automatic page and retries only when requested", async () => {
  await mount();
  await vi.waitFor(() => expect(host.querySelectorAll(".shared-card")).toHaveLength(9));
  vi.mocked(api).mockRejectedValueOnce(new Error("加载失败"));
  intersect(host.querySelector(".shared-day .scroll-loader")!);
  await vi.waitFor(() => expect(host.textContent).toContain("加载失败"));
  expect(host.querySelectorAll(".shared-card")).toHaveLength(9);
  await nextTick();
  expect(api).toHaveBeenCalledTimes(3);
  vi.mocked(api).mockResolvedValueOnce({ items: items.slice(8), total: 12 });
  button("重试").click();
  await vi.waitFor(() => expect(host.querySelectorAll(".shared-card")).toHaveLength(9));
});
it("displays an unavailable share without private navigation or sign-in", async () => {
  vi.mocked(api).mockRejectedValue(new Error("分享已失效或不存在"));
  await mount();
  await vi.waitFor(() =>
    expect(host.textContent).toContain("请联系分享者获取新的链接"),
  );
  expect(host.querySelectorAll(".shared-card")).toHaveLength(0);
  expect(vi.mocked(api)).toHaveBeenCalledTimes(2);
  expect(host.textContent).not.toContain("上传");
  expect(post).not.toHaveBeenCalled();
});
it("clears content once the link expires while the page remains open", async () => {
  const data = response();
  data.share.expires_at = new Date(Date.now() + 300).toISOString();
  vi.mocked(api).mockResolvedValue(data);
  await mount();
  await vi.waitFor(() =>
    expect(host.querySelectorAll(".shared-card")).toHaveLength(9),
  );
  await vi.waitFor(() =>
    expect(host.textContent).toContain("分享已失效或不存在"),
  );
  expect(host.querySelectorAll(".shared-card")).toHaveLength(0);
});

it("switches chronological direction and paginates using the corresponding day cursor", async () => {
  await mount();
  await vi.waitFor(() =>
    expect(host.querySelectorAll(".shared-day")).toHaveLength(2),
  );
  const reversed = response();
  reversed.days[0].items = items;
  reversed.days.reverse();
  vi.mocked(api).mockResolvedValueOnce({
    ...reversed,
    next_before: null,
    next_after: "2024-01-02",
  });
  button("最早在前").click();
  await vi.waitFor(() =>
    expect(host.querySelector(".shared-day h2")?.textContent).toBe(
      "2024.01.01",
    ),
  );
  expect(api).toHaveBeenCalledWith("/public/shares/virtual?order=asc");
  expect(localStorage.getItem("yearly-shared-order")).toBe("asc");
  expect(post).toHaveBeenCalledExactlyOnceWith("/public/shares/virtual/visits");
  vi.mocked(api).mockResolvedValueOnce({
    ...reversed,
    days: [],
    next_after: null,
  });
  intersect(host.querySelector("footer .scroll-loader")!);
  await vi.waitFor(() =>
    expect(api).toHaveBeenLastCalledWith(
      "/public/shares/virtual?order=asc&after=2024-01-02",
    ),
  );
});

it("keeps shared content readable when visit recording fails", async () => {
  vi.mocked(post).mockRejectedValue(new Error("网络不可用"));
  await mount();
  await vi.waitFor(() => expect(host.querySelectorAll(".shared-card")).toHaveLength(9));
  expect(post).toHaveBeenCalledOnce();
  expect(host.textContent).not.toContain("网络不可用");
});

it("folds months without fetching media and preserves the fold when loading another page", async () => {
  vi.mocked(api).mockResolvedValueOnce({
    ...response(),
    days: response().days.map((day) => ({ ...day, total: day.items.length })),
    next_before: "2024-01-01",
  });
  await mount();
  await vi.waitFor(() =>
    expect(host.querySelectorAll(".shared-card")).toHaveLength(9),
  );
  button("收起全部回忆").click();
  await vi.waitFor(() =>
    expect(host.querySelectorAll(".shared-card")).toHaveLength(0),
  );
  expect(api).toHaveBeenCalledTimes(2);
  vi.mocked(api).mockResolvedValueOnce({
    ...response(),
    days: [{ day: "2023-12-31", total: 1, items: [items[0]] }],
  });
  intersect(host.querySelector("footer .scroll-loader")!);
  await vi.waitFor(() =>
    expect(host.querySelectorAll(".timeline-month")).toHaveLength(2),
  );
  expect(host.querySelectorAll(".shared-card")).toHaveLength(0);
  button("2023年12月").click();
  await vi.waitFor(() =>
    expect(host.querySelectorAll(".shared-card")).toHaveLength(1),
  );
  expect(api).toHaveBeenCalledTimes(3);
});

it("reveals a folded date and fetches an unloaded date only on navigation", async () => {
  const data = {
    ...response(),
    dates: ["2023-12-31", "2024-01-01", "2024-01-02"],
  };
  vi.mocked(api).mockResolvedValue(data);
  const scroll = vi.fn();
  host = document.createElement("div");
  const original = HTMLElement.prototype.scrollIntoView;
  HTMLElement.prototype.scrollIntoView = scroll;
  try {
    await mount();
    await vi.waitFor(() =>
      expect(host.querySelectorAll(".shared-day")).toHaveLength(2),
    );
    button("收起全部回忆").click();
    await vi.waitFor(() =>
      expect(host.querySelectorAll(".shared-day")).toHaveLength(0),
    );
    const rail = host.querySelector('[role="slider"]')!;
    rail.dispatchEvent(
      new KeyboardEvent("keydown", { key: "ArrowDown", bubbles: true }),
    );
    await vi.waitFor(() => expect(scroll).toHaveBeenCalled());
    expect(host.querySelectorAll(".shared-day")).toHaveLength(2);
    expect(api).toHaveBeenCalledTimes(2);
    vi.mocked(api).mockResolvedValueOnce({
      ...data,
      days: [{ day: "2023-12-31", total: 1, items: [items[0]] }],
    });
    const track = rail as HTMLElement;
    track.getBoundingClientRect = () => ({ top: 0, height: 300 }) as DOMRect;
    track.setPointerCapture = vi.fn();
    const pointer = (type: string, y: number) => track.dispatchEvent(new PointerEvent(type, {
      clientY: y, pointerId: 1, isPrimary: true, button: 0, bubbles: true,
    }));
    pointer("pointerdown", 16);
    pointer("pointermove", 284);
    await nextTick();
    expect(api).toHaveBeenCalledTimes(2);
    pointer("pointerup", 284);
    await vi.waitFor(() => expect(
      [...host.querySelectorAll(".shared-day")].map((day) => day.getAttribute("data-day")),
    ).toEqual(["2024-01-02", "2024-01-01", "2023-12-31"]));
    expect(api).toHaveBeenCalledWith(
      "/public/shares/virtual?order=desc&anchor=2023-12-31",
    );
    expect(api).toHaveBeenCalledWith(
      "/public/shares/virtual?order=desc&backward=true&after=2023-12-31",
    );
    expect(rail.getAttribute("aria-valuetext")).toBe("2023-12-31");
    expect(scroll).toHaveBeenCalledTimes(2);
  } finally {
    HTMLElement.prototype.scrollIntoView = original;
  }
});

it("shows the duration of a shared video before downloading it", async () => {
  const data = {
    ...response(),
    days: [{
      day: "2024-01-02",
      total: 1,
      items: [{ ...items[0], media_type: "video", duration_ms: 90_750 }],
    }],
  };
  vi.mocked(api).mockImplementation(async (path) => {
    if (path.includes("/url?")) return { url: "/poster.jpg", status: "ready" };
    return data;
  });
  await mount();
  await vi.waitFor(() => expect(host.querySelector(".shared-card")).not.toBeNull());
  host.querySelector<HTMLButtonElement>(".shared-card")!.click();
  await vi.waitFor(() =>
    expect(document.querySelector(".player-time")?.textContent).toContain("/ 1:30"),
  );
  expect(vi.mocked(api).mock.calls.every(([path]) => !path.includes("purpose=preview"))).toBe(true);
});

it("plays layered Live Photos using only share-authorized preview URLs", async () => {
  const data = response();
  data.days = [{ day: "2024-01-02", total: 1, items: [{ ...items[0], media_type: "live_photo" }] }];
  vi.mocked(api).mockImplementation(async (path) => {
    if (path.includes("/url?")) return { url: path.endsWith("live=true") ? "/motion.mp4" : "/still.jpg", status: "ready" };
    return data;
  });
  const play = vi.spyOn(HTMLMediaElement.prototype, "play").mockResolvedValue();
  try {
    await mount();
    await vi.waitFor(() => expect(host.querySelector(".shared-card")).not.toBeNull());
    (host.querySelector(".shared-card") as HTMLButtonElement).click();
    await vi.waitFor(() => expect(document.querySelector(".live-photo-img")?.getAttribute("src")).toBe("/still.jpg"));
    await vi.waitFor(() => expect(play).toHaveBeenCalledOnce());
    (document.querySelector(".live-photo-badge") as HTMLButtonElement).click();
    await vi.waitFor(() => expect(play).toHaveBeenCalledTimes(2));
    expect(document.querySelector(".live-photo-video")?.getAttribute("src")).toBe("/motion.mp4");
    expect(api).toHaveBeenCalledWith("/public/shares/virtual/media/1/url?purpose=preview&live=true");
    expect(vi.mocked(api).mock.calls.every(([path]) => path.startsWith("/public/shares/virtual"))).toBe(true);
  } finally { play.mockRestore(); }
});

it.each(["photo", "video", "live_photo"])("opens a shared %s fullscreen immediately, including while its preview loads", async (mediaType) => {
  const data = response();
  data.days = [{ day: "2024-01-02", total: 1, items: [{ ...items[0], media_type: mediaType }] }];
  vi.mocked(api).mockImplementation(async (path) => {
    if (path.includes("/url?")) return new Promise(() => {});
    return data;
  });
  await mount();
  await vi.waitFor(() => expect(host.querySelector(".shared-card")).not.toBeNull());
  (host.querySelector(".shared-card") as HTMLButtonElement).click();
  await vi.waitFor(() => expect(document.querySelector(".shared-viewer-dialog.is-fullscreen")).not.toBeNull());
  expect(document.querySelector(".shared-media-fullscreen")?.textContent).toContain("正在加载预览");
  (document.querySelector(".shared-media-fullscreen .el-dialog__headerbtn") as HTMLButtonElement).click();
  await vi.waitFor(() => expect(document.querySelector(".shared-viewer")).toBeNull());
  expect(host.querySelectorAll(".shared-card")).toHaveLength(1);
});

it("counts a guest view only after a usable preview, including a retry and a change of tab", async () => {
  const base = "/public/shares/virtual";
  const data = response();
  data.media_counts = { "2024-01-01": 0, "2024-01-02": 2 };
  data.days = [{ day: "2024-01-02", total: 2, items: items.slice(0, 2) }];
  let attempt = 0;
  vi.mocked(api).mockImplementation(async path => path.includes("/url?")
    ? { url: "/image" + ++attempt + ".jpg", status: "ready" } : data);
  await mount();
  await vi.waitFor(() => expect(host.querySelectorAll(".shared-card")).toHaveLength(2));
  expect(post).toHaveBeenCalledExactlyOnceWith(base + "/visits");
  button("Memory 0").click();
  const image = () => document.querySelector<HTMLImageElement>(".shared-viewer img")!;
  await vi.waitFor(() => expect(image()?.src).toContain("image1.jpg"));
  image().dispatchEvent(new Event("error"));
  await vi.waitFor(() => expect(document.querySelector(".shared-status button")).not.toBeNull());
  document.querySelector<HTMLButtonElement>(".shared-status button")!.click();
  await vi.waitFor(() => expect(image()?.src).toContain("image2.jpg"));
  expect(post).toHaveBeenCalledTimes(1);
  const visibility = vi.spyOn(document, "hidden", "get").mockReturnValue(true);
  try {
    image().dispatchEvent(new Event("load"));
    expect(post).toHaveBeenCalledTimes(1);
    visibility.mockReturnValue(false);
    document.dispatchEvent(new Event("visibilitychange"));
    image().dispatchEvent(new Event("load"));
    expect(post).toHaveBeenLastCalledWith(base + "/media/1/visits", {}, { invalidateLists: false, keepalive: true });
    window.dispatchEvent(new KeyboardEvent("keydown", { key: "ArrowRight", bubbles: true }));
    await vi.waitFor(() => expect(image()?.src).toContain("image3.jpg"));
    expect(post).toHaveBeenCalledTimes(2);
    image().dispatchEvent(new Event("load"));
    expect(post).toHaveBeenLastCalledWith(base + "/media/2/visits", {}, { invalidateLists: false, keepalive: true });
    expect(post).toHaveBeenCalledTimes(3);
  } finally { visibility.mockRestore(); }
});

it("shows exact selection without implying a date range or month grouping, and keeps pagination", async () => {
  const data = { ...response(), share: { ...response().share, scope: "selection", selected_count: 12 } };
  data.days = [data.days[0]];
  vi.mocked(api).mockResolvedValue(data);
  await mount();
  await vi.waitFor(() => expect(host.querySelectorAll(".shared-card")).toHaveLength(8));
  expect(host.textContent).toContain("指定影像分享");
  expect(host.querySelector(".reading-toolbar")?.textContent).toContain("所选影像");
  expect(host.querySelector(".shared-day h2")).toBeNull();
  expect(host.querySelector(".month-controls")).toBeNull();
  expect(host.querySelector(".shared-sort")).toBeNull();
  expect(host.querySelector(".rail-hint")).toBeNull();
  vi.mocked(api).mockResolvedValue({ items: items.slice(8), total: 12 });
  intersect(host.querySelector(".shared-day .scroll-loader")!);
  await vi.waitFor(() => expect(host.querySelectorAll(".shared-card")).toHaveLength(12));
});

it("fills unfinished days when a fast scroll reaches the footer before loading later dates", async () => {
  vi.mocked(api).mockResolvedValue({ ...response(), next_before: "2024-01-01" });
  await mount();
  await vi.waitFor(() => expect(host.querySelectorAll(".shared-card")).toHaveLength(9));
  vi.mocked(api)
    .mockResolvedValueOnce({ items: items.slice(8), total: 12 })
    .mockResolvedValueOnce({ ...response(), days: [], next_before: null });
  intersect(host.querySelector("footer .scroll-loader")!);
  await vi.waitFor(() => expect(host.querySelectorAll(".shared-card")).toHaveLength(9));
  await vi.waitFor(() => expect(host.querySelector("footer .scroll-loader")).toBeNull());
  const calls = vi.mocked(api).mock.calls.map(([path]) => path);
  expect(calls.slice(-2)).toEqual([
    "/public/shares/virtual/days/2024-01-02?offset=8&order=desc",
    "/public/shares/virtual?order=desc&before=2024-01-01",
  ]);
});

it("opens a full-screen diary with its archive date and keeps the timeline position", async () => {
  const data = response();
  data.days = [{ day: "2024-01-02", total: 1, items: [{
    id: 90, kind: "event", title: "第一篇日记", content: "第一段。\n第二段。",
  } as any] }];
  vi.mocked(api).mockResolvedValue(data);
  await mount();
  await vi.waitFor(() => expect(host.querySelectorAll(".shared-card")).toHaveLength(1));
  button("第一篇日记").click();
  await vi.waitFor(() => expect(document.querySelector(".shared-diary-fullscreen .shared-story h2")?.textContent).toBe("第一篇日记"));
  expect(document.querySelector(".shared-story time")?.getAttribute("datetime")).toBe("2024-01-02");
  expect(document.querySelector(".story-content")?.textContent).toBe("第一段。\n第二段。");
  expect(api).toHaveBeenCalledTimes(2);
  (document.querySelector(".shared-diary-fullscreen .el-dialog__headerbtn") as HTMLButtonElement).click();
  await vi.waitFor(() => expect(document.querySelector(".shared-story")).toBeNull());
  expect(host.querySelectorAll(".shared-card")).toHaveLength(1);
});

it("continues fullscreen browsing past the day fold and into the next day", async () => {
  const base = "/public/shares/virtual";
  const previousDay = { id: 17, kind: "media", media_type: "photo", title: "Previous day" };
  const data = {
    ...response(), total: 10, media_counts: { "2024-01-02": 9, "2024-01-01": 1 },
    days: [
      { day: "2024-01-02", total: 9, items: items.slice(0, 8) },
      { day: "2024-01-01", total: 1, items: [previousDay] },
    ],
  };
  vi.mocked(api).mockImplementation(async (path) => {
    if (path.includes("/url?")) return { url: "/preview.jpg", status: "ready" };
    if (path.includes("/days/")) return { total: 9, items: [items[8]] };
    return data;
  });
  await mount();
  await vi.waitFor(() => expect(host.querySelectorAll(".shared-card")).toHaveLength(9));
  button("Memory 7").click();
  const nav = (name: string) => document.querySelector<HTMLButtonElement>(`.shared-preview-navigation button[aria-label="${name}"]`)!;
  const position = () => document.querySelector(".shared-preview-position")?.textContent;
  await vi.waitFor(() => expect(position()).toContain("全部 8 / 10"));
  nav("下一项").click();
  await vi.waitFor(() => expect(position()).toContain("全部 9 / 10"));
  expect(api).toHaveBeenCalledWith(base + "/days/2024-01-02?offset=8&order=desc");
  window.dispatchEvent(new KeyboardEvent("keydown", { key: "ArrowRight", bubbles: true }));
  await vi.waitFor(() => expect(position()).toContain("当天 1 / 1"));
  expect(position()).toContain("全部 10 / 10");
  expect(nav("下一项").disabled).toBe(true);
  nav("上一项").click();
  await vi.waitFor(() => expect(position()).toContain("全部 9 / 10"));
});

it.each(["desc", "asc"])("continues backward automatically after a date jump (%s), preserving the reading anchor", async (order) => {
  localStorage.setItem("yearly-shared-order", order);
  const dates = Array.from({ length: 40 }, (_, index) => new Date(Date.UTC(2024, 0, index + 1)).toISOString().slice(0, 10));
  const ordered = order === "asc" ? dates : [...dates].reverse();
  let topVisible = false;
  const rect = vi.spyOn(HTMLElement.prototype, "getBoundingClientRect").mockImplementation(function (this: HTMLElement) {
    const top = this.closest(".shared-previous") && !topVisible ? -1000 : 0;
    return { top, bottom: top + 10, height: 10, width: 40, left: 0, right: 40, x: 0, y: top, toJSON() {} };
  });
  const scrollBy = vi.spyOn(window, "scrollBy").mockImplementation(() => {});
  const originalScroll = HTMLElement.prototype.scrollIntoView;
  HTMLElement.prototype.scrollIntoView = vi.fn();
  const backwardCalls: string[] = [];
  vi.mocked(api).mockImplementation(async (path: string) => {
    if (path.endsWith("/dates")) return { dates };
    const params = new URL(path, "http://fixture.invalid").searchParams;
    let page = ordered.slice(0, 7);
    const anchor = params.get("anchor");
    if (anchor) page = ordered.slice(ordered.indexOf(anchor), ordered.indexOf(anchor) + 7);
    if (params.has("backward")) {
      const boundary = params.get(order === "asc" ? "before" : "after")!;
      page = ordered.slice(Math.max(0, ordered.indexOf(boundary) - 7), ordered.indexOf(boundary));
      backwardCalls.push(boundary);
      topVisible = false;
    }
    return { ...response(), days: page.map(day => ({ day, total: 1, items: [items[0]] })), next_before: null, next_after: null };
  });
  try {
    await mount();
    await vi.waitFor(() => expect(host.querySelectorAll(".shared-day")).toHaveLength(7));
    host.querySelector('[role="slider"]')!.dispatchEvent(new KeyboardEvent("keydown", { key: "End", bubbles: true }));
    await vi.waitFor(() => expect(host.querySelectorAll(".shared-day")).toHaveLength(8));
    await vi.waitFor(() => expect(host.querySelector(".shared-previous .scroll-loader")?.textContent).not.toContain("正在加载"));
    const first = host.querySelector<HTMLElement>(".shared-day")!;
    const firstDay = first.dataset.day!;
    Object.defineProperty(first, "getBoundingClientRect", { configurable: true, value: vi.fn().mockReturnValueOnce({ top: 50 }).mockReturnValue({ top: 750 }) });
    topVisible = true;
    intersect(host.querySelector(".shared-previous .scroll-loader")!);
    await vi.waitFor(() => expect(host.querySelectorAll(".shared-day")).toHaveLength(15));
    expect(backwardCalls).toContain(firstDay);
    expect(scrollBy).toHaveBeenCalledWith(0, 700);
    delete (first as any).getBoundingClientRect;
    while (host.querySelector(".shared-previous .scroll-loader")) {
      const before = host.querySelectorAll(".shared-day").length;
      topVisible = true;
      intersect(host.querySelector(".shared-previous .scroll-loader")!);
      await vi.waitFor(() => expect(host.querySelectorAll(".shared-day").length).toBeGreaterThan(before));
    }
    expect([...host.querySelectorAll<HTMLElement>(".shared-day")].map(day => day.dataset.day)).toEqual(ordered);
    expect(new Set(backwardCalls).size).toBe(backwardCalls.length);
  } finally {
    rect.mockRestore(); scrollBy.mockRestore();
    HTMLElement.prototype.scrollIntoView = originalScroll;
  }
});

it("keeps shared days after a backward page fails and retries without an automatic request loop", async () => {
  const data = { ...response(), dates: ["2024-01-01", "2024-01-02", "2024-01-03"] };
  vi.mocked(api).mockResolvedValue(data);
  await mount();
  await vi.waitFor(() => expect(host.querySelectorAll(".shared-card")).toHaveLength(9));
  vi.mocked(api).mockRejectedValueOnce(new Error("向上加载失败"));
  intersect(host.querySelector(".shared-previous .scroll-loader")!);
  await vi.waitFor(() => expect(host.querySelector(".shared-previous")?.textContent).toContain("向上加载失败"));
  expect(host.querySelectorAll(".shared-card")).toHaveLength(9);
  await nextTick();
  expect(api).toHaveBeenCalledTimes(3);
  vi.mocked(api).mockResolvedValueOnce({ ...data, days: [{ day: "2024-01-03", total: 1, items: [items[0]] }] });
  button("重试").click();
  await vi.waitFor(() => expect(host.querySelector(".shared-previous")).toBeNull());
  expect(host.querySelectorAll(".shared-card")).toHaveLength(10);
  expect(api).toHaveBeenLastCalledWith("/public/shares/virtual?order=desc&backward=true&after=2024-01-02");
});
