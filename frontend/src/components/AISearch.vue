<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref } from "vue";
import { Search, Sparkles } from "lucide-vue-next";
import { api, searchMemories, localDate, type SearchPage, type SearchItem } from "../lib/api";
import { t } from "../lib/i18n";
import MotionDialog from "./MotionDialog.vue";
import MediaCard from "./MediaCard.vue";
import MediaDetail from "./MediaDetail.vue";
import EventEditor from "./EventEditor.vue";
const props = withDefaults(defineProps<{ filters: Record<string, unknown>; open?: boolean; initialQuery?: string; readOnly?: boolean }>(), { open: true });
const emit = defineEmits(["close", "locate"]);
const query = ref(props.initialQuery ?? "");
const busy = ref(false), composing = ref(false);
const error = ref("");
const stage = ref("waiting"), elapsed = ref(0);
const stageLabels: Record<string, string> = { waiting: "正在提交搜索…", understanding: "正在理解描述…", matching: "正在查找候选影像…" };
let activeSearch: AbortController | undefined;
onUnmounted(() => activeSearch?.abort());
const results = ref<SearchPage>();
const streamed = ref<SearchItem[]>([]);
const visibleItems = computed(() => streamed.value.length ? streamed.value : results.value?.items ?? []);
const pageCount = computed(() => results.value ? Math.ceil(results.value.total / results.value.page_size) : 0);
const paging = ref(false);
const detail = ref<number | null>(null);
type TextHit = SearchItem & { kind: "media" | "event"; content?: string; remark?: string; batch_name?: string };
const textRows = ref<TextHit[]>([]), cursor = ref<string | null>(null), textError = ref("");
const textBusy = ref(false), submitted = ref(""), journal = ref<number>();
const seconds = computed(() => visibleItems.value.find(m => m.id === detail.value)?.search_hit_seconds);
const withdrawn = ref(new Set<number>());
const textOnly = computed(() => {
  const visible = new Set(visibleItems.value.map(m => m.id));
  return textRows.value.filter(m => m.kind === "event" || (!visible.has(m.id) && !withdrawn.value.has(m.id)));
});
const collection = computed(() => [...visibleItems.value, ...textOnly.value.filter(m => m.kind === "media")]);
const status = ref<{ enabled: boolean; indexed: number; total: number; failed: number }>();
const interpreted = computed(() => results.value?.filters);
const scope = computed(() => {
  const f = props.filters;
  return [Array.isArray(f.child_ids) && f.child_ids.length ? t("已选人物") : "", f.owner_id ? t("已选上传人") : "",
    f.restriction ? t(f.restriction === "admin_only" ? "仅管理员可见" : "禁止外链分享") : "",
    f.batch_name ? String(f.batch_name) : "",
    f.media_type ? t(String(f.media_type === "video" ? "视频" : f.media_type === "photo" ? "照片" : "Live Photo")) : "",
    f.start || f.end ? `${String(f.start || "").slice(0, 10)} — ${String(f.end || "").slice(0, 10)} ${t('结束日不含')}` : ""].filter(Boolean).join(" · ");
});
async function loadStatus() {
  error.value = "";
  try { status.value = await api("/ai-search/status"); }
  catch (e) { error.value = (e as Error).message; }
}
async function lookup(more = false) {
  if (textBusy.value || !submitted.value) return;
  const controller = activeSearch;
  textBusy.value = true;
  textError.value = "";
  const params = new URLSearchParams({ q: submitted.value, page_size: "20" });
  if (status.value?.enabled !== false) params.set("include_search_text", "true");
  for (const [field, value] of Object.entries(props.filters)) {
    if (Array.isArray(value) && field === "child_ids") value.forEach(id => params.append("child_id", String(id)));
    else if (value != null && value !== "") params.set(field, String(value));
  }
  if (more && cursor.value) params.set("cursor", cursor.value);
  try {
    const page = await api<{items: TextHit[]; next_cursor: string | null}>("/timeline?" + params,
      { cache: "no-store", signal: controller?.signal });
    if (controller !== activeSearch) return;
    textRows.value = more ? [...textRows.value, ...page.items] : page.items;
    cursor.value = page.next_cursor;
  } catch (e) { if (controller === activeSearch) textError.value = (e as Error).message; }
  finally { if (controller === activeSearch) textBusy.value = false; }
}
async function search() {
  const term = query.value.trim();
  if (composing.value || !term || ((busy.value || paging.value || textBusy.value) && term === submitted.value)) return;
  activeSearch?.abort();
  textBusy.value = false; paging.value = false;
  busy.value = true; error.value = ""; results.value = undefined; streamed.value = [];
  const controller = new AbortController(); activeSearch = controller;
  submitted.value = term;
  withdrawn.value.clear();
  cursor.value = null; textRows.value = [];
  const textSearch = lookup();
  stage.value = "waiting"; elapsed.value = 0;
  const timer = setInterval(() => { if (!controller.signal.aborted) elapsed.value++; }, 1000);
  controller.signal.addEventListener("abort", () => clearInterval(timer), { once: true });
  try {
    if (status.value?.enabled === false) return;
    const page = await searchMemories({ ...props.filters, query: term }, controller.signal,
      item => { if (!controller.signal.aborted) streamed.value.push(item); },
      value => { if (!controller.signal.aborted && value in stageLabels) stage.value = value; });
    if (!controller.signal.aborted) {
      const confirmed = new Set(page.items.map(item => item.id));
      for (const item of streamed.value) {
        if (!confirmed.has(item.id)) withdrawn.value.add(item.id);
      }
      if (detail.value != null && withdrawn.value.has(detail.value)) detail.value = null;
      results.value = page;
      streamed.value = [];
    }
  } catch (e) { if (!controller.signal.aborted) error.value = (e as Error).message; }
  finally {
    clearInterval(timer);
    await textSearch;
    if (controller === activeSearch) busy.value = false;
  }
}
async function changePage(page: number) {
  if (!results.value || paging.value || busy.value || page < 1 || page > pageCount.value) return;
  const controller = activeSearch;
  paging.value = true;
  error.value = "";
  try {
    const value = await api<SearchPage>(`/ai-search/results/${results.value.search_id}?page=${page}`);
    if (controller !== activeSearch) return;
    results.value = { ...value, filters: interpreted.value };
    streamed.value = [];
  }
  catch (e) { if (controller === activeSearch) error.value = (e as Error).message; }
  finally { if (controller === activeSearch) paging.value = false; }
}
onMounted(loadStatus);
</script>
<template>
  <MotionDialog :model-value="open" :title="t('智能找回忆')" class="ai-search-dialog" width="960px" top="5vh" @close="open && emit('close')">
    <div class="ai-search-intro"><Sparkles :size="20" /><p>{{ t("描述一个画面，找回照片和视频里的瞬间。") }}</p></div>
    <p v-if="scope" class="ai-search-note">{{ t("沿用当前筛选") }}：{{ scope }}</p>
    <form class="ai-search-form" @submit.prevent="search">
      <input v-model="query" :aria-label="t('描述想找的回忆')" :placeholder="t('例如：去年夏天在海边玩沙子')" maxlength="200"
        @compositionstart="composing = true" @compositionend="composing = false" @keydown.enter="($event.isComposing || composing) && $event.preventDefault()" />
      <button class="button primary" type="submit" :disabled="!query.trim() || ((busy || paging || textBusy) && query.trim() === submitted)"><Search :size="16" />{{ t(busy && query.trim() === submitted ? "正在寻找…" : "查找") }}</button>
    </form>
    <div class="ai-search-note" aria-live="polite">
      <template v-if="status && !status.enabled">{{ t("画面搜索未开启，可直接查标题、批次、地点、备注和日记。") }}</template>
      <template v-else-if="status">{{ t("已分析") }} {{ status.indexed }} / {{ status.total }} {{ t("项影像") }}<span v-if="status.failed"> · {{ status.failed }} {{ t("项分析失败，等待重试") }}</span></template>
      <template v-else>{{ t("正在读取搜索状态…") }}</template>
      <button class="text-button" :disabled="busy" @click="loadStatus">{{ t("刷新状态") }}</button>
    </div>
    <p class="ai-search-note">{{ t("输入完整批次名可直接查找影像。画面搜索仅匹配已分析的影像，视频和实况照片中的短暂动作可能遗漏。") }}</p>
    <p v-if="error" role="alert" class="ai-search-error">{{ error }}</p>
    <p v-if="interpreted?.start || interpreted?.end" class="ai-search-note">{{ t("识别到的归档日期") }}：{{ interpreted?.start || '…' }} — {{ interpreted?.end || '…' }}{{ t("（含起止日）") }}</p>
    <p v-if="busy" role="status">{{ t(stageLabels[stage]) }} · {{ t("已等待") }} {{ elapsed }} {{ t("秒") }}</p>
    <template v-if="results || streamed.length">
      <p class="ai-search-count" role="status">{{ streamed.length
        ? t("已收到 {count} 项结果", {count: streamed.length})
        : t("已找到 {count} 项相关回忆", {count: results?.total ?? 0}) }}</p>
      <nav v-if="results && pageCount > 1 && !streamed.length" class="ai-search-pages" :aria-label="t('搜索结果分页')" :aria-busy="paging">
        <button class="chip" :disabled="paging || results.page === 1" @click="changePage(results.page - 1)">{{ t("上一页") }}</button>
        <span role="status">{{ t("第 {page} / {pages} 页", { page: results.page, pages: pageCount }) }}</span>
        <button class="chip" :disabled="paging || results.page === pageCount" @click="changePage(results.page + 1)">{{ t("下一页") }}</button>
      </nav>
      <div v-if="visibleItems.length" class="ai-search-grid">
        <div v-for="item in visibleItems" :key="item.id" class="ai-search-result">
          <MediaCard :media="item" :hide-lock="readOnly" thumbnail @open="detail = item.id" />
          <button class="text-button ai-search-open" @click="detail = item.id">{{ item.title || localDate(item.timeline_day) }} · {{ t("查看") }}</button>
          <button class="text-button ai-search-locate" @click="emit('locate', item)">{{ t("在时间线查看") }}</button>
          <p v-if="item.search_hit_seconds != null">{{ t("从第 {seconds} 秒播放", { seconds: item.search_hit_seconds }) }}</p>
          <p>{{ item.search_description }}</p>
        </div>
      </div>
      <div v-else-if="results && !textOnly.length && !textBusy" class="ai-search-empty">{{ t("没有找到相关影像，试试描述场景、物体或动作，或放宽时间线筛选。") }}</div>
    </template>
    <div v-else-if="!busy && !submitted" class="ai-search-examples">
      <span>{{ t("试着找找") }}</span>
      <button v-for="example in ['在草地上奔跑的小狗', '吹生日蜡烛的视频', '穿黄色雨衣踩水坑']" :key="example" class="chip" @click="query = t(example)">{{ t(example) }}</button>
    </div>
    <section v-if="submitted && (textOnly.length || cursor || textBusy || textError || !results)" class="family-text-hits">
      <h3>{{ t("文字匹配") }}</h3>
      <p v-if="textError" role="alert">{{ textError }} <button class="text-button" @click="lookup(!!cursor)">{{ t("重试") }}</button></p>
      <p v-else-if="!textBusy && !textOnly.length && !cursor && !visibleItems.length" class="muted">{{ t("标题、批次、地点、备注和日记中没有找到匹配。") }}</p>
      <div v-if="textOnly.length" class="ai-search-grid">
        <div v-for="item in textOnly" :key="item.kind + item.id" class="ai-search-result">
          <button v-if="item.kind === 'event'" class="button" @click="journal = item.id">{{ t("日记") }} · {{ item.title || localDate(item.timeline_day) }}</button>
          <template v-else>
            <MediaCard :media="item" :hide-lock="readOnly" thumbnail @open="detail = item.id" />
            <button class="text-button" @click="detail = item.id">{{ item.title || item.batch_name || localDate(item.timeline_day) }}</button>
            <button class="text-button" @click="emit('locate', item)">{{ t("在时间线查看") }}</button>
          </template>
          <p>{{ item.content?.slice(0, 100) || item.remark?.slice(0, 100) }}</p>
        </div>
      </div>
      <span v-if="textBusy" role="status">{{ t("正在加载…") }}</span>
      <button v-else-if="cursor" class="button" @click="lookup(true)">{{ t("更多文字结果") }}</button>
    </section>
    <EventEditor v-if="journal" :open="true" :event-id="journal" @close="journal = undefined" @saved="journal = undefined; lookup()" />
    <MediaDetail :id="detail" :collection="collection" :initial-seconds="seconds" @move="detail = $event.id" @close="detail = null" @saved="detail = null; lookup()" />
  </MotionDialog>
