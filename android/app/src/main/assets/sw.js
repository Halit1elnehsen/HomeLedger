// Keep the suffix aligned with android/app/build.gradle's versionCode.
const CACHE_NAME = "homeledger-shell-v15";
const APP_SHELL = [
  "./index.html",
  "./manifest.json",
  "./css/style.css",
  "./css/accounts.css",
  "./css/experience.css",
  "./css/fonts/manrope-latin.woff2",
  "./css/fonts/manrope-latin-ext.woff2",
  "./images/auth-living-room.webp",
  "./js/appearance.js",
  "./js/backend-config.js",
  "./js/supabase-api.js",
  "./js/app.js",
  "./js/vendor/supabase.js",
  "./icons/icon.svg",
  "./icons/icon-192.png",
  "./icons/icon-512.png",
  "./icons/apple-touch-icon.png",
];

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches
      .open(CACHE_NAME)
      .then((cache) => cache.addAll(APP_SHELL))
      .then(() => self.skipWaiting()),
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) =>
        Promise.all(
          keys
            .filter(
              (key) =>
                (key.startsWith("softhome-") ||
                  key.startsWith("homeledger-")) &&
                key !== CACHE_NAME,
            )
            .map((key) => caches.delete(key)),
        ),
      )
      .then(() => self.clients.claim()),
  );
});

self.addEventListener("fetch", (event) => {
  const request = event.request;
  if (request.method !== "GET") return;

  const url = new URL(request.url);
  if (url.origin !== self.location.origin || url.pathname.startsWith("/api/"))
    return;

  if (request.mode === "navigate") {
    event.respondWith(
      fetch(request).catch(async () => {
        const cachedPage = await caches.match("./index.html");
        return cachedPage || Response.error();
      }),
    );
    return;
  }

  event.respondWith(
    caches.match(request).then((cached) => {
      if (cached) return cached;
      return fetch(request).then((response) => {
        if (response.ok && response.type === "basic") {
          const copy = response.clone();
          void caches.open(CACHE_NAME).then((cache) => cache.put(request, copy));
        }
        return response;
      });
    }),
  );
});
