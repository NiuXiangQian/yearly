// @vitest-environment happy-dom
import { afterEach, expect, it, vi } from "vitest";
import { createApp, nextTick } from "vue";
import FaceConsole from "../../views/FaceConsole.vue";
import { api, put } from "../api";
import type { ReviewFace } from "../memory-review";

vi.mock("../api", () => ({ api: vi.fn(), post: vi.fn(), put: vi.fn(), localDate: (value: string) => value }));
vi.mock("../../stores/yearly", () => ({ useYearly: () => ({ children: [
  { id: 7, name: "家人甲", profile_type: "person" },
  { id: 8, name: "多多", profile_type: "pet" },
  { id: 9, name: "家人乙", profile_type: "person" },
] }) }));
vi.mock("../../components/MediaViewer.vue", () => ({ default: {
  props: ["media", "initialSeconds"], template: '<div class="preview-test" :data-media="media.id" :data-seconds="initialSeconds" />',
} }));
vi.mock("../../components/MotionDialog.vue", () => ({ default: {
  props: ["modelValue"], emits: ["update:modelValue"],
  template: '<div v-if="modelValue" role="dialog"><slot /><button @click="$emit(\'update:modelValue\', false)">关闭</button></div>',
} }));

const face = (id: number, group?: number): ReviewFace => ({
  id, thumbnail: `virtual-crop-${id}`, child_id: null, ignored: false, frame_seconds: id === 21 ? 4.5 : null,
  review_group_id: group,
  media: { id: id + 100, title: "", media_type: id === 21 ? "video" : "photo", timeline_day: "2026-12-01", taken_at_local: null, tags: [], remark: "", child_ids: [], files: [] },
  candidates: [{ child_id: 7, name: "家人甲", similarity: .9, reference_thumbnail: "virtual-reference" }],
});
const queue = (items: ReviewFace[], next_cursor: number | null = null) => ({
  items, next_cursor, enabled: true, ready: true, message: "", pending_faces: items.length,
  pending_memories: 0, unanalysed_media: 0,
});

let app: ReturnType<typeof createApp>;
afterEach(() => { app?.unmount(); document.body.innerHTML = ""; vi.resetAllMocks(); });

async function mount(items = [face(21, 21), face(20, 21), face(19)], nextCursor: number | null = null, autoLink = false) {
  vi.mocked(api).mockResolvedValueOnce({ ...queue(items, nextCursor), auto_link_enabled: autoLink });
  const host = document.createElement("div");
  document.body.append(host);
  app = createApp(FaceConsole);
  app.mount(host);
  await vi.waitFor(() => expect(host.querySelectorAll(".queue-face")).toHaveLength(items.length));
  return host;
}

function button(host: HTMLElement, label: string) {
  return [...host.querySelectorAll<HTMLButtonElement>("button")].find(element =>
    element.getAttribute("aria-label") === label || element.textContent?.trim() === label)!;
}

it("selects a suggestion with the keyboard and advances after an explicit confirmation", async () => {
  const host = await mount();
  const stage = host.querySelector<HTMLElement>(".review-stage")!;
  const scope = host.querySelector<HTMLInputElement>(".queue-scope input")!;
  stage.focus();
  scope.dispatchEvent(new KeyboardEvent("keydown", { key: "1", bubbles: true }));
  stage.dispatchEvent(new KeyboardEvent("keydown", { key: "1", isComposing: true, bubbles: true }));
  await nextTick();
  expect(host.querySelector(".candidate-choice.chosen")).toBeNull();
  stage.dispatchEvent(new KeyboardEvent("keydown", { key: "1", bubbles: true }));
  await nextTick();
  expect(host.querySelector(".candidate-choice.chosen")?.textContent).toContain("家人甲");
  expect(put).not.toHaveBeenCalled();

  vi.mocked(put).mockResolvedValueOnce({ matching_queued: true });
  stage.dispatchEvent(new KeyboardEvent("keydown", { key: "c", bubbles: true }));
  await vi.waitFor(() => expect(host.querySelectorAll(".queue-face")).toHaveLength(2));
  expect(put).toHaveBeenCalledWith("/faces/review/confirm-group", { child_id: 7, face_ids: [21] });
  expect(host.textContent).toContain("后台会继续整理相关影像。");
  expect(host.querySelector(".person-choices .selected")).toBeNull();
  expect(api).toHaveBeenCalledTimes(1);
});

it("shows non-candidate people as direct actions and keeps the active face on save failure", async () => {
  const host = await mount();
  const people = host.querySelector<HTMLElement>(".person-choices")!;
  expect(host.querySelector("select")).toBeNull();
  expect(people.textContent).not.toContain("多多");
  vi.mocked(put).mockRejectedValueOnce(new Error("模拟保存失败"));
  button(people, "确认为 家人乙").click();
  await vi.waitFor(() => expect(host.querySelector('[role="alert"]')?.textContent).toContain("模拟保存失败"));
  expect(host.querySelectorAll(".queue-face")).toHaveLength(3);
  expect(people.querySelector(".selected")?.textContent).toContain("家人乙");
  vi.mocked(put).mockResolvedValueOnce({});
  button(people, "确认为 家人乙").click();
  await vi.waitFor(() => expect(host.querySelectorAll(".queue-face")).toHaveLength(2));
  expect(put).toHaveBeenLastCalledWith("/faces/review/confirm-group", { child_id: 9, face_ids: [21] });
});

