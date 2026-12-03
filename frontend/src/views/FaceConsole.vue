<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref } from "vue";
import { ArrowLeft, ArrowRight, Check, Image, Layers, Pencil, RefreshCw, ScanFace } from "lucide-vue-next";
import { api, localDate, post, put } from "../lib/api";
import { t } from "../lib/i18n";
import { useYearly } from "../stores/yearly";
import ChildAvatar from "../components/ChildAvatar.vue";
import MediaViewer from "../components/MediaViewer.vue";
import MotionDialog from "../components/MotionDialog.vue";
import type { ReviewFace, ReviewQueue } from "../lib/memory-review";

type Scope = "pending" | "all";
type EditableFace = {
  id: number; mediaId: number; thumbnail: string; childId: number | null;
  ignored: boolean; reference?: boolean;
};
const yearly = useYearly();
const queue = ref<ReviewQueue>();
const scope = ref<Scope>("pending");
const before = ref<number | null>(null);
const history = ref<(number | null)[]>([]);
const activeId = ref<number>();
const choices = ref<Record<number, number>>({});
const batchIds = ref<number[]>([]);
const batchPerson = ref<number>();
const batching = ref(false);
const previewing = ref<ReviewFace>();
const recentFace = ref<EditableFace>();
const editingFace = ref<EditableFace>();
const editPerson = ref<number | null>(null);
const editError = ref("");
const workspace = ref<HTMLElement>();
const loading = ref(false);
const refreshing = ref(false);
const saving = ref(false);
const scanning = ref(false);
const stopScan = ref(false);
const scanned = ref(0);
const error = ref("");
const notice = ref<{ text: string; params?: { n: number; name?: string } }>();
let refreshTimer: number;
let refreshRequest: Promise<boolean> | undefined;
let active = true;

onMounted(() => {
  refreshTimer = window.setInterval(refreshPending, 15_000);
  document.addEventListener("visibilitychange", refreshPending);
});
onBeforeUnmount(() => {
  active = false;
  stopScan.value = true;
  window.clearInterval(refreshTimer);
  document.removeEventListener("visibilitychange", refreshPending);
});

const items = computed(() => queue.value?.items ?? []);
const activeIndex = computed(() => items.value.findIndex(face => face.id === activeId.value));
const current = computed(() => items.value[activeIndex.value]);
const readingQueue = computed(() => loading.value || (refreshing.value && !!queue.value?.pending_faces && !current.value));
const choice = computed<number | undefined>({
  get: () => current.value ? (batching.value ? batchPerson.value : choices.value[current.value.id] ?? current.value.child_id ?? undefined) : undefined,
  set: value => {
    if (batching.value) batchPerson.value = value;
    else if (current.value && value !== undefined) choices.value[current.value.id] = value;
  },
});
const similar = computed(() => {
  const group = current.value?.review_group_id;
  return scope.value === "pending" && group != null ? items.value.filter(face => face.review_group_id === group) : [];
});
const locked = computed(() => loading.value || saving.value || scanning.value);
const editCurrentLabel = computed(() => {
  const face = editingFace.value;
  if (!face) return "";
  if (face.childId == null) return t(face.ignored ? "已忽略" : "待确认");
  return yearly.children.find(person => person.id === face.childId)?.name ?? t("已确认");
});
const canConfirm = computed(() => {
  if (locked.value || !current.value || choice.value === undefined) return false;
  if (batching.value) return !!batchIds.value.length;
  return choice.value !== current.value.child_id || !!current.value.auto_assigned;
});

function canRefreshPending() {
  return active && scope.value === "pending" && !!queue.value &&
    !locked.value && !batching.value && !previewing.value && !editingFace.value && !error.value && !document.hidden;
}

function refreshPending() {
  if (refreshRequest || !canRefreshPending()) return;
  refreshing.value = true;
  refreshRequest = load(before.value, scope.value, true).finally(() => {
    refreshing.value = false;
    refreshRequest = undefined;
  });
}

