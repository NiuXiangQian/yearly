// @vitest-environment happy-dom
import { afterEach, expect, it, vi } from "vitest";
import { createApp, nextTick } from "vue";
import AISearch from "../../components/AISearch.vue";
import { api, searchMemories, type SearchPage } from "../api";
vi.mock("../api", () => ({ api: vi.fn(), searchMemories: vi.fn(), localDate: (v: string) => v }));
vi.mock("../../components/MotionDialog.vue", () => ({default: {template:'<div role="dialog"><slot /></div>'}}));
vi.mock("../../components/EventEditor.vue", () => ({default: {props:["eventId"],template:'<div :data-event="eventId"></div>'}}));
vi.mock("../../components/MediaDetail.vue", () => ({default: {props:["id"],template:'<div :data-detail="id"></div>'}}));
vi.mock("../../components/MediaCard.vue", () => ({default: {props:["media"],emits:["open"],template:'<button class="test-media" @click="$emit(\'open\')">{{media.title}}</button>'}}));
let app: ReturnType<typeof createApp>;
afterEach(() => { app?.unmount(); document.body.innerHTML = ""; vi.resetAllMocks(); });
async function mount(enabled=true, indexed=3, onLocate = vi.fn()) {
  vi.mocked(api).mockImplementation(async path => path.startsWith("/timeline?") ? {items:[],next_cursor:null} : {enabled,indexed,total:5,failed:0});
  const host=document.createElement("div"); document.body.append(host);
  app=createApp(AISearch,{filters:{child_ids:[7],media_type:"video"},onLocate}); app.mount(host);
  await vi.waitFor(()=>expect(host.textContent).toContain(enabled ? `${indexed} / 5` : "画面搜索未开启"));
  const input=host.querySelector("input")!;
  input.value="小狗跑步";input.dispatchEvent(new Event("input",{bubbles:true}));await nextTick();
  return {host,input,form:host.querySelector("form")!,button:host.querySelector('button[type="submit"]') as HTMLButtonElement};
}
it("submits explicit scope only once, honors IME composition, and opens a matching item",async()=>{
  const {host,input,form}=await mount();
  vi.mocked(searchMemories).mockResolvedValue({search_id:"test",page:1,page_size:20,total:1,items:[{id:42,title:"草地上的小狗",search_description:"小狗在草地奔跑"}],filters:{start:"2025-06-01",end:"2025-08-31"}});
  input.dispatchEvent(new CompositionEvent("compositionstart",{bubbles:true}));
  form.dispatchEvent(new Event("submit",{cancelable:true}));await nextTick();expect(searchMemories).not.toHaveBeenCalled();
  input.dispatchEvent(new CompositionEvent("compositionend",{bubbles:true}));
  form.dispatchEvent(new Event("submit",{cancelable:true}));form.dispatchEvent(new Event("submit",{cancelable:true}));
  await vi.waitFor(()=>expect(host.textContent).toContain("草地上的小狗"));
  expect(searchMemories).toHaveBeenCalledTimes(1);
  expect(vi.mocked(searchMemories).mock.calls[0][0]).toEqual({query:"小狗跑步",child_ids:[7],media_type:"video"});
  (host.querySelector('.test-media') as HTMLButtonElement).click();await nextTick();
  expect(host.querySelector('[data-detail="42"]')).not.toBeNull();
  expect(host.textContent).toContain("2025-06-01");
});
it("locates the selected result without replacing its preview action",async()=>{
  const onLocate=vi.fn();
  const {host,form}=await mount(true,3,onLocate);
  const item={id:42,title:"草地上的小狗",timeline_day:"2024-03-31",folder_id:90};
  vi.mocked(searchMemories).mockResolvedValue({search_id:"test",page:1,page_size:20,total:1,items:[item]});
  form.dispatchEvent(new Event("submit",{cancelable:true}));
  await vi.waitFor(()=>expect(host.querySelector('.ai-search-locate')).not.toBeNull());
  (host.querySelector('.ai-search-locate') as HTMLButtonElement).click();
  expect(onLocate).toHaveBeenCalledWith(item);
  expect(host.querySelector('[data-detail="42"]')).toBeNull();
});
it("retains input and shows a recoverable failure instead of stale results",async()=>{
  const {host,input,form}=await mount();
  vi.mocked(searchMemories).mockRejectedValue(new Error("本月智能搜索预算已用完，下月可继续使用"));
  form.dispatchEvent(new Event("submit",{cancelable:true}));
  await vi.waitFor(()=>expect(host.querySelector('[role="alert"]')?.textContent).toContain("预算已用完"));
  expect(input.value).toBe("小狗跑步");
  expect(host.textContent).not.toContain("0 项相关回忆");
  vi.mocked(searchMemories).mockResolvedValue({search_id:"test",page:1,page_size:20,total:0,items:[],filters:null});
  form.dispatchEvent(new Event("submit",{cancelable:true}));
  await vi.waitFor(()=>expect(host.textContent).toContain("没有找到相关影像"));
});
it("can find a batch before any images have been analyzed", async () => {
  const { host, button, input, form } = await mount(true, 0);
  vi.mocked(searchMemories).mockResolvedValue({search_id: "batch", page: 1, page_size: 20, total: 1,
    items: [{id: 42, title: "出发前", search_description: "批次：周末出游"}]});
  input.value = "周末出游";
  input.dispatchEvent(new Event("input", {bubbles: true}));
  await nextTick();
  expect(button.disabled).toBe(false);
  form.dispatchEvent(new Event("submit", {cancelable: true}));
  await vi.waitFor(() => expect(host.querySelector(".test-media")?.textContent).toBe("出发前"));
  expect(vi.mocked(searchMemories).mock.lastCall?.[0].query).toBe("周末出游");
});

