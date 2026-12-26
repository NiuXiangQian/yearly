// This worker does not intercept requests or cache any family media.
self.addEventListener("push", event => {
  const english = self.navigator.language?.startsWith("en");
  event.waitUntil(self.registration.showNotification(english ? "Family album" : "家庭相册", {
    body: english ? "Your family added new memories. Tap to view." : "家人有新上传，点按查看。",
    icon: new URL("yearly-icon.png", self.registration.scope).href,
    tag: "yearly-family",
  }));
});

self.addEventListener("notificationclick", event => {
  event.notification.close();
  const url = new URL("family", self.registration.scope).href;
  event.waitUntil((async () => {
    const pages = await self.clients.matchAll({ type: "window", includeUncontrolled: true });
    const inbox = pages.find(page => page.url === url);
    if (!inbox) return self.clients.openWindow(url);
    inbox.postMessage({ kind: "refresh-family" });
    return inbox.focus();
  })());
});
