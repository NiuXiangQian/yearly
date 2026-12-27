<script setup lang="ts">
import { computed, onMounted, onBeforeUnmount, ref, watch } from "vue";
import { useRoute } from "vue-router";
import { validBatchId } from "../lib/upload-batches";
import { ArrowLeft, Printer, RefreshCw } from "lucide-vue-next";
import { api, post, notify } from "../lib/api";
import { t } from "../lib/i18n";
import { useFamily } from "../stores/family";
import { useYearly } from "../stores/yearly";
import MediaCard from "../components/MediaCard.vue";
import MediaDetail from "../components/MediaDetail.vue";
import EventEditor from "../components/EventEditor.vue";
import AgeCompare from "../components/AgeCompare.vue";
import FamilyPush from "../components/FamilyPush.vue";

const route = useRoute(), family = useFamily(), yearly = useYearly();
const tabs = computed<Record<string, string>>(() => ({
  inbox: t("家人新上传"), recent: t("最近加入"), favorites: t("我的收藏"),
  recall: t("往年这周"), book: t("家庭年册"), age: t("同龄对比"),
  ...(family.selection.length ? { selection: t("本次上传") } : {}),
}));
const tab = computed(() => Object.hasOwn(tabs.value, String(route.query.tab)) ? String(route.query.tab) : "inbox");
const batchId = computed(() => tab.value === "inbox" ? validBatchId(route.query.batch_id) : undefined);
const isRecall = computed(() => tab.value === "book" || tab.value === "recall");
const now = new Date(), today = [now.getFullYear(), now.getMonth()+1, now.getDate()].map(v => String(v).padStart(2, "0")).join("-");
const year = ref(now.getFullYear()), years = ref<number[]>([year.value]), month = ref("");
const unreadOnly = ref(false), rows = ref<any[]>([]), cursor = ref<string | number | null>(null);
const busy = ref(false), error = ref(""), settings = ref<any>(), saving = ref(false);
const detail = ref<number | null>(null), journal = ref<any>();