async function load(targetBefore = before.value, targetScope = scope.value, background = false) {
  const previousQueue = queue.value;
  const previousItems = previousQueue?.items;
  const canApplyRefresh = () => canRefreshPending() && queue.value === previousQueue && queue.value?.items === previousItems;
  if (!background) {
    loading.value = true;
    error.value = "";
  }
  try {
    const params = new URLSearchParams({ scope: targetScope, limit: "12" });
    if (targetBefore != null) params.set("before", String(targetBefore));
    let data = await api<ReviewQueue>(`/faces/review?${params}`);
    const returnToFirst = targetScope === "pending" && targetBefore != null && targetBefore === before.value &&
      !data.items.length && data.pending_faces > 0;
    if (returnToFirst) {
      params.delete("before");
      data = await api<ReviewQueue>(`/faces/review?${params}`);
      targetBefore = null;
    }
    if (background && !canApplyRefresh()) return false;
    const samePage = targetBefore === before.value && targetScope === scope.value;
    const previousId = activeId.value;
    const previousIndex = activeIndex.value;
    if (samePage && targetScope === "pending") {
      const incoming = new Map(data.items.map(face => [face.id, face]));
      const selected = current.value;
      if (background && selected && data.next_cursor != null && selected.id < data.next_cursor) {
        // Newer rows can push the current face out of the window while it is still pending.
        const selectedParams = new URLSearchParams({
          scope: "pending", limit: "1", before: String(selected.id + 1), media_id: String(selected.media.id),
        });
        const { items: [updated] } = await api<ReviewQueue>(`/faces/review?${selectedParams}`);
        if (!canApplyRefresh() || activeId.value !== selected.id) return false;
        if (updated?.id === selected.id) incoming.set(updated.id, updated);
      }
      const retained: ReviewFace[] = [];
      for (const face of items.value) {
        const updated = incoming.get(face.id);
        if (updated) {
          retained.push(updated);
          incoming.delete(face.id);
        }
      }
      data.items = [...retained, ...incoming.values()];
    }
    const restoreFocus = background && workspace.value?.contains(document.activeElement);
    const priorChoices = Object.fromEntries(items.value
      .filter(face => choices.value[face.id] !== undefined && choices.value[face.id] !== face.child_id)
      .map(face => [face.id, choices.value[face.id]]));
    choices.value = samePage ? priorChoices : {};
    queue.value = data;
    scope.value = targetScope;
    before.value = targetBefore;
    if (returnToFirst) history.value = [];
    if (!samePage) activeId.value = items.value[0]?.id;
    else if (!items.value.some(face => face.id === previousId)) {
      const next = previousItems?.slice(previousIndex + 1).find(face => items.value.some(item => item.id === face.id));
      activeId.value = next?.id ?? items.value[0]?.id;
      if (background && previousId !== undefined) {
        notice.value = { text: "待确认队列已更新。" };
        if (restoreFocus) await nextTick(() => workspace.value?.focus({ preventScroll: true }));
      }
    }
    if (batching.value) {
      const available = new Set(similar.value.map(face => face.id));
      batchIds.value = batchIds.value.filter(id => available.has(id));
      if (!samePage || similar.value.length < 2) batching.value = false;
    }
    return true;
  } catch (e) {
    if (!background) error.value = (e as Error).message;
    return false;
  } finally {
    if (!background) loading.value = false;
  }
}

async function switchScope(event: Event) {
  const input = event.target as HTMLInputElement;
  if (await load(null, input.checked ? "all" : "pending")) {
    history.value = [];
    notice.value = undefined;
  } else {
    input.checked = scope.value === "all";
  }
}

async function page(step: -1 | 1) {
  const previous = before.value;
  const target = step === 1 ? queue.value?.next_cursor : history.value.at(-1);
  if (target === undefined || (step === 1 && target === null)) return;
  if (await load(target)) {
    if (step === 1) history.value.push(previous);
    else history.value.pop();
  }
}

function selectFace(id: number) {
  if (locked.value || id === activeId.value) return;
  if (batching.value && !similar.value.some(face => face.id === id)) batching.value = false;
  activeId.value = id;
  error.value = "";
}

function startBatch() {
  if (!current.value) return;
  batchPerson.value = choice.value;
  batchIds.value = [current.value.id];
  batching.value = true;
}

function choosePerson(id: number) {
  choice.value = id;
  if (!batching.value) void save();
}

function editTarget(face: ReviewFace): EditableFace {
  return { id: face.id, mediaId: face.media.id, thumbnail: face.thumbnail, childId: face.child_id, ignored: face.ignored };
}

function openFaceEdit(face: EditableFace | undefined, event?: MouseEvent) {
  if (!face || locked.value) return;
  event?.preventDefault();
  editingFace.value = face;
  editPerson.value = face.childId;
  editError.value = "";
}

function editReference(candidate: ReviewFace["candidates"][number]) {
  openFaceEdit({
    id: candidate.reference_face_id, mediaId: candidate.reference_media_id,
    thumbnail: candidate.reference_thumbnail, childId: candidate.child_id, ignored: false, reference: true,
  });
}

function updateFace(mediaId: number, id: number, childId: number | null, ignored = false) {
  return put<{ matching_queued?: boolean }>(`/faces/media/${mediaId}/confirm`, {
    assignments: [{ face_id: id, child_id: childId, ignored }],
  });
}

