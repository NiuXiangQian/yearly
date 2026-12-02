<script setup lang="ts">
import { t } from "../lib/i18n";
import { ref, watch, onBeforeUnmount } from "vue";
import { api } from "../lib/api";
import { mediaResource, releaseMediaResource, waitForThumbnail } from "../lib/media-resource";
const props = defineProps<{ mediaId: number | null }>();
const url = ref(""),
  failed = ref(false);
watch(
  () => props.mediaId,
  async (id, _, onCleanup) => {
    const request = new AbortController();
    onCleanup(() => request.abort());
    url.value = "";
    failed.value = false;
    if (!id) return;
    try {
      const media = await api(`/media/${id}`);
      const file =
        media.files.find((f: any) => f.file_role === "preview") ||
        media.files.find((f: any) => f.file_role === "original");
      if (file && !request.signal.aborted) {
        const resource = await waitForThumbnail(
          () => mediaResource(id, file.id, "thumbnail"), request.signal,
        );
        if (request.signal.aborted) releaseMediaResource(resource.url);
        else url.value = resource.url || "";
      }
    } catch {
      if (!request.signal.aborted) failed.value = true;
    }
  },
  { immediate: true },
);
onBeforeUnmount(() => releaseMediaResource(url.value));
watch(url, (_, previous) => releaseMediaResource(previous));
</script>
<template>
  <img
    v-if="url && !failed"
    class="event-cover-image"
    :src="url"
    :alt="t('成长日记自定义封面')"
    loading="lazy"
    @error="failed = true"
  />
</template>
