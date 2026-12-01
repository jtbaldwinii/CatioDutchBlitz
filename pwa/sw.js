const offlineCachePrefix = 'catio-offline-';
const offlineCache = offlineCachePrefix + 'v1';
const offlinePage = '/offline.html';

self.addEventListener('install', event => {
  event.waitUntil(caches.open(offlineCache).then(cache => {
    return cache.add(new Request(offlinePage, {cache: 'reload'}));
  }).then(() => self.skipWaiting()));
});

self.addEventListener('activate', event => {
  event.waitUntil(caches.keys().then(keys => Promise.all(
    keys.filter(key => key.startsWith(offlineCachePrefix) && key !== offlineCache)
      .map(key => caches.delete(key))
  )).then(() => clients.claim()));
});

self.addEventListener('fetch', event => {
  const request = event.request;
  if (request.method !== 'GET' || request.mode !== 'navigate' ||
      new URL(request.url).origin !== self.location.origin) return;

  event.respondWith(fetch(request).catch(async () => {
    const cache = await caches.open(offlineCache);
    return await cache.match(offlinePage) ?? Response.error();
  }));
});

function farkleNotification(data) {
  if (typeof data?.game !== 'string' ||
      !/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(data.game) ||
      !Number.isSafeInteger(data.version)) return null;
  const url = new URL('/',self.location.origin);
  url.searchParams.set('game','farkle');
  url.searchParams.set('id',data.game);
  return { url:url.href, tag:'farkle-turn-' + data.game + '-' + data.version };
}

self.addEventListener('push', event => {
  let target;
  let test;
  try {
    const data = event.data?.json();
    test = data?.test === true;
    target = test ? {url:new URL('/',self.location.origin).href,tag:'catio-push-test'} : farkleNotification(data);
  } catch {
    return;
  }
  if (!target) return;
  event.waitUntil(self.registration.showNotification(test ? 'Catio Games test notification' : 'Your Farkle turn', {
    body:test ? 'Notifications are working on this device.' : 'Open Catio Games to play.',
    icon:'/icons/catio-192.png',
    tag:target.tag,
    data:{url:target.url},
  }));
});

self.addEventListener('notificationclick', event => {
  event.notification.close();
  let url;
  try {
    url = new URL(event.notification.data?.url);
  } catch {
    return;
  }
  if (url.origin !== self.location.origin || url.pathname !== '/' ||
      (event.notification.tag !== 'catio-push-test' && url.searchParams.get('game') !== 'farkle')) return;
  event.waitUntil((async () => {
    const windows = await clients.matchAll({type:'window',includeUncontrolled:true});
    const open = windows.find(client => client.url === url.href);
    if (open) return open.focus();
    return clients.openWindow(url.href);
  })());
});
