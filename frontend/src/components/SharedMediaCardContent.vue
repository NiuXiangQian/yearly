<script setup lang="ts">
import SharedThumbnail from "./SharedThumbnail.vue";
import { ageLabel, locale, t } from "../lib/i18n";
import type { SharedMedia } from "../lib/media-resource";

defineProps<{
  base: string;
  media: SharedMedia;
}>();
</script>

<template>
  <div class="shared-media-image">
    <SharedThumbnail :base="base" :media="media" />
    <span
      v-if="media.title.trim()"
      class="shared-caption"
      :class="{ 'with-live-badge': media.media_type === 'live_photo' }"
    >{{ media.title }}</span>
  </div>
  <div class="shared-media-meta">
    <span class="shared-media-visit-count">{{ t("浏览 {count} 次", { count: media.visit_count.toLocaleString(locale) }) }}</span>
    <span v-if="media.child_ages?.length" class="shared-child-ages">
      <span v-for="({ name, age }, index) in media.child_ages" :key="index">
        {{ name }} · {{ ageLabel(age) }}
      </span>
    </span>
  </div>
</template>

<style scoped>
.shared-media-image {
  display: block;
  position: relative;
}
.shared-caption {
  display: block;
  position: absolute;
  left: 0;
  right: 0;
  bottom: 0;
  border-radius: 0 0 14px 14px;
  background: linear-gradient(transparent, #000b);
  color: white;
  pointer-events: none;
  padding: 24px 10px 10px;
  font-size: 12px;
  overflow: hidden;
  white-space: nowrap;
  text-overflow: ellipsis;
}
.shared-caption.with-live-badge {
  padding-left: 68px;
}
.shared-media-meta {
  padding: 5px 0 0;
  color: var(--muted);
  font-size: 12px;
  line-height: 1.5;
  overflow-wrap: anywhere;
}
.shared-media-visit-count { font-variant-numeric: tabular-nums; }
.shared-child-ages, .shared-child-ages > span {
  display: block;
}
</style>
