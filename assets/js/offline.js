/**
 * Offline shopping outbox.
 *
 * IndexedDB owns the durable queue; the LiveView socket is still the only
 * writer. While the socket is down, clicks/form submits are intercepted before
 * LiveView sees them, painted optimistically, and stored as typed operations.
 * On reconnect they are flushed in order to `replay_outbox`, which re-authorizes
 * and applies them through `Mise.ShoppingList.replay_batch/2`.
 *
 * Operations are explicit:
 * - `check` carries the desired boolean, never "toggle" (replay must be
 *   idempotent);
 * - `update` carries changed fields;
 * - `add` carries a client UUID so a duplicate flush cannot duplicate a row;
 * - `delete` carries the item UUID.
 */

const DB_PREFIX = "mise-outbox-";
const BATCH_SIZE = 50;
const MAX_ATTEMPTS = 8;
const REPLY_TIMEOUT_MS = 15000;

function uuid() {
  if (window.crypto && typeof window.crypto.randomUUID === "function") {
    return window.crypto.randomUUID();
  }

  return "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx".replace(/[xy]/g, (char) => {
    const random = (Math.random() * 16) | 0;
    const value = char === "x" ? random : (random & 0x3) | 0x8;
    return value.toString(16);
  });
}

function now() {
  return new Date().toISOString();
}

function openDb(name) {
  return new Promise((resolve, reject) => {
    if (!("indexedDB" in window)) {
      reject(new Error("IndexedDB unavailable"));
      return;
    }

    const request = indexedDB.open(name, 1);

    request.onupgradeneeded = () => {
      const db = request.result;
      if (!db.objectStoreNames.contains("operations")) {
        db.createObjectStore("operations", { keyPath: "seq", autoIncrement: true });
      }
    };

    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error || new Error("IndexedDB open failed"));
  });
}

function allOperations(db) {
  return new Promise((resolve, reject) => {
    const transaction = db.transaction("operations", "readonly");
    const request = transaction.objectStore("operations").getAll();
    request.onsuccess = () => resolve(request.result || []);
    request.onerror = () => reject(request.error);
  });
}

function addOperation(db, operation) {
  return new Promise((resolve, reject) => {
    const transaction = db.transaction("operations", "readwrite");
    const request = transaction.objectStore("operations").add(operation);
    transaction.oncomplete = () => resolve(request.result);
    transaction.onerror = () => reject(transaction.error);
    transaction.onabort = () => reject(transaction.error);
  });
}

function deleteOperations(db, keys) {
  return new Promise((resolve, reject) => {
    const transaction = db.transaction("operations", "readwrite");
    const store = transaction.objectStore("operations");
    keys.forEach((key) => store.delete(key));
    transaction.oncomplete = () => resolve();
    transaction.onerror = () => reject(transaction.error);
    transaction.onabort = () => reject(transaction.error);
  });
}

