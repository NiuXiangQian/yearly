<script setup lang="ts">
import MotionDialog from "../components/MotionDialog.vue";
import { hasGrowthTimeline } from "../lib/profiles";
import { t, ageLabel } from "../lib/i18n";
import PageHeading from "../components/PageHeading.vue";
import MotionPager from "../components/MotionPager.vue";
import { captureStacks } from "../lib/capture-stacks";
import AISearch from "../components/AISearch.vue";
import ShareDialog from "../components/ShareDialog.vue";
import TimelineMonths from "../components/TimelineMonths.vue";
import ScrollLoader from "../components/ScrollLoader.vue";
import TimelineOrder from "../components/TimelineOrder.vue";
import DateField from "../components/DateField.vue";
import { ref, computed, watch, onMounted, onBeforeUnmount, nextTick } from "vue";
import { accountName } from "../lib/accounts";
import { useRoute, useRouter } from "vue-router";
import {
  ArrowUpRight,
  Plus,
  Upload,
  CalendarDays,
  CheckSquare,
  Search,
  Sparkles,
  Ellipsis,
  Link2,
  SlidersHorizontal,
  BookHeart,
  X,
  RotateCcw,
  ChevronDown,
  MousePointer2,
  GripVertical,
  ArrowLeft,
  ArrowRight,
  FolderInput,
  Pencil,
  Folder,
} from "lucide-vue-next";
import { api, post, put, notify, localDate } from "../lib/api";
import { getDragPosition, reorderItems } from "../lib/reorder";
import { useYearly } from "../stores/yearly";
import ChildPicker from "../components/ChildPicker.vue";
import EmptyState from "../components/EmptyState.vue";
import MediaCard from "../components/MediaCard.vue";
import MediaDetail from "../components/MediaDetail.vue";
import EventEditor from "../components/EventEditor.vue";
import EventCover from "../components/EventCover.vue";
import FolderPanel from "../components/FolderPanel.vue";
import FolderMoveDialog from "../components/FolderMoveDialog.vue";
const yearly = useYearly(),
  route = useRoute(),
  router = useRouter();
const shareOpen = ref(false);
const shareInput = ref<{ initialProfiles: number[]; initialDate?: string; initialEnd?: string; omitted: string[] }>();
function openShare() {
  const omitted: string[] = [];
  if (q.value.trim()) omitted.push(t("搜索词"));
  if (match.value === "all" && yearly.selected.length > 1) omitted.push(t("人物需同时出现"));
  if (uploader.value) omitted.push(t("上传人"));
  if (type.value) omitted.push(t("媒体类型"));
  if (restriction.value) omitted.push(t("权限范围"));
  if (view.value === "age") omitted.push(t("年龄与拍摄日期"));
  if (selected.value.length) omitted.push(t("仅限已勾选的影像"));
  // Timeline bounds end before midnight. A date link includes its last calendar day.
  const bounds = view.value === "calendar" ? range() : {};
  const last = bounds.end ? new Date(bounds.end) : undefined;
  if (last) last.setDate(last.getDate() - 1);
  shareInput.value = {
    initialProfiles: [...yearly.selected], omitted,
    initialDate: bounds.start?.slice(0, 10), initialEnd: last ? dateString(last) : undefined,
  };
  shareOpen.value = true;
}
const aiSearchOpen = ref(false);
const savedSearch = ref<{ filters: Record<string, unknown>; query: string }>();
function showSearch() {
  savedSearch.value ??= {
    filters: { child_ids: [...yearly.selected], match: match.value, owner_id: uploader.value ? Number(uploader.value) : null,
      media_type: type.value || null, restriction: restriction.value || null, ...range() },
    query: q.value,
  };
  aiSearchOpen.value = true;
}
const filtersOpen = ref(false);
const locatingSearchResult = ref(false);
const timelineMonths = ref<{ reveal(date: string): void }>();
const timelineOrder = ref(
  localStorage.getItem("yearly-timeline-order") === "asc" ? "asc" : "desc",
);
watch(timelineOrder, (value) =>
  localStorage.setItem("yearly-timeline-order", value),
);
const daySharing = ref<Record<string, boolean>>({});
const savingDaySharing = ref("");
async function saveDaySharing(date: string, event: Event) {
  const previous = daySharing.value[date] !== false;
  const allowed = (event.target as HTMLInputElement).checked;
  daySharing.value[date] = allowed;
  savingDaySharing.value = date;
  try {
    await put(`/timeline/days/${date}/sharing`, { share_allowed: allowed });
  } catch (e) {
    daySharing.value[date] = previous;
    notify(e);
  } finally {
    savingDaySharing.value = "";
  }
}
const nextCursor = ref<string | null>(null);
const folderId = ref<number | null>(null),
  folderCreate = ref(false),
  folderName = ref(""),
  folderDay = ref(""),
  folderBusy = ref(false),
  folderMoving = ref(false),
  folderMoveDay = ref(""),
  folderDrag = ref<number | null>(null),
  dragDay = ref(""),
  dragFromFolder = ref<number | null>(null),
  dropFolder = ref<number | null>(null);
function newFolder(date: string) {
  folderDay.value = date;
  folderName.value = "";
  folderCreate.value = true;
}
async function saveFolder() {
  folderBusy.value = true;
  try {
    await post("/folders", {
      name: folderName.value.trim(),
      timeline_date: folderDay.value,
    });
    folderCreate.value = false;
    await load(true, true);
  } catch (e) {
    notify(e);
  } finally {
    folderBusy.value = false;
  }
}
function moveIntoFolder() {
  const dates = new Set(
    items.value
      .filter((m) => m.kind === "media" && selected.value.includes(m.id))
      .map((m) => m.timeline_day),
  );
  if (dates.size !== 1 || ![...dates][0]) {
    notify(new Error(t("请先选择同一天且日期已知的影像")));
    return;
  }
  folderMoveDay.value = [...dates][0];
  folderMoving.value = true;
}
const items = ref<any[]>([]),
  total = ref(0),
  loading = ref(false),
  error = ref(""),
  failedMore = ref(false),
  selection = ref(false),
  selected = ref<number[]>([]),
  detail = ref<number | null>(null),
  eventOpen = ref(false),
  eventId = ref<number | null>(null),
  eventDate = ref("");
const mediaRestrictionLabels = { sharing_blocked: "禁止外链分享", admin_only: "仅管理员可见" } as const;
const q = ref(""),
  type = ref(""),
  restriction = ref<keyof typeof mediaRestrictionLabels | "">(""),
  uploader = ref(""),
  uploaders = ref<{id:number;username:string;nickname?:string}[]>([]),
  uploadersError = ref(""),
  year = ref(""),
  month = ref(""),
  day = ref(typeof route.query.day === "string" ? route.query.day : ""),
  match = ref("any"),
  view = ref("calendar"),
  stages = ref([
    { label: "0～1 个月", start: 0, end: 1 },
    { label: "1～3 个月", start: 1, end: 3 },
    { label: "3～6 个月", start: 3, end: 6 },
    { label: "6～12 个月", start: 6, end: 12 },
    { label: "1～2 岁", start: 12, end: 24 },
    { label: "2～3 岁", start: 24, end: 36 },
  ]),
  stage = ref(-1),
  markers = ref<any[]>([]),
  batchOpen = ref(false),
  batchKids = ref<number[]>([]),
  batchMode = ref("add"),
  stageDialog = ref(false);
