/* Cashfra service worker — offline app shell.
 *
 * Cache-first so the app opens instantly and works with no connection.
 * BUILD is the cache name; bump it on every deploy (./bump-version.sh does it).
 * Nothing here touches app data — the ledger lives in localStorage, never in
 * the cache, so activating a new shell can never drop a single entry.
 *
 * The site can sit behind a secret link (deploy/vps-protect.sh): without the
 * key the server answers 404 for the page. A cached shell must not open the
 * door the server has shut, so a page load asks the server first, and a 404
 * there drops the cache and this worker with it. Offline — no answer at all —
 * still opens from the cache.
 */
var BUILD = '2026-12-20-1';
var CACHE = 'cashfra-' + BUILD;
var WAIT = 4000;   /* ms a page load waits for the server before using the cache */
var SHELL = [
  './',
  './index.html',
  './manifest.json',
  './favicon.ico',
  './icons/icon-192.png',
  './icons/icon-512.png',
  './icons/icon-maskable-192.png',
  './icons/icon-maskable-512.png',
  './icons/apple-touch-icon.png'
];

self.addEventListener('install', function (e) {
  e.waitUntil(caches.open(CACHE).then(function (c) {
    /* bypass the HTTP cache so a deploy is never precached stale */
    return Promise.all(SHELL.map(function (u) {
      return fetch(new Request(u, { cache: 'reload' })).then(function (res) {
        /* a 404 is the gate saying this browser is not let in: install with
           nothing cached, and take over at once so the old shell stops being
           served. Any other failure is a broken deploy and must not install. */
        if (res && res.status === 404) { self.skipWaiting(); return; }
        if (!res || !res.ok) throw new Error('precache failed: ' + u);
        return c.put(u, res);
      });
    }));
  }));
});

/* the gate is shut: forget the shell and step aside */
function shutOut() {
  return caches.keys().then(function (keys) {
    return Promise.all(keys.map(function (k) {
      if (k.indexOf('cashfra-') === 0) return caches.delete(k);
    }));
  }).then(function () { return self.registration.unregister(); });
}

self.addEventListener('activate', function (e) {
  e.waitUntil(caches.keys().then(function (keys) {
    return Promise.all(keys.map(function (k) {
      if (k !== CACHE && k.indexOf('cashfra-') === 0) return caches.delete(k);
    }));
  }).then(function () {
    return self.clients.claim();
  }).then(function () {
    /* installed with nothing cached means the gate was shut at install. An
       older worker may have an app on screen from its cache: reload it, so
       it gets the server's answer instead. */
    return caches.open(CACHE).then(function (c) { return c.match('./index.html'); }).then(function (hit) {
      if (hit) return;
      return self.clients.matchAll({ type: 'window' }).then(function (list) {
        /* not waited for: the reload comes back through this worker, which
           answers nothing until activation is over — waiting would deadlock */
        list.forEach(function (w) { w.navigate(w.url)['catch'](function () {}); });
      });
    });
  }));
});

/* the page asks for the swap once it is hidden, so a live screen never blinks */
self.addEventListener('message', function (e) {
  if (e.data && e.data.type === 'SKIP_WAITING') self.skipWaiting();
});

self.addEventListener('fetch', function (e) {
  var req = e.request;
  if (req.method !== 'GET') return;

  var url;
  try { url = new URL(req.url); } catch (err) { return; }
  if (url.origin !== self.location.origin) return;

  /* the ledger sync is live data, not shell. Serving it from the cache would
     hand the app a stale version number, and every write after that would be
     refused as out of date — so it goes straight to the network. */
  if (req.headers.get('X-Cashfra-Token')) return;

  /* a page load asks the server first: it is the server that says who is let
     in. Give it a few seconds, then fall back to the cached shell, so a dead
     or slow connection still opens the app. */
  if (req.mode === 'navigate') {
    e.respondWith(caches.open(CACHE).then(function (c) {
      var net = fetch(req).then(function (res) {
        if (res && res.status === 404) return shutOut().then(function () { return res; });
        if (res && res.ok && res.type === 'basic') {
          c.put('./index.html', res.clone());
          c.put('./', res.clone());
        }
        return res;
      });
      var slow = new Promise(function (resolve) { setTimeout(function () { resolve(null); }, WAIT); });
      e.waitUntil(net['catch'](function () {}));
      return Promise.race([net['catch'](function () { return null; }), slow]).then(function (res) {
        if (res && (res.ok || res.status === 404)) return res;
        return c.match('./index.html').then(function (hit) {
          /* offline: whatever we already hold, else an honest failure */
          return hit || res || new Response('', { status: 504, statusText: 'Offline' });
        });
      });
    }));
    return;
  }

  /* everything else in the shell is cache-first, refreshed in the background */
  e.respondWith(caches.open(CACHE).then(function (c) {
    return c.match(req).then(function (hit) {
      var net = fetch(req).then(function (res) {
        if (res && res.ok && res.type === 'basic') c.put(req, res.clone());
        return res;
      })['catch'](function () {
        return hit || new Response('', { status: 504, statusText: 'Offline' });
      });

      if (hit) { e.waitUntil(net); return hit; }
      return net;
    });
  }));
});
