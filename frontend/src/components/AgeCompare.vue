<script setup lang="ts">
import { computed, ref, watch } from "vue";
import { api } from "../lib/api";
import { t, ageLabel } from "../lib/i18n";
import { useRoute } from "vue-router";
import { useYearly } from "../stores/yearly";
import MediaDetail from "./MediaDetail.vue";
import MediaCard from "./MediaCard.vue";

const yearly = useYearly(), route = useRoute();
const people = computed(() => yearly.children.filter(c => c.status === "active" && c.birthday && c.growth_enabled &&
  (c.profile_type === "child" || (c.profile_type === "person" && c.relationship === "孩子"))));
const primary = ref(0), second = ref(0), unit = ref("year"), age = ref(2);
const detail = ref<number | null>(null), group = ref<any[]>([]);
const first = computed(() => primary.value || people.value.find(p => p.id === Number(route.query.child))?.id || people.value[0]?.id || 0);
const ids = computed(() => [...new Set([first.value, second.value].filter(Boolean))]);
interface Page { items: any[]; next_cursor?: string; total?: number; busy?: boolean; error?: string }
const columns = ref<Record<number, Page>>({});
let generation = 0;
async function load(id: number) {
  const page = columns.value[id], current = generation;
  if (!page || page.busy) return;
  page.busy = true;
  page.error = "";
  try {
    const params = new URLSearchParams({
      date_basis: "capture", child_id: String(id), order: "asc", age_span: unit.value,
      age_months: String(age.value * (unit.value === "year" ? 12 : 1)),
    });
    if (page.next_cursor) params.set("cursor", page.next_cursor);
    const response = await api("/timeline?" + params, { cache: "no-store" });
    if (generation !== current) return;
    page.items.push(...response.items);
    page.total = response.total;
    page.next_cursor = response.next_cursor;
  } catch (e) { page.error = (e as Error).message; } finally { page.busy = false; }
}
function refresh() {
  generation++;
  columns.value = Object.fromEntries(ids.value.map(id => [id, { items: [] }]));
  ids.value.forEach(load);
}
watch(first, value => { if (value === second.value) second.value = 0; });
watch([ids, unit, age], refresh, { immediate: true });
function caption(row: any, id: number) {
  return ageLabel(row.children?.find((child: any) => child.id === id)?.age);
}
</script>
<template>
  <p v-if="!people.length" class="muted">{{ t("请先为孩子填写生日并开启成长记录。") }}</p>
  <template v-else>
    <div class="family-actions">
      <select v-model="primary" :aria-label="t('孩子')">
        <option v-for="person in people" :key="person.id" :value="person.id === people[0].id ? 0 : person.id">{{ person.nickname || person.name }}</option>
      </select>
      <select v-model="second" :aria-label="t('同龄对比')">
        <option :value="0">{{ t("添加对比") }}</option>
        <option v-for="person in people.filter(p => p.id !== first)" :key="person.id" :value="person.id">{{ person.nickname || person.name }}</option>
      </select>
      <select v-model="age" :aria-label="t('年龄')">
        <option v-for="i in (unit === 'year' ? 121 : 241)" :key="i" :value="i-1">{{ i-1 }}</option>
      </select>
      <select v-model="unit" :aria-label="t('年龄单位')" @change="age = unit === 'year' ? Math.floor(age / 12) : Math.min(240, age * 12)">
        <option value="year">{{ t("岁") }}</option><option value="month">{{ t("个月") }}</option>
      </select>
    </div>
    <p class="muted">{{ t("按各自生日和拍摄日期计算，不含拍摄时间未知的影像。") }}</p>
    <div class="age-columns">
      <section v-for="id in ids" :key="id">
        <h3>{{ people.find(c => c.id === id)?.name }} · {{ columns[id].total ?? "…" }}</h3>
        <div class="age-grid">
          <div v-for="row in columns[id].items" :key="row.id">
            <MediaCard :hide-lock="!yearly.canEdit" :media="row" @open="group = columns[id].items; detail = row.id" />
            <small>{{ row.taken_at_local?.slice(0,10) }} · {{ caption(row,id) }}</small>
          </div>
        </div>
        <p v-if="columns[id].error" role="alert">{{ columns[id].error }}</p>
        <p v-if="columns[id].busy">{{ t("正在加载…") }}</p>
        <button v-else-if="columns[id].next_cursor || columns[id].error" class="button" @click="load(id)">{{ t(columns[id].error ? "重试" : "加载更多") }}</button>
      </section>
    </div>
    <MediaDetail :id="detail" :collection="group" @close="detail = null" @move="detail = $event.id" @saved="detail = null; refresh()" />
  </template>
</template>
<style scoped>
.age-columns { display:flex; gap:16px; }
.age-columns > section { flex:1; min-width:0; }
.age-grid { display:grid; grid-template-columns:repeat(auto-fill, minmax(min(195px, 100%),1fr)); gap:16px 10px; margin-bottom:16px; }
.age-grid .media-card { width:100%; }
.age-grid small { color:var(--muted); }
</style>