it("previews a source at its video timestamp and retains the chosen person", async () => {
  const host = await mount();
  host.querySelector<HTMLElement>(".review-stage")!.dispatchEvent(new KeyboardEvent("keydown", { key: "1", bubbles: true }));
  await nextTick();
  button(host, "查看来源影像").click();
  await nextTick();
  expect(host.querySelector('[role="dialog"] .preview-test')?.getAttribute("data-media")).toBe("121");
  expect(host.querySelector(".preview-test")?.getAttribute("data-seconds")).toBe("4.5");
  button(host, "关闭").click();
  await nextTick();
  expect(host.querySelector(".candidate-choice.chosen")?.textContent).toContain("家人甲");
  expect(put).not.toHaveBeenCalled();
});

it("keeps explicit group selection and the person on failure, then advances past the selected faces", async () => {
  const host = await mount();
  button(host, "核对 2 张相似人脸").click();
  await nextTick();
  expect(host.querySelectorAll(".similar-face input:checked")).toHaveLength(1);
  button(host, "选择本组").click();
  button(host.querySelector<HTMLElement>(".person-choices")!, "选择 家人乙").click();
  await nextTick();
  expect(put).not.toHaveBeenCalled();
  vi.mocked(put).mockRejectedValueOnce(new Error("模拟保存失败"));
  button(host, "确认所选 2 张").click();
  await vi.waitFor(() => expect(host.querySelector('[role="alert"]')?.textContent).toContain("模拟保存失败"));
  expect(host.querySelectorAll(".similar-face input:checked")).toHaveLength(2);
  expect(host.querySelector('.person-choices [aria-pressed="true"]')?.textContent).toContain("家人乙");
  vi.mocked(put).mockResolvedValueOnce({});
  button(host, "确认所选 2 张").click();
  await vi.waitFor(() => expect(host.querySelectorAll(".queue-face")).toHaveLength(1));
  expect(put).toHaveBeenLastCalledWith("/faces/review/confirm-group", { child_id: 9, face_ids: [21, 20] });
  expect(host.querySelector<HTMLButtonElement>(".source-preview")).toBeTruthy();
  expect(host.querySelector(".current-face > img")).toBeTruthy();
});

it("moves forward when the current page is completed and can still go back", async () => {
  const host = await mount([face(21)], 21);
  vi.mocked(api).mockResolvedValueOnce(queue([face(20)]));
  vi.mocked(put).mockResolvedValueOnce({});
  button(host, "忽略这张脸").click();
  await vi.waitFor(() => expect(host.textContent).toContain("第 2 页"));
  expect(put).toHaveBeenCalledWith("/faces/media/121/confirm", { assignments: [{ face_id: 21, child_id: null, ignored: true }] });
  expect(api).toHaveBeenCalledWith("/faces/review?scope=pending&limit=12&before=21");
  vi.mocked(api).mockResolvedValueOnce(queue([face(20)]));
  button(host, "上一页").click();
  await vi.waitFor(() => expect(api).toHaveBeenLastCalledWith("/faces/review?scope=pending&limit=12"));
});

it("includes handled faces on request and can reopen an ignored face", async () => {
  const host = await mount();
  vi.mocked(api).mockResolvedValueOnce(queue([{ ...face(22), ignored: true }]));
  const scope = host.querySelector<HTMLInputElement>(".queue-scope input")!;
  scope.click();
  await vi.waitFor(() => expect(host.querySelectorAll(".queue-face")).toHaveLength(1));
  expect(scope.checked).toBe(true);
  expect(host.querySelector(".stage-heading p")?.textContent).toBe("已忽略");
  vi.mocked(put).mockResolvedValueOnce({});
  button(host, "恢复为待确认").click();
  await vi.waitFor(() => expect(host.textContent).toContain("已恢复为待确认。"));
  expect(put).toHaveBeenCalledWith("/faces/media/122/confirm", { assignments: [{ face_id: 22, child_id: null, ignored: false }] });
});

it("refreshes automatic matches on return, holds the active face, and pauses for batch review", async () => {
  const host = await mount([face(23), face(22), face(21, 21), face(20, 21), face(19)], null, true);
  button(host, "人脸 3").click();
  await nextTick();
  vi.mocked(api).mockResolvedValueOnce({ ...queue([face(22), face(21, 21), face(20, 21), face(19)]), auto_link_enabled: true });
  document.dispatchEvent(new Event("visibilitychange"));
  await vi.waitFor(() => expect(host.querySelectorAll(".queue-face")).toHaveLength(4));
  expect(host.querySelector(".current-face > img")?.getAttribute("src")).toBe("virtual-crop-21");

  button(host, "核对 2 张相似人脸").click();
  await nextTick();
  document.dispatchEvent(new Event("visibilitychange"));
  expect(api).toHaveBeenCalledTimes(2);
  button(host, "取消多选").click();
  await nextTick();
  vi.mocked(api).mockResolvedValueOnce({ ...queue([face(22), face(20), face(19)]), auto_link_enabled: true });
  document.dispatchEvent(new Event("visibilitychange"));
  await vi.waitFor(() => expect(host.textContent).toContain("待确认队列已更新。"));
  expect(host.querySelector(".current-face > img")?.getAttribute("src")).toBe("virtual-crop-20");
  expect(put).not.toHaveBeenCalled();
});

it("refreshes a single confirmation conflict and moves on if the face was already handled", async () => {
  const host = await mount();
  vi.mocked(put).mockRejectedValueOnce(Object.assign(new Error("部分人脸已被处理，请刷新后重试"), { status: 409 }));
  vi.mocked(api).mockResolvedValueOnce(queue([face(20), face(19)]));
  host.querySelector<HTMLButtonElement>(".candidate-choice")!.click();
  await vi.waitFor(() => expect(host.textContent).toContain("待确认队列已更新。"));
  expect(host.querySelector('[role="alert"]')).toBeNull();
  expect(host.querySelector(".current-face > img")?.getAttribute("src")).toBe("virtual-crop-20");
});
