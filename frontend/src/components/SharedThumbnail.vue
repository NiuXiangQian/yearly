<script setup lang="ts">
import { computed, ref, onMounted, onBeforeUnmount } from "vue";
import { Play, ImageOff } from "lucide-vue-next";
import { cachedMediaResource, releaseMediaResource, waitForThumbnail, type SharedMedia } from "../lib/media-resource";
import { formatVideoTime } from "../lib/media-time";
import { t } from "../lib/i18n";
import LivePhotoIcon from "./LivePhotoIcon.vue";
const props = defineProps<{ base: string; media: SharedMedia }>();
const duration = computed(() =>
  props.media.duration_ms ? formatVideoTime(props.media.duration_ms / 1000) : "",
);
const root = ref<HTMLElement>(),
  url = ref(""),
  failed = ref(false),
  loaded = ref(false);
const thumbnailRequest = new AbortController();
let observer: IntersectionObserver;
onMounted(() => {
  observer = new IntersectionObserver(
    async (entries) => {
      if (!entries[0].isIntersecting) return;
      observer.disconnect();
      try {
        const path = `${props.base}/media/${props.media.id}/url?purpose=thumbnail`;
        const resource = await waitForThumbnail(
          () => cachedMediaResource(path, true), thumbnailRequest.signal,
        );
        if (thumbnailRequest.signal.aborted) releaseMediaResource(resource.url);
        else {
          url.value = resource.url || "";
          failed.value = resource.status === "failed";
        }
      } catch {
        failed.value = true;
      }
    },
    { rootMargin: "100px" },
  );
  if (root.value) observer.observe(root.value);
});
onBeforeUnmount(() => {
  thumbnailRequest.abort();
  observer?.disconnect();
  releaseMediaResource(url.value);
});
</script>
<template>
  <div ref="root" class="shared-thumb">
    <img
      v-if="url && !failed"
      :src="url"
      class="preview-image"
      :class="{ 'is-loaded': loaded }"
      @load="loaded = true"
      :alt="media.title || t('影像预览')"
      loading="lazy"
      referrerpolicy="no-referrer"
      @error="failed = true"
    />
    <div
      v-if="!loaded || failed"
      class="thumb-placeholder"
      :class="{ skeleton: !failed }"
    >
      <ImageOff v-if="failed" :size="24" />
    </div>
    <span v-if="media.media_type === 'video'" class="type-icon shared-video-badge"
      :class="{ 'above-caption': media.title.trim() }"
      :aria-label="duration ? `${t('视频')} ${duration}` : t('视频')" role="img"
    ><Play :size="13" fill="currentColor" aria-hidden="true" />{{ duration }}</span>
    <span
      v-else-if="media.media_type === 'live_photo'"
      class="type-icon shared-live-badge"
      role="img"
      :aria-label="t('实况照片')"
    ><LivePhotoIcon width="14" height="14" /> LIVE</span>
  </div>
</template>
<style scoped>
.shared-thumb {
  aspect-ratio: 4/3;
  position: relative;
  overflow: hidden;
  border-radius: 14px;
  background: var(--surface-soft);
}
.shared-thumb img {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
  object-fit: contain;
  display: block;
}
.thumb-placeholder {
  position: absolute;
  inset: 0;
  display: grid;
  place-items: center;
  color: var(--muted);
}
.type-icon {
  position: absolute;
  bottom: 7px;
  right: 7px;
  z-index: 1;
  color: var(--text);
  background: color-mix(in srgb, var(--surface) 90%, transparent);
  backdrop-filter: blur(8px);
  pointer-events: none;
}
.shared-video-badge {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 4px;
  min-width: 28px;
  height: 28px;
  padding: 0 7px;
  border-radius: 999px;
  font-size: 12px;
  font-weight: 600;
  font-variant-numeric: tabular-nums;
  white-space: nowrap;
}
.shared-video-badge.above-caption { top: 7px; bottom: auto; }
.shared-live-badge {
  right: auto;
  left: 7px;
  bottom: 7px;
  z-index: 1;
  display: inline-flex;
  align-items: center;
  gap: 4px;
  padding: 4px 7px;
  border-radius: 999px;
  font-size: 10px;
  line-height: 1;
  font-weight: 600;
  pointer-events: none;
}
</style>