</template>
<style>
.ai-search-dialog { max-width: calc(100vw - 24px); }
.ai-search-dialog .el-dialog__body { padding-top: 8px; }
.ai-search-intro { display: flex; align-items: center; gap: 10px; color: var(--text); }
.ai-search-intro p { margin: 8px 0 18px; }
.ai-search-form { display: flex; gap: 10px; }
.ai-search-form input { flex: 1; min-width: 0; min-height: 46px; }
.ai-search-form button { flex-shrink: 0; min-height: 46px; }
.ai-search-note { font-size: 13px; color: var(--muted); line-height: 1.7; margin: 10px 0; overflow-wrap: anywhere; }
.ai-search-note button { margin-left: 8px; min-height: 36px; }
.ai-search-error { color: var(--el-color-danger); }
.ai-search-count { margin: 24px 0 14px; font-variant-numeric: tabular-nums; }
.ai-search-pages { display: flex; align-items: center; justify-content: space-between; margin-bottom: 12px; }
.ai-search-pages button { min-height: 44px; }
.ai-search-grid { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 20px 14px; }
.ai-search-result { min-width: 0; }
.ai-search-result .media-card { width: 100%; }
.ai-search-result p { font-size: 13px; color: var(--muted); margin: 4px 0; line-height: 1.6; display: -webkit-box; -webkit-line-clamp: 3; -webkit-box-orient: vertical; overflow: hidden; }
.ai-search-open { min-height: 40px; text-align: left; overflow-wrap: anywhere; }
.ai-search-locate { display: block; min-height: 44px; }
.ai-search-examples { display: flex; flex-wrap: wrap; gap: 10px; align-items: center; padding: 24px 0; }
.ai-search-examples .chip { min-height: 40px; white-space: normal; text-align: left; }
.ai-search-empty { padding: 32px 0; line-height: 1.8; color: var(--muted); }
@media (max-width: 600px) { .ai-search-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); } .ai-search-form { flex-wrap: wrap; } .ai-search-form input { flex-basis: 100%; } .ai-search-form button { width: 100%; } }
</style>
