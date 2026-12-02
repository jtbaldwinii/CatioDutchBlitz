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

  event.respondWith(fetch(request, {cache: 'no-store'}).catch(async () => {
    const cache = await caches.open(offlineCache);
    return await cache.match(offlinePage) ?? Response.error();
  }));
});

function gameNotification(data) {
  if (typeof data?.game !== 'string' ||
      !/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(data.game) ||
      (!data.ready && !Number.isSafeInteger(data.version))) return null;
  const kind = data.ready ? data.kind : 'farkle';
  if (!['blitz','farkle'].includes(kind)) return null;
  const url = new URL('/',self.location.origin);
  url.searchParams.set('game',kind);
  url.searchParams.set('id',data.game);
  return { url:url.href, tag:data.ready ? 'game-ready-' + kind + '-' + data.game : 'farkle-turn-' + data.game + '-' + data.version };
}

self.addEventListener('push', event => {
  let target;
  let test;
  let ready;
  try {
    const data = event.data?.json();
    test = data?.test === true;
    ready = data?.ready === true;
    target = test ? {url:new URL('/',self.location.origin).href,tag:'catio-push-test'} : gameNotification(data);
  } catch {
    return;
  }
  if (!target) return;
  event.waitUntil(self.registration.showNotification(test ? 'Catio Games test notification' : ready ? 'Your game is ready' : 'Your Farkle turn', {
    body:test ? 'Notifications are working on this device.' : ready ? 'The host is asking you to join.' : 'Open Catio Games to play.',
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
      (event.notification.tag !== 'catio-push-test' && !['blitz','farkle'].includes(url.searchParams.get('game')))) return;
  event.waitUntil((async () => {
    const windows = await clients.matchAll({type:'window',includeUncontrolled:true});
    const open = windows.find(client => client.url === url.href);
    if (open) return open.focus();
    return clients.openWindow(url.href);
  })());
});