async function saveFaceEdit(childId: number | null) {
  const face = editingFace.value;
  if (!face || locked.value) return;
  saving.value = true;
  editError.value = "";
  try {
    if (face.childId == null && !face.ignored && childId != null) {
      await put("/faces/review/confirm-group", { child_id: childId, face_ids: [face.id] });
    } else {
      await updateFace(face.mediaId, face.id, childId);
    }
    recentFace.value = { ...face, childId, ignored: false };
    delete choices.value[face.id];
    editingFace.value = undefined;
    notice.value = { text: childId == null ? "已恢复为待确认。" : face.reference ? "已修改参考样本。" : "已修改人脸归属。" };
    await load();
  } catch (e) {
    editError.value = (e as Error).message;
  } finally {
    saving.value = false;
  }
}

async function save(action: "confirm" | "ignore" | "reopen" = "confirm") {
  const face = current.value;
  if (!face || !queue.value || locked.value || (action === "confirm" && !canConfirm.value)) return;
  const childId = action === "confirm" ? choice.value ?? null : null;
  const ids = batching.value ? [...batchIds.value] : [face.id];
  const ignored = action === "ignore";
  const wasPending = !face.child_id && !face.ignored;
  const pending = !childId && !ignored;
  saving.value = true;
  error.value = "";
  notice.value = undefined;
  let refill = false;
  try {
    const result = scope.value === "pending" && childId
      ? await put<{ matching_queued?: boolean }>("/faces/review/confirm-group", { child_id: childId, face_ids: ids })
      : await updateFace(face.media.id, face.id, childId, ignored);
    const nextFace = items.value.slice(activeIndex.value + 1).find(item => !ids.includes(item.id))
      ?? items.value.slice(0, activeIndex.value).reverse().find(item => !ids.includes(item.id));
    const savedFace = ids.length === 1 ? items.value.find(item => item.id === ids[0]) : undefined;
    recentFace.value = savedFace ? { ...editTarget(savedFace), childId, ignored } : undefined;
    queue.value.pending_faces += pending ? Number(!wasPending) : wasPending ? -ids.length : 0;
    if (scope.value === "pending") queue.value.items = items.value.filter(item => !ids.includes(item.id));
    else Object.assign(face, { child_id: childId, ignored, auto_assigned: false, candidates: [] });
    for (const id of ids) delete choices.value[id];
    batching.value = false;
    activeId.value = nextFace?.id ?? queue.value.items[0]?.id;
    const pet = yearly.children.find(profile => profile.id === childId && profile.profile_type === "pet");
    notice.value = {
      text: ignored ? "已忽略这张脸。" : pending ? "已恢复为待确认。"
        : pet ? "已将 {n} 张裁图确认为「{name}」。" : result.matching_queued ? "已确认 {n} 张人脸，后台会继续整理相关影像。" : "已确认 {n} 张人脸。",
      params: { n: ids.length, name: pet?.name ?? "" },
    };
    refill = scope.value === "pending" && (queue.value.next_cursor != null || queue.value.pending_faces > items.value.length);
    await nextTick();
    workspace.value?.focus({ preventScroll: true });
  } catch (e) {
    const failure = e as Error & { status?: number };
    if (scope.value === "pending" && !batching.value && failure.status === 409 &&
        await load() && !items.value.some(item => item.id === face.id)) {
      notice.value = { text: "待确认队列已更新。" };
      await nextTick(() => workspace.value?.focus({ preventScroll: true }));
    } else error.value = failure.message;
  } finally {
    saving.value = false;
  }
  if (refill) {
    await refreshRequest;
    refreshPending();
  }
}

async function scan() {
  scanning.value = true;
  stopScan.value = false;
  scanned.value = 0;
  error.value = "";
  notice.value = undefined;
  let failure = "";
  try {
    for (let batch = 0; batch < 4 && !stopScan.value; batch++) {
      const result = await post<{ processed: number[]; failed: { message: string }[]; remaining: number }>("/faces/analyze-next?limit=5");
      scanned.value += result.processed.length;
      if (result.failed.length) {
        failure = result.failed.map(item => item.message).join("；");
        break;
      }
      if (!result.remaining || !result.processed.length) break;
    }
    notice.value = { text: "本次已分析 {n} 份影像。", params: { n: scanned.value } };
    await load();
    if (failure) error.value = failure;
  } catch (e) {
    error.value = (e as Error).message;
  } finally {
    scanning.value = false;
  }
}

