/**
 * Mise service worker: static shell only.
 *
 * The rule that matters: signed-in HTML is never cached. A cached shopping
 * list, plan, or chat page would outlive logout and could show one partner's
 * data (or a nutrition-rendered summary) to whoever uses the device next.
 *
 * - Navigation requests: network only. On failure the static, data-free
 *   `/offline.html` shell is served.
 * - `/assets/*`, the manifest and the icons: network-first with a cache
 *   fallback, so updated JS/CSS is picked up immediately online while the
 *   installed shell still paints offline.
 * - Everything else: not intercepted.
 */

const VERSION = "mise-shell-v6";
const OFFLINE_URL = "/offline.html";
const SHELL = [
  OFFLINE_URL,
  "/manifest.webmanifest",
  "/images/logo.svg",
  "/images/icon-180.png",
  "/images/icon-192.png",
  "/images/icon-512.png",
  "/images/icon-maskable-512.png"
];

self.addEventListener("install", (event) => {
  event.waitUntil(primeShell().then(() => self.skipWaiting()));
});

// Sign-out clears Cache Storage (including the static shell) so a shared
// device leaves nothing behind. The page asks the worker to re-prime the
// data-free shell immediately afterwards.
self.addEventListener("message", (event) => {
  if (event.data && event.data.type === "prime-shell") {
    event.waitUntil(primeShell());
  }
});

async function primeShell() {
  const cache = await caches.open(VERSION);
  return Promise.allSettled(SHELL.map((url) => cache.add(url)));
}

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) =>
        Promise.all(keys.filter((key) => key !== VERSION).map((key) => caches.delete(key)))
      )
      .then(() => self.clients.claim())
  );
});

self.addEventListener("fetch", (event) => {
  const request = event.request;
  if (request.method !== "GET") return;

  const url = new URL(request.url);
  if (url.origin !== self.location.origin) return;

  // Pages are always live. The fallback is a static document, never a cached
  // authenticated response.
  if (request.mode === "navigate") {
    event.respondWith(fetch(request).catch(() => caches.match(OFFLINE_URL)));
    return;
  }

  if (isShellAsset(url.pathname)) {
    event.respondWith(networkFirst(request));
  }
});

function isShellAsset(pathname) {
  // `/images/` is tracked, public artwork only. Never serve user uploads from
  // here: anything under this prefix is eligible for Cache Storage.
  return (
    pathname.startsWith("/assets/") ||
    pathname.startsWith("/images/") ||
    pathname === "/manifest.webmanifest"
  );
}

async function networkFirst(request) {
  const cache = await caches.open(VERSION);

  try {
    const response = await fetch(request);
    if (response && response.ok) cache.put(request, response.clone());
    return response;
  } catch (_error) {
    const cached = await cache.match(request);
    if (cached) return cached;
    throw _error;
  }
}
