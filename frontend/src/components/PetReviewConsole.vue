<script setup lang="ts">
import { computed, onBeforeUnmount, ref } from "vue";
import { Image, PawPrint, RefreshCw } from "lucide-vue-next";
import { api, post, put, localDate } from "../lib/api";
import { t } from "../lib/i18n";
import { useYearly } from "../stores/yearly";
import ChildAvatar from "./ChildAvatar.vue";
import type { ReviewFace, ReviewMedia } from "../lib/memory-review";

type Dog = {
  index: number;
  child_id: number | null;
  ignored: boolean;
  thumbnail: string;
  appearance: string;
  frame_seconds: number | null;
  candidates: ReviewFace["candidates"];
};
type Group = { media: ReviewMedia; dogs: Dog[] };
type Queue = { items: Group[]; pending_pets: number; unanalysed_media: number; next_cursor: number | null };
const emit = defineEmits<{ choose: [media: ReviewMedia, seconds?: number] }>();
const yearly = useYearly();
const queue = ref<Queue>();
const all = ref(false), before = ref<number | null>(null), history = ref<(number | null)[]>([]);
const loading = ref(false), saving = ref(false), scanning = ref(false), stopping = ref(false);
const scanned = ref<number>();
const error = ref(""), notice = ref("");
const locked = computed(() => loading.value || saving.value || scanning.value);
const profiles = computed(() => yearly.children.filter(p => p.profile_type === "pet" && p.species === "狗"));
const groups = computed(() => (queue.value?.items ?? []).map(group => ({
  media: group.media, dogs: all.value ? group.dogs : group.dogs.filter(dog => !dog.child_id && !dog.ignored),
})).filter(group => group.dogs.length));

onBeforeUnmount(() => { stopping.value = true; });

async function load(target = before.value, showAll = all.value) {
  loading.value = true;
  error.value = "";
  try {
    const params = new URLSearchParams({ scope: showAll ? "all" : "pending" });
    if (target !== null) params.set("before", String(target));
    queue.value = await api<Queue>(`/pets/review?${params}`);
    before.value = target;
    all.value = showAll;
    return true;
  } catch (e) {
    error.value = (e as Error).message;
    return false;
  } finally {
    loading.value = false;
  }
}