let generation = 0;
const loadedThrough = ref(0), batchTotal = ref(0);
let readChain = Promise.resolve();
function printBook() { window.print(); }
function timestamp(text: string) {
  return text ? new Date(text + "Z").toLocaleString() : "";
}
async function load(more = false) {
  const ticket = ++generation, account = family.scope;
  if (!more) { rows.value = []; batchTotal.value = 0; cursor.value = null; settings.value = null; error.value = ""; }
  busy.value = true;
  try {
    let page;
    if (tab.value === "age") return;
    if (tab.value === "inbox") {
      const filters = new URLSearchParams({ unread_only: String(!batchId.value && unreadOnly.value) });
      if (batchId.value) filters.set("batch_id", batchId.value);
      if (cursor.value) filters.set("before", String(cursor.value));
      page = await api("/family/updates?" + filters);
    } else if (tab.value === "selection") {
      const start = Number(cursor.value || 0);
      page = await post("/family/selection", { ids: family.selection.slice(start, start+100) }, { invalidateLists: false });
      page.next_cursor = start + 100 < family.selection.length ? start + 100 : null;
    } else if (isRecall.value) {
      const path = "/family/memories?today=" + today + (tab.value === "book" ? "&year=" + year.value : "") +
        (month.value ? "&month=" + month.value.slice(-2) + "&offset=" + (cursor.value || 0) : "");
      const [memories, prefs] = await Promise.all([api(path), api("/family/preferences")]);
      if (ticket !== generation || account !== family.scope) return;
      settings.value = prefs;
      page = memories;
    } else {
      const params = new URLSearchParams(tab.value === "favorites" ? "favorites_only=true" : "date_basis=upload");
      if (tab.value === "recent") params.set("timezone_offset_minutes", String(-now.getTimezoneOffset()));
      if (cursor.value) params.set("cursor", String(cursor.value));
      page = await api("/timeline?" + params, { cache: "no-store" });
    }
    if (ticket !== generation || account !== family.scope) return;
    if (tab.value === "inbox") {
      batchTotal.value = page.batch ? page.batch.photos + page.batch.videos : 0;
      if (!more) loadedThrough.value = page.latest_id;
      family.update(page, account);
    }
    const known = new Set(rows.value.map(row => row.id));
    rows.value.push(...page.items.filter((row: any) => !known.has(row.id)));
    cursor.value = page.next_cursor ?? page.next_offset ?? null;
    error.value = "";
  } catch (failure) { if (ticket === generation) error.value = (failure as Error).message; }
  finally { if (ticket === generation) busy.value = false; }
}
async function togglePin(row: any) {
  if (saving.value || busy.value) return;
  const account = family.scope;
  saving.value = true;
  try {
    await api("/media/" + row.id + "/favorite/pin", { method: row.is_pinned ? "DELETE" : "PUT" });
    if (account === family.scope && tab.value === "favorites") await load();
  } catch (failure) { notify(failure); }
  finally { saving.value = false; }
}
const unread = computed(() => rows.value.filter(row => row.unread));
function markLoaded() {
  const selected = [...unread.value];
  if (window.confirm(t("将当前列表中的 {count} 项标为已读？", {count: selected.length}))) read(selected);
}
function read(items: any[]) {
  const account = family.scope;
  readChain = readChain.then(async () => {
    if (family.scope === account) await commitRead(items);
  });
}
async function commitRead(items: any[]) {
  const ids = items.filter(row => row.unread).map(row => row.notice_id);
  if (!ids.length) return;
  saving.value = true;
  try {
    await family.read(ids);
    items.forEach(row => { row.unread = false; });
    if (unreadOnly.value && !detail.value) rows.value = rows.value.filter(row => row.unread);
  } catch (e) { notify(e); } finally { saving.value = false; }
}
function open(row: any) {
  detail.value = row.id;
}
function viewed(id: number) {
  if (tab.value !== "inbox" || detail.value !== id) return;
  const row = rows.value.find(item => item.id === id);
  if (row?.unread) read([row]);
}
async function change(patch: Record<string, unknown>) {
  if (!settings.value || busy.value || saving.value) return;
  saving.value = true;
  const account = family.scope, ticket = generation;
  try {
    await api("/family/preferences", { method: "PATCH", body: JSON.stringify(patch), invalidateLists: false });
    if (account !== family.scope || ticket !== generation) return;
    if (month.value) month.value = "";
    else await load();
  } catch (e) {
    if (account !== family.scope || ticket !== generation) return;
    notify(e);
    if ((e as { status?: number }).status === 409) await load();
  } finally { saving.value = false; }
}
function hide(kind: string, value: number | string) {
  void change({ kind, hidden: true, values: [value] });
}
function restore(kind: string) {
  void change({ kind, hidden: false, values: settings.value[kind] });
}
function cover(id: number) {
  const key = month.value;
  void change({ kind: "cover", month: key, media_id: id, previous_id: settings.value.covers[key] ?? null });
}
function pushMessage(event: MessageEvent) {
  if (event.data?.kind === "refresh-family" && tab.value === "inbox") void load();
}
onBeforeUnmount(() => navigator.serviceWorker?.removeEventListener("message", pushMessage));
function toggleRecall(event: Event) {
  const input = event.target as HTMLInputElement;
  const value = input.checked;
  input.checked = settings.value.enabled;
  void change({ kind: "enabled", value });
}
watch([tab, batchId, () => family.scope], () => { month.value = ""; unreadOnly.value = false; detail.value = null; journal.value = undefined; });
watch([tab, batchId, unreadOnly, year, month, () => family.scope], () => void load(), { immediate: true });
onMounted(async () => {
  navigator.serviceWorker?.addEventListener("message", pushMessage);
  try {
    const values = await api("/timeline?years_only=true");
    years.value = Array.from(new Set<number>([year.value, ...values.years])).sort((a,b) => b-a);
  } catch (e) { notify(e); }
});
</script>
<template>
  <section class="family-page">
    <nav class="family-nav" :aria-label="t('家庭回忆')">
      <RouterLink class="back-timeline" to="/"><ArrowLeft :size="15" />{{ t("时间线") }}</RouterLink>
      <RouterLink v-for="(name, key) in tabs" :to="'/family?tab=' + key" :key="key"
        :class="{current:tab === key}" :aria-current="tab === key ? 'page' : 'false'">{{ name }}</RouterLink>
    </nav>
    <header class="family-heading" :class="{inbox: tab === 'inbox'}">
      <h1>{{ batchId ? t("本次上传") : tabs[tab] }}<template v-if="batchId && batchTotal"> · {{ batchTotal }}</template><template v-if="tab === 'book'"> · {{ year }}</template></h1>
      <template v-if="tab === 'inbox'">
        <RouterLink v-if="batchId" to="/family">{{ t("全部动态") }}</RouterLink>
        <label v-else><input v-model="unreadOnly" type="checkbox" /> {{ t("只看未读") }} · {{ family.unread }}</label>
        <button class="button" :disabled="!unread.length || busy || saving" @click="markLoaded">
          {{ t("标为已读") }} · {{ unread.length }}
        </button>
      </template>
      <template v-if="tab === 'book'">
        <button v-if="month" class="button" @click="month = ''">{{ t("返回年册") }}</button>
        <template v-else>
          <select v-model="year" :aria-label="t('家庭年册')"><option v-for="y in years" :key="y" :value="y">{{ y }}</option></select>
          <button class="button" :disabled="!rows.length" @click="printBook"><Printer :size="16" />{{ t("打印年册") }}</button>
        </template>
      </template>
      <button v-if="tab !== 'age'" class="icon-button" :aria-label="t('刷新')" :disabled="busy" @click="load()"><RefreshCw :size="17" /></button>
    </header>
    <FamilyPush v-if="tab === 'inbox'" />
    <button v-if="tab === 'inbox' && !batchId && !busy && family.latest > loadedThrough" class="button" @click="load()">{{ t("有新上传，点按刷新") }}</button>
    <details v-if="settings && isRecall" class="recall-settings">
      <summary>{{ t("我的回顾偏好") }}</summary>
      <label><input type="checkbox" :checked="settings.enabled" :disabled="saving" @change="toggleRecall" /> {{ t("往年这周") }}</label>
      <template v-for="key in ['hidden_media', 'hidden_profiles', 'hidden_days']" :key="key">
        <button v-if="settings[key].length" class="text-button" @click="restore(key)">
          {{ t(key === 'hidden_media' ? '恢复隐藏的影像' : key === 'hidden_profiles' ? '恢复隐藏的人物' : '恢复隐藏的日期') }} · {{ settings[key].length }}
        </button>
      </template>
    </details>
    <AgeCompare v-if="tab === 'age'" />
    <template v-else>
      <p v-if="error" role="alert">{{ error }} <button class="button" @click="load()">{{ t("重试") }}</button></p>
      <p v-else-if="!busy && !rows.length" class="muted">{{ t(tab === 'inbox' && unreadOnly ? '没有未读通知' : '暂无内容') }}</p>
      <div class="family-grid" :class="{ stories: isRecall, uploads: tab === 'inbox' || tab === 'recent' }">
        <article v-for="row in rows" :key="row.id" class="family-entry">
          <MediaCard :media="row" :thumbnail="isRecall || tab === 'inbox' || tab === 'recent'" :eager="tab === 'book' && !month" hide-lock @open="open(row)" />
          <div class="family-caption">
            <strong v-if="tab === 'inbox' || tab === 'recent'">
              <span v-if="row.unread" class="new-label">{{ t("未读") }}</span>{{ row.owner_name || t("家人") }} · {{ t(row.media_type === "video" ? "视频" : row.media_type === "live_photo" ? "实况" : "照片") }}
            </strong>
            <strong v-else>{{ row.diary_title || row.title || row.batch_name || t("珍藏的瞬间") }}</strong>
            <time v-if="tab === 'inbox' || tab === 'recent'" class="muted">{{ timestamp(row.uploaded_at) }}</time>
            <p v-if="row.diary_excerpt">{{ row.diary_excerpt }}</p>
            <RouterLink :to="{ path:'/', query:{day: row.timeline_day} }">{{ t("归档") }} · {{ row.timeline_day }}</RouterLink>
            <button v-if="tab === 'favorites'" class="text-button" :disabled="saving || busy"
              :aria-pressed="row.is_pinned" @click="togglePin(row)">{{ t(row.is_pinned ? "取消置顶" : "置顶") }}</button>
            <template v-if="isRecall">
              <div class="family-actions">
                <button v-if="row.diary_id || yearly.canEdit" class="text-button" @click="journal = row">{{ t(row.diary_id ? '看日记' : '写日记') }}</button>
                <button v-if="tab === 'book'" class="text-button" :disabled="saving" @click="month ? cover(row.id) : month = row.timeline_day.slice(0,7)">
                  {{ t(month ? '设为封面' : '换一张') }}
                </button>
              </div>
              <details>
                <summary>{{ t("不再回顾") }}</summary>
                <button class="text-button" @click="hide('hidden_media', row.id)">{{ t("这张影像") }}</button>
                <button class="text-button" @click="hide('hidden_days', row.timeline_day)">{{ t("这一天") }}</button>
                <button v-for="profile in row.children" :key="profile.id" class="text-button" @click="hide('hidden_profiles', profile.id)">{{ profile.name }}</button>
              </details>
            </template>
          </div>
        </article>
      </div>
      <p v-if="busy" role="status">{{ t("正在加载…") }}</p>
      <button v-else-if="cursor !== null" class="button" @click="load(true)">{{ t("加载更多") }}</button>
    </template>
    <MediaDetail :id="detail" :collection="rows" @move="open" @viewed="viewed" @saved="detail = null; load()"
      @close="detail = null; if (unreadOnly) rows = rows.filter(row => row.unread); if (tab === 'favorites') load()" />
    <EventEditor v-if="journal" :open="true" :event-id="journal.diary_id" :media-ids="[journal.id]" :initial-date="journal.timeline_day"
      @close="journal = undefined" @saved="journal = undefined; load()" />
  </section>
