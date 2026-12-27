<script setup lang="ts">
import MotionDialog from "./MotionDialog.vue";
import { computed, ref, watch, nextTick } from "vue";
import { ElMessage } from "element-plus";
import { Link, X } from "lucide-vue-next";
import { api, post, del, notify, sitePath } from "../lib/api";
import MediaCard from "./MediaCard.vue";
import { t, locale, ageLabel } from "../lib/i18n";
import DateField from "./DateField.vue";
const props = defineProps<{
  open: boolean; initialDate?: string; initialEnd?: string; initialProfiles?: number[]; omitted?: string[];
}>();
const missingProfiles = ref(false), confirmedScope = ref(false);
const scopeWarning = computed(() => missingProfiles.value || !!props.omitted?.length);
const emit = defineEmits(["close"]);
const profiles = ref<{ id: number; name: string; nickname: string; profile_type: string; relationship?: string }[]>([]);
const profileIDs = ref<number[]>([]);
const allProfiles = ref(false);
const profilesLoaded = ref(false);
const loadError = ref("");
let loadGeneration = 0;
const startMode = ref("earliest"),
  earliest = ref("");
function dateString(date: Date) {
  return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, "0")}-${String(date.getDate()).padStart(2, "0")}`;
}
function chooseStart() {
  if (startMode.value === "custom") return;
  if (startMode.value === "earliest") {
    start.value = earliest.value;
    return;
  }
  const today = new Date();
  const months = startMode.value === "year" ? 12 : 6;
  const date = new Date(today.getFullYear(), today.getMonth() - months, 1);
  date.setDate(
    Math.min(
      today.getDate(),
      new Date(date.getFullYear(), date.getMonth() + 1, 0).getDate(),
    ),
  );
  start.value = dateString(date);
}
const start = ref(""),
  end = ref(""),
  hours = ref(24);
const busy = ref(false),
  history = ref<any[]>([]),
  link = ref(""),
  activeLinkID = ref<number>(),
  creatingError = ref("");
function showLink(id: number, token: string) {
  link.value = location.origin + sitePath(`/share/${token}`);
  activeLinkID.value = id;
}
function scopeLabel(item: { scope: string; batch_name?: string; selected_count?: number; start_date: string; end_date: string }) {
  if (item.scope === "batch") return `${t("批次分享")} · ${item.batch_name}`;
  if (item.scope === "selection") return `${t("指定影像分享")} · ${item.selected_count}`;
  return `${item.start_date} — ${item.end_date}`;
}
const preview = ref<GuestPage>(), copyID = ref<number>();
const valid = computed(
  () =>
    profilesLoaded.value &&
    (!scopeWarning.value || confirmedScope.value) &&
    (allProfiles.value || profileIDs.value.length > 0) &&
    start.value &&
    end.value &&
    start.value <= end.value &&
    Number.isInteger(hours.value) &&
    hours.value >= 1 &&
    hours.value <= 168,
);
watch(
  () => props.open,
  (open) => {
    if (!open) {
      loadGeneration++;
      preview.value = undefined;
      link.value = "";
      activeLinkID.value = undefined;
      return;
    }
    creatingError.value = "";
    startMode.value = props.initialDate ? "custom" : "earliest";
    earliest.value = "";
    start.value = props.initialDate || "";
    end.value = props.initialEnd || props.initialDate || dateString(new Date());
    void load();
  },
  { immediate: true },
);
async function load() {
  const generation = ++loadGeneration;
  profilesLoaded.value = false;
  confirmedScope.value = missingProfiles.value = false;
  loadError.value = "";
  try {
    const [links, bounds, people] = await Promise.all([
      api("/shares"),
      api("/shares/bounds"),
      api<typeof profiles.value>("/children", { cache: "no-store" }),
    ]);
    if (generation !== loadGeneration) return;
    profiles.value = people;
    const requested = props.initialProfiles || [];
    profileIDs.value = people.filter(profile => requested.length
      ? requested.includes(profile.id)
      : profile.profile_type === "child" || (profile.profile_type === "person" && profile.relationship === "孩子"),
    ).map(profile => profile.id);
    missingProfiles.value = requested.some(id => !profileIDs.value.includes(id));
    allProfiles.value = !requested.length && !profileIDs.value.length;
    profilesLoaded.value = true;
    history.value = links;
    earliest.value = bounds.earliest || "";
    chooseStart();
  } catch (e) {
    if (generation === loadGeneration) loadError.value = e instanceof Error ? e.message : t("操作失败");
  }
}
interface GuestPage {
  media_count: number; event_count: number; dynamic: boolean; revision: string;
  items: Array<{ kind: string; id: number; title: string; day: string; content?: string;
    thumbnail_file_id?: number; media_type?: string; child_ages?: { name: string; age: string }[] }>;
  next_offset: number | null;
}
const previewHeading = ref<HTMLElement>(), startPreview = ref<HTMLButtonElement>();
let opener: HTMLElement | null = null;
function back() {
  preview.value = undefined;
  creatingError.value = "";
  void nextTick(() => (opener || startPreview.value)?.focus());
}
function shareScope() {
  return { start_date: start.value, end_date: end.value, profile_ids: [...profileIDs.value] };
}
async function review(id?: number, more = false) {
  if (busy.value || (!id && !valid.value) || !Number.isInteger(hours.value) || hours.value < 1 || hours.value > 168) return;
  if (!preview.value) opener = document.activeElement instanceof HTMLElement ? document.activeElement : null;
  busy.value = true;
  copyID.value = id;
  creatingError.value = "";
  const offset = more ? preview.value?.next_offset : 0;
  const ticket = loadGeneration;
  try {
    const path = id ? "/shares/" + id + "/copy/preview" : "/shares/preview";
    const page = await post<GuestPage>(path + "?offset=" + offset, id ? {} : shareScope(), { invalidateLists: false });
    if (ticket !== loadGeneration) return;
    if (more && preview.value) {
      if (preview.value.revision !== page.revision) throw new Error(t("分享内容发生了变化，请重新预览并确认"));
      page.items = [...preview.value.items, ...page.items];
    }
    preview.value = page;
    link.value = "";
    if (!more) await nextTick(() => previewHeading.value?.focus());
  } catch (e) {
    creatingError.value = e instanceof Error ? e.message : t("操作失败");
  } finally {
    busy.value = false;
  }
}
async function create() {
  if (!preview.value || busy.value || creatingError.value) return;
  busy.value = true;
  const selected = [...profileIDs.value];
  const common = { hours: hours.value, preview_revision: preview.value.revision };
  try {
    const data = copyID.value
      ? await post("/shares/" + copyID.value + "/copy", common)
      : await post("/shares", { ...shareScope(), ...common });
    if (!copyID.value && (!Array.isArray(data.profile_ids) || data.profile_ids.length !== selected.length ||
        !selected.every(id => data.profile_ids.includes(id)))) {
      await del("/shares/" + data.id);
      throw new Error(t("服务端返回的分享范围有误，分享已撤销。"));
    }
    showLink(data.id, data.token);
    preview.value = undefined;
    history.value.unshift(data);
    ElMessage.success(t("分享链接已创建"));
    void nextTick(() => document.querySelector<HTMLInputElement>(".created-share input")?.focus());
  } catch (e) {
    creatingError.value = e instanceof Error ? e.message : t("操作失败");
  } finally {
    busy.value = false;
  }
}
async function copy() {
  try {
    await navigator.clipboard.writeText(link.value);
    ElMessage.success(t("链接已复制"));
  } catch {
    ElMessage.info(t("请选中链接手动复制"));
  }
}
async function revoke(item: any) {
  try {
    await del(`/shares/${item.id}`);
    item.revoked = true;
    if (activeLinkID.value === item.id) link.value = "";
  } catch (e) {
    notify(e);
  }
}
async function viewRecord(item: any) {
  busy.value = true;
  try {
    const data = await api(`/shares/${item.id}/link`);
    showLink(item.id, data.token);
  } catch (e) {
    notify(e);
  } finally {
    busy.value = false;
  }
}
</script>
<template>
  <MotionDialog
    :model-value="open"
    :title="t('分享时间线')"
    width="620px"
    class="share-dialog"
    :close-on-click-modal="false"
    :close-on-press-escape="!busy"
    :show-close="!busy"
    @close="emit('close')"
  >
    <div v-show="!preview">
    <p class="muted">{{ t("选择日期和人物，再预览访客可见的内容。") }}</p>
    <form @submit.prevent="review()" @keydown.enter="$event.isComposing && $event.preventDefault()">
      <fieldset class="share-form-section" :disabled="busy">
        <legend>{{ t("分享范围") }}</legend>
      <div v-if="profilesLoaded && scopeWarning" class="notice share-scope-warning" role="alert">
        <p v-if="omitted?.length">{{ t("日期链接不会沿用这些筛选条件") }} · {{ omitted.join(locale === "en" ? ", " : "、") }}</p>
        <p v-if="missingProfiles">{{ t("部分已选档案不可用，请重新核对分享人物。") }}</p>
        <label class="checkbox-label">
          <input type="checkbox" v-model="confirmedScope" />
          {{ t("我确认按下方日期和人物范围预览") }}
        </label>
      </div>
      <fieldset v-if="profilesLoaded" class="share-profiles">
        <legend>{{ t("分享人物") }}</legend>
        <label class="checkbox-label">
          <input type="radio" :checked="allProfiles" @change="allProfiles = true; profileIDs = []" />
          {{ t("全部内容") }}
        </label>
        <label v-for="profile in profiles" :key="profile.id" class="checkbox-label">
          <input type="checkbox" :value="profile.id" v-model="profileIDs" @change="allProfiles = false" />
          {{ profile.nickname || profile.name }}
        </label>
        <p v-if="!allProfiles" class="muted">{{ t(profileIDs.length ? "包含关联任一所选人物的内容。" : "请选择至少一位人物，或选择全部内容。") }}</p>
      </fieldset>
      <template v-else-if="loadError">
        <p role="alert">{{ loadError }}</p>
        <button type="button" class="text-button" @click="load">{{ t("重新加载人物") }}</button>
      </template>
      <p v-else role="status">{{ t("正在加载人物…") }}</p>
      <p class="muted">{{ t("链接有效期内，新加入且符合范围的内容也会显示。") }}</p>
      <label
        >{{ t("开始时间")
        }}<select
          v-model="startMode"
          @change="chooseStart"
          :aria-label="t('开始时间快捷选择')"
        >
          <option value="earliest">{{ t("最早") }}</option>
          <option value="year">{{ t("一年前") }}</option>
          <option value="halfYear">{{ t("六个月前") }}</option>
          <option value="custom">{{ t("自选日期") }}</option>
        </select></label
      >
      <p v-if="startMode === 'earliest' && !earliest" class="muted">
        {{ t("暂无有日期且允许分享的内容，可选择自选日期。") }}
      </p>
      <div class="share-fields">
        <label
          >{{ t("开始日期")
          }}<DateField
            v-model="start"
            required
            :disabled="startMode !== 'custom'"
        /></label>
        <label
          >{{ t("结束日期（含当天）")
          }}<DateField v-model="end" required /><button
            type="button"
            class="text-button"
            @click="end = dateString(new Date())"
          >
            {{ t("今天") }}
          </button></label
        >
      </div>
      <p v-if="start && end && start > end" role="alert">
        {{ t("结束日期不能早于开始日期") }}
      </p>
      </fieldset>
      <fieldset class="share-form-section" :disabled="busy">
        <legend>{{ t("链接有效期") }}</legend>
      <label
        >{{ t("有效时长（小时）")
        }}<input
          v-model.number="hours"
          type="number"
          min="1"
          max="168"
          step="1"
          required
        /><small>{{ t("1 小时至 7 天") }}</small></label
      >
      </fieldset>
      <div class="share-help">
        <p>
          {{
            t(
              "可在影像、文件夹或当天时间线中设置分享权限。关闭分享的内容会从已有和新建的分享链接中隐藏。",
            )
          }}
        </p>
      </div>
      <p v-if="creatingError" role="alert" class="notice">{{ creatingError }}</p>
      <div class="dialog-actions">
        <button ref="startPreview" type="submit" class="button primary" :disabled="busy || !valid">
          {{ busy ? t("正在加载…") : t("预览访客可见内容") }}
        </button>
      </div>
    </form>
    <div v-if="link" class="created-share" role="status">
      <label
        >{{ t("分享链接")
        }}<input
          :value="link"
          readonly
          @focus="($event.target as HTMLInputElement).select()"
      /></label>
      <div class="share-link-actions">
        <button class="button primary" @click="copy">{{ t("复制链接") }}</button
        ><a class="button" :href="link" target="_blank" rel="noreferrer">{{
          t("预览分享")
        }}</a>
      </div>
    </div>
    <details v-if="history.length" class="share-history">
      <summary>{{ t("管理最近的分享") }} · {{ history.length }}</summary>
      <div v-for="item in history" :key="item.id" class="history-row">
        <div>
          <b>{{ item.card_title || item.title || t("成长时间线") }}</b
          ><small>{{ scopeLabel(item) }}</small
          ><small
            >{{ t("到期时间") }}:
            {{ new Date(item.expires_at).toLocaleString(locale) }}</small
          >
          <small class="share-counts">{{ t("访问 {count} 次", { count: item.visit_count ?? 0 }) }} · {{ t("访客 {count} 人", { count: item.visitor_count ?? 0 }) }}</small>
        </div>
        <div class="share-link-actions">
          <span v-if="item.revoked || item.expired" class="muted">{{ item.revoked ? t("已撤销") : t("已过期") }}</span>
          <template v-else>
            <template v-if="item.id === activeLinkID && link">
              <a class="text-button" :href="link" target="_blank" rel="noreferrer">{{ t("预览分享") }}</a>
              <button class="text-button" @click="copy">{{ t("复制链接") }}</button>
            </template>
            <button v-else-if="item.link_available" class="text-button" :disabled="busy" @click="viewRecord(item)">{{ t("查看链接") }}</button>
            <button class="text-button" :disabled="busy" @click="revoke(item)"><X :size="14" />{{ t("撤销分享") }}</button>
          </template>
          <button v-if="item.can_copy && (!item.link_available || item.revoked || item.expired)" class="text-button"
            :disabled="busy || !Number.isInteger(hours) || hours < 1 || hours > 168"
            @click="review(item.id)">{{ t("按原范围创建新链接") }}</button>
        </div>
      </div>
      <p class="muted share-footnote">{{ t("访客按浏览器客户端去重，清除 Cookie 或更换浏览器会计为新访客。统计从功能启用后开始，预览也计入访问。") }}</p>
    </details>
    <p class="muted share-footnote">
      {{
        t(
          "持有链接的人均可阅读，请只发给信任的人。撤销后停止新的访问，已签发的预览地址最多再有效 60 秒，已保存的内容无法收回。",
        )
      }}
    </p>
    </div>
    <section v-if="preview" class="guest-review" :aria-busy="busy">
      <h3 ref="previewHeading" tabindex="-1">{{ t("访客将看到") }}</h3>
      <p>{{ t("{photos} 份影像 · {events} 篇日记 · 有效 {hours} 小时", { photos: preview.media_count, events: preview.event_count, hours }) }}</p>
      <p v-if="preview.dynamic" class="muted">{{ t("有效期内，新加入且符合范围的内容也会展示。") }}</p>
      <p class="muted">{{ t("预览不会创建链接，也不会计入访问。") }}</p>
      <ol>
        <li v-for="item in preview.items" :key="item.kind + item.id">
          <MediaCard v-if="item.thumbnail_file_id" inert thumbnail hide-lock
            :media="{ ...item, files: [{ id: item.thumbnail_file_id, file_role: 'original' }] }" />
          <div>
            <small>{{ item.day }} · {{ t(item.kind === "event" ? "日记" : item.media_type === "video" ? "视频" : item.media_type === "live_photo" ? "实况" : "照片") }}</small>
            <strong v-if="item.title">{{ item.title }}</strong>
            <p v-if="item.content">{{ item.content }}</p>
            <small v-for="(child, i) in item.child_ages" :key="i">{{ child.name }} · {{ ageLabel(child.age) }}</small>
          </div>
        </li>
      </ol>
      <button v-if="preview.next_offset != null" class="button" :disabled="busy" @click="review(copyID, true)">{{ t("查看更多") }}</button>
      <p v-if="creatingError" role="alert">{{ creatingError }}</p>
      <div class="dialog-actions">
        <button class="button" :disabled="busy" @click="back">{{ t("返回调整") }}</button>
        <button v-if="creatingError" class="button primary" :disabled="busy" @click="review(copyID)">{{ t("重新预览") }}</button>
        <button v-else class="button primary confirm-share" :disabled="busy || !preview.items.length" @click="create">
          <Link :size="16" aria-hidden="true" />{{ busy ? t("处理中…") : t("确认创建链接") }}
        </button>
      </div>
    </section>
  </MotionDialog>
</template>
<style scoped>
.guest-review ol { list-style:none; margin:12px 0; padding:0; }
.guest-review li { display:flex; align-items:center; gap:12px; padding:12px 0; border-bottom:1px solid var(--line); overflow-wrap:anywhere; }
.guest-review small, .guest-review strong { display:block; }
.guest-review p { white-space:pre-wrap; margin-block:6px; }
.guest-review .media-card { width:76px; flex:none; cursor:default; }
.guest-review button { min-height:44px; }
.guest-review h3:focus-visible { outline:2px solid currentColor; outline-offset:3px; }
.share-form-section {
  margin-top: 16px;
  padding: 0 12px 2px;
  border: 1px solid var(--line);
  border-radius: 8px;
}
.share-form-section > legend {
  padding-inline: 5px;
  font-weight: var(--weight-heading);
}
.share-form-section label {
  margin-block: 10px;
}
.share-profiles {
  border: 0;
  padding: 0;
  margin: 10px 0;
  min-width: 0;
}
.share-profiles legend {
  padding: 0;
}
.share-profiles .checkbox-label {
  margin: 0;
  min-height: 44px;
  color: var(--text);
  font-size: 14px;
}

.share-fields {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 12px;
}
.share-help {
  background: var(--sage-light);
  border-radius: 10px;
  padding: 14px;
  margin: 16px 0;
  line-height: 1.7;
}
.share-help p {
  margin: 5px 0;
  font-size: 12px;
}
.created-share {
  padding: 16px;
  border: 1px solid var(--sage);
  border-radius: 10px;
}
.share-link-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
}
.share-history {
  margin-top: 24px;
}
.share-history summary {
  cursor: pointer;
}
.history-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  padding: 12px 0;
  border-bottom: 1px solid var(--line);
}
.history-row > div:first-child {
  min-width: 0;
  overflow-wrap: anywhere;
}
.history-row small {
  display: block;
  margin-top: 5px;
  color: var(--muted);
}
.share-counts {
  font-variant-numeric: tabular-nums;
}
.share-footnote {
  font-size: 11px;
  line-height: 1.8;
  margin-top: 20px;
}
@media (max-width: 600px) {
  .share-fields {
    grid-template-columns: 1fr;
  }
}
</style>