function shortcut(event: KeyboardEvent) {
  const target = event.target as HTMLElement;
  if (locked.value || previewing.value || editingFace.value || !current.value || event.isComposing ||
      event.altKey || event.ctrlKey || event.metaKey || event.shiftKey ||
      target.closest("input, select, textarea, [contenteditable]")) return;
  if (event.key === "ArrowLeft" || event.key === "ArrowRight") {
    const item = items.value[activeIndex.value + (event.key === "ArrowLeft" ? -1 : 1)];
    if (item) {
      event.preventDefault();
      selectFace(item.id);
      workspace.value?.focus({ preventScroll: true });
    }
  } else if (/^[1-3]$/.test(event.key)) {
    const candidate = current.value.candidates[Number(event.key) - 1];
    if (candidate) {
      event.preventDefault();
      choice.value = candidate.child_id;
    }
  } else if (event.key.toLowerCase() === "c" && canConfirm.value && !event.repeat) {
    event.preventDefault();
    void save();
  }
}

void load();
</script>

<template>
  <section class="face-workbench" :aria-label="t('人脸审核')">
    <header class="face-toolbar">
      <div v-if="queue" class="queue-counts">
        <span><strong>{{ queue.pending_faces }}</strong> {{ t("张脸待确认") }}</span>
        <span><strong>{{ queue.unanalysed_media }}</strong> {{ t("份影像待分析") }}</span>
      </div>
      <div class="toolbar-actions">
        <button v-if="scope === 'all' || error || (!readingQueue && !current && queue?.pending_faces)"
          type="button" class="button" :disabled="locked" @click="load()">
          <RefreshCw :size="16" aria-hidden="true" />{{ t("刷新") }}
        </button>
        <button type="button" class="button" :disabled="locked || !queue?.enabled || !queue.ready || !queue.unanalysed_media" @click="scan">
          <ScanFace :size="17" aria-hidden="true" />{{ t("分析下一批影像") }}
        </button>
      </div>
    </header>
    <p v-if="queue && (!queue.enabled || !queue.ready)" class="notice">{{ t(queue.message) }}</p>
    <div v-if="scanning" class="scan-progress">
      <span role="status">{{ t("已分析 {n} 份，正在处理下一组…", { n: scanned }) }}</span>
      <button type="button" class="button" :disabled="stopScan" @click="stopScan = true">
        {{ t(stopScan ? "当前一组完成后停止" : "停止后续分析") }}
      </button>
    </div>

    <div class="review-layout" @keydown="shortcut">
      <aside class="review-queue" :aria-label="t('人脸队列')">
        <div class="queue-heading">
          <h2>{{ t("人脸队列") }}</h2>
          <label class="queue-scope">
            <input type="checkbox" :checked="scope === 'all'" :disabled="locked" @change="switchScope" />
            {{ t("含已处理") }}
          </label>
        </div>
        <div v-if="items.length" class="queue-faces">
          <button v-for="(face, index) in items" :key="face.id" type="button" class="queue-face"
            :aria-label="t('人脸 {n}', { n: index + 1 })" :aria-current="face.id === activeId ? 'true' : undefined"
            aria-keyshortcuts="Shift+F10" :disabled="locked" @click="selectFace(face.id)"
            @contextmenu="openFaceEdit(editTarget(face), $event)" @keydown.shift.f10.prevent.stop="openFaceEdit(editTarget(face))">
            <img :src="face.thumbnail" alt="" />
            <Check v-if="face.child_id" class="queue-mark" :size="14" aria-hidden="true" />
            <span v-else-if="face.ignored" class="queue-mark" aria-hidden="true">–</span>
          </button>
        </div>
        <div v-if="history.length || queue?.next_cursor" class="queue-pages">
          <button type="button" class="button" :aria-label="t('上一页')" :disabled="locked || !history.length" @click="page(-1)"><ArrowLeft :size="17" aria-hidden="true" /></button>
          <span>{{ t("第 {n} 页", { n: history.length + 1 }) }}</span>
          <button type="button" class="button" :aria-label="t('下一页')" :disabled="locked || !queue?.next_cursor" @click="page(1)"><ArrowRight :size="17" aria-hidden="true" /></button>
        </div>
      </aside>

      <article ref="workspace" class="review-stage" tabindex="0" :aria-label="t('当前人脸')" :aria-busy="locked || readingQueue"
        :aria-describedby="current ? 'face-review-shortcuts' : undefined">
        <p v-if="readingQueue && !current" class="review-message" role="status">{{ t("正在读取待处理内容…") }}</p>
        <template v-if="current">
          <header class="stage-heading">
            <div>
              <h2>{{ t("人脸 {n}", { n: activeIndex + 1 }) }} <small>/ {{ items.length }}</small></h2>
              <p>{{ t(saving ? "正在保存…" : current.ignored ? "已忽略" : current.auto_assigned ? "自动关联" : current.child_id ? "已确认" : "待确认") }}</p>
            </div>
            <div class="item-navigation">
              <button type="button" class="button" :aria-label="t('上一张人脸')" aria-keyshortcuts="ArrowLeft" :disabled="locked || activeIndex === 0" @click="selectFace(items[activeIndex - 1].id)"><ArrowLeft :size="18" aria-hidden="true" /></button>
              <button type="button" class="button" :aria-label="t('下一张人脸')" aria-keyshortcuts="ArrowRight" :disabled="locked || activeIndex + 1 === items.length" @click="selectFace(items[activeIndex + 1].id)"><ArrowRight :size="18" aria-hidden="true" /></button>
            </div>
          </header>
          <div class="face-comparison">
            <div class="current-face">
              <img :src="current.thumbnail" :alt="t('当前人脸')" @contextmenu="openFaceEdit(editTarget(current), $event)" />
              <div class="source-details">
                <span v-if="current.media.timeline_day || current.media.taken_at_local || current.frame_seconds != null">
                  {{ localDate(current.media.timeline_day || current.media.taken_at_local || undefined) }}
                  <span v-if="current.frame_seconds != null">{{ t("视频 {seconds} 秒", { seconds: current.frame_seconds }) }}</span>
                </span>
                <button type="button" class="button source-preview" @click="previewing = current"><Image :size="16" aria-hidden="true" />{{ t("查看来源影像") }}</button>
              </div>
            </div>
            <section class="candidate-panel" :aria-label="t('候选人物')">
              <h3>{{ t(!batching && current.candidates.length ? "点候选确认人物" : "候选人物") }}</h3>
              <div v-if="current.candidates.length" :key="current.id" class="candidate-grid">
                <div v-for="(candidate, index) in current.candidates" :key="candidate.child_id" class="candidate-card"
                  @contextmenu.prevent="editReference(candidate)">
                  <button type="button" class="candidate-choice" :class="{ chosen: choice === candidate.child_id }"
                    :aria-label="t(batching ? '选择 {name}' : '确认为 {name}', { name: candidate.name })"
                    :aria-describedby="`review-similarity-${candidate.child_id}`"
                    :aria-pressed="batching ? choice === candidate.child_id : undefined"
                    :disabled="locked || (!batching && current.child_id === candidate.child_id && !current.auto_assigned)" @click="choosePerson(candidate.child_id)">
                    <img :src="candidate.reference_thumbnail" :alt="t('{name} 的参考样本', { name: candidate.name })" />
                    <span><strong>{{ candidate.name }}</strong><kbd>{{ index + 1 }}</kbd></span>
                    <small :id="`review-similarity-${candidate.child_id}`">{{ t("相似度 {score}", { score: candidate.similarity.toFixed(2) }) }}</small>
                  </button>
                  <button type="button" class="reference-edit" :aria-label="t('修改 {name} 的参考样本', { name: candidate.name })"
                    :disabled="locked" @click="editReference(candidate)">
                    <Pencil :size="14" aria-hidden="true" /><span>{{ t("修改参考样本") }}</span>
                  </button>
                </div>
              </div>
              <p v-else-if="!current.child_id && !current.ignored">{{ t("没有足够相似的已确认样本，请手动选择。") }}</p>
              <p v-else>{{ t("可以重新选择人物或宠物，也可以恢复为待确认。") }}</p>
            </section>
          </div>

          <section v-if="batching" class="batch-panel">
            <div class="batch-heading">
              <h3>{{ t("本组选中 {n} / {total} 张", { n: batchIds.length, total: similar.length }) }}</h3>
              <div>
                <button type="button" class="button" :disabled="locked" @click="batchIds = similar.map(face => face.id)">{{ t("选择本组") }}</button>
                <button type="button" class="button" :disabled="locked" @click="batching = false">{{ t("取消多选") }}</button>
              </div>
            </div>
            <div class="similar-faces">
              <div v-for="face in similar" :key="face.id" class="similar-face">
                <button type="button" class="similar-preview" :aria-label="t('查看人脸 {n} 的来源影像', { n: items.indexOf(face) + 1 })"
                  @click="previewing = face"><img :src="face.thumbnail" alt="" /></button>
                <label><input v-model="batchIds" type="checkbox" :value="face.id" :disabled="locked" />{{ t("人脸 {n}", { n: items.indexOf(face) + 1 }) }}</label>
              </div>
            </div>
          </section>

          <section :key="current.id" class="review-actions" aria-labelledby="face-people-heading">
            <h3 id="face-people-heading">{{ t(batching ? "为所选裁图选择人物或宠物" : "点头像确认人物或宠物") }}</h3>
            <div v-if="yearly.children.length" class="child-picker person-choices">
              <button v-for="person in yearly.children" :key="person.id" type="button" class="child-pill"
                :class="{ selected: choice === person.id }"
                :aria-label="t(batching ? '选择 {name}' : '确认为 {name}', { name: person.name })"
                :aria-pressed="batching ? choice === person.id : undefined"
                :disabled="locked || (!batching && current.child_id === person.id && !current.auto_assigned)"
                @click="choosePerson(person.id)">
                <ChildAvatar :child="person" aria-hidden="true" />
                <span class="person-name">{{ person.name }}</span>
                <Check v-if="choice === person.id" :size="16" aria-hidden="true" />
              </button>
            </div>
            <p v-else-if="!loading && !current.candidates.length" class="muted">{{ t("还没有人物或宠物档案。") }}</p>
            <div class="review-buttons">
              <button v-if="batching" type="button" class="button primary" aria-keyshortcuts="C" :disabled="!canConfirm" @click="save()">
                <Check :size="17" aria-hidden="true" />
                {{ t("确认所选 {n} 张", { n: batchIds.length }) }}
              </button>
              <template v-else>
                <button v-if="similar.length > 1" type="button" class="button" :disabled="locked" @click="startBatch">
                  <Layers :size="16" aria-hidden="true" />{{ t("核对 {n} 张相似人脸", { n: similar.length }) }}
                </button>
                <button v-if="current.child_id || current.ignored" type="button" class="button" :disabled="locked" @click="save('reopen')">{{ t("恢复为待确认") }}</button>
                <button v-if="!current.ignored" type="button" class="button" :disabled="locked" @click="save('ignore')">{{ t("忽略这张脸") }}</button>
              </template>
            </div>
          </section>
          <p id="face-review-shortcuts" class="shortcuts">
            <span><kbd>←</kbd> <kbd>→</kbd> {{ t("切换人脸") }}</span>
            <span><kbd>1–3</kbd> {{ t("选择候选") }}</span>
            <span><kbd>C</kbd> {{ t("确认选择") }}</span>
          </p>
        </template>
        <div v-else-if="!readingQueue && !error" class="review-empty">
          <ScanFace :size="30" aria-hidden="true" />
          <h2>{{ t(scope === 'all' ? "没有可查看的人脸" : queue?.pending_faces ? "待确认队列暂未加载" : "本页没有待确认人脸") }}</h2>
          <p>{{ t(scope === 'pending' ? "有新的待确认人脸时会自动加入。" : "可以分析下一批影像，或查看其他页。") }}</p>
        </div>
        <p v-if="error" role="alert" class="notice">{{ error }}</p>
        <div v-show="notice || recentFace" class="review-feedback">
          <p class="review-notice" role="status" @contextmenu="openFaceEdit(recentFace, $event)">{{ notice ? t(notice.text, notice.params) : "" }}</p>
          <button v-if="recentFace" type="button" class="button" :disabled="locked" @click="openFaceEdit(recentFace)"
            @contextmenu="openFaceEdit(recentFace, $event)">
            <Pencil :size="15" aria-hidden="true" />{{ t("修改刚处理的人脸") }}
          </button>
        </div>
      </article>
    </div>
    <MotionDialog :model-value="!!previewing" :title="t('识别来源')" width="900px" destroy-on-close
      @update:model-value="(value: boolean) => { if (!value) previewing = undefined }">
      <MediaViewer v-if="previewing" :key="previewing.id" :media="previewing.media" :initial-seconds="previewing.frame_seconds ?? undefined" />
    </MotionDialog>
    <MotionDialog :model-value="!!editingFace" :title="t(editingFace?.reference ? '修改参考样本' : '修改人脸归属')" width="480px" destroy-on-close
      :close-on-click-modal="false" :close-on-press-escape="!saving" :show-close="!saving"
      @update:model-value="(value: boolean) => { if (!value) editingFace = undefined }">
      <div v-if="editingFace" class="face-edit" :aria-busy="saving">
        <div class="face-edit-preview">
          <img :src="editingFace.thumbnail" :alt="t('待修改的人脸')" />
          <div><p>{{ t("当前归属") }}</p><strong>{{ editCurrentLabel }}</strong></div>
        </div>
        <div v-if="yearly.children.length" class="child-picker person-choices" role="group" :aria-label="t('选择人物或宠物')">
          <button v-for="person in yearly.children" :key="person.id" type="button" class="child-pill"
            :class="{ selected: editPerson === person.id }" :aria-label="t('选择 {name}', { name: person.name })" :aria-pressed="editPerson === person.id"
            :disabled="saving" @click="editPerson = person.id; editError = ''">
            <ChildAvatar :child="person" aria-hidden="true" />
            <span class="person-name">{{ person.name }}</span>
            <Check v-if="editPerson === person.id" :size="16" aria-hidden="true" />
          </button>
        </div>
        <p v-else class="muted">{{ t("还没有人物或宠物档案。") }}</p>
        <p v-if="editError" class="notice" role="alert">{{ editError }}</p>
      </div>
      <template #footer>
        <div v-if="editingFace" class="face-edit-actions">
          <button v-if="editingFace.childId != null || editingFace.ignored" type="button" class="button" :disabled="saving"
            @click="saveFaceEdit(null)">{{ t("恢复为待确认") }}</button>
          <button type="button" class="button" :disabled="saving" @click="editingFace = undefined">{{ t("取消") }}</button>
          <button type="button" class="button primary" :disabled="saving || editPerson == null || editPerson === editingFace.childId"
            @click="saveFaceEdit(editPerson)">{{ t(saving ? "正在保存…" : "保存修改") }}</button>
        </div>
      </template>
    </MotionDialog>
  </section>
