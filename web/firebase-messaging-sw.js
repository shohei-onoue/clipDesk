// プッシュ通知を受け取って表示し、タップされたらアプリを開く。
// アプリを閉じていても動く。送る側は functions/、受け取り先の登録は lib/data/push_service.dart。

// lib/core/push/push_platform_web.dart と同じ名前にする。
const CACHE_NAME = 'clipdesk-push';
const OPENED_KEY = '/__opened_notification';

self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (event) => event.waitUntil(self.clients.claim()));

self.addEventListener('push', (event) => {
  let data = {};
  try {
    data = (event.data && event.data.json().data) || {};
  } catch (e) {
    console.warn('通知の内容を読めませんでした', e);
  }
  // 受け取ったら必ず表示する（表示しないと、ブラウザが通知の許可を取り消すことがある）。
  event.waitUntil(self.registration.showNotification(data.title || 'Clip Desk', {
    body: data.body || '新しい通知があります',
    icon: '/icons/clipdesk-192.png',
    tag: data.notificationId || undefined,
    data: {
      requestId: data.requestId || '',
      notificationId: data.notificationId || '',
      type: data.type || '',
      recipientUid: data.recipientUid || '',
    },
  }));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  event.waitUntil((async () => {
    // アプリがどの状態でも受け取れるように、タップされた内容を残してから開く。
    // 残せなくても、アプリは開く。
    try {
      const cache = await caches.open(CACHE_NAME);
      await cache.put(OPENED_KEY, new Response(
        JSON.stringify({ ...(event.notification.data || {}), at: Date.now() })));
    } catch (e) {
      console.warn('タップされた通知を残せませんでした', e);
    }
    const windows = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    if (windows.length > 0) {
      try {
        windows[0].postMessage({ type: 'clipdesk-open' });
        await windows[0].focus();
        return;
      } catch (e) {
        console.warn('開いている画面に切り替えられませんでした', e);
      }
    }
    await self.clients.openWindow('/');
  })());
});
