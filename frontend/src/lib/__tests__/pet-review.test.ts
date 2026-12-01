// @vitest-environment happy-dom
import { afterEach, expect, it, vi } from "vitest";
import { createApp, h } from "vue";
import PetReviewConsole from "../../components/PetReviewConsole.vue";
import { api, post, put } from "../api";

vi.mock("../api", () => ({ api: vi.fn(), post: vi.fn(), put: vi.fn(), localDate: (v: string) => v }));
vi.mock("../../stores/yearly", () => ({ useYearly: () => ({ children: [
  { id: 7, name: "示例狗狗", profile_type: "pet", species: "狗" },
  { id: 8, name: "示例人物", profile_type: "person" },
  { id: 9, name: "示例猫", profile_type: "pet", species: "猫" },
] }) }));

const media = { id: 42, title: "虚拟狗狗视频", timeline_day: "2026-11-13", child_ids: [], files: [] };
const dog = { index: 0, child_id: null, ignored: false, appearance: "棕白色竖耳狗", thumbnail: "", frame_seconds: 5.2,
  candidates: [{ child_id: 7, name: "示例狗狗", similarity: .9, reference_thumbnail: "" }] };
const queue = { items: [{ media, dogs: [dog] }], pending_pets: 1, unanalysed_media: 1, next_cursor: null };

let app: ReturnType<typeof createApp>;
afterEach(() => { app?.unmount(); document.body.innerHTML = ""; vi.resetAllMocks(); });

function button(host: HTMLElement, text: string) {
  return [...host.querySelectorAll("button")].find(b => b.textContent?.trim() === text || b.getAttribute("aria-label") === text)!;
}

async function mount() {
  vi.mocked(api).mockResolvedValue(queue);
  const choose = vi.fn(), host = document.createElement("div");
  document.body.append(host);
  app = createApp({ render: () => h(PetReviewConsole, { onChoose: choose }) });
  app.mount(host);
  await vi.waitFor(() => expect(host.textContent).toContain("棕白色竖耳狗"));
  return { host, choose };
}

it("previews at the detection timestamp and confirms a dog profile in one click", async () => {
  const { host, choose } = await mount();
  const profiles = host.querySelector<HTMLElement>(".pet-profiles")!;
  expect(host.querySelector("select")).toBeNull();
  expect(profiles.textContent).not.toMatch(/示例人物|示例猫/);
  button(host, "查看来源影像").click();
  expect(choose).toHaveBeenCalledWith(media, 5.2);
  expect(put).not.toHaveBeenCalled();
  expect(post).not.toHaveBeenCalled();

  vi.mocked(put).mockResolvedValueOnce({});
  vi.mocked(api).mockResolvedValueOnce({ ...queue, items: [], pending_pets: 0 });
  button(profiles, "确认为 示例狗狗").click();
  await vi.waitFor(() => expect(host.querySelectorAll(".pet-card")).toHaveLength(0));
  expect(put).toHaveBeenCalledWith("/pets/media/42/confirm", { index: 0, child_id: 7, ignored: false });
});

it("leaves a detection available for retry when candidate confirmation fails", async () => {
  const { host } = await mount();
  vi.mocked(put).mockRejectedValueOnce(new Error("模拟保存失败"));
  host.querySelector<HTMLButtonElement>(".pet-candidate")!.click();
  await vi.waitFor(() => expect(host.querySelector('[role="alert"]')?.textContent).toContain("模拟保存失败"));
  expect(host.querySelector<HTMLButtonElement>(".pet-candidate")?.disabled).toBe(false);
});

it("loads reviewed items only on request and can reopen an ignored dog", async () => {
  const { host } = await mount();
  vi.mocked(api).mockResolvedValueOnce({ ...queue, items: [{ media, dogs: [{ ...dog, ignored: true, candidates: [] }] }] });
  host.querySelector<HTMLInputElement>(".pet-scope input")!.click();
  await vi.waitFor(() => expect(host.textContent).toContain("已忽略"));
  expect(api).toHaveBeenCalledWith("/pets/review?scope=all");
  vi.mocked(put).mockResolvedValueOnce({});
  button(host, "恢复为待确认").click();
  await vi.waitFor(() => expect(host.textContent).toContain("已恢复为待确认。"));
  expect(put).toHaveBeenCalledWith("/pets/media/42/confirm", { index: 0, child_id: null, ignored: false });
});