it("drops a withdrawn preview even if delayed text hits have the same id, keeping a same-id diary", async () => {
  const {host, form} = await mount();
  let finish!: (page: SearchPage) => void;
  vi.mocked(searchMemories).mockImplementation((_, _signal, onResult) => {
    onResult({id:42, title:"已撤回的照片"});
    return new Promise(resolve => { finish = resolve; });
  });
  let reply!: (page: unknown) => void;
  vi.mocked(api).mockImplementationOnce(() => new Promise(resolve => { reply = resolve; }));
  form.dispatchEvent(new Event("submit",{cancelable:true}));
  await vi.waitFor(() => expect(host.textContent).toContain("已撤回的照片"));
  (host.querySelector('.test-media') as HTMLButtonElement).click();
  await nextTick();
  finish({search_id:"fresh",page:1,page_size:20,total:0,items:[]});
  await nextTick();
  reply({items:[{id:42,kind:"media",title:"已撤回的照片"},{id:42,kind:"event",title:"同号日记"}],next_cursor:null});
  await vi.waitFor(() => expect(host.textContent).toContain("同号日记"));
  expect(host.textContent).not.toContain("已撤回的照片");
  expect(host.querySelector('[data-detail="42"]')).toBeNull();
});

it("shows a streamed result while the request is pending and retains it on interruption",async()=>{
  const {host,form}=await mount();
  let fail!: (reason: Error) => void;
  vi.mocked(searchMemories).mockImplementation((_, _signal, onResult, onStage) => {
    onStage?.("matching");
    onResult({id:42, title:"匹配到的第一条"});
    return new Promise((_resolve, reject) => { fail = reject; });
  });
  form.dispatchEvent(new Event("submit",{cancelable:true}));
  await vi.waitFor(()=>expect(host.textContent).toContain("正在查找候选影像"));
  expect(host.textContent).toContain("匹配到的第一条");
  expect(host.textContent).not.toContain("没有找到相关影像");
  (host.querySelector('.test-media') as HTMLButtonElement).click();
  await nextTick();
  expect(host.querySelector('[data-detail="42"]')).not.toBeNull();
  fail(new Error("连接中断"));
  await vi.waitFor(()=>expect(host.querySelector('[role="alert"]')?.textContent).toContain("连接中断"));
  expect(host.textContent).toContain("匹配到的第一条");
});

it("replaces an in-flight search without accepting its late photos", async () => {
  const {host, input, form, button} = await mount();
  let finish!: (page: SearchPage) => void;
  const page = (id: number) => ({search_id: String(id), page: 1, page_size: 20, total: 1, items: [{id, title: "画面" + id}]});
  vi.mocked(searchMemories).mockImplementationOnce((_body, _signal, onResult) => {
    onResult(page(1).items[0]);
    return new Promise(resolve => { finish = resolve; });
  }).mockResolvedValueOnce(page(2));
  form.dispatchEvent(new Event("submit"));
  await nextTick();
  expect(input.disabled).toBe(false);
  expect(vi.mocked(api).mock.calls.some(([path]) => path.includes("include_search_text=true"))).toBe(true);
  input.value = "海边";
  input.dispatchEvent(new Event("input", {bubbles: true}));
  await nextTick();
  expect(button.disabled).toBe(false);
  form.dispatchEvent(new Event("submit"));
  await vi.waitFor(() => expect(host.textContent).toContain("画面2"));
  expect(vi.mocked(searchMemories).mock.calls[0][1].aborted).toBe(true);
  finish(page(1));
  await nextTick();
  await nextTick();
  expect(host.textContent).not.toContain("画面1");
  expect(host.textContent).toContain("画面2");
});

