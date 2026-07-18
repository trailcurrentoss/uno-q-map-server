// UnoQ example — service worker.
//
// Cache-first for the shell + MapLibre bundle; network-first (with
// cache fallback) for map tiles so a fresh MBTiles swap on the Uno Q
// eventually reaches the client without a full reinstall.

const SHELL_CACHE = 'unoq-shell-v1';
const TILES_CACHE = 'unoq-tiles-v1';

const SHELL_ASSETS = [
    '/',
    '/index.html',
    '/manifest.json',
    '/css/main.css',
    '/js/app.js',
    '/js/map.js',
    '/js/ws.js',
    '/js/search.js',
    '/libs/maplibre/maplibre-gl.js',
    '/libs/maplibre/maplibre-gl.css',
    '/icons/icon-192.png',
    '/icons/icon-512.png',
];

self.addEventListener('install', event => {
    event.waitUntil(
        caches.open(SHELL_CACHE).then(cache => cache.addAll(SHELL_ASSETS)).then(() => self.skipWaiting())
    );
});

self.addEventListener('activate', event => {
    event.waitUntil(
        caches.keys().then(keys => Promise.all(
            keys.filter(k => k !== SHELL_CACHE && k !== TILES_CACHE)
                .map(k => caches.delete(k))
        )).then(() => self.clients.claim())
    );
});

self.addEventListener('fetch', event => {
    const url = new URL(event.request.url);
    if (event.request.method !== 'GET') return;

    // Never cache websockets or API calls.
    if (url.pathname.startsWith('/ws') || url.pathname.startsWith('/api/')) return;

    // Vector tiles + style/glyph/sprite responses — network first, tile cache fallback.
    if (/^\/(styles|data|fonts|sprites)\//.test(url.pathname)) {
        event.respondWith(networkFirst(event.request, TILES_CACHE));
        return;
    }

    // Everything else (the app shell) — cache first.
    event.respondWith(cacheFirst(event.request, SHELL_CACHE));
});

async function cacheFirst(request, cacheName) {
    const cached = await caches.match(request);
    if (cached) return cached;
    const response = await fetch(request);
    if (response.ok) {
        const cache = await caches.open(cacheName);
        cache.put(request, response.clone());
    }
    return response;
}

async function networkFirst(request, cacheName) {
    try {
        const response = await fetch(request);
        if (response.ok) {
            const cache = await caches.open(cacheName);
            cache.put(request, response.clone());
        }
        return response;
    } catch {
        const cached = await caches.match(request);
        if (cached) return cached;
        throw new Error('Network failed and no cache entry');
    }
}
