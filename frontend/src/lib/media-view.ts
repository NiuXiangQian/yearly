import { onBeforeUnmount, onMounted, watch } from "vue";
import { post } from "./api";

// A retry or quality switch stays within the same view. Closing or paging starts a new one.
export function useMediaView(current: () => number | undefined, viewed?: (id: number) => void, base = "") {
  let ready: number | undefined, counted = false;
  watch(current, () => { ready = undefined; counted = false; }, { flush: "sync" });
  function report() {
    if (!ready || ready !== current() || counted || document.hidden) return;
    const id = ready;
    counted = true;
    viewed?.(id);
    void post(`${base}/media/${id}/visits`, {}, { invalidateLists: false, keepalive: true }).catch(() => {});
  }
  onMounted(() => document.addEventListener("visibilitychange", report));
  onBeforeUnmount(() => document.removeEventListener("visibilitychange", report));
  return () => {
    ready = current();
    report();
  };
}
