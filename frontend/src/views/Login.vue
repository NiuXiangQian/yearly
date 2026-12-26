<script setup lang="ts">
import { inboxRoute } from "../lib/upload-batches";
import LanguageSwitch from "../components/LanguageSwitch.vue";
import { t } from "../lib/i18n";
import { ref, onMounted } from "vue";
import { useRouter } from "vue-router";
import { ShieldCheck, ArrowRight } from "lucide-vue-next";
import { api, post, setCSRF } from "../lib/api";
import { useYearly } from "../stores/yearly";
const brandIcon = import.meta.env.BASE_URL + "yearly-icon.png";
const albumCover = `${import.meta.env.BASE_URL}family-album-cover.webp`;
type SliderCaptcha = { id: string; image: string; piece: string; width: number; height: number; piece_size: number; environment: string };
const form = ref({ username: "", password: "" }),
  captcha = ref<SliderCaptcha | null>(null),
  position = ref<number | null>(null),
  environment = ref(""),
  error = ref(""),
  captchaError = ref(""),
  refreshing = ref(false),
  busy = ref(false);
const yearly = useYearly(),
  router = useRouter();
async function refresh() {
  if (refreshing.value) return;
  refreshing.value = true;
  captchaError.value = "";
  captcha.value = null;
  position.value = null;
  try {
    const c = await api<SliderCaptcha>("/auth/captcha");
    captcha.value = c;
    environment.value = c.environment;
  } catch (e) {
    captchaError.value = e instanceof Error ? e.message : t("加载失败");
  } finally {
    refreshing.value = false;
  }
}
onMounted(refresh);

function placeCard(event: PointerEvent) {
  const track = event.currentTarget as HTMLElement;
  if (!captcha.value || busy.value || !event.isPrimary) return;
  if (event.type === "pointerdown") {
    if (event.button !== 0) return;
    track.setPointerCapture(event.pointerId);
  } else if (!track.hasPointerCapture(event.pointerId)) return;
  const { left, width } = track.getBoundingClientRect();
  const pieceWidth = width * captcha.value.piece_size / captcha.value.width;
  const fraction = (event.clientX - left - pieceWidth / 2) / (width - pieceWidth);
  position.value = Math.round(1000 * Math.min(1, Math.max(0, fraction)));
}

function moveCard(event: KeyboardEvent) {
  if (busy.value) return;
  const current = position.value ?? 0;
  const moves: Record<string, number> = {
    ArrowLeft: current - 15, ArrowDown: current - 15,
    ArrowRight: current + 15, ArrowUp: current + 15, Home: 0, End: 1000,
  };
  if (moves[event.key] === undefined) return;
  event.preventDefault();
  position.value = Math.min(1000, Math.max(0, moves[event.key]));
}

async function login() {
  if (busy.value || refreshing.value || !captcha.value || position.value === null) return;
  error.value = "";
  busy.value = true;
  try {
    yearly.user = await post("/auth/login", {
      ...form.value,
      captcha_id: captcha.value.id,
      captcha_position: position.value,
    });
    setCSRF(yearly.user.csrf_token);
    const query = router.currentRoute.value.query;
    router.replace(query.inbox === "1" ? inboxRoute(query.batch_id) : "/");
  } catch (e) {
    error.value = e instanceof Error ? e.message : t("操作失败");
    await refresh();
  } finally {
    busy.value = false;
  }
}
</script>
<template>
  <div class="login-page">
    <div class="login-stage">
      <LanguageSwitch />
    </div>
    <section class="login-story">
      <div class="brand">
        <img class="brand-symbol" :src="brandIcon" alt="" width="38" height="38" />
        <span>Yearly</span>
      </div>
      <div class="login-copy">
        <p class="login-headline">
          {{ t("日子慢慢过，") }} <br />
          {{ t("成长好好记。") }}
        </p>
        <p>
          {{ t("从第一次微笑，到每一个平凡的今天。") }} <br />
          {{ t("把一家人的时光，珍藏在一起。") }}
        </p>
      </div>
      <img class="login-cover" :src="albumCover" alt="" width="1400" height="1050" />
    </section>
    <section class="login-form">
      <div>
        <span
          v-if="environment"
          class="environment-badge login-environment"
          :class="{ testing: environment === 'test' }"
          >{{ environment === "test" ? t("测试环境") : t("正式环境") }}</span
        >
        <h1>{{ t("欢迎回家") }}</h1>
        <p class="muted">{{ t("登录，翻开属于你们的成长故事。") }}</p>
        <form @submit.prevent="login" @keydown.enter="$event.isComposing && $event.preventDefault()">
          <label>
            {{ t("用户名") }}
            <input
              v-model="form.username"
              name="username"
              autocomplete="username"
              required
              :placeholder="t('输入家庭账户')" /></label
          ><label>
            {{ t("密码") }}
            <input
              v-model="form.password"
              name="password"
              type="password"
              autocomplete="current-password"
              required
              :placeholder="t('输入密码')" /></label
          ><div class="login-captcha">
            <div class="captcha-heading">
              <span id="login-captcha-label">{{ t("拖动卡片对准缺口") }}</span>
              <button
                type="button"
                :disabled="busy || refreshing"
                @click="refresh"
              >
                {{ refreshing ? t("正在加载…") : t("换一道验证") }}
              </button>
            </div>
            <div
              v-if="captcha"
              class="captcha-track"
              role="slider"
              :tabindex="busy ? -1 : 0"
              :aria-disabled="busy"
              aria-labelledby="login-captcha-label"
              aria-valuemin="0"
              aria-valuemax="1000"
              :aria-valuenow="position ?? 0"
              :style="{ aspectRatio: captcha.width + ' / ' + captcha.height }"
              @pointerdown="placeCard"
              @pointermove="placeCard"
              @keydown="moveCard"
            >
              <img class="captcha-backdrop" :src="captcha.image" alt="" draggable="false" />
              <img
                class="captcha-piece"
                :src="captcha.piece"
                alt=""
                draggable="false"
                :style="{
                  width: (100 * captcha.piece_size / captcha.width) + '%',
                  left: ((position ?? 0) * (1 - captcha.piece_size / captcha.width) / 10) + '%',
                }"
              />
            </div>
            <p v-if="captchaError" id="login-captcha-error" class="notice" role="alert">{{ captchaError }}</p>
          </div>
          <p v-if="error" class="notice" role="alert">{{ error }}</p>
          <button type="submit" class="button primary login-submit" :disabled="busy || refreshing || !captcha || position === null">
            {{ busy ? t("正在登录…") : t("进入我的家庭")
            }}<ArrowRight :size="17" />
          </button>
        </form>
        <div class="login-safety">
          <ShieldCheck :size="17" /> {{ t("私人家庭空间，仅受邀成员可见") }}
        </div>
        <p class="login-help">
          {{ t("首次使用请通过服务器管理命令创建管理员。") }} <br />
          {{ t("账户由家庭管理员邀请，公开注册已关闭。") }}
        </p>
      </div>
    </section>
  </div>
</template>