</template>
<style>
.family-heading h1 { margin:0 auto 0 0; font-size:clamp(23px,3vw,32px); }
.family-heading { margin-bottom:12px; }
.family-grid { display:grid; grid-template-columns:repeat(auto-fill,minmax(min(225px, 100%),1fr)); gap:24px 16px; margin:20px 0 }
.family-grid.stories { grid-template-columns:repeat(auto-fill,minmax(min(320px, 100%),1fr)); }
.family-entry { min-width:0; background:var(--surface); border-radius:16px; overflow:hidden; }
.family-entry .media-card { width:100%; }
.family-caption { display:grid; padding:14px; gap:7px; overflow-wrap:anywhere; }
.family-caption strong { font-size:14px; }
.family-caption .new-label { display:inline-block; padding:2px 6px; color:var(--on-sage); background:var(--sage); border-radius:6px; font-size:12px; margin-right:8px; }
.family-entry .media-visual { max-height:none; width:100%; }
.family-entry .media-visual > img { object-fit:cover; }
.family-page .family-grid.stories .media-visual { aspect-ratio:4/3; }
.family-heading label,.family-push label,.recall-settings label,.fold-shots {
  margin:0; flex-direction:row; align-items:center; min-height:44px; gap:8px; cursor:pointer;
}
.family-page input[type=checkbox],.fold-shots input { width:18px; height:18px; margin:0; accent-color:var(--sage) }
.family-page .family-grid.uploads { grid-template-columns:repeat(auto-fill,minmax(min(345px, 100%),1fr)); gap:12px; margin-top:12px; }
.family-grid.uploads .family-entry { display:flex; align-items:center; border:1px solid var(--line); padding:10px 12px; gap:14px; }
.family-grid.uploads .media-card { width:clamp(88px,26%,120px); flex:none; }
.family-grid.uploads .family-caption { gap:5px; padding:0; min-width:0; align-items:center; }
.family-grid.uploads time { font-size:13px; }
.family-grid.uploads a { display:inline-flex; align-items:center; min-height:30px; text-decoration:none; }
.family-grid.uploads a:hover { text-decoration:underline; }
.family-page .family-nav a.current { background:var(--sage); color:var(--on-sage); }
@media (max-width:700px) {
  .family-page .family-nav { display:grid; grid-template-columns:repeat(3,minmax(0,1fr)); gap:4px; margin:0 0 14px; }
  .family-page .family-nav a { justify-content:center; padding:6px; font-size:13px; text-align:center; }
  .family-page .family-nav .back-timeline { display:none }
  .family-heading.inbox { display:grid; grid-template-columns:minmax(0,1fr) auto; gap:4px 8px; margin-bottom:4px; }
  .family-heading.inbox .icon-button { grid-row:1; grid-column:2; justify-self:end; min-height:44px; min-width:44px; }
  .family-heading.inbox .button { border-color:transparent; background:transparent; padding-inline:4px; color:var(--sage); }
  .family-page .family-grid:not(.stories,.uploads) { grid-template-columns:repeat(2,minmax(0,1fr)); gap:12px; }
}
.family-caption p { margin:4px 0; line-height:1.75; }
.family-caption a,.family-caption details,.recall-settings { color:var(--sage); font-size:13px; }
.family-caption summary,.recall-settings summary { cursor:pointer; min-height:44px; display:flex; align-items:center; }
.family-caption button,.recall-settings button { margin-right:12px; min-height:40px; }
@media print {
  .shell:has(.family-page),.workspace:has(.family-page),body:has(.family-page),#app:has(.family-page) { display:block; height:auto; overflow:visible }
  .shell:has(.family-page) :is(.topbar,.sidebar,.mobile-nav,nav,button,details,select) { display:none!important }
  .family-page .family-grid.stories { grid-template-columns:1fr 1fr; }
  .family-entry { break-inside:avoid; }
}
</style>
