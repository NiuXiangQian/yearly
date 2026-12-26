// This worker does not intercept requests or cache any family media.
function validBatch(value) {
  return typeof value === "string" && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/.test(value);
}

self.addEventListener("push", event => {
  const data = event.data?.json();
  if (data?.kind !== "family-upload" || !Array.isArray(data.batches)) return;
  const english = self.navigator.language?.startsWith("en");
  event.waitUntil(Promise.all(data.batches.map(batch => {
    const { batch_id, uploader, photos, videos } = batch;
    if (!validBatch(batch_id)) return;
    const counts = [];
    if (photos) counts.push(english ? photos + (photos === 1 ? " photo" : " photos") : photos + " 张照片");
    if (videos) counts.push(english ? videos + (videos === 1 ? " video" : " videos") : videos + " 个视频");
    const title = uploader + (english ? " uploaded " : "上传了 ") + counts.join(english ? " and " : "和 ");
    return self.registration.showNotification(title, {
      body: english ? "Tap to view this upload." : "点按查看本次上传",
      icon: new URL("yearly-icon.png", self.registration.scope).href,
      tag: "yearly-family-" + batch_id,
      data: { batch_id },
    });
  })));
});

self.addEventListener("notificationclick", event => {
  event.notification.close();
  const id = event.notification.data?.batch_id;
  if (!validBatch(id)) return;
  const url = new URL("family?batch_id=" + id, self.registration.scope).href;
  event.waitUntil((async () => {
    const pages = await self.clients.matchAll({ type: "window", includeUncontrolled: true });
    const inbox = pages.find(page => page.url === url);
    if (!inbox) return self.clients.openWindow(url);
    inbox.postMessage({ kind: "refresh-family" });
    return inbox.focus();
  })());
});