export const ShoppingOutbox = {
  mounted() {
    this.userId = this.el.dataset.userId;
    this.db = null;
    this.flushing = false;
    this.failures = 0;
    this.pending = 0;
    this.retryTimer = null;
    this.noteTimer = null;

    this.bind();
    this.dbReady = this.open();

    this.dbReady
      .then(() => this.refresh())
      .then(() => this.flush())
      .catch(() => this.note("Offline queue unavailable on this device."));
  },

  reconnected() {
    this.failures = 0;
    this.flush();
  },

  disconnected() {
    // The socket can drop while the network is up; do not paint "offline" here.
  },

  destroyed() {
    document.removeEventListener("click", this.onClick, true);
    document.removeEventListener("submit", this.onSubmit, true);
    document.removeEventListener("change", this.onChange, true);
    document.removeEventListener("mise:outbox-shopping-move", this.onShoppingMove);
    window.removeEventListener("mise:outbox-note", this.onNote);
    window.removeEventListener("online", this.onOnline);
    clearTimeout(this.retryTimer);
    clearTimeout(this.noteTimer);
    if (this.db) this.db.close();
  },

  open() {
    if (!this.userId) return Promise.resolve(null);

    return openDb(`${DB_PREFIX}${this.userId}`).then((db) => {
      this.db = db;
      return db;
    });
  },

  bind() {
    this.onClick = (event) => {
      if (!this.offline()) return;
      if (!(event.target instanceof Element)) return;

      const needsNetwork = event.target.closest("[data-offline-requires-network]");
      if (needsNetwork) {
        event.preventDefault();
        event.stopImmediatePropagation();
        this.note("That action needs a connection. Try again once you are back online.");
        return;
      }

      const target = event.target.closest("[data-outbox]");
      if (!target) return;

      const action = target.dataset.outbox;
      if (action !== "check" && action !== "delete") return;

      event.preventDefault();
      event.stopImmediatePropagation();

      if (action === "check") this.queueCheck(target);
      if (action === "delete") this.queueDelete(target);
    };

    this.onSubmit = (event) => {
      if (!this.offline()) return;

      const form = event.target.closest("form[data-outbox='add']");
      if (!form) return;

      event.preventDefault();
      event.stopImmediatePropagation();
      this.queueAdd(form);
    };

    this.onChange = (event) => {
      if (!this.offline()) return;

      const form = event.target.closest("form[data-outbox='update']");
      if (!form) return;

      event.stopImmediatePropagation();
      this.queueUpdate(form);
    };

    this.onOnline = () => {
      this.failures = 0;
      this.flush();
    };

    this.onShoppingMove = (event) => {
      this.queueShoppingMove(event.detail || {});
    };

    this.onNote = (event) => {
      const detail = event.detail || {};
      this.note(detail.message || "That action needs a connection.");
    };

    document.addEventListener("click", this.onClick, true);
    document.addEventListener("submit", this.onSubmit, true);
    document.addEventListener("change", this.onChange, true);
    document.addEventListener("mise:outbox-shopping-move", this.onShoppingMove);
    window.addEventListener("mise:outbox-note", this.onNote);
    window.addEventListener("online", this.onOnline);
  },

  offline() {
    if (!navigator.onLine) return true;

    const socket = this.liveSocket || window.liveSocket;
    if (!socket || typeof socket.isConnected !== "function") return false;

    try {
      return !socket.isConnected();
    } catch (_error) {
      return false;
    }
  },

  async queueCheck(button) {
    if (!button.dataset.itemUuid) return;

    const wasChecked = button.dataset.checked === "true";
    const checked = !wasChecked;
    paintChecked(button, checked);

    const seq = await this.enqueue({
      op: "check",
      uuid: button.dataset.itemUuid,
      fields: { checked },
      client_ts: now(),
    });

    if (seq === null) {
      paintChecked(button, wasChecked);
      this.note("The check was not queued. The list was restored.");
    }
  },

  async queueDelete(button) {
    if (!button.dataset.itemUuid) return;

    if (!window.confirm(button.dataset.confirm || "Remove this item?")) return;

    const row = button.closest("li");
    const parent = row ? row.parentNode : null;
    const next = row ? row.nextSibling : null;
    if (row) row.remove();

    const seq = await this.enqueue({
      op: "delete",
      uuid: button.dataset.itemUuid,
      fields: {},
      client_ts: now(),
    });

    if (seq === null && parent && row) {
      parent.insertBefore(row, next);
      this.note("The removal was not queued. The item was restored.");
    }
  },

  queueAdd(form) {
    const name = form.querySelector("[name='item[name]']");
    const trimmed = name ? name.value.trim() : "";

    if (!trimmed) {
      this.note("Enter an item name before adding it offline.");
      return;
    }

    const fields = { name: trimmed };
    const quantity = form.querySelector("[name='item[quantity]']");
    const unit = form.querySelector("[name='item[unit]']");
    const category = form.querySelector("[name='item[category]']");

    if (quantity && quantity.value !== "") fields.quantity = quantity.value;
    if (unit && unit.value.trim() !== "") fields.unit = unit.value.trim();
    if (category && category.value !== "") fields.category = category.value;

    const operation = { op: "add", uuid: uuid(), fields, client_ts: now() };

    this.enqueue(operation).then((seq) => {
      if (seq === null || seq === undefined) {
        this.note("The item was not queued. The form was left intact.");
        return;
      }

      this.renderPending(seq, trimmed);
      form.reset();
      this.note("Added offline; it will sync when the connection returns.");
    });
  },

  async queueUpdate(form) {
    const select = form.querySelector("select[name='item[category]']");
    if (!select || !form.dataset.itemUuid) return;

    const previous = select.dataset.previousValue || select.value;
    const seq = await this.enqueue({
      op: "update",
      uuid: form.dataset.itemUuid,
      fields: { category: select.value },
      client_ts: now(),
    });

    if (seq === null) {
      select.value = previous;
      this.note("The category change was not queued. The value was restored.");
      return;
    }

    select.dataset.previousValue = select.value;
    this.note("Category change queued.");
  },

  async queueShoppingMove(detail) {
    if (!detail.itemUuid || !detail.category) return;

    const seq = await this.enqueue({
      op: "update",
      uuid: detail.itemUuid,
      fields: { category: detail.category },
      client_ts: now(),
    });

    if (seq === null) {
      this.note("The category move was not queued. The item stayed where it was.");
      return;
    }

    this.note("Category move queued.");
  },

  async enqueue(operation) {
    try {
      const db = await this.dbReady;
      if (!db) {
        this.note("Offline queue unavailable; the change was not saved.");
        return null;
      }

      const seq = await addOperation(db, operation);
      await this.refresh();
      if (!this.offline()) this.flush();
      return seq;
    } catch (_error) {
      this.note("Could not save the change on this device.");
      return null;
    }
  },

  async refresh() {
    if (!this.db) {
      this.setPending(0);
      return 0;
    }

    try {
      const operations = await allOperations(this.db);
      this.setPending(operations.length);
      return operations.length;
    } catch (_error) {
      this.setPending(0);
      return 0;
    }
  },

  setPending(count) {
    this.pending = count;
    window.dispatchEvent(new CustomEvent("mise:outbox", { detail: { pending: count } }));
  },

  async flush() {
    if (this.flushing || this.offline()) return;

    this.flushing = true;

    try {
      const db = await this.dbReady;
      if (!db) return;

      const operations = await allOperations(db);
      if (operations.length === 0) {
        this.setPending(0);
        return;
      }

      await this.send(operations.slice(0, BATCH_SIZE));
    } catch (_error) {
      this.recordFailure();
    } finally {
      this.flushing = false;
    }

    // An operation can arrive while the reply is in flight. Re-check after
    // releasing the guard; recordFailure owns its own backoff timer.
    if (this.failures === 0 && !this.offline()) {
      const remaining = await this.refresh();
      if (remaining > 0) this.retryTimer = setTimeout(() => this.flush(), 250);
    }
  },

  send(batch) {
    return new Promise((resolve, reject) => {
      let settled = false;

      const timer = setTimeout(() => {
        if (settled) return;
        settled = true;
        reject(new Error("outbox reply timed out"));
      }, REPLY_TIMEOUT_MS);

      const operations = batch.map(({ op, uuid, fields, client_ts }) => ({
        op,
        uuid,
        fields,
        client_ts,
      }));

      try {
        this.pushEvent("replay_outbox", { operations }, (reply) => {
          if (settled) return;
          settled = true;
          clearTimeout(timer);
          this.applyReply(batch, reply).then(resolve).catch(reject);
        });
      } catch (error) {
        settled = true;
        clearTimeout(timer);
        reject(error);
      }
    });
  },

  async applyReply(batch, reply) {
    if (reply && reply.error) {
      const message =
        reply.error === "forbidden"
          ? "Signed out; queued changes were dropped."
          : "Queued changes were refused and dropped.";
      await this.dropBatch(batch, message);
      return;
    }

    const results = (reply && reply.results) || [];
    if (results.length === 0) throw new Error("empty outbox reply");

    let applied = 0;
    const rejected = [];

    for (const result of results) {
      const operation = batch[result.index];
      if (!operation) continue;

      await deleteOperations(this.db, [operation.seq]);

      if (result.status === "applied") applied += 1;

      if (result.status === "rejected" || result.status === "forbidden") {
        rejected.push(result.reason || result.status);
      }
    }

    if (applied > 0) {
      this.note(`${applied} queued change${applied === 1 ? "" : "s"} synced.`);
    }

    if (rejected.length > 0) {
      const unique = [...new Set(rejected)].join(", ");
      this.note(
        `${rejected.length} queued change${rejected.length === 1 ? "" : "s"} ` +
          `could not be applied and ${rejected.length === 1 ? "was" : "were"} dropped (${unique}).`
      );
    }

    this.failures = 0;
    this.clearPendingDom();
    await this.refresh();
    this.requestReload();
  },

  async dropBatch(batch, message) {
    try {
      await deleteOperations(this.db, batch.map((operation) => operation.seq));
    } catch (_error) {
      // The queue will be retried on the next reconnect.
    }

    this.note(message);
    this.clearPendingDom();
    await this.refresh();
    this.requestReload();
  },

  recordFailure() {
    this.failures += 1;

    if (this.failures >= MAX_ATTEMPTS) {
      this.dropOldestWithNote();
      this.failures = 0;
      return;
    }

    const delay = Math.min(1000 * 2 ** (this.failures - 1), 30000);
    clearTimeout(this.retryTimer);
    this.retryTimer = setTimeout(() => this.flush(), delay);
  },

  async dropOldestWithNote() {
    try {
      const operations = await allOperations(this.db);
      const batch = operations.slice(0, BATCH_SIZE);
      if (batch.length === 0) return;

      await deleteOperations(this.db, batch.map((operation) => operation.seq));
      this.note(
        `${batch.length} queued change${batch.length === 1 ? "" : "s"} could not be ` +
          `synced after ${MAX_ATTEMPTS} attempts and ${batch.length === 1 ? "was" : "were"} dropped.`
      );
      this.clearPendingDom();
      await this.refresh();
      this.requestReload();

      if (this.pending > 0 && !this.offline()) {
        this.retryTimer = setTimeout(() => this.flush(), 250);
      }
    } catch (_error) {
      // Nothing else to do; the next reconnect tries again.
    }
  },

  requestReload() {
    try {
      this.pushEvent("reload", {});
    } catch (_error) {
      // The socket is gone; the next connect reloads from the server.
    }
  },

  renderPending(seq, name) {
    const list = document.getElementById("outbox-pending");
    if (!list) return;

    const item = document.createElement("li");
    item.dataset.seq = String(seq);
    item.textContent = `${name}: queued`;
    list.appendChild(item);
    setOutboxBanner();
  },

  clearPendingDom() {
    const list = document.getElementById("outbox-pending");
    if (list) list.replaceChildren();
    setOutboxBanner();
  },

  note(message) {
    const status = document.getElementById("outbox-status");
    if (!status) return;

    status.textContent = message;
    setOutboxBanner();
    clearTimeout(this.noteTimer);
    this.noteTimer = setTimeout(() => {
      status.textContent = "";
      setOutboxBanner();
    }, 10000);
  },
};