it("pages through the submitted search, keeps the current page on error, and resets for a new search", async () => {
  const {host, input, form} = await mount();
  const page = (n: number) => ({search_id:"original", page:n, page_size:20, total:41,
    items:Array.from({length:n === 3 ? 1 : 20}, (_, i) => ({id:(n-1)*20+i+1, title:`result-${(n-1)*20+i+1}`}))});
  vi.mocked(searchMemories).mockResolvedValue(page(1));
  form.dispatchEvent(new Event("submit"));
  const nav = () => Array.from(host.querySelectorAll<HTMLButtonElement>("nav button"));
  await vi.waitFor(() => expect(nav()[0].disabled).toBe(true));
  input.value = "新的查询"; input.dispatchEvent(new Event("input"));
  vi.mocked(api).mockRejectedValueOnce(new Error("网络错误")).mockResolvedValueOnce(page(2)).mockResolvedValueOnce(page(3)).mockResolvedValueOnce(page(2));
  nav()[1].click();
  await vi.waitFor(() => expect(host.textContent).toContain("网络错误"));
  expect(host.querySelector(".test-media")?.textContent).toBe("result-1");
  nav()[1].click();
  await vi.waitFor(() => expect(host.querySelector(".test-media")?.textContent).toBe("result-21"));
  expect(api).toHaveBeenLastCalledWith("/ai-search/results/original?page=2");
  nav()[1].click();
  await vi.waitFor(() => expect(nav()[1].disabled).toBe(true));
  await vi.waitFor(() => expect(host.querySelector(".test-media")?.textContent).toBe("result-41"));
  expect(host.querySelectorAll(".test-media")).toHaveLength(1);
  nav()[0].click();
  await vi.waitFor(() => expect(host.textContent).toContain("第 2 / 3 页"));
  expect(searchMemories).toHaveBeenCalledTimes(1);
  form.dispatchEvent(new Event("submit"));
  await vi.waitFor(() => expect(host.textContent).toContain("第 1 / 3 页"));
  expect(vi.mocked(searchMemories).mock.lastCall?.[0]).toMatchObject({query:"新的查询"});
});

it("reads a result from split SSE chunks before receiving page metadata", async () => {
  const { searchMemories: readSearch } = await vi.importActual<typeof import("../api")>("../api");
  const encoder = new TextEncoder();
  let stream!: ReadableStreamDefaultController<Uint8Array>;
  const body = new ReadableStream<Uint8Array>({start(controller) { stream = controller; }});
  const fetchSearch = vi.fn().mockResolvedValue(new Response(body, {headers: {"Content-Type": "text/event-stream"}}));
  vi.stubGlobal("fetch", fetchSearch);
  try {
    const onResult = vi.fn();
    const response: Promise<SearchPage> = readSearch({query:"海边"}, new AbortController().signal, onResult);
    stream.enqueue(encoder.encode(": ping\r\n\r\nevent: res"));
    stream.enqueue(encoder.encode('ult\r\ndata: {"id":42,"title":"第一张"}\r\n\r'));
    stream.enqueue(encoder.encode("\n"));
    await vi.waitFor(() => expect(onResult).toHaveBeenCalledWith({id:42,title:"第一张"}));
    expect(fetchSearch.mock.calls[0][1].headers.Accept).toBe("text/event-stream");
    stream.enqueue(encoder.encode('event: done\ndata: {"item_ids":[42],"search_id":"stream","page":1,"page_size":20,"total":1}\n\n'));
    stream.close();
    expect((await response).items).toEqual([{id:42,title:"第一张"}]);
  } finally {
    vi.unstubAllGlobals();
  }
});

it("finds journal entries with AI off and reuses the submitted keyword on pagination", async () => {
  const {host, input, form} = await mount(false);
  vi.mocked(api).mockResolvedValueOnce({items:[{id:11,kind:"event",title:"小狗跑步的日记"}], next_cursor:"next"})
    .mockResolvedValueOnce({items:[{id:12,kind:"media",title:"另一段记忆"}],next_cursor:null});
  form.dispatchEvent(new Event("submit"));
  await vi.waitFor(() => expect(host.textContent).toContain("小狗跑步的日记"));
  expect(searchMemories).not.toHaveBeenCalled();
  const buttons = () => Array.from(host.querySelectorAll<HTMLButtonElement>("button"));
  buttons().find(b => b.textContent?.includes("小狗跑步的日记"))!.click();
  await nextTick();
  expect(host.querySelector('[data-event="11"]')).not.toBeNull();
  input.value = "改变输入"; input.dispatchEvent(new Event("input"));
  buttons().find(b => b.textContent?.includes("更多文字结果"))!.click();
  await vi.waitFor(() => expect(host.textContent).toContain("另一段记忆"));
  const params = new URL(vi.mocked(api).mock.calls.at(-1)![0], "https://local.invalid").searchParams;
  expect(params.get("q")).toBe("小狗跑步");
  expect(params.get("child_id")).toBe("7");
  expect(params.get("cursor")).toBe("next");
});

it("keeps the scene match and time hint once when it also matches the title", async () => {
  const {host,form} = await mount();
  const item = {id:12,kind:"media",title:"小狗跑步"};
  vi.mocked(api).mockResolvedValueOnce({items:[item],next_cursor:null});
  vi.mocked(searchMemories).mockResolvedValue({search_id:"test",page:1,page_size:20,total:1,
    items:[{...item,search_hit_seconds:3.5}]});
  form.dispatchEvent(new Event("submit"));
  await vi.waitFor(() => expect(host.textContent).toContain("从第 3.5 秒播放"));
  expect(host.querySelectorAll(".test-media")).toHaveLength(1);
});
