// Cloak and Lantern service worker: shows push notifications (the installed app on a locked phone)
// and brings the game back to the front when a notification is tapped.
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));

self.addEventListener('push', e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (err) { d = { title: 'Cloak and Lantern', body: e.data ? e.data.text() : '' }; }
  // iPhones withdraw permission if a push arrives and nothing is shown, so always show it
  e.waitUntil(self.registration.showNotification(d.title || 'Cloak and Lantern', {
    body: d.body || 'Something is happening in the castle.',
    tag: d.tag || 'cloak',
    renotify: true,
    icon: 'icon-192.png',
    badge: 'icon-192.png',
    data: { url: './' }
  }));
});

self.addEventListener('notificationclick', e => {
  e.notification.close();
  e.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(list => {
      for (const c of list) { if ('focus' in c) return c.focus(); }
      if (self.clients.openWindow) return self.clients.openWindow('./');
    })
  );
});