</template>

<style scoped>
.face-workbench { display: grid; gap: 16px; }
.face-toolbar, .toolbar-actions, .queue-counts, .queue-heading, .queue-pages, .stage-heading,
.item-navigation, .batch-heading, .batch-heading > div, .review-buttons, .review-feedback, .face-edit-actions, .scan-progress, .shortcuts {
  display: flex; align-items: center; gap: 8px; flex-wrap: wrap;
}
.face-toolbar { justify-content: space-between; gap: 12px; }
.queue-counts { gap: 18px; color: var(--muted); font-size: 13px; font-variant-numeric: tabular-nums; }
.queue-counts strong { color: var(--text); font-size: 24px; margin-inline-end: 3px; }
.face-workbench .button, .face-edit-actions .button { min-height: 44px; }
.review-layout { display: grid; grid-template-columns: clamp(215px, 25%, 300px) minmax(0, 1fr); background: var(--surface); border: 1px solid var(--line); border-radius: 16px; }
.review-queue { padding: 16px; border-inline-end: 1px solid var(--line); }
.queue-heading, .stage-heading, .queue-pages, .batch-heading { justify-content: space-between; }
.queue-heading h2, .stage-heading h2, .candidate-panel h3, .batch-heading h3, .review-empty h2 { margin: 0; font-weight: var(--weight-heading); }
.queue-heading h2, .candidate-panel h3, .batch-heading h3 { font-size: 14px; }
.queue-scope { display: inline-flex; flex-direction: row; align-items: center; gap: 5px; min-height: 44px; margin: 0; color: var(--muted); font-size: 13px; cursor: pointer; }
.queue-scope input, .similar-face input { width: 16px; height: 16px; accent-color: var(--sage); }
.queue-faces { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 6px; }
.queue-face, .similar-preview { position: relative; display: grid; width: 100%; aspect-ratio: 1; min-height: 44px; padding: 2px; border: 1px solid var(--line); border-radius: 8px; background: var(--surface-soft); cursor: pointer; }
.queue-face[aria-current] { border: 2px solid var(--sage); box-shadow: inset 0 0 0 1px var(--sage-light); }
.queue-face img, .similar-preview img { position: absolute; inset: 3px; height: calc(100% - 6px); width: calc(100% - 6px); object-fit: cover; border-radius: 5px; }
.queue-mark { position: absolute; bottom: 1px; right: 1px; min-width: 17px; min-height: 17px; padding: 2px; color: var(--text); background: var(--surface); border-radius: 6px; text-align: center; }
.queue-pages { margin-top: 14px; font-size: 13px; color: var(--muted); }
.queue-pages .button, .item-navigation .button { width: 44px; padding: 0; }
.review-stage { display: grid; align-content: start; gap: 16px; padding: clamp(14px, 2.2vw, 26px); min-width: 0; border-radius: 0 16px 16px 0; }
.review-stage:focus-visible { outline: 2px solid var(--sage); outline-offset: -2px; }
.stage-heading h2 { font-size: 21px; font-variant-numeric: tabular-nums; }
.stage-heading small, .stage-heading p { color: var(--muted); font-size: 13px; margin: 3px 0 0; }
.face-comparison { display: grid; grid-template-columns: minmax(126px, .65fr) minmax(0, 1.6fr); align-items: start; gap: 16px; }
.current-face { display: grid; gap: 8px; }
.current-face > img { display: block; width: 100%; max-height: 220px; aspect-ratio: 1; object-fit: contain; background: var(--surface-soft); border-radius: 12px; }
.source-details { display: grid; justify-items: start; gap: 6px; color: var(--muted); font-size: 12px; }
.source-details > span { display: flex; flex-wrap: wrap; gap: 6px; }
.source-preview { max-width: 100%; padding-inline: 9px; text-align: start; }
.source-preview svg { flex-shrink: 0; }
.candidate-panel { display: grid; gap: 8px; min-width: 0; }
.candidate-panel p { margin: 0; color: var(--muted); line-height: 1.55; }
.candidate-grid { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 8px; }
.candidate-card { display: grid; grid-template-rows: 1fr auto; min-width: 0; border: 1px solid var(--line); border-radius: 10px; background: var(--surface-soft); }
.candidate-choice { display: grid; align-content: start; min-width: 0; gap: 5px; padding: 5px; text-align: start; color: var(--text); border: 0; border-radius: 9px 9px 0 0; background: transparent; cursor: pointer; }
.candidate-choice.chosen { box-shadow: inset 0 0 0 1px var(--sage); background: var(--sage-light); }
.candidate-choice img { width: 100%; min-width: 0; max-height: 158px; aspect-ratio: 1; object-fit: cover; border-radius: 6px; }
.candidate-choice > span { display: flex; align-items: baseline; justify-content: space-between; gap: 3px; overflow-wrap: anywhere; }
.candidate-choice strong { min-width: 0; font-size: 13px; }
.candidate-choice small { color: var(--muted); font-size: 12px; font-variant-numeric: tabular-nums; }
.reference-edit { display: flex; align-items: center; gap: 5px; min-width: 0; min-height: 44px; padding: 5px 7px; text-align: start; color: var(--muted); font-size: 12px; background: transparent; border: 0; border-top: 1px solid var(--line); border-radius: 0 0 9px 9px; }
.reference-edit span { min-width: 0; overflow-wrap: anywhere; }
.reference-edit:hover:not(:disabled) { background: var(--sage-light); color: var(--sage); }
.batch-panel { border-top: 1px solid var(--line); padding-top: 12px; }
.similar-faces { display: grid; grid-template-columns: repeat(auto-fill, minmax(64px, 1fr)); gap: 8px; margin-top: 10px; }
.similar-face { max-width: 96px; min-width: 0; }
.similar-face:has(input:checked) .similar-preview { border-color: var(--sage); box-shadow: inset 0 0 0 1px var(--sage); }
.similar-face label { display: flex; flex-direction: row; align-items: center; justify-content: center; gap: 4px; min-height: 44px; margin: 0; font-size: 12px; cursor: pointer; }
.similar-face input { margin: 0; flex-shrink: 0; }
.review-actions { display: grid; gap: 10px; padding-top: 12px; border-top: 1px solid var(--line); }
.review-actions h3 { margin: 0; font-size: 14px; font-weight: var(--weight-heading); }
.person-choices .child-pill { min-height: 44px; max-width: 100%; text-align: start; }
.person-choices .child-pill:hover:not(:disabled) { background: var(--sage-light); border-color: var(--sage); }
.person-name { white-space: normal; overflow-wrap: anywhere; }
.person-choices :deep(.child-avatar), .person-choices svg { flex-shrink: 0; }
.shortcuts { margin: 0; gap: 12px; font-size: 12px; color: var(--muted); }
kbd { border: 1px solid var(--line); border-radius: 4px; padding: 0 3px; font-size: 11px; color: var(--muted); background: var(--surface); white-space: nowrap; }
.review-notice, .review-message, .face-workbench .notice { margin: 0; }
.review-notice, .review-message { color: var(--sage); }
.review-notice:empty { display: none; }
.face-edit { display: grid; gap: 14px; }
.face-edit-preview { display: flex; align-items: center; gap: 12px; }
.face-edit-preview img { width: 72px; height: 72px; object-fit: contain; background: var(--surface-soft); border-radius: 8px; }
.face-edit p { margin: 0; }
.face-edit-preview p { color: var(--muted); font-size: 12px; }
.face-edit-preview strong { overflow-wrap: anywhere; }
.face-edit-actions { justify-content: flex-end; }
.face-edit-actions .button { white-space: normal; }
.review-empty { display: grid; justify-items: center; align-content: center; gap: 10px; min-height: 230px; text-align: center; color: var(--muted); }
.review-empty h2 { color: var(--text); font-size: 18px; }
.review-empty p { margin: 0; }
@media (max-width: 980px) {
  .review-layout { grid-template-columns: 1fr; }
  .review-queue { border-inline-end: 0; border-bottom: 1px solid var(--line); padding: 12px; }
  .queue-faces { grid-template-columns: repeat(6, minmax(0, 56px)); }
  .review-stage { border-radius: 0 0 16px 16px; }
}
@media (max-width: 560px) {
  .face-comparison { grid-template-columns: minmax(0, 1fr); gap: 12px; }
  .current-face { grid-template-columns: minmax(0, 120px) minmax(0, 1fr); align-items: center; }
  .review-buttons .button { flex: 1 1 auto; }
  .shortcuts { display: none; }
}
</style>
