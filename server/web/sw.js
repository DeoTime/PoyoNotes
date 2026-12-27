// Keeps the viewer itself and the pages' pictures, so that both open without the server.
// The server fills in the version and the files (src/pages.ts).
const VERSION = 'VERSION'
const FILES = ['FILES']
const SHELL = `shell-${VERSION}`
const PICTURES = 'pictures'

self.addEventListener('install', event => {
  event.waitUntil(caches.open(SHELL).then(cache => cache.addAll(FILES.map(file => new Request(file, { cache: 'reload' })))).then(() => self.skipWaiting()))
})

self.addEventListener('activate', event => {
  event.waitUntil(caches.keys()
    .then(names => Promise.all(names.filter(name => name !== SHELL && name !== PICTURES).map(name => caches.delete(name))))
    .then(() => self.clients.claim()))
})

self.addEventListener('fetch', event => {
  const { request } = event, url = new URL(request.url)
  if (request.method !== 'GET' || url.origin !== location.origin) return
  const kept = request.mode === 'navigate' && url.pathname === '/' || FILES.includes(url.pathname) ? [SHELL, url.pathname]
    : url.pathname.startsWith('/v1/blobs/') ? [PICTURES, url.pathname] : null
  if (!kept) return
  event.respondWith(caches.open(kept[0]).then(cache => cache.match(kept[1])).then(found => found ?? fetch(request)))
})