async function switchScope(event?: Event) {
  const input = event?.target as HTMLInputElement | undefined;
  if (await load(null, input?.checked ?? true)) history.value = [];
  else if (input) input.checked = all.value;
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

async function confirm(group: Group, dog: Dog, childId: number | null, ignored = false) {
  if (locked.value) return;
  saving.value = true;
  error.value = "";
  notice.value = "";
  scanned.value = undefined;
  try {
    await put(`/pets/media/${group.media.id}/confirm`, { index: dog.index, child_id: childId, ignored });
    notice.value = ignored ? "已忽略这条宠物记录。" : childId === null ? "已恢复为待确认。" : "宠物确认已保存，后续候选会参考这些样本。";
    if (await load() && !groups.value.length && history.value.length && await load(null)) history.value = [];
  } catch (e) {
    error.value = (e as Error).message;
  } finally {
    saving.value = false;
  }
}

async function scan() {
  scanning.value = true;
  stopping.value = false;
  error.value = "";
  notice.value = "";
  scanned.value = 0;
  try {
    for (let n = 0; n < 5 && !stopping.value; n++) {
      const result = await post<{ processed: number[] }>("/pets/analyze-next");
      scanned.value += result.processed.length;
      if (!result.processed.length) break;
    }
    if (!stopping.value || scanned.value > 0) await load();
  } catch (e) {
    error.value = (e as Error).message;
  } finally {
    scanning.value = false;
  }
}

void load();
</script>

<template>
  <section class="pet-console" :aria-label="t('宠物审核')">
    <header class="pet-toolbar">
      <div class="pet-counts" v-if="queue">
        <strong>{{ t("{n} 条宠物待确认", { n: queue.pending_pets }) }}</strong>
        <span>{{ t("{n} 份含狗线索的影像待分析", { n: queue.unanalysed_media }) }}</span>
      </div>
      <div class="pet-tools">
        <label class="pet-scope"><input type="checkbox" :checked="all" :disabled="locked" @change="switchScope" />{{ t("含已处理") }}</label>
        <button type="button" class="button" :disabled="locked" @click="load()"><RefreshCw :size="16" aria-hidden="true" />{{ t("刷新") }}</button>
        <button type="button" class="button" :disabled="locked || !queue?.unanalysed_media" @click="scan"><PawPrint :size="16" aria-hidden="true" />{{ t("分析狗狗影像") }}</button>
      </div>
    </header>

    <div v-if="scanning" class="pet-tools">
      <span role="status">{{ t("已分析 {n} 份，正在处理下一组…", { n: scanned ?? 0 }) }}</span>
      <button type="button" class="button" :disabled="stopping" @click="stopping = true">{{ t(stopping ? "本份完成后停止" : "停止后续分析") }}</button>
    </div>
    <p v-else-if="loading" role="status">{{ t("正在读取待处理内容…") }}</p>
    <p v-else-if="saving" role="status">{{ t("正在保存…") }}</p>
    <p v-if="error" role="alert" class="notice">{{ error }}</p>
    <p v-if="notice || (!scanning && scanned !== undefined)" role="status">{{ notice ? t(notice) : t("本次已分析 {n} 份影像。", { n: scanned ?? 0 }) }}</p>

    <section v-for="group in groups" :key="group.media.id" class="pet-group">
      <header>
        <h2>{{ group.media.title || localDate(group.media.timeline_day || group.media.taken_at_local || undefined) }}</h2>
      </header>
      <article v-for="dog in group.dogs" :key="dog.index" class="pet-card">
        <div class="pet-source">
          <img class="pet-crop" :src="dog.thumbnail" :alt="t('检测到的狗狗')" />
          <button type="button" class="button pet-preview" @click="emit('choose', group.media, dog.frame_seconds ?? undefined)">
            <Image :size="16" aria-hidden="true" />{{ t("查看来源影像") }}
          </button>
        </div>
        <div class="pet-fields">
          <div>
            <strong>{{ t(dog.ignored ? "已忽略" : dog.child_id ? "已确认宠物" : "这只狗是谁？") }}</strong>
            <small v-if="dog.frame_seconds != null">{{ t("视频 {seconds} 秒", { seconds: dog.frame_seconds }) }}</small>
            <p v-if="dog.appearance">{{ dog.appearance }}</p>
          </div>
          <div v-if="dog.candidates.length" class="pet-candidates">
            <button v-for="candidate in dog.candidates" :key="candidate.child_id" type="button" class="pet-candidate"
              :disabled="locked" @click="confirm(group, dog, candidate.child_id)">
              <img :src="candidate.reference_thumbnail" alt="" />
              <span>{{ t("确认为 {name}", { name: candidate.name }) }}
                <small>{{ t("外观描述相似度 {score}，供人工判断", { score: candidate.similarity.toFixed(2) }) }}</small>
              </span>
            </button>
          </div>
          <div v-if="profiles.length" class="child-picker pet-profiles">
            <button v-for="profile in profiles" :key="profile.id" type="button" class="child-pill"
              :class="{ selected: dog.child_id === profile.id }" :disabled="locked || dog.child_id === profile.id"
              :aria-label="t('确认为 {name}', { name: profile.name })" @click="confirm(group, dog, profile.id)">
              <ChildAvatar :child="profile" aria-hidden="true" /><span class="pet-name">{{ profile.name }}</span>
            </button>
          </div>
          <p v-else-if="!dog.candidates.length" class="muted">{{ t("还没有狗狗档案。") }}</p>
          <div class="pet-tools">
            <button v-if="dog.child_id || dog.ignored" type="button" class="button" :disabled="locked" @click="confirm(group, dog, null)">{{ t("恢复为待确认") }}</button>
            <button v-if="!dog.ignored" type="button" class="button" :disabled="locked" @click="confirm(group, dog, null, true)">{{ t("忽略") }}</button>
          </div>
        </div>
      </article>
    </section>
    <div v-if="queue && !groups.length && !locked && !error" class="pet-empty">
      <p>{{ t(all ? "没有可查看的宠物识别记录。" : "当前没有待确认的狗狗。") }}</p>
      <button v-if="!all" type="button" class="button" @click="switchScope()">{{ t("查看已处理") }}</button>
    </div>

    <footer v-if="history.length || queue?.next_cursor" class="pet-tools">
      <button type="button" class="button" :disabled="locked || !history.length" @click="page(-1)">{{ t("上一页") }}</button>
      <span>{{ t("第 {n} 页", { n: history.length + 1 }) }}</span>
      <button type="button" class="button" :disabled="locked || !queue?.next_cursor" @click="page(1)">{{ t("下一页") }}</button>
    </footer>
  </section>
</template>

<style scoped>
.pet-console { display: grid; gap: 16px; min-width: 0; }
.pet-toolbar, .pet-tools, .pet-counts { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; }
.pet-toolbar { justify-content: space-between; gap: 12px; }
.pet-counts { gap: 12px; color: var(--muted); font-size: 13px; font-variant-numeric: tabular-nums; }
.pet-counts strong { color: var(--text); font-size: 15px; }
.pet-console .button, .pet-profiles .child-pill { min-height: 44px; }
.pet-scope { display: flex; flex-direction: row; align-items: center; margin: 0; min-height: 44px; gap: 5px; cursor: pointer; }
.pet-scope input { width: 16px; height: 16px; accent-color: var(--sage); }
.pet-console p { margin: 0; line-height: 1.55; }
.pet-group { padding: 16px; background: var(--surface); border: 1px solid var(--line); border-radius: 14px; min-width: 0; }
.pet-group h2 { margin: 0; font-size: 15px; overflow-wrap: anywhere; }
.pet-card { display: grid; grid-template-columns: minmax(120px, 150px) minmax(0, 1fr); gap: 16px; padding-top: 14px; }
.pet-card + .pet-card { margin-top: 14px; border-top: 1px solid var(--line); }
.pet-source, .pet-fields { display: grid; align-content: start; justify-items: start; gap: 10px; min-width: 0; }
.pet-crop { width: 100%; aspect-ratio: 1; border-radius: 10px; object-fit: contain; background: var(--surface-soft); }
.pet-preview { max-width: 100%; padding-inline: 9px; white-space: normal; }
.pet-preview svg, .pet-profiles :deep(.child-avatar) { flex-shrink: 0; }
.pet-fields small { display: block; color: var(--muted); }
.pet-fields p { margin-top: 4px; overflow-wrap: anywhere; }
.pet-candidates { display: flex; flex-wrap: wrap; gap: 8px; min-width: 0; }
.pet-candidate { display: flex; align-items: center; gap: 9px; max-width: 100%; text-align: start; background: var(--surface-soft); color: var(--text); padding: 6px 10px 6px 6px; border: 1px solid var(--line); border-radius: 8px; overflow-wrap: anywhere; }
.pet-candidate:hover:not(:disabled), .pet-profiles .child-pill:hover:not(:disabled) { background: var(--sage-light); border-color: var(--sage); }
.pet-candidate img { width: 44px; height: 44px; flex-shrink: 0; border-radius: 5px; object-fit: cover; }
.pet-candidate small { margin-top: 2px; }
.pet-profiles .child-pill { max-width: 100%; text-align: start; }
.pet-name { white-space: normal; overflow-wrap: anywhere; }
.pet-empty { display: flex; flex-wrap: wrap; align-items: center; gap: 12px; padding: 20px 16px; color: var(--muted); border-block: 1px solid var(--line); }
@media (max-width: 560px) {
  .pet-card { grid-template-columns: minmax(0, 1fr); gap: 12px; }
  .pet-source { grid-template-columns: 92px minmax(0, 1fr); align-items: center; }
}
</style>
