<script setup lang="ts">
import { ref, onMounted } from "vue";
import { t } from "../lib/i18n";
import { api, post, put } from "../lib/api";
import { useYearly } from "../stores/yearly";
import { useFamily } from "../stores/family";
const props = defineProps<{ id: number }>();
const family = useFamily(), yearly = useYearly();
const path = "/family/media/" + props.id + "/notes";
const key = family.scope + ":note:" + props.id;
const notes = ref<any[]>([]), cursor = ref<number | null>(null);
const draft = ref(localStorage.getItem(key) || ""), editing = ref<number | null>(null);
const busy = ref(false), error = ref("");
function reset() { draft.value = localStorage.getItem(key) || ""; editing.value = null; }
function backup() { if (editing.value === null) localStorage.setItem(key, draft.value); }
async function load(more = false) {
  busy.value = true; error.value = "";
  try {
    const page = await api(path + (more ? "?before=" + cursor.value : ""));
    notes.value = (more ? notes.value : []).concat(page.items);
    cursor.value = page.next_cursor;
  } catch (e) { error.value = (e as Error).message; } finally { busy.value = false; }
}
async function save() {
  if (!draft.value.trim() || busy.value) return;
  busy.value = true;
  try {
    if (editing.value) await put(path + "/" + editing.value, { text: draft.value });
    else {
      await post(path, { text: draft.value });
      localStorage.removeItem(key);
    }
    reset();
    await load();
  } catch (e) { error.value = (e as Error).message; } finally { busy.value = false; }
}
onMounted(() => load());
</script>
<template>
  <section class="family-notes">
    <p class="muted">{{ t("能查看影像的家人可见，公开分享不包含补记。") }}</p>
    <form v-if="yearly.canEdit" @submit.prevent="save">
      <textarea v-model="draft" :aria-label="t('家人补记')" :disabled="busy" @input="backup" maxlength="500" rows="3" :placeholder="t('还记得当时发生了什么？')" />
      <small>{{ t("新补记草稿保留在本机。") }}</small>
      <div>
        <button class="button primary" :disabled="busy || !draft.trim()">{{ t(editing ? "保存修改" : "写下补记") }}</button>
        <button v-if="editing" class="button" type="button" @click="reset">{{ t("取消") }}</button>
      </div>
    </form>
    <p v-if="error" role="alert">{{ error }} <button class="text-button" @click="load()">{{ t("重试") }}</button></p>
    <p v-if="!busy && !error && !notes.length">{{ t("暂时没有补记") }}</p>
    <article v-for="note in notes" :key="note.id">
      <strong>{{ note.author }}</strong> · {{ note.created_at.slice(0,10) }}
      <button v-if="yearly.canEdit && note.can_edit" :disabled="busy || !!editing" class="text-button" @click="editing = note.id; draft = note.text">{{ t("修改") }}</button>
      <p>{{ note.text }}</p>
    </article>
    <button v-if="cursor" class="text-button" :disabled="busy" @click="load(true)">{{ t("更早的补记") }}</button>
  </section>
</template>
<style scoped>
.family-notes textarea { width:100%; }
.family-notes article { margin-top:14px; border-top:1px solid var(--line); padding-top:12px; }
.family-notes p { white-space:pre-wrap; overflow-wrap:anywhere; }
.family-notes small { display:block; margin:5px 0 10px; color:var(--muted); }
</style>