// The queue banner is hidden until there is something to say, but it is always
// in the DOM so the first optimistic change paints without a server render.
function setOutboxBanner() {
  const banner = document.getElementById("outbox-banner");
  if (!banner) return;

  const heading = document.getElementById("outbox-heading");
  if (heading) {
    heading.textContent = navigator.onLine
      ? "Sync status"
      : "Offline. Changes are queued.";
  }

  const list = document.getElementById("outbox-pending");
  const status = document.getElementById("outbox-status");
  const visible =
    (list && list.children.length > 0) ||
    (status && status.textContent.trim().length > 0)
  banner.classList.toggle("hidden", !visible)
}

function paintChecked(button, checked) {
  button.dataset.checked = String(checked);
  button.classList.toggle("btn-success", checked);
  button.classList.toggle("btn-outline", !checked);
  button.setAttribute("aria-label", checked ? "Mark as to buy" : "Mark as bought");

  const row = button.closest("li");
  const label = row ? row.querySelector("p.truncate") : null;

  if (label) {
    label.classList.toggle("line-through", checked);
    label.classList.toggle("opacity-60", checked);
  }
}

export const ConnectionStatus = {
  mounted() {
    this.pending = 0;
    this.bind();
    this.render();
  },

  reconnected() {
    this.render();
  },

  disconnected() {
    this.render();
  },

  destroyed() {
    window.removeEventListener("online", this.onOnline);
    window.removeEventListener("offline", this.onOffline);
    window.removeEventListener("mise:outbox", this.onOutbox);
  },

  bind() {
    this.onOnline = () => this.render();
    this.onOffline = () => this.render();
    this.onOutbox = (event) => {
      this.pending = (event.detail && event.detail.pending) || 0;
      this.render();
    };

    window.addEventListener("online", this.onOnline);
    window.addEventListener("offline", this.onOffline);
    window.addEventListener("mise:outbox", this.onOutbox);
  },

  render() {
    const offline = !navigator.onLine;
    const pending = this.pending;

    this.el.classList.toggle("hidden", !offline && pending === 0);

    if (offline) {
      this.el.textContent = pending > 0 ? `Offline: ${pending} queued` : "Offline";
    } else {
      this.el.textContent = `${pending} queued`;
    }
  },
};
