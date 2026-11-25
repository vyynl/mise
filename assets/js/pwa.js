/**
 * PWA plumbing: service-worker registration and sign-out cleanup.
 *
 * The service worker caches only the static shell. Signing out still clears
 * Cache Storage and every user-scoped outbox database on this device, so a
 * shared phone cannot hand one partner's queued list to the next person.
 */

const OUTBOX_PREFIX = "mise-outbox-";

export function registerServiceWorker() {
  if (!("serviceWorker" in navigator)) return;

  window.addEventListener("load", () => {
    navigator.serviceWorker.register("/sw.js", { scope: "/" }).catch(() => {
      // Registration is best-effort; the app works online without it.
    });
  });
}

export function installLogoutCleanup() {
  document.addEventListener(
    "submit",
    (event) => {
      const form = event.target;
      if (!(form instanceof HTMLFormElement)) return;
      if (!form.matches("form[action='/logout']")) return;

      // Clear device state before the navigation. `form.submit()` does not
      // re-fire this listener.
      event.preventDefault();
      event.stopImmediatePropagation();
      clearOfflineData().finally(() => form.submit());
    },
    true
  );
}

export async function clearOfflineData() {
  await clearCaches();
  await repopulateShell();
  await clearOutboxDatabases();
  clearLocalState();
}

// Cache Storage is cleared on sign-out so nothing survives the session. The
// shell is static and data-free, so ask the worker to restore it immediately;
// otherwise a cold start offline would show a browser error until the worker
// reinstalls.
async function repopulateShell() {
  if (!("serviceWorker" in navigator)) return;

  try {
    const registration = await navigator.serviceWorker.getRegistration();
    const worker =
      navigator.serviceWorker.controller ||
      (registration && (registration.active || registration.waiting || registration.installing));

    if (worker) worker.postMessage({ type: "prime-shell" });
  } catch (_error) {
    // Registration can be blocked in private modes.
  }
}

async function clearCaches() {
  if (!("caches" in window)) return;

  try {
    const keys = await caches.keys();
    await Promise.all(keys.map((key) => caches.delete(key)));
  } catch (_error) {
    // Cache Storage is unavailable in some private modes.
  }
}

async function clearOutboxDatabases() {
  const names = new Set();

  if ("indexedDB" in window && typeof indexedDB.databases === "function") {
    try {
      const databases = await indexedDB.databases();
      for (const database of databases) {
        if (database.name && database.name.startsWith(OUTBOX_PREFIX)) {
          names.add(database.name);
        }
      }
    } catch (_error) {
      // Fall through to the current-user database below.
    }
  }

  const meta = document.querySelector("meta[name='current-user-id']");
  if (meta && meta.content) names.add(`${OUTBOX_PREFIX}${meta.content}`);

  await Promise.all([...names].map(deleteDatabase));
}

function deleteDatabase(name) {
  return new Promise((resolve) => {
    const request = indexedDB.deleteDatabase(name);
    request.onsuccess = () => resolve();
    request.onerror = () => resolve();
    request.onblocked = () => resolve();
  });
}

function clearLocalState() {
  try {
    for (const key of Object.keys(localStorage)) {
      if (key.startsWith("mise:")) localStorage.removeItem(key);
    }
  } catch (_error) {
    // Storage can be blocked; nothing user-scoped is required for the app.
  }
}