type DateMode = "date" | "month" | "year";
const dateMode = ref<DateMode>("date");
const dateModes: { value: DateMode; label: string }[] = [
  { value: "date", label: "按天" },
  { value: "month", label: "按月" },
  { value: "year", label: "按年" },
];
const dateValue = computed({
  get: () =>
    day.value ||
    (year.value
      ? year.value + (month.value ? "-" + month.value.padStart(2, "0") : "")
      : ""),
  set: (value: string) => {
    day.value = dateMode.value === "date" ? value : "";
    year.value = dateMode.value !== "date" && value ? value.slice(0, 4) : "";
    month.value = dateMode.value === "month" && value ? value.slice(5, 7) : "";
  },
});
const filterCount = computed(() =>
  Number(yearly.selected.length > 0) + Number(Boolean(dateValue.value) || view.value === "age") +
    Number(Boolean(type.value)) + Number(Boolean(uploader.value)) + Number(Boolean(restriction.value)),
);
function dateString(date: Date) {
  return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, "0")}-${String(date.getDate()).padStart(2, "0")}`;
}
function changeDateMode(mode: DateMode) {
  const current = dateValue.value;
  dateMode.value = mode;
  dateValue.value = current
    ? (current + "-01-01").slice(
        0,
        mode === "year" ? 4 : mode === "month" ? 7 : 10,
      )
    : "";
}
function quickDate(mode: "today" | "month") {
  dateMode.value = mode === "today" ? "date" : "month";
  dateValue.value = dateString(new Date()).slice(0, mode === "today" ? 10 : 7);
}
function birthdayDate() {
  dateMode.value = "date";
  dateValue.value = activeChild.value.birthday;
}
function shiftDate(delta: number) {
  const date = new Date(
    (dateValue.value + "-01-01").slice(0, 10) + "T12:00:00",
  );
  if (dateMode.value === "year") date.setFullYear(date.getFullYear() + delta);
  else if (dateMode.value === "month") date.setMonth(date.getMonth() + delta);
  else date.setDate(date.getDate() + delta);
  dateValue.value = dateString(date).slice(
    0,
    dateMode.value === "year" ? 4 : dateMode.value === "month" ? 7 : 10,
  );
}
const sortDate = ref(""),
  orderSaving = ref(false),
  draggedIds = ref<number[]>([]),
  dropTarget = ref<{
    id: number;
    kind: "media" | "folder";
    placement: "before" | "after";
  } | null>(null),
  organizeOpen = ref(false),
  organizeAction = ref<"name" | "date">("name"),
  organizeName = ref(""),
  organizeDate = ref(""),
  resetDate = ref(false),
  organizeSaving = ref(false),
  dateDialog = ref(false),
  newDate = ref("");
const grid = ref<HTMLElement>(),
  rect = ref<any>(null),
  anchor = ref(0),
  dragEnabled = ref(false);
let dragStart: any = null,
  searchTimer: ReturnType<typeof setTimeout>,
  generation = 0;
const trash = computed(() => !!route.meta.trash);
const activeChild = computed(() =>
  yearly.selected.length === 1
    ? yearly.children.find((c) => c.id === yearly.selected[0])
    : null,
);
const growthChild = computed(() =>
  hasGrowthTimeline(activeChild.value) ? activeChild.value : null,
);
watch(
  growthChild,
  (profile) => {
    if (!profile?.birthday && view.value === "age") view.value = "calendar";
  },
  { flush: "sync" },
);
const heading = computed(() => {
  if (trash.value) return t("回收站");
  if (!activeChild.value) return t("成长时间线");
  return t(growthChild.value ? "{p0}的成长时光" : "与{p0}有关的回忆", {
    p0: activeChild.value.nickname || activeChild.value.name,
  });
});
const filterSummary = computed(() => [
  ...yearly.children.filter((profile) => yearly.selected.includes(profile.id))
    .map((profile) => profile.nickname || profile.name),
  uploaders.value.filter((person) => String(person.id) === uploader.value).map(accountName).join(""),
  type.value && ({ photo: t("照片"), video: t("视频"), live_photo: "Live Photo" }[type.value]),
  restriction.value && t(mediaRestrictionLabels[restriction.value]),
  view.value === "age" ? t(stages.value[stage.value]?.label || "全部年龄") : dateValue.value,
].filter(Boolean));

function clearFilters() {
  q.value = "";
  yearly.selected = [];
  uploader.value = "";
  type.value = "";
  restriction.value = "";
  match.value = "any";
  view.value = "calendar";
  stage.value = -1;
  dateValue.value = "";
}
const expandedDays = ref<Record<string, boolean>>({});
const foldShots = ref(localStorage.getItem("yearly-fold-shots") === "true");
watch(foldShots, enabled => localStorage.setItem("yearly-fold-shots", String(enabled)));
const expandedShots = ref(new Set<string>());
const covers = ref<Record<string, number>>({});
function toggleShots(key: string, date: string) {
  if (expandedShots.value.has(key)) expandedShots.value.delete(key);
  else { expandedShots.value.add(key); expandedDays.value[date] = true; }
}
function setCover(key: string, id: number) {
  covers.value[key] = id;
  expandedShots.value.delete(key);
}
async function toggleDay(date: string) {
  expandedDays.value[date] = !expandedDays.value[date];
  if (!expandedDays.value[date]) {
    await nextTick();
    document.getElementById(`timeline-day-${date}`)?.scrollIntoView({ block: "start" });
  }
}
const groups = computed(() => {
  const map = new Map<string, any[]>();
  for (const item of items.value) {
    const key =
      item.timeline_day || (item.taken_at_local || "unknown").slice(0, 10);
    if (!map.has(key)) map.set(key, []);
    map.get(key)!.push(item);
  }
  return [...map].map(([date, media]) => ({
    date,
    media,
    ...captureStacks(media, foldShots.value && !trash.value && !selection.value && sortDate.value !== date,
      expandedShots.value, covers.value),
    files: media.filter((item) => item.kind === "media"),
    folders: media.filter((item) => item.kind === "folder"),
    orderable: media.filter(
      (item) => item.kind === "folder" || item.kind === "media",
    ),
  }));
});
function toggleMe() {
  const id = yearly.user?.family_profile_id;
  if (!id) return;
  if (yearly.selected.includes(id)) yearly.selected = yearly.selected.filter(profile => profile !== id);
  else {
    yearly.selected = [...yearly.selected, id];
    match.value = "all";
  }
}
function calendarMonth(birth: string, months: number) {
  const [y, m, d] = birth.split("-").map(Number);
  const value = new Date(y, m - 1 + months, 1, 12);
  const last = new Date(value.getFullYear(), value.getMonth() + 1, 0).getDate();
  return `${value.getFullYear()}-${String(value.getMonth() + 1).padStart(2, "0")}-${String(Math.min(d, last)).padStart(2, "0")}T00:00:00`;
}
function range() {
  if (view.value === "age" && growthChild.value?.birthday && stage.value >= 0) {
    const s = stages.value[stage.value];
    return {
      start: calendarMonth(activeChild.value.birthday, s.start),
      end: calendarMonth(activeChild.value.birthday, s.end),
    };
  }
  if (day.value) {
    const next = new Date(day.value + "T12:00:00");
    next.setDate(next.getDate() + 1);
    return {
      start: day.value + "T00:00:00",
      end: `${next.getFullYear()}-${String(next.getMonth() + 1).padStart(2, "0")}-${String(next.getDate()).padStart(2, "0")}T00:00:00`,
    };
  }
  if (year.value) {
    const m = +(month.value || 1);
    return {
      start: `${year.value}-${String(m).padStart(2, "0")}-01T00:00:00`,
      end: month.value
        ? `${m === 12 ? +year.value + 1 : year.value}-${String(m === 12 ? 1 : m + 1).padStart(2, "0")}-01T00:00:00`
        : `${+year.value + 1}-01-01T00:00:00`,
    };
  }
  return {};
}
async function load(reset = true, preserveLoaded = false, locate?: { id: number; folder_id?: number }) {
  const ticket = ++generation;
  const targetCount =
    reset && preserveLoaded ? Math.max(items.value.length, 40) : 40;
  loading.value = true;
  error.value = "";
  try {
    const params = new URLSearchParams({
      page_size: "40",
      order: timelineOrder.value,
      match: match.value,
      status: trash.value ? "deleted" : "active",
      q: q.value,
      group_folders:
        view.value === "calendar" && !trash.value ? "true" : "false",
    });
    yearly.selected.forEach((id) => params.append("child_id", String(id)));
    const me = yearly.user?.family_profile_id;
    if (!trash.value && me && yearly.selected.includes(me) && (yearly.selected.length === 1 || match.value === "all")) {
      params.set("contains_me", "true");
      params.set("expected_family_profile_id", String(me));
    }
    if (uploader.value) params.set("owner_id", uploader.value);
    if (type.value) params.set("media_type", type.value);
    if (restriction.value) params.set("restriction", restriction.value);
    if (view.value === "age") params.set("date_basis", "capture");
    Object.entries(range()).forEach(([k, v]) => params.set(k, v!));
    const loaded: any[] = [];
    let cursor = reset ? null : nextCursor.value;
    let result: any;
    do {
      if (cursor) params.set("cursor", cursor);
      else params.delete("cursor");
      params.set("page", "1");
      result = await api("/timeline?" + params);
      if (ticket !== generation) return;
      Object.assign(daySharing.value, result.day_sharing || {});
      loaded.push(...result.items);
      cursor = result.next_cursor;
    } while (cursor && (locate
      ? !loaded.some((item) => item.kind === "media" && item.id === locate.id || item.kind === "folder" && item.id === locate.folder_id)
      : loaded.length < targetCount));
    items.value = reset ? loaded : [...items.value, ...loaded];
    total.value = result.total;
    nextCursor.value = cursor;
  } catch (e) {
    if (ticket === generation) {
      error.value = e instanceof Error ? e.message : t("加载失败");
      failedMore.value = !reset;
    }
  } finally {
    if (ticket === generation) loading.value = false;
  }
}
async function next() {
  if (loading.value || !nextCursor.value) return;
  await load(false);
}
watch(q, () => {
  clearTimeout(searchTimer);
  if (locatingSearchResult.value) return;
  searchTimer = setTimeout(() => load(), q.value ? 350 : 0);
});
watch(
  [
    () => yearly.selected,
    year,
    month,
    day,
    type,
    restriction,
    uploader,
    match,
    view,
    timelineOrder,
    stage,
    () => route.path,
  ],
  () => {
    if (locatingSearchResult.value) return;
    clearTimeout(searchTimer);
    selected.value = [];
    sortDate.value = "";
    load();
    loadMarkers();
  },
  { deep: true },
);
async function locateSearchResult(item: { id: number; timeline_day: string; folder_id?: number }) {
  aiSearchOpen.value = false;
  locatingSearchResult.value = true;
  q.value = "";
  restriction.value = "";
  clearTimeout(searchTimer);
  selection.value = false;
  selected.value = [];
  sortDate.value = "";
  dateMode.value = "date";
  day.value = item.timeline_day;
  year.value = "";
  month.value = "";
  view.value = "calendar";
  expandedDays.value[item.timeline_day] = true;
  timelineMonths.value?.reveal(item.timeline_day);
  await nextTick();
  locatingSearchResult.value = false;
  await load(true, false, item);
  const hit = items.value.find(m => m.kind === "media" && m.id === item.id);
  if (hit?.capture_stack) expandedShots.value.add(hit.capture_stack);
  await nextTick();
  document.getElementById(`timeline-day-${item.timeline_day}`)?.scrollIntoView({ block: "start" });
  if (item.folder_id && items.value.some((row) => row.kind === "folder" && row.id === item.folder_id)) folderId.value = item.folder_id;
}
async function loadMarkers() {
  if (growthChild.value?.birthday) {
    try {
      const id = growthChild.value.id;
      const result = await api(`/children/${id}/milestones`);
      if (growthChild.value?.id === id) markers.value = result;
    } catch (e) {
      notify(e);
    }
  } else markers.value = [];
}
async function loadUploaders() {
  uploadersError.value = "";
  try { uploaders.value = await api("/uploaders"); }
  catch (error) { uploadersError.value = error instanceof Error ? error.message : t("加载失败"); }
}
onMounted(() => {
  try {
    const saved = localStorage.getItem("yearly-age-stages");
    if (saved) stages.value = JSON.parse(saved);
  } catch {}
  load();
  loadMarkers();
  loadUploaders();
  window.addEventListener("pointerup", endDrag);
});
onBeforeUnmount(() => {
  clearTimeout(searchTimer);
  window.removeEventListener("pointerup", endDrag);
});
function toggle(m: any, shift = false) {
  if (m.can_edit === false) return;
  const index = items.value.findIndex(
    (x) => x.kind === "media" && x.id === m.id,
  );
  if (shift) {
    const ids = items.value
      .slice(Math.min(anchor.value, index), Math.max(anchor.value, index) + 1)
      .filter((x) => x.kind === "media" && x.can_edit !== false)
      .map((x) => x.id);
    selected.value = [...new Set([...selected.value, ...ids])];
  } else
    selected.value = selected.value.includes(m.id)
      ? selected.value.filter((id) => id !== m.id)
      : [...selected.value, m.id];
  anchor.value = index;
}
function longpress(m: any) {
  if (m.can_edit === false) return;
  selection.value = true;
  if (!selected.value.includes(m.id)) selected.value.push(m.id);
}
function startDrag(e: PointerEvent) {
  if (!selection.value || !dragEnabled.value || e.pointerType !== "mouse")
    return;
  e.preventDefault();
  dragStart = {
    x: e.clientX,
    y: e.clientY,
    base: e.ctrlKey ? [...selected.value] : [],
  };
  rect.value = { left: e.clientX, top: e.clientY, width: 0, height: 0 };
}
function moveDrag(e: PointerEvent) {
  if (!dragStart || !grid.value) return;
  const r = {
    left: Math.min(e.clientX, dragStart.x),
    top: Math.min(e.clientY, dragStart.y),
    width: Math.abs(e.clientX - dragStart.x),
    height: Math.abs(e.clientY - dragStart.y),
  };
  rect.value = r;
  const ids: number[] = [];
  grid.value
    .querySelectorAll(".timeline-entry > [data-media-id]")
    .forEach((el) => {
      const b = el.getBoundingClientRect();
      if (
        b.right > r.left &&
        b.left < r.left + r.width &&
        b.bottom > r.top &&
        b.top < r.top + r.height
      )
        {
          const id = Number((el as HTMLElement).dataset.mediaId);
          if (items.value.some(m => m.kind === "media" && m.id === id && m.can_edit !== false)) ids.push(id);
        }
    });
  selected.value = [...new Set([...dragStart.base, ...ids])];
}
function endDrag() {
  dragStart = null;
  setTimeout(() => (rect.value = null), 0);
}
function openMedia(m: any) {
  if (sortDate.value || (dragEnabled.value && selection.value)) return;
  if (!trash.value) detail.value = m.id;
}
function newEvent() {
  eventId.value = null;
  eventDate.value = "";
  eventOpen.value = true;
}
function appendToDate(date: string) {
  router.push({ path: "/upload", query: { date } });
}
function selectDay(group: any) {
  selection.value = true;
  const ids = group.media
    .filter((m: any) => m.kind === "media" && m.can_edit !== false)
    .map((m: any) => m.id);
  if (ids.every((id: number) => selected.value.includes(id)))
    selected.value = selected.value.filter((id) => !ids.includes(id));
  else selected.value = [...new Set([...selected.value, ...ids])];
}
function startSort(date: string) {
  sortDate.value = sortDate.value === date ? "" : date;
  dragEnabled.value = false;
}
let orderBeforeDrag: any[] | null = null;
function previewOrder(
  moving: { id: number; kind: "media" | "folder" }[],
  target: { id: number; kind: "media" | "folder" },
  placement: "before" | "after",
) {
  const original = orderBeforeDrag || items.value;
  const entries = original.filter((item) =>
    moving.some((m) => m.id === item.id && m.kind === item.kind),
  );
  // Folder thumbnails are also draggable. Keep their source mounted until drop.
  if (dragFromFolder.value) {
    const folder = original.find(
      (item) => item.kind === "folder" && item.id === dragFromFolder.value,
    );
    entries.push(
      ...(folder?.previews || [])
        .filter((item: any) => moving.some((m) => m.id === item.id))
        .map((item: any) => ({
          ...item,
          kind: "media",
          folder_id: null,
          timeline_day: dragDay.value,
        })),
    );
  }
  const destination = original.find(
    (item) => item.id === target.id && item.kind === target.kind,
  );
  items.value = reorderItems(original, entries, destination, placement);
}
function endOrderDrag() {
  if (orderBeforeDrag) items.value = orderBeforeDrag;
  orderBeforeDrag = null;
  folderDrag.value = null;
  dragFromFolder.value = null;
  dragDay.value = "";
  dropFolder.value = null;
  draggedIds.value = [];
  dropTarget.value = null;
}
function startOrderDrag(event: DragEvent, media: any, group: any) {
  if (
    !yearly.canEdit ||
    media.can_edit === false ||
    trash.value ||
    view.value !== "calendar" ||
    orderSaving.value ||
    dragEnabled.value ||
    media.kind === "event"
  ) {
    event.preventDefault();
    return;
  }
  orderBeforeDrag = items.value;
  dragFromFolder.value = media.folder_id || null;
  dragDay.value = group.date;
  folderDrag.value = media.kind === "folder" ? media.id : null;
  draggedIds.value =
    media.kind === "folder"
      ? []
      : selected.value.includes(media.id)
        ? group.files
            .filter((m: any) => selected.value.includes(m.id))
            .map((m: any) => m.id)
        : [media.id];
  if (event.dataTransfer) {
    event.dataTransfer.setData("text/plain", String(media.id));
    event.dataTransfer.effectAllowed = "move";
  }
}
function dragOver(event: DragEvent, media: any, group: any) {
  if (
    orderSaving.value ||
    dragDay.value !== group.date ||
    media.kind === "event" || media.can_edit === false
  ) {
    dropFolder.value = null;
    dropTarget.value = null;
    return;
  }
  if (!folderDrag.value && !draggedIds.value.length) return;
  if (
    (media.kind === "folder" && media.id === folderDrag.value) ||
    (media.kind === "media" && draggedIds.value.includes(media.id))
  ) {
    // The preview can move the dragged card under the pointer.
    event.preventDefault();
    return;
  }
  event.preventDefault();
  const position = getDragPosition(event);
  if (position === null) return;
  if (
    media.kind === "folder" &&
    draggedIds.value.length &&
    position > 0.25 &&
    position < 0.75
  ) {
    if (media.id === dragFromFolder.value) {
      dropTarget.value = null;
      dropFolder.value = null;
      return;
    }
    dropTarget.value = null;
    dropFolder.value = media.id;
    return;
  }
  dropFolder.value = null;
  const placement = position < 0.5 ? "before" : "after";
  if (
    dropTarget.value?.id === media.id &&
    dropTarget.value?.kind === media.kind &&
    dropTarget.value?.placement === placement
  )
    return;
  dropTarget.value = {
    id: media.id,
    kind: media.kind,
    placement,
  };
  previewOrder(
    folderDrag.value
      ? [{ id: folderDrag.value, kind: "folder" }]
      : draggedIds.value.map((id) => ({ id, kind: "media" })),
    media,
    dropTarget.value.placement,
  );
}
async function restoreDayOrder(date: string) {
  orderSaving.value = true;
  try {
    await post("/media/reset-order", { day: date === "unknown" ? null : date });
    await load(true, true);
  } catch (e) {
    notify(e);
  } finally {
    orderSaving.value = false;
  }
}
async function saveOrder(
  moving: { id: number; kind: "media" | "folder" }[],
  target: { id: number; kind: "media" | "folder" },
  placement: "before" | "after",
  moveOut = false,
) {
  if (orderSaving.value) return;
  const previous = orderBeforeDrag || items.value;
  previewOrder(moving, target, placement);
  orderBeforeDrag = null;
  endOrderDrag();
  orderSaving.value = true;
  try {
    if (moveOut)
      await post("/folders/move-media", {
        media_ids: moving.map((item) => item.id),
        folder_id: null,
      });
    await post("/timeline/reorder", { items: moving, target, placement });
    await load(true, true);
  } catch (e) {
    items.value = previous;
    notify(e);
    if (moveOut) await load(true, true);
  } finally {
    orderSaving.value = false;
  }
}
async function dropOrder(media: any, group: any) {
  if (orderSaving.value || dragDay.value !== group.date) return;
  if (
    draggedIds.value.length &&
    media.kind === "folder" &&
    dropFolder.value === media.id
  ) {
    const ids = [...draggedIds.value];
    const previous = orderBeforeDrag || items.value;
    items.value = previous.filter(
      (item) => item.kind !== "media" || !ids.includes(item.id),
    );
    orderBeforeDrag = null;
    endOrderDrag();
    orderSaving.value = true;
    try {
      await post("/folders/move-media", {
        media_ids: ids,
        folder_id: media.id,
      });
      selected.value = selected.value.filter((id) => !ids.includes(id));
      await load(true, true);
    } catch (e) {
      items.value = previous;
      notify(e);
    } finally {
      orderSaving.value = false;
    }
    return;
  }
  if (!dropTarget.value) return;
  const { id, kind, placement } = dropTarget.value;
  const moving: { id: number; kind: "media" | "folder" }[] = folderDrag.value
    ? [{ id: folderDrag.value, kind: "folder" }]
    : draggedIds.value.map((id) => ({ id, kind: "media" }));
  const moveOut = !!dragFromFolder.value;
  await saveOrder(moving, { id, kind }, placement, moveOut);
}
async function dropToDay(date: string) {
  if (!dragFromFolder.value || dragDay.value !== date || orderSaving.value)
    return;
  const ids = [...draggedIds.value];
  if (orderBeforeDrag) items.value = orderBeforeDrag;
  orderBeforeDrag = null;
  endOrderDrag();
  orderSaving.value = true;
  try {
    await post("/folders/move-media", { media_ids: ids, folder_id: null });
    await load(true, true);
  } catch (e) {
    notify(e);
  } finally {
    orderSaving.value = false;
  }
}
function moveOne(media: any, group: any, direction: number) {
  const entries = group.orderable;
  const index = entries.findIndex(
    (m: any) => m.id === media.id && m.kind === media.kind,
  );
  const target = entries[index + direction];
  if (target)
    saveOrder(
      [{ id: media.id, kind: media.kind }],
      { id: target.id, kind: target.kind },
      direction < 0 ? "before" : "after",
    );
}
function openOrganize(action: "name" | "date") {
  organizeAction.value = action;
  organizeName.value = "";
  organizeDate.value = "";
  resetDate.value = false;
  organizeOpen.value = true;
}
async function saveOrganization() {
  organizeSaving.value = true;
  try {
    await post("/media/batch-organize", {
      media_ids: selected.value,
      ...(organizeAction.value === "name"
        ? { batch_name: organizeName.value.trim() }
        : { timeline_date: resetDate.value ? null : organizeDate.value }),
    });
    organizeOpen.value = false;
    selected.value = [];
    await load(true, true);
  } catch (e) {
    notify(e);
  } finally {
    organizeSaving.value = false;
  }
}
async function batch() {
  try {
    await post("/media/batch-children", {
      media_ids: selected.value,
      child_ids: batchKids.value,
      mode: batchMode.value,
    });
    batchOpen.value = false;
    selected.value = [];
    await load();
  } catch (e) {
    notify(e);
  }
}
async function restore(id: number, kind = "media") {
  try {
    await post(`/${kind === "event" ? "events" : "media"}/${id}/restore`);
    await yearly.load();
    load();
  } catch (e) {
    notify(e);
  }
}
function jump(marker: any) {
  dateMode.value = "date";
  day.value = marker.date;
  view.value = "calendar";
}
function saveStages() {
  if (stages.value.some((s) => s.start < 0 || s.end <= s.start)) {
    notify(new Error(t("年龄阶段结束月龄需大于开始月龄")));
    return;
  }
  localStorage.setItem("yearly-age-stages", JSON.stringify(stages.value));
  stage.value = -1;
  stageDialog.value = false;
}
</script>
<template>
  <div class="timeline-page">
    <nav v-if="!trash" class="family-nav" :aria-label="t('家庭回忆')">
      <RouterLink to="/family?tab=recent">{{ t("最近加入") }}</RouterLink>
      <RouterLink to="/family?tab=favorites">{{ t("我的收藏") }}</RouterLink>
      <RouterLink to="/family?tab=recall">{{ t("往年这周") }}</RouterLink>
      <RouterLink to="/family?tab=book">{{ t("家庭年册") }}</RouterLink>
      <RouterLink to="/family?tab=age">{{ t("同龄对比") }}</RouterLink>
    </nav>
    <PageHeading
      :title="heading"
      :description="trash ? t('这里的回忆可以恢复，原文件会继续安全保存。') : undefined"
    >
      <template v-if="!trash" #summary>
        <ul class="memory-summary">
          <li><b>{{ yearly.stats.media }}</b> {{ t("珍藏的瞬间") }}</li>
          <li><b>{{ yearly.stats.events }}</b> {{ t("写下的成长故事") }}</li>
          <li>
            <b>{{ (yearly.stats.people ?? yearly.stats.children) + (yearly.stats.pets || 0) }}</b>
            {{ t("人物与宠物档案") }}
          </li>
        </ul>
      </template>
      <template v-if="yearly.canEdit && !trash" #default>
        <button type="button" class="button" @click="openShare">
          <Link2 :size="16" aria-hidden="true" /> {{ t("分享时间线") }}
        </button>
        <button type="button" class="button" @click="dateDialog = true">
          <CalendarDays :size="16" aria-hidden="true" /> {{ t("添加日期") }}
        </button>
      </template>
    </PageHeading>
    <div class="timeline-controls">
      <div class="timeline-search">
        <div class="search-box">
          <Search :size="17" aria-hidden="true" />
          <input
            v-model="q"
            type="search"
            :placeholder="t('搜索批次、标题、地点')"
            :aria-label="t('搜索回忆')"
          />
        </div>
        <button v-if="!trash" type="button" class="button" @click="showSearch">
          <Sparkles :size="16" aria-hidden="true" /> {{ t(savedSearch ? "返回搜索结果" : "智能找回忆") }}
        </button>
        <button
          type="button"
          class="button"
          :class="{ pressed: filtersOpen || filterCount }"
          :aria-expanded="filtersOpen"
          aria-controls="timeline-filters"
          @click="filtersOpen = !filtersOpen"
        >
          <SlidersHorizontal :size="16" aria-hidden="true" /> {{ t("筛选") }}
          <span v-if="filterCount" class="filter-count">{{ filterCount }}</span>
        </button>
      </div>
      <div v-show="filtersOpen" id="timeline-filters" class="timeline-filter-panel">
        <div class="timeline-filter-fields">
          <label>
            {{ t("上传人") }}
            <select v-model="uploader" :aria-label="t('上传人')">
              <option value="">{{ t("全部上传人") }}</option>
              <option v-for="person in uploaders" :key="person.id" :value="String(person.id)">{{ accountName(person) }}</option>
            </select>
          </label>
          <label>
            {{ t("媒体类型") }}
            <select v-model="type">
              <option value="">{{ t("全部类型") }}</option>
              <option value="photo">{{ t("照片") }}</option>
              <option value="video">{{ t("视频") }}</option>
              <option value="live_photo">Live Photo</option>
            </select>
          </label>
          <label>
            {{ t("权限范围") }}
            <select v-model="restriction">
              <option value="">{{ t("不限") }}</option>
              <option value="sharing_blocked">{{ t(mediaRestrictionLabels.sharing_blocked) }}</option>
              <option v-if="yearly.isAdmin" value="admin_only">{{ t(mediaRestrictionLabels.admin_only) }}</option>
            </select>
          </label>
        </div>
        <label v-if="!trash" class="fold-shots">
          <input type="checkbox" v-model="foldShots" />{{ t("自动折叠密集连拍") }}
        </label>
        <p v-if="uploadersError" class="notice" role="alert">
          {{ uploadersError }} <button type="button" class="text-button" @click="loadUploaders">{{ t("重试") }}</button>
        </p>
        <div class="child-filter">
        <button v-if="yearly.user?.family_profile_id && !trash" class="button" :aria-pressed="yearly.selected.includes(yearly.user.family_profile_id)"
          @click="toggleMe">{{ t(yearly.selected.includes(yearly.user.family_profile_id) ? '移除我' : '有我一起') }}</button>
        <ChildPicker v-model="yearly.selected" all
          ><RouterLink
            v-if="yearly.canEdit"
            to="/children"
            class="add-child-link"
            ><Plus :size="15" /> {{ t("添加档案") }}
          </RouterLink></ChildPicker
        ><select
          v-if="yearly.selected.length > 1"
          v-model="match"
          class="compact-select"
          :aria-label="t('档案匹配方式')"
        >
          <option value="any">{{ t("包含任意所选档案") }}</option>
          <option value="all">{{ t("同时包含全部所选档案") }}</option>
        </select>
      </div>
      <MotionPager v-model="view" :tabs="[
        { value: 'calendar', label: t('按日历') },
        ...(!activeChild || growthChild ? [{ value: 'age', label: t('按年龄'), disabled: !growthChild?.birthday }] : []),
      ]">
      <template #calendar><div class="date-filters">
        <div class="date-mode" role="group" :aria-label="t('日期筛选方式')">
          <button
            v-for="mode in dateModes"
            :key="mode.value"
            :class="{ active: dateMode === mode.value }"
            :aria-pressed="dateMode === mode.value"
            @click="changeDateMode(mode.value)"
          >
            {{ t(mode.label) }}
          </button>
        </div>
        <div class="date-navigation">
          <button
            class="icon-button"
            :disabled="!dateValue"
            :aria-label="t('上一段日期')"
            @click="shiftDate(-1)"
          >
            <ArrowLeft :size="16" />
          </button>
          <DateField
            v-model="dateValue"
            :type="dateMode"
            :aria-label="t('筛选日期')"
          />
          <button
            class="icon-button"
            :disabled="!dateValue"
            :aria-label="t('下一段日期')"
            @click="shiftDate(1)"
          >
            <ArrowRight :size="16" />
          </button>
        </div>
        <div class="date-shortcuts">
          <button
            class="chip"
            :class="{ active: !dateValue }"
            @click="dateValue = ''"
          >
            {{ t("全部时间") }}
          </button>
          <button class="chip" @click="quickDate('today')">
            {{ t("今天") }}
          </button>
          <button class="chip" @click="quickDate('month')">
            {{ t("本月") }}
          </button>
          <button
            v-if="growthChild?.birthday"
            class="chip"
            @click="birthdayDate"
          >
            {{ t("出生当天") }}
          </button>
        </div>
      </div>
      </template><template #age><div class="age-stage-list">
        <button
          class="chip"
          :class="{ active: stage === -1 }"
          @click="stage = -1"
        >
          {{ t("全部年龄") }}</button
        ><button
          v-for="(s, i) in stages"
          :key="i"
          class="chip"
          :class="{ active: stage === i }"
          @click="stage = i"
        >
          {{ t(s.label) }}</button
        ><button class="text-button" @click="stageDialog = true">
          {{ t("设置阶段") }}
        </button>
      </div></template>
        </MotionPager>
      </div>
      <div v-if="filterCount || q" class="timeline-filter-summary">
        <ul v-if="filterSummary.length" :aria-label="t('已选筛选条件')">
          <li v-for="(label, index) in filterSummary" :key="index" class="chip">{{ label }}</li>
        </ul>
        <button type="button" class="text-button" @click="clearFilters">{{ t("清除筛选") }}</button>
      </div>
      <div class="timeline-result-bar">
        <p class="result-count" role="status">
          {{ loading ? t("正在加载…") : t("{p0} 条记录", { p0: total }) }}
        </p>
        <TimelineOrder v-model="timelineOrder" />
        <button
          v-if="yearly.canEdit && !trash"
          type="button"
          class="button small"
          :class="{ pressed: selection }"
          :aria-pressed="selection"
          @click="
            selection = !selection;
            selected = [];
            dragEnabled = false;
          "
        >
          <CheckSquare :size="15" aria-hidden="true" /> {{ t("多选") }}
        </button>
      </div>
    </div>
    <div v-if="growthChild && markers.length && !trash" class="milestone-bar">
      <span> {{ t("成长足迹") }} </span
      ><button v-for="m in markers" :key="m.title" @click="jump(m)">
        {{ ageLabel(m.title) }}<small>{{ localDate(m.date) }}</small></button
      ><button
        v-if="yearly.canEdit"
        @click="
          eventId = null;
          eventDate = day ? day + 'T00:00' : '';
          eventOpen = true;
        "
      >
        {{ t("＋ 写下里程碑") }}
      </button>
    </div>
    <div v-if="selection" class="selection-toolbar">
      <span>
        {{ t("已选") }} <b>{{ selected.length }}</b> {{ t("份回忆") }} </span
      ><button
        class="text-button"
        @click="
          selected = items.filter((m) => m.kind === 'media' && m.can_edit !== false).map((m) => m.id)
        "
      >
        {{ t("选择已加载影像") }}</button
      ><button
        class="button small desktop-only"
        :class="{ pressed: dragEnabled }"
        @click="
          sortDate = '';
          dragEnabled = !dragEnabled;
        "
      >
        <MousePointer2 :size="14" /> {{ t("框选模式") }}</button
      ><button
        class="button small"
        :disabled="!selected.length"
        @click="
          batchKids = [];
          batchOpen = true;
        "
      >
        {{ t("关联人物与宠物") }}</button
      ><button
        class="button small"
        :disabled="!selected.length"
        @click="openOrganize('name')"
      >
        <Pencil :size="14" /> {{ t("批量命名") }}</button
      ><button
        class="button small"
        :disabled="!selected.length"
        @click="moveIntoFolder"
      >
        <Folder :size="14" /> {{ t("移入文件夹") }}</button
      ><button
        class="button small"
        :disabled="!selected.length"
        @click="openOrganize('date')"
      >
        <FolderInput :size="14" /> {{ t("调整日期") }}</button
      ><button
        class="button primary small"
        :disabled="!selected.length"
        @click="newEvent"
      >
        <BookHeart :size="14" /> {{ t("创建成长日记") }}</button
      ><button
        class="icon-button"
        :aria-label="t('退出多选')"
        @click="
          selection = false;
          selected = [];
        "
      >
        <X :size="17" />
      </button>
    </div>
    <div v-if="error" class="error-panel" role="alert">
      <h3>{{ t("暂时没能翻开回忆") }}</h3>
      <p>{{ error }}</p>
      <button class="button" @click="load(!failedMore)">{{ t("重新加载") }}</button>
    </div>
    <div
      ref="grid"
      class="timeline-content"
      :class="{ 'drag-mode': dragEnabled }"
      @pointerdown="startDrag"
      @pointermove="moveDrag"
    >
      <TimelineMonths
        ref="timelineMonths"
        :days="groups"
        :disabled="
          selection || !!sortDate || !!draggedIds.length || !!folderDrag
        "
        v-slot="{ day: group }"
      >
        <div class="day-group" :id="`timeline-day-${group.date}`">
          <div class="date-heading">
            <span class="date-dot"></span>
            <h2>
              {{
                group.date === "unknown"
                  ? t("拍摄时间未知")
                  : localDate(group.date)
              }}
            </h2>
            <span>{{ group.media.length }} {{ t("条记录") }} </span>
            <details v-if="yearly.canEdit && !trash" class="daily-tools">
              <summary>
                <Ellipsis :size="18" aria-hidden="true" />
                {{ t("当日操作") }}
              </summary>
              <div class="day-actions">
              <label
                v-if="yearly.isAdmin && group.date !== 'unknown' && view === 'calendar'"
                class="checkbox-label day-share-option"
                :title="t('关闭后，这一天的全部内容仅管理员可见，也不会出现在任何分享链接中。')"
                ><input
                  type="checkbox"
                  :checked="daySharing[group.date] !== false"
                  :disabled="!!savingDaySharing"
                  @change="saveDaySharing(group.date, $event)"
                />{{ t("当天内容对家人可见并可通过外链分享") }}</label
              >
              <button
                v-if="group.date !== 'unknown'"
                class="button small"
                @click="appendToDate(group.date)"
              >
                <Plus :size="14" /> {{ t("追加") }}
              </button>
              <button
                class="text-button"
                :disabled="!group.files.length"
                :title="t('选择本日已加载的照片与视频')"
                @click="selectDay(group)"
              >
                {{ t("选本组") }}
              </button>
              <button
                v-if="group.date !== 'unknown'"
                class="text-button"
                @click="newFolder(group.date)"
              >
                <Folder :size="14" /> {{ t("新建文件夹") }}
              </button>
              <button
                class="text-button"
                :disabled="
                  orderSaving || group.orderable.some((item: any) => item.can_edit === false) || (!group.files.length && !group.folders.length)
                "
                @click="startSort(group.date)"
              >
                <GripVertical :size="14" />{{
                  sortDate === group.date ? t("完成排序") : t("排序")
                }}
              </button>
              <ElPopconfirm
                :width="280"
                :title="
                  t(
                    '恢复本日默认排序：文件夹置前，全部影像（含文件夹内）按拍摄时间从新到旧排列。其他日期不受影响。',
                  )
                "
                :confirm-button-text="t('恢复排序')"
                :cancel-button-text="t('取消')"
                @confirm="restoreDayOrder(group.date)"
                ><template #reference
                  ><button
                    class="text-button"
                    :disabled="orderSaving || group.orderable.some((item: any) => item.can_edit === false)"
                    :title="t('恢复本日全部影像的拍摄时间排序')"
                  >
                    <RotateCcw :size="14" /> {{ t("恢复默认排序") }}
                  </button></template
                ></ElPopconfirm
              >
              </div>
            </details>
          </div>
          <p v-if="sortDate === group.date" class="sort-instructions">
            {{
              orderSaving
                ? t("正在保存顺序…")
                : t(
                    "文件夹与影像可自由混排；拖到卡片左右两侧插入排序，拖到文件夹中间移入。多选影像可一起拖动。",
                  )
            }}
          </p>
          <div
            v-if="dragFromFolder && dragDay === group.date && draggedIds.length"
            class="day-drop-out"
            @dragover.prevent
            @drop.prevent.stop="dropToDay(group.date)"
          >
            {{ t("松开移回当天时间线") }}
          </div>
          <TransitionGroup
            tag="div"
            name="order-shift"
            class="media-grid"
            :class="{ 'order-preview': dragDay === group.date && dropTarget }"
          >
            <div
              v-for="m in selection || sortDate === group.date || expandedDays[group.date] ? group.display : group.display.slice(0, 8)"
              :key="m.kind + '-' + m.id"
              class="timeline-entry"
              :class="{
                'is-order-dragging':
                  m.kind === 'folder'
                    ? folderDrag === m.id
                    : m.kind === 'media' && draggedIds.includes(m.id),
                'sortable-entry':
                  yearly.canEdit && m.can_edit !== false &&
                  !trash &&
                  view === 'calendar' &&
                  !dragEnabled &&
                  m.kind !== 'event',
                'drop-into-folder': m.kind === 'folder' && dropFolder === m.id,
                'drop-before':
                  dropTarget?.kind === m.kind &&
                  dropTarget?.id === m.id &&
                  dropTarget?.placement === 'before',
                'drop-after':
                  dropTarget?.kind === m.kind &&
                  dropTarget?.id === m.id &&
                  dropTarget?.placement === 'after',
              }"
              :draggable="
                yearly.canEdit && m.can_edit !== false &&
                !trash &&
                view === 'calendar' &&
                !dragEnabled &&
                m.kind !== 'event' &&
                !orderSaving
              "
              @dragstart="startOrderDrag($event, m, group)"
              @dragenter="dragOver($event, m, group)"
              @dragover="dragOver($event, m, group)"
              @dragleave="
                if (
                  m.kind === 'folder' &&
                  dropFolder === m.id &&
                  !($event.currentTarget as HTMLElement).contains(
                    $event.relatedTarget as Node,
                  )
                ) {
                  dropFolder = null;
                }
              "
              @drop.prevent="dropOrder(m, group)"
              @dragend="endOrderDrag"
            >
              <div
                v-if="sortDate === group.date && m.kind !== 'event' && m.can_edit !== false"
                class="sort-entry-tools"
              >
                <GripVertical :size="16" /><button
                  class="text-button"
                  :disabled="
                    orderSaving ||
                    (group.orderable[0]?.id === m.id &&
                      group.orderable[0]?.kind === m.kind)
                  "
                  @click="moveOne(m, group, -1)"
                >
                  <ArrowLeft :size="13" /> {{ t("前移") }}</button
                ><button
                  class="text-button"
                  :disabled="
                    orderSaving ||
                    (group.orderable.at(-1)?.id === m.id &&
                      group.orderable.at(-1)?.kind === m.kind)
                  "
                  @click="moveOne(m, group, 1)"
                >
                  {{ t("后移") }} <ArrowRight :size="13" />
                </button>
              </div>
              <div
                v-if="m.kind === 'folder'"
                class="day-folder-card"
                role="button"
                tabindex="0"
                :aria-label="t('打开文件夹 {p0}', { p0: m.name })"
                :title="
                  dropFolder === m.id
                    ? t('松开移入 {p0} 份影像', { p0: draggedIds.length })
                    : yearly.canEdit
                      ? t('拖动标题排序；拖到两侧插入，中间移入影像')
                      : m.name
                "
                @click="folderId = m.id"
                @keydown.enter.self="folderId = m.id"
                @keydown.space.prevent.self="folderId = m.id"
              >
                <div class="folder-card-body media-visual">
                  <div class="folder-card-heading">
                    <Folder :size="23" /><b>{{ m.name }}</b><span v-if="m.can_edit === false" class="chip">{{ t("已锁定") }}</span>
                    <span
                      v-if="yearly.canEdit && m.can_edit !== false"
                      class="folder-drag-handle"
                      :title="t('拖动文件夹，可放在照片、视频之间')"
                      ><GripVertical :size="15"
                    /></span>
                  </div>
                  <div v-if="m.previews?.length" class="folder-thumbnails">
                    <div
                      v-for="preview in m.previews"
                      :key="preview.id"
                      :draggable="
                        yearly.canEdit && preview.can_edit !== false && !orderSaving && !dragEnabled
                      "
                      :aria-label="
                        t('拖动影像 {p0}', { p0: preview.title || preview.id })
                      "
                      @dragstart.stop="
                        startOrderDrag(
                          $event,
                          { ...preview, kind: 'media' },
                          group,
                        )
                      "
                    >
                      <MediaCard :media="preview" thumbnail :hide-lock="!yearly.canEdit" />
                    </div>
                  </div>
                  <div v-else class="folder-empty-preview">
                    <Folder :size="28" />
                  </div>
                </div>
              </div>
              <button
                v-else-if="m.kind === 'event'"
                class="timeline-diary"
                @click="!trash && ((eventId = m.id), (eventOpen = true))"
              >
                <EventCover :media-id="m.cover_media_id" /><BookHeart
                  :size="27"
                  stroke-width="1.3"
                /><span class="eyebrow"> {{ t("成长日记") }} </span>
                <h3>{{ m.title }}</h3>
                <p>{{ m.content }}</p>
                <small
                  >{{ localDate(m.start_at)
                  }}<template v-if="m.end_at">
                    — {{ localDate(m.end_at) }}</template
                  ></small
                >
                <div class="age-labels">
                  <span v-for="c in m.children" :key="c.id"
                    >{{ c.name
                    }}<template v-if="c.age_start">
                      · {{ ageLabel(c.age_start) }}</template
                    ><template v-if="c.age_end && c.age_end !== c.age_start">
                      ～ {{ ageLabel(c.age_end) }}</template
                    ></span
                  >
                </div>
                <small
                  >{{ m.media_ids.length }} {{ t("份回忆 · 全部事件媒体") }}
                </small></button
              ><MediaCard
                v-else
                :media="m"
                :hide-lock="!yearly.canEdit"
                :selection="selection"
                :selected="selected.includes(m.id)"
                @open="openMedia"
                @select="toggle"
                @longpress="longpress"
              />
              <div v-if="group.stacks.has(m.capture_stack)" class="shot-actions">
                <button class="text-button" :aria-expanded="expandedShots.has(m.capture_stack)" @click="toggleShots(m.capture_stack, group.date)">
                  {{ expandedShots.has(m.capture_stack) ? t("收起连拍") : t("展开连拍 · {count} 张", {count: group.stacks.get(m.capture_stack)!.length}) }}
                </button>
                <button v-if="expandedShots.has(m.capture_stack)" class="text-button" @click="setCover(m.capture_stack, m.id)">{{ t("设为封面") }}</button>
              </div>
              <button
                v-if="trash && yearly.canEdit && m.can_edit !== false"
                class="button small restore-button"
                @click="restore(m.id, m.kind)"
              >
                <RotateCcw :size="14" /> {{ t("恢复这份回忆") }}
              </button>
            </div>
          </TransitionGroup>
          <button v-if="group.display.length > 8 && !selection && sortDate !== group.date"
            class="button day-toggle" :aria-expanded="!!expandedDays[group.date]" @click="toggleDay(group.date)">
            {{ expandedDays[group.date] ? t("收起当天影像") : t("展开其余 {p0} 项", { p0: group.display.length - 8 }) }}
          </button>
        </div>
      </TimelineMonths>
      <div v-if="loading" class="media-grid loading-grid">
        <div v-for="i in 4" :key="i" class="media-card" aria-hidden="true">
          <div class="media-visual skeleton"></div>
        </div>
      </div>
      <EmptyState
        v-if="!items.length && !loading && !error"
        :title="
          trash
            ? t('回收站空空的')
            : q || yearly.selected.length || year || day || type || uploader
              ? t('还没有符合条件的回忆')
              : undefined
        "
        :description="
          trash
            ? t('每一份回忆，都在好好收藏。')
            : yearly.selected.length && !q && !year && !day && !type
              ? t(
                  '这个档案还没有关联影像。可在“全部人物与宠物”中多选已有影像后关联，也可以直接上传。',
                )
              : q || yearly.selected.length || year || day || type || uploader
                ? t('换个筛选条件，或为这个档案上传新的成长影像。')
                : undefined
        "
        ><RouterLink
          v-if="yearly.canEdit && !trash && !q && !filterCount"
          to="/upload"
          class="button primary"
          ><Upload :size="16" /> {{ t("上传第一份回忆") }} </RouterLink
        ><button v-else-if="q || filterCount" type="button" class="button" @click="clearFilters">
          {{ t("清除筛选") }}
        </button
        ><span v-if="!trash && !q && !filterCount" class="empty-footnote">
          {{ t("照片、视频、Live Photo · 原文件无损珍藏") }}
        </span></EmptyState
      >
    </div>
    <div class="load-more">
      <ScrollLoader
        v-if="nextCursor && !error"
        :loading="loading"
        :has-more="!!nextCursor"
        @load="next"
      />
      <span v-else-if="items.length && !loading">{{ t("— 这些日子，都在这里 —") }}</span>
    </div>
    <div
      v-if="rect"
      class="selection-rect"
      :style="{
        left: rect.left + 'px',
        top: rect.top + 'px',
        width: rect.width + 'px',
        height: rect.height + 'px',
      }"
    ></div>
    <AISearch v-if="savedSearch" :open="aiSearchOpen" :filters="savedSearch.filters" :initial-query="savedSearch.query"
      :read-only="!yearly.canEdit" @close="aiSearchOpen = false; savedSearch = undefined" @locate="locateSearchResult" />
    <ShareDialog
      :open="shareOpen"
      v-bind="shareInput"
      @close="shareOpen = false"
    />
    <MediaDetail
      :id="detail"
      @close="detail = null"
      @saved="
        load();
        yearly.load();
      "
    /><EventEditor
      :open="eventOpen"
      :event-id="eventId"
      :media-ids="selected"
      :initial-date="eventDate"
      @close="eventOpen = false"
      @saved="
        selected = [];
        selection = false;
        load();
      "
    />
    <FolderPanel
      :id="folderId"
      :owner-id="uploader ? Number(uploader) : undefined"
      :match="match"
      @close="folderId = null"
      @changed="load(true, true)"
    />
    <FolderMoveDialog
      :open="folderMoving"
      :day="folderMoveDay"
      :ids="selected"
      @close="folderMoving = false"
      @saved="
        selected = [];
        load(true, true);
      "
    />
    <MotionDialog v-model="folderCreate" :title="t('新建当天文件夹')" width="440px"
      ><form @submit.prevent="saveFolder">
        <p class="muted">
          {{ folderDay }} {{ t("· 文件夹仅用于整理当天影像") }}
        </p>
        <label>
          {{ t("文件夹名称") }}
          <input
            v-model="folderName"
            maxlength="255"
            :placeholder="t('例如：出生纪念、家人合影')"
        /></label>
        <div class="dialog-actions">
          <button
            class="button primary"
            :disabled="folderBusy || !folderName.trim()"
          >
            {{ t("创建文件夹") }}
          </button>
        </div>
      </form></MotionDialog
    >
    <MotionDialog v-model="batchOpen" :title="t('批量关联人物与宠物')" width="540px"
      ><p class="muted">
        {{ t("将调整已选") }} {{ selected.length }}
        {{ t("份回忆的关联，原文件保持独立保存。") }}
      </p>
      <label>
        {{ t("操作方式") }}
        <select v-model="batchMode">
          <option value="add">{{ t("追加关联") }}</option>
          <option value="remove">{{ t("解除所选档案的关联") }}</option>
          <option value="replace">{{ t("替换为所选档案（可清空）") }}</option>
        </select></label
      ><ChildPicker v-model="batchKids" />
      <div class="dialog-actions">
        <button class="button primary" @click="batch">
          {{ t("保存关联") }}
        </button>
      </div></MotionDialog
    >
    <MotionDialog v-model="dateDialog" :title="t('添加一个时间节点')" width="440px">
      <p class="muted">{{ t("选择日期，再把这一天的回忆一起上传。") }}</p>
      <label>
        {{ t("时间节点日期") }} <DateField v-model="newDate" type="date"
      /></label>
      <div class="dialog-actions">
        <button
          class="button primary"
          :disabled="!newDate"
          @click="appendToDate(newDate)"
        >
          {{ t("选择这一天的文件") }}
        </button>
      </div>
    </MotionDialog>
    <MotionDialog
      v-model="organizeOpen"
      :title="
        organizeAction === 'name' ? t('给所选回忆命名') : t('调整归档日期')
      "
      width="480px"
    >
      <p class="muted">
        {{ t("将应用到已选的") }} {{ selected.length }} {{ t("份回忆。") }}
      </p>
      <label v-if="organizeAction === 'name'">
        {{ t("批次名称") }}
        <input
          v-model="organizeName"
          maxlength="255"
          :placeholder="t('例如：满月纪念；留空可清除批次名')"
      /></label>
      <template v-else
        ><label>
          {{ t("归档日期") }}
          <DateField
            v-model="organizeDate"
            type="date"
            :disabled="resetDate" /></label
        ><label class="checkbox-label"
          ><input v-model="resetDate" type="checkbox" />
          {{ t("恢复按各文件的拍摄日期归档") }}
        </label>
        <p class="muted">
          {{ t("归档日期用于时间线分组，拍摄时间和原始元数据单独保留。") }}
        </p></template
      >
      <div class="dialog-actions">
        <button
          class="button primary"
          :disabled="
            organizeSaving ||
            !selected.length ||
            (organizeAction === 'date' && !organizeDate && !resetDate)
          "
          @click="saveOrganization"
        >
          {{ organizeSaving ? t("正在保存…") : t("应用到所选回忆") }}
        </button>
      </div>
    </MotionDialog>
    <MotionDialog v-model="stageDialog" :title="t('自定义年龄阶段')" width="600px"
      ><p class="muted">
        {{ t("按真实日历月龄筛选，结束月龄不包含在本阶段内。") }}
      </p>
      <div v-for="(s, i) in stages" :key="i" class="stage-row">
        <input v-model="s.label" :aria-label="t('阶段名称')" /><input
          type="number"
          v-model.number="s.start"
          min="0"
          :aria-label="t('开始月龄')"
        /><span>～</span
        ><input
          type="number"
          v-model.number="s.end"
          min="1"
          :aria-label="t('结束月龄')"
        /><button class="icon-button" @click="stages.splice(i, 1)">
          <X :size="15" />
        </button>
      </div>
      <button
        class="text-button"
        @click="stages.push({ label: t('新的阶段'), start: 36, end: 48 })"
      >
        {{ t("＋ 添加阶段") }}
      </button>
      <div class="dialog-actions">
        <button class="button primary" @click="saveStages">
          {{ t("保存阶段") }}
        </button>
      </div></MotionDialog
    >
  </div>
</template>
<style scoped>
.folder-drag-handle {
  margin-left: auto;
  display: inline-flex;
  cursor: grab;
}
.sortable-entry .day-folder-card {
  cursor: grab;
}
.folder-card-heading {
  width: 100%;
  display: flex;
  align-items: center;
  gap: 7px;
}
.folder-thumbnails {
  display: grid;
  grid-template-columns: repeat(4, minmax(0, 1fr));
  gap: 4px;
  width: 100%;
  padding: 8px 0;
}
.folder-thumbnails > div {
  cursor: grab;
  min-width: 0;
}
.folder-thumbnails :deep(.media-card) {
  border-radius: 5px;
}
.folder-empty-preview {
  height: 58px;
  display: flex;
  align-items: center;
  gap: 8px;
}
.day-drop-out {
  padding: 16px;
  margin-bottom: 12px;
  border: 2px dashed var(--sage);
  border-radius: 10px;
  text-align: center;
  color: var(--sage);
  background: var(--sage-light);
}

.drop-into-folder .day-folder-card {
  border: 1px dashed var(--sage);
  background: color-mix(in srgb, var(--sage) 18%, var(--surface));
  box-shadow: 0 0 0 4px color-mix(in srgb, var(--sage) 12%, transparent);
}

.folder-card-body {
  padding: 10px;
  display: flex;
  flex-direction: column;
  justify-content: center;
  gap: 6px;
  background: transparent;
}
.day-folder-card {
  width: 100%;
  overflow: hidden;
  text-align: left;
  border: 1px solid transparent;
  border-radius: 9px;
  background: var(--surface-soft);
  color: var(--text);
  cursor: pointer;
}
.day-folder-card svg {
  color: #87996b;
}
.day-folder-card b {
  font-size: 14px;
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.folder-card-heading > svg {
  flex-shrink: 0;
}
.day-folder-card span {
  color: var(--muted);
  font-size: 12px;
}
.day-folder-card:where(:hover) {
  background: var(--surface-hover);
}

.timeline-search {
  display: grid;
  grid-template-columns: minmax(160px, 1fr) auto auto;
  gap: 8px;
}
.timeline-search .search-box {
  min-height: 44px;
  padding-inline: 14px;
}
.timeline-search .search-box input {
  width: 100%;
  font-size: 14px;
}
.timeline-search .button {
  min-height: 44px;
}
.filter-count {
  display: inline-grid;
  min-width: 20px;
  height: 20px;
  padding-inline: 4px;
  place-items: center;
  border-radius: 5px;
  background: var(--sage);
  color: var(--on-sage);
  font-variant-numeric: tabular-nums;
}
.timeline-filter-panel {
  margin-top: 10px;
  padding: 16px;
  border: 1px solid var(--line);
  border-radius: 10px;
  background: var(--surface);
}
.timeline-filter-fields {
  display: flex;
  flex-wrap: wrap;
  gap: 8px 12px;
  margin-bottom: 16px;
}
.timeline-filter-fields label {
  margin: 0;
  flex: 0 1 200px;
  min-width: 0;
}
.timeline-filter-summary {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 6px 12px;
  margin-top: 8px;
}
.timeline-filter-summary ul {
  display: flex;
  flex-wrap: wrap;
  gap: 5px;
  list-style: none;
  margin: 0;
  padding: 0;
}
.timeline-filter-summary li {
  overflow-wrap: anywhere;
}
.timeline-filter-summary .text-button {
  min-height: 36px;
}
.timeline-result-bar {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  justify-content: flex-end;
  gap: 6px 8px;
  padding-top: 12px;
}
.timeline-result-bar .result-count {
  margin: 0 auto 0 0;
}
.date-heading {
  position: relative;
  min-height: 44px;
}
.daily-tools {
  margin-inline-start: auto;
}
.daily-tools summary {
  list-style: none;
  display: flex;
  align-items: center;
  gap: 6px;
  min-height: 40px;
  padding-inline: 10px;
  border-radius: 6px;
  color: var(--sage);
  font-size: 12px;
  white-space: nowrap;
  cursor: pointer;
}
.daily-tools summary::-webkit-details-marker {
  display: none;
}
.daily-tools[open] summary,
.daily-tools summary:hover {
  background: var(--sage-light);
}
.date-heading:has(.daily-tools[open]) {
  padding-bottom: 2px;
  flex-wrap: wrap;
}
.daily-tools[open] {
  display: contents;
}
.daily-tools[open] summary {
  margin-inline-start: auto;
}
.day-actions {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 4px 13px;
  width: 100%;
  padding: 6px 10px;
  border: 1px solid var(--line);
  border-radius: 8px;
  background: var(--surface);
}
.day-share-option {
  min-height: 40px;
  margin: 0;
  white-space: nowrap;
}
.day-share-option input {
  width: 16px;
}
.day-actions .text-button {
  min-height: 40px;
  white-space: nowrap;
}
.selection-toolbar {
  flex-wrap: wrap;
}
.media-grid {
  display: grid;
  grid-template-columns: repeat(auto-fill, minmax(155px, 1fr));
  gap: 12px;
  columns: auto;
  align-items: start;
}
.media-grid > div {
  margin-bottom: 0;
  min-width: 0;
}
.day-toggle { width: 100%; min-height: 44px; margin-top: 12px; }
.day-group {
  margin-bottom: 34px;
}
.sort-instructions {
  margin: -5px 0 16px;
  font-size: 12px;
  color: var(--sage);
}
.sortable-entry {
  cursor: grab;
  border-radius: 9px;
}
.order-shift-move {
  transition: transform 240ms cubic-bezier(0.22, 1, 0.36, 1);
}
.timeline-entry > * {
  transition:
    translate 180ms ease-out,
    scale 180ms ease-out,
    opacity 180ms ease-out;
}
.order-preview
  .timeline-entry:not(.is-order-dragging):has(~ .is-order-dragging)
  > * {
  translate: -10px 0;
}
.order-preview .is-order-dragging ~ .timeline-entry:not(.is-order-dragging) > * {
  translate: 10px 0;
}
.sort-entry-tools {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 8px;
  background: var(--sage-light);
  color: var(--sage);
  border-radius: 8px 8px 0 0;
}
.sort-entry-tools button {
  display: flex;
  align-items: center;
  gap: 4px;
}
.drop-before {
  box-shadow: -4px 0 0 var(--sage);
}
.is-order-dragging {
  outline: 2px dashed var(--sage);
  outline-offset: 3px;
}
.is-order-dragging > * {
  opacity: 0.4;
  scale: 0.94;
}
.drop-after {
  box-shadow: 4px 0 0 var(--sage);
}
@media (max-width: 700px) {
  .timeline-search {
    grid-template-columns: minmax(0, 1fr) auto;
  }
  .timeline-search .search-box {
    grid-column: 1 / -1;
  }
  .timeline-search .search-box input {
    font-size: 16px;
  }
  .timeline-search .button {
    justify-self: start;
  }
  .timeline-search .button:last-child {
    justify-self: end;
  }
  .timeline-filter-fields label {
    flex: 1 1 120px;
  }
  .daily-tools summary,
  .day-actions .button,
  .day-actions .text-button,
  .day-share-option {
    min-height: 44px;
  }
  .media-grid {
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 10px;
  }
  .date-heading {
    flex-wrap: wrap;
    gap: 8px;
  }
  .sort-entry-tools {
    padding: 7px 5px;
  }
  .sort-entry-tools > svg {
    display: none;
  }
  .sort-instructions {
    font-size: 11px;
    line-height: 1.7;
  }
}
</style>
