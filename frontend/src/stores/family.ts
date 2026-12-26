import { defineStore } from "pinia";
import { computed, ref } from "vue";
import { api, post } from "../lib/api";
import { useYearly } from "./yearly";

interface Summary { unread: number; latest_id: number }
export const useFamily = defineStore("family", () => {
  const yearly = useYearly();
  const scope = computed(() => yearly.user?.id ? "family:" + import.meta.env.BASE_URL + ":" + yearly.user.id : "");
  const unread = ref(0), latest = ref(0);
  const selection = ref<number[]>([]);
  let revision = 0;

  function reset() {
    revision++;
    selection.value = [];
    unread.value = 0;
    latest.value = 0;
  }
  function update(value: Summary, account: string) {
    if (!account || account !== scope.value) return;
    revision++;
    unread.value = value.unread;
    latest.value = value.latest_id;
  }
  async function refresh() {
    const account = scope.value, ticket = revision;
    if (!account) return;
    const value = await api<Summary>("/family/updates/summary", { cache: "no-store" });
    if (ticket === revision) update(value, account);
  }
  async function read(ids: number[]) {
    const account = scope.value;
    for (let i = 0; i < ids.length; i += 200) {
      if (account !== scope.value) return;
      const data = await post<Summary>("/family/updates/read", { ids: ids.slice(i, i + 200) }, { invalidateLists: false });
      update(data, account);
    }
  }
  return { scope, unread, latest, selection, reset, update, refresh, read };
});
