<script setup lang="ts">
import { ref, watch, onBeforeUnmount } from "vue";
import { api } from "../lib/api";
import { mediaResource, releaseMediaResource, waitForThumbnail } from "../lib/media-resource";
const props = defineProps<{ child: any }>(),
  url = ref(""),
  failed = ref(false);
watch(
  () => props.child.avatar_media_id,
  async (id, _, onCleanup) => {
    const request = new AbortController();
    onCleanup(() => request.abort());
    url.value = "";
    failed.value = false;
    if (!id) return;
    try {
      const media = await api("/media/" + id);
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
  <span class="child-avatar" :style="{ '--child-color': child.theme_color }"
    ><img
      v-if="url && !failed"
      :src="url"
      :alt="child.nickname || child.name"
      @error="failed = true"
    /><template v-else>{{
      (child.nickname || child.name).slice(0, 1)
    }}</template></span
  >
</template>
