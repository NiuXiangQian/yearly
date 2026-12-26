<script setup lang="ts">
import { ref, watch } from "vue";
import { api } from "../lib/api";
import { t } from "../lib/i18n";
import { useFamily } from "../stores/family";

const family = useFamily();
const supported = "Notification" in window && "PushManager" in window && "serviceWorker" in navigator;
const onIOS = /iPad|iPhone|iPod/.test(navigator.userAgent) ||
  (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);
const needsHome = onIOS && !window.matchMedia("(display-mode: standalone)").matches;
const enabled = ref(false), available = ref(false), busy = ref(false), error = ref("");
let registration: ServiceWorkerRegistration | undefined, key = "";
let revision = 0;

async function prepare() {
  const ticket = ++revision;
  enabled.value = available.value = false;
  error.value = "";
  if (!family.scope || needsHome || !supported) return;
  busy.value = true;
  try {
    const status = await api("/family/push", { cache: "no-store" });
    if (!status.available || ticket !== revision) return;
    await navigator.serviceWorker.register(import.meta.env.BASE_URL + "family-sw.js");
    const worker = await navigator.serviceWorker.ready;
    const subscribed = await worker.pushManager.getSubscription();
    if (ticket !== revision) return;
    registration = worker;
    key = status.public_key;
    available.value = true;
    enabled.value = status.enabled && !!subscribed && Notification.permission === "granted";
  } catch {
    if (ticket === revision) error.value = t("无法获取推送状态，请重试。");
  } finally {
    if (ticket === revision) busy.value = false;
  }
}

async function toggle() {
  if (!registration || busy.value) return;
  const ticket = revision, worker = registration;
  busy.value = true;
  error.value = "";
  try {
    if (enabled.value) {
      await api("/family/push", { method: "DELETE", invalidateLists: false });
      if (ticket !== revision) return;
      enabled.value = false;
      const subscription = await worker.pushManager.getSubscription();
      if (ticket === revision) await subscription?.unsubscribe();
      return;
    }
    if (await Notification.requestPermission() !== "granted") throw new Error();
    if (ticket !== revision) return;
    const bytes = Uint8Array.from(atob(key.replace(/-/g, "+").replace(/_/g, "/") + "="), c => c.charCodeAt(0));
    const subscription = await worker.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: bytes });
    if (ticket !== revision) return;
    await api("/family/push", { method: "PUT", body: JSON.stringify(subscription.toJSON()), invalidateLists: false });
    if (ticket === revision) enabled.value = true;
  } catch (e) {
    if (ticket !== revision) return;
    error.value = Notification.permission === "denied" ? t("请在浏览器设置中允许通知。")
      : e instanceof Error && e.message ? e.message : t("设置未完成，请重试。");
  } finally {
    if (ticket === revision) busy.value = false;
  }
}
watch(() => family.scope, prepare, { immediate: true });
</script>
<template>
  <details class="family-push" :open="!!error">
    <summary>{{ t("通知设置") }}<span v-if="enabled"> · {{ t("网页推送已开启") }}</span></summary>
    <p class="muted">{{ t("只显示其他家人新上传、你有权查看的影像。") }}</p>
    <p v-if="needsHome" class="muted">{{ t("需要锁屏提醒？在 Safari 的分享菜单选择“添加到主屏幕”，从主屏幕打开后登录并开启通知。") }}</p>
    <label v-else-if="available">
      <input type="checkbox" :checked="enabled" :disabled="busy" @click.prevent="toggle" />
      {{ t("此设备接收网页推送") }}
    </label>
    <span v-if="busy" role="status">{{ t("处理中…") }}</span>
    <p v-if="error" role="alert">{{ error }}
      <button v-if="!available" class="button" @click="prepare">{{ t("重试") }}</button>
    </p>
  </details>
</template>
<style scoped>
.family-push { display:block; padding:0; margin:0; }
.family-push summary { cursor:pointer; color:var(--sage); font-size:14px; line-height:44px; }
.family-push p { line-height:1.6; }
.family-push label { flex-direction:row; margin:0; }
</style>
