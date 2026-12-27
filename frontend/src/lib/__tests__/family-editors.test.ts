// @vitest-environment happy-dom
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { createApp, nextTick, reactive, ref, h } from "vue";
import { createPinia, setActivePinia } from "pinia";
import EventEditor from "../../components/EventEditor.vue";
import AgeCompare from "../../components/AgeCompare.vue";
import { useYearly } from "../../stores/yearly";
import { api, post } from "../api";

vi.mock("element-plus/es/components/base/style/css", () => ({}));
vi.mock("element-plus/es/components/select/style/css", () => ({}));
vi.mock("element-plus/es/components/option/style/css", () => ({}));
vi.mock("element-plus/es/components/popconfirm/style/css", () => ({}));
vi.mock("element-plus/es/components/dialog/style/css", () => ({}));
vi.mock("../api", () => ({ api: vi.fn(), post: vi.fn(), notify: vi.fn(), setCSRF: vi.fn() }));
vi.mock("vue-router", () => ({ useRoute: () => route }));
vi.mock("../../components/MediaCard.vue", () => ({ default: { template: "<div/>" } }));
vi.mock("../../components/MediaDetail.vue", () => ({ default: { template: "<div/>" } }));
vi.mock("../../components/ChildPicker.vue", () => ({ default: {
  props: ["modelValue"], emits: ["update:modelValue"],
  template: '<button type="button" class="clear-people" @click="$emit(\'update:modelValue\', [])">clear</button>',
} }));
vi.mock("../../components/MotionDialog.vue", () => ({ default: {
  props: ["modelValue"], template: '<div v-if="modelValue"><slot/></div>',
} }));
vi.mock("../../components/DateField.vue", () => ({ default: {
  props: ["modelValue"], emits: ["update:modelValue"],
  template: '<input class="date" :value="modelValue" @input="$emit(\'update:modelValue\', $event.target.value)" />',
} }));
const route = reactive({ query: { child: "2" } });
const day = "2026-04-03";
const key = ["diary", import.meta.env.BASE_URL, 1, day, "11,12"].join("|");
let app: ReturnType<typeof createApp>, yearly: ReturnType<typeof useYearly>, host: HTMLElement;
const profiles = ["小禾", "小满"].map((nickname, index) => ({
  id: index + 1, status: "active", profile_type: "child", growth_enabled: true,
  birthday: "2020-05-03", nickname, name: "姓名" + index,
}));
const open = ref(false);
let removed: number | undefined;
beforeEach(() => {
  open.value = false;
  route.query.child = "2";
  removed = undefined;
  const pinia = createPinia();
  setActivePinia(pinia);
  yearly = useYearly();
  yearly.user = { id: 1, role: "member" };
  yearly.children = [...profiles];
  vi.spyOn(yearly, "load").mockResolvedValue();
  host = document.createElement("div");
  document.body.append(host);
  vi.mocked(post).mockImplementation(async (path, data) => {
    if (path === "/family/selection") return {
      items: data.ids.filter((id: number) => id !== removed).map((id: number) =>
        ({ id, title: "影像 " + id, child_ids: [1], url: "should-not-persist" })),
    };
    return {};
  });
});
afterEach(() => {
  app?.unmount();
  document.body.innerHTML = "";
  localStorage.clear();
  vi.restoreAllMocks();
  vi.resetAllMocks();
});
const save = () => host.querySelector<HTMLButtonElement>(".dialog-actions .primary")!;
const draft = () => host.querySelector<HTMLButtonElement>(".dialog-actions button")!;
const visibility = () => host.querySelector<HTMLInputElement>(".event-form input[type=checkbox]")!;
function text(input: HTMLInputElement | HTMLTextAreaElement, value: string) {
  input.value = value;
  input.dispatchEvent(new Event("input", { bubbles: true }));
}
async function show() {
  open.value = true;
  await vi.waitFor(() => expect(host.querySelector(".event-form")).toBeTruthy());
}
function mount() {
  app = createApp({ setup: () => () => h(EventEditor, {
    open: open.value, initialDate: day, mediaIds: [12, 11], onClose: () => { open.value = false; },
  }) });
  app.mount(host);
}
it.each([false, true])("restores the visibility choice %s and the exact associations before posting", async allowed => {
  mount();
  await show();
  text(host.querySelector("input")!, "周末");
  text(host.querySelector("textarea")!, "新的故事");
  text(host.querySelectorAll<HTMLInputElement>(".date")[0], "");
  text(host.querySelectorAll<HTMLInputElement>(".date")[1], "2026-04-04T18:02");
  host.querySelector<HTMLButtonElement>(".clear-people")!.click();
  host.querySelector<HTMLButtonElement>('[aria-label="向后排序"]')!.click();
  const cover = host.querySelector<HTMLSelectElement>("select")!;
  cover.selectedIndex = 0;
  cover.dispatchEvent(new Event("change"));
  if (!allowed) visibility().click();
  await nextTick();
  draft().click();
  await nextTick();
  expect(open.value).toBe(false);
  const data = { title: "周末", content: "新的故事", start_at: null, end_at: "2026-04-04T18:02",
    child_ids: [], media_ids: [11, 12], cover_media_id: null, share_allowed: allowed };
  expect(JSON.parse(localStorage.getItem(key)!)).toEqual(data);
  yearly.user = { id: 2, role: "member" };
  await show();
  expect(host.querySelector("input")!.value).toBe("");
  yearly.user = { id: 1, role: "member" };
  await vi.waitFor(() => expect(host.querySelector("input")?.value).toBe("周末"));
  expect(visibility().checked).toBe(allowed);
  if (!allowed) expect(host.textContent).toContain("正式保存后你也无法查看");
  vi.mocked(post).mockRejectedValueOnce(new Error("暂时断网"));
  save().click();
  await vi.waitFor(() => expect(host.textContent).toContain("暂时断网"));
  expect(JSON.parse(localStorage.getItem(key)!)).toEqual(data);
  save().click();
  await vi.waitFor(() => expect(open.value).toBe(false));
  expect(post).toHaveBeenLastCalledWith("/events", data);
  expect(localStorage.getItem(key)).toBeNull();
});
it("requires an explicit choice when only draft text exists", async () => {
  localStorage.setItem(key, JSON.stringify({ title: "旧文字", content: "留在本机" }));
  mount();
  await show();
  expect(save().disabled).toBe(true);
  expect(host.querySelectorAll("input[type=radio]:checked")).toHaveLength(0);
  host.querySelector(".event-form")!.dispatchEvent(new Event("submit"));
  expect(post).not.toHaveBeenCalledWith("/events", expect.anything());
  host.querySelector<HTMLInputElement>("input[type=radio]")!.click();
  await nextTick();
  expect(visibility().checked).toBe(false);
  expect(save().disabled).toBe(false);
});
it("does not reattach removed or unavailable items, profiles or the cover", async () => {
  removed = 11;
  localStorage.setItem(key, JSON.stringify({ title: "保存", content: "", media_ids: [11, 13],
    cover_media_id: 11, child_ids: [1, 42], share_allowed: false }));
  mount();
  await show();
  expect(host.textContent).toContain("部分影像或档案已不可用");
  save().click();
  await vi.waitFor(() => expect(post).toHaveBeenLastCalledWith("/events", expect.objectContaining({
    media_ids: [13], cover_media_id: null, child_ids: [1], share_allowed: false,
  })));
});
it("keeps the picker, headings and requests on the same child through late loading and navigation", async () => {
  yearly.children = [];
  vi.mocked(api).mockResolvedValue({ items: [], total: 0 });
  app = createApp(AgeCompare);
  app.mount(host);
  expect(api).not.toHaveBeenCalled();
  yearly.children = [...profiles];
  const pick = () => host.querySelector<HTMLSelectElement>('select[aria-label="孩子"]')!;
  const verify = async (id: number) => {
    await nextTick();
    expect(pick().value).toBe(String(id));
    expect(host.querySelector("h3")?.textContent).toContain(profiles[id-1].nickname);
    expect(api).toHaveBeenLastCalledWith(expect.stringContaining("child_id=" + id + "&"), { cache: "no-store" });
  };
  await verify(2);
  pick().selectedIndex = 0;
  pick().dispatchEvent(new Event("change"));
  await verify(1);
  yearly.children = [...profiles];
  await verify(1);
  route.query.child = "1";
  await nextTick();
  route.query.child = "2";
  await verify(2);
  yearly.children = [profiles[0]];
  await verify(1);
});

it("does not submit a diary twice if the browser denies clearing the local draft", async () => {
  mount();
  await show();
  text(host.querySelector("input")!, "郊游");
  const remove = vi.fn(() => { throw new Error("Denied"); });
  vi.stubGlobal("localStorage", { removeItem: remove });
  try {
    await nextTick();
    save().click();
    await vi.waitFor(() => expect(open.value).toBe(false));
    expect(vi.mocked(post).mock.calls.filter(([path]) => path === "/events")).toHaveLength(1);
    expect(remove).toHaveBeenCalledWith(key);
  } finally {
    vi.unstubAllGlobals();
  }
});
