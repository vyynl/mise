// Drag-and-drop ordering for recipe and cookbook lists.
//
// Containers configure items, index attribute, event name, and optional section
// through data-reorder-* attributes. Nested scopes only handle their own drags.
// Items are draggable from anywhere except interactive controls, and the handle
// remains as a visual affordance. Containers that share a move event can also
// accept recipes dragged in from another list.
//
// Desktop uses native HTML5 drag. Touch uses pointer events with a small move
// threshold so page scrolling still works until a drag actually starts.
let activeExternalDrag = null

const IngredientReorder = {
  mounted() {
    this.dragged = null
    this.dropTarget = null
    this.pointerDrag = null
    this.pendingPointer = null
    this.lastDownTarget = null
    this.scrollFrame = null
    this.autoScrollDelta = 0
    this.autoScrollLast = 0
    this.itemSelector = this.el.dataset.reorderItems || "tr[data-ingredient-row]"
    this.indexAttribute = this.el.dataset.reorderIndex || "data-ingredient-index"
    this.eventName = this.el.dataset.reorderEvent || "reorder_ingredient"
    this.moveEvent = this.el.dataset.reorderMoveEvent || null
    this.acceptsMove = this.el.dataset.reorderAccept || null
    this.moveMode = this.el.dataset.reorderMoveMode || "recipe"
    this.allowInternal = this.el.dataset.reorderInternal !== "false"
    this.localKey = this.el.dataset.reorderLocalKey || null
    this.reorderIdAttribute = this.el.dataset.reorderIdAttribute || "data-reorder-id"
    this.pointerExternalTarget = null

    this.onDragStart = (event) => {
      const origin = this.lastDownTarget && this.lastDownTarget.closest
        ? this.lastDownTarget
        : event.target
      if (this.scopeFor(origin) !== this.el) return

      const handle = origin.closest && origin.closest("[data-drag-handle]")
      if (!handle && this.isInteractive(origin)) {
        event.preventDefault()
        return
      }

      const row = this.itemFromTarget(origin) || this.itemFromTarget(event.target)
      if (!row || row.dataset.reorderDisabled === "true") {
        event.preventDefault()
        return
      }

      if (this.offlineMoveBlocked()) {
        event.preventDefault()
        this.notifyOfflineMove()
        return
      }

      this.dragged = row
      row.classList.add("ingredient-dragging")
      if (event.dataTransfer) {
        event.dataTransfer.effectAllowed = "move"
        event.dataTransfer.setData("text/plain", String(this.itemIndex(row)))
        if (event.dataTransfer.setDragImage) event.dataTransfer.setDragImage(row, 24, 24)
      }

      if (this.moveEvent) {
        activeExternalDrag = {
          source: this,
          eventName: this.moveEvent,
          itemId: this.moveId(row),
          itemUuid: row.dataset.itemUuid || this.moveId(row),
          moveMode: this.moveMode,
        }
      }
    }

    this.onDragOver = (event) => {
      if (this.dragged) {
        if (!this.allowInternal) return

        const row = this.itemFromTarget(event.target)
        if (!row || row === this.dragged || this.scopeFor(row) !== this.el) return

        event.preventDefault()
        if (event.dataTransfer) event.dataTransfer.dropEffect = "move"
        this.setDropTarget(row, event.clientY)
        return
      }

      if (!this.canAcceptExternal()) return

      event.preventDefault()
      if (event.dataTransfer) event.dataTransfer.dropEffect = "move"

      if (this.moveMode === "shopping") {
        this.clearTarget()
        this.dropTarget = {row: null, after: true}
        this.el.classList.add("ingredient-drop-inside")
        return
      }

      const row = this.itemFromTarget(event.target)
      const scopedRow = row && this.scopeFor(row) === this.el ? row : null

      if (scopedRow) {
        this.setDropTarget(scopedRow, event.clientY)
      } else {
        this.clearTarget()
        this.dropTarget = {row: null, after: true}
        this.el.classList.add("ingredient-drop-inside")
      }
    }

    this.onDrop = (event) => {
      if (this.dragged && this.dropTarget) {
        event.preventDefault()
        this.commitDrop()
        return
      }

      if (this.canAcceptExternal()) {
        event.preventDefault()
        this.commitExternalDrop()
      }
    }

    this.onDragEnd = () => this.cleanup()

    this.onDragLeave = (event) => {
      if (!this.el.contains(event.relatedTarget)) this.clearTarget()
    }

    this.onPointerDown = (event) => {
      this.lastDownTarget = event.target
      if (event.pointerType === "mouse") return
      if (this.scopeFor(event.target) !== this.el) return

      const handle = event.target.closest && event.target.closest("[data-drag-handle]")
      if (!handle && this.isInteractive(event.target)) return

      const row = this.itemFromTarget(event.target)
      if (!row || row.dataset.reorderDisabled === "true") return

      this.pendingPointer = {
        row,
        pointerId: event.pointerId,
        startX: event.clientX,
        startY: event.clientY,
        captureTarget: event.target,
      }
    }

    this.onPointerMove = (event) => {
      if (this.pendingPointer && event.pointerId === this.pendingPointer.pointerId) {
        const pending = this.pendingPointer
        const distance = Math.hypot(
          event.clientX - pending.startX,
          event.clientY - pending.startY
        )
        if (distance < 8) return

        event.preventDefault()

        if (this.offlineMoveBlocked()) {
          this.pendingPointer = null
          this.notifyOfflineMove()
          return
        }

        this.pointerDrag = {
          pointerId: pending.pointerId,
          captureTarget: pending.captureTarget,
        }
        this.dragged = pending.row
        pending.row.classList.add("ingredient-dragging")
        if (this.moveEvent) {
          activeExternalDrag = {
            source: this,
            eventName: this.moveEvent,
            itemId: this.moveId(pending.row),
            itemUuid: pending.row.dataset.itemUuid || this.moveId(pending.row),
            moveMode: this.moveMode,
          }
        }
        if (pending.captureTarget.setPointerCapture) {
          pending.captureTarget.setPointerCapture(pending.pointerId)
        }
        this.pendingPointer = null
      }

      if (!this.pointerDrag || event.pointerId !== this.pointerDrag.pointerId) return
      event.preventDefault()

      const under = document.elementFromPoint(event.clientX, event.clientY)

      if (!this.allowInternal) {
        const scope = under && under.closest ? under.closest("[data-reorder-scope]") : null
        const moveMode = scope && scope.dataset.reorderMoveMode
        const validTarget =
          scope &&
          scope !== this.el &&
          scope.dataset.reorderAccept &&
          scope.dataset.reorderAccept === this.moveEvent &&
          (moveMode === "shopping" || moveMode === "master")

        if (this.pointerExternalTarget && this.pointerExternalTarget !== scope) {
          this.pointerExternalTarget.classList.remove("ingredient-drop-inside")
        }

        this.pointerExternalTarget = validTarget ? scope : null
        if (this.pointerExternalTarget) {
          this.pointerExternalTarget.classList.add("ingredient-drop-inside")
        }

        this.autoScroll(event.clientY)
        return
      }

      const row = this.itemFromTarget(under)

      if (row && row !== this.dragged && this.scopeFor(row) === this.el) {
        this.setDropTarget(row, event.clientY)
      } else if (!row || this.scopeFor(row) !== this.el) {
        this.clearTarget()
        this.dropTarget = null
      }

      this.autoScroll(event.clientY)
    }

    this.onPointerUp = (event) => {
      if (this.pendingPointer && event.pointerId === this.pendingPointer.pointerId) {
        this.pendingPointer = null
        return
      }

      if (!this.pointerDrag || event.pointerId !== this.pointerDrag.pointerId) return
      if (!this.allowInternal && this.pointerExternalTarget) {
        const sourceEl = this.el
        this.el = this.pointerExternalTarget
        this.dropTarget = {row: null, after: true}
        this.commitExternalDrop()
        this.el = sourceEl
        return
      }
      if (this.dragged && this.dropTarget) this.commitDrop()
      else this.cleanup()
    }

    this.onPointerCancel = () => {
      if (this.pointerDrag || this.pendingPointer) this.cleanup()
    }

    this.el.addEventListener("dragstart", this.onDragStart)
    this.el.addEventListener("dragover", this.onDragOver)
    this.el.addEventListener("drop", this.onDrop)
    this.el.addEventListener("dragend", this.onDragEnd)
    this.el.addEventListener("dragleave", this.onDragLeave)
    this.el.addEventListener("pointerdown", this.onPointerDown)
    this.el.addEventListener("pointermove", this.onPointerMove)
    this.el.addEventListener("pointerup", this.onPointerUp)
    this.el.addEventListener("pointercancel", this.onPointerCancel)

    this.syncDraggableItems()
    this.applyLocalOrder()
  },

  updated() {
    this.syncDraggableItems()
    this.applyLocalOrder()
  },

  syncDraggableItems() {
    this.el.querySelectorAll(this.itemSelector).forEach((item) => {
      if (item.dataset.reorderDisabled === "true") {
        item.removeAttribute("draggable")
      } else {
        item.setAttribute("draggable", "true")
      }
    })
  },

  applyLocalOrder() {
    if (!this.localKey || this.dragged) return

    try {
      const raw = window.localStorage.getItem(this.localKey)
      if (!raw) return
      const saved = JSON.parse(raw)
      if (!Array.isArray(saved) || saved.length === 0) return

      const order = new Map(saved.map((id, index) => [String(id), index]))
      const items = [...this.el.querySelectorAll(this.itemSelector)]
      const sorted = [...items].sort((left, right) => {
        const leftIndex = order.has(left.getAttribute(this.reorderIdAttribute))
          ? order.get(left.getAttribute(this.reorderIdAttribute))
          : Number.MAX_SAFE_INTEGER
        const rightIndex = order.has(right.getAttribute(this.reorderIdAttribute))
          ? order.get(right.getAttribute(this.reorderIdAttribute))
          : Number.MAX_SAFE_INTEGER
        return leftIndex - rightIndex
      })

      sorted.forEach((item) => this.el.appendChild(item))
      this.refreshIndices(sorted)
    } catch (_error) {
      // Private modes can refuse storage; keep the server order.
    }
  },

  saveLocalOrder() {
    if (!this.localKey) return

    try {
      const ids = [...this.el.querySelectorAll(this.itemSelector)].map((item) =>
        item.getAttribute(this.reorderIdAttribute)
      )
      const raw = window.localStorage.getItem(this.localKey)
      let preserved = []

      if (raw) {
        const saved = JSON.parse(raw)
        if (Array.isArray(saved)) {
          const present = new Set(ids)
          preserved = saved.filter((id) => !present.has(String(id)))
        }
      }

      window.localStorage.setItem(this.localKey, JSON.stringify([...ids, ...preserved]))
    } catch (_error) {
      // Keep the DOM reorder for this session even if storage is unavailable.
    }
  },

  refreshIndices(items) {
    items.forEach((item, index) => item.setAttribute(this.indexAttribute, String(index)))
  },

  scopeFor(target) {
    if (!target || !target.closest) return null
    return target.closest("[data-reorder-scope]")
  },

  isInteractive(target) {
    if (!target || !target.closest) return false
    return Boolean(
      target.closest("input, textarea, select, button, a, label, [contenteditable='true']")
    )
  },

  canAcceptExternal() {
    return Boolean(
      this.acceptsMove &&
      activeExternalDrag &&
      activeExternalDrag.source !== this &&
      activeExternalDrag.eventName === this.acceptsMove
    )
  },

  moveId(item) {
    return item.dataset.moveId || item.getAttribute("data-recipe-id") || String(this.itemIndex(item))
  },

  itemFromTarget(target) {
    if (!target || !target.closest) return null

    const direct = target.closest(this.itemSelector)
    if (direct && this.el.contains(direct)) return direct

    const tr = target.closest("tr")
    if (!tr) return null
    const previous = tr.previousElementSibling
    if (previous && previous.matches(this.itemSelector)) return previous
    return null
  },

  itemIndex(item) {
    return Number.parseInt(item.getAttribute(this.indexAttribute), 10)
  },

  setDropTarget(row, clientY) {
    const rect = row.getBoundingClientRect()
    const after = clientY > rect.top + rect.height / 2
    this.dropTarget = {row, after}
    this.markTarget(row, after)
  },

  // Moves the item once for a completed drag. The indices are resolved at drop
  // time so a server re-render mid-drag cannot desynchronise them.
  commitDrop() {
    const from = this.itemIndex(this.dragged)
    const target = this.itemIndex(this.dropTarget.row)
    let to = this.dropTarget.after ? target + 1 : target
    if (from < to) to -= 1

    if (Number.isInteger(from) && Number.isInteger(to) && from !== to) {
      if (this.localKey) {
        const items = [...this.el.querySelectorAll(this.itemSelector)]
        if (items[from] && to >= 0 && to <= items.length) {
          const [moved] = items.splice(from, 1)
          items.splice(to, 0, moved)
          items.forEach((item) => this.el.appendChild(item))
          this.refreshIndices(items)
          this.saveLocalOrder()
        }
      } else {
        const payload = {from, to}
        const section = this.el.dataset.reorderSection
        if (section !== undefined) {
          const parsed = Number.parseInt(section, 10)
          payload.section = Number.isNaN(parsed) ? section : parsed
        }
        this.pushEvent(this.eventName, payload)
      }
    }

    this.cleanup()
  },

  isOffline() {
    if (!navigator.onLine) return true

    const socket = this.liveSocket || window.liveSocket
    if (!socket || typeof socket.isConnected !== "function") return false
    try {
      return !socket.isConnected()
    } catch (_error) {
      return false
    }
  },

  offlineMoveBlocked() {
    return this.moveEvent && this.moveMode === "master" && this.isOffline()
  },

  notifyOfflineMove() {
    window.dispatchEvent(
      new CustomEvent("mise:outbox-note", {
        detail: {
          message: "Moving master items needs a connection. Try again once you are back online.",
        },
      })
    )
  },

  commitExternalDrop() {
    if (!activeExternalDrag) return

    const targetRow = this.dropTarget && this.dropTarget.row
    const section = this.el.dataset.reorderSection

    if (activeExternalDrag.moveMode === "shopping" || activeExternalDrag.moveMode === "master") {
      const category = section === undefined ? "misc" : section

      if (this.isOffline()) {
        if (activeExternalDrag.moveMode === "shopping") {
          this.el.dispatchEvent(
            new CustomEvent("mise:outbox-shopping-move", {
              bubbles: true,
              detail: {
                itemUuid: activeExternalDrag.itemUuid,
                category,
              },
            })
          )
        } else {
          this.notifyOfflineMove()
        }
      } else {
        this.pushEvent(activeExternalDrag.eventName, {
          item_id: activeExternalDrag.itemId,
          category_id: category,
          target_item_id: targetRow ? this.moveId(targetRow) : null,
          placement: targetRow ? (this.dropTarget.after ? "after" : "before") : "end",
        })
      }
    } else {
      this.pushEvent(activeExternalDrag.eventName, {
        recipe_id: activeExternalDrag.itemId,
        chapter_id: section === undefined ? "unassigned" : section,
        target_recipe_id: targetRow ? this.moveId(targetRow) : null,
        placement: targetRow ? (this.dropTarget.after ? "after" : "before") : "end",
      })
    }

    activeExternalDrag = null
    this.cleanup()
  },

  // Keeps the dragged row reachable when the list is taller than the viewport.
  autoScroll(clientY) {
    const margin = 48
    let delta = 0

    if (clientY < margin) delta = Math.max(clientY - margin, -margin)
    else if (clientY > window.innerHeight - margin) {
      delta = Math.min(clientY - (window.innerHeight - margin), margin)
    }

    this.autoScrollDelta = delta

    if (delta === 0) {
      this.cancelAutoScroll()
      return
    }

    if (this.scrollFrame) return

    this.autoScrollLast = performance.now()
    const step = (now) => {
      const elapsed = Math.min(Math.max(now - this.autoScrollLast, 0), 64)
      this.autoScrollLast = now

      const current = this.autoScrollDelta
      if (current === 0) {
        this.scrollFrame = null
        return
      }

      // Speed scales with edge depth and caps near 0.6px/ms so the page moves
      // smoothly instead of jumping by the raw pointer distance every frame.
      const speed = (current / margin) * 0.6
      window.scrollBy(0, speed * elapsed)
      this.scrollFrame = window.requestAnimationFrame(step)
    }

    this.scrollFrame = window.requestAnimationFrame(step)
  },

  cancelAutoScroll() {
    if (this.scrollFrame) window.cancelAnimationFrame(this.scrollFrame)
    this.scrollFrame = null
    this.autoScrollDelta = 0
  },

  markTarget(row, after) {
    this.clearTarget()
    row.classList.add(after ? "ingredient-drop-after" : "ingredient-drop-before")
  },

  clearTarget() {
    this.el.querySelectorAll(this.itemSelector).forEach((row) => {
      row.classList.remove("ingredient-drop-before", "ingredient-drop-after")
    })
    this.el.classList.remove("ingredient-drop-inside")
  },

  cleanup() {
    if (this.dragged) this.dragged.classList.remove("ingredient-dragging")
    if (
      this.pointerDrag &&
      this.pointerDrag.captureTarget &&
      this.pointerDrag.captureTarget.hasPointerCapture &&
      this.pointerDrag.captureTarget.hasPointerCapture(this.pointerDrag.pointerId)
    ) {
      this.pointerDrag.captureTarget.releasePointerCapture(this.pointerDrag.pointerId)
    }
    if (activeExternalDrag && activeExternalDrag.source === this) activeExternalDrag = null
    if (this.pointerExternalTarget) {
      this.pointerExternalTarget.classList.remove("ingredient-drop-inside")
      this.pointerExternalTarget = null
    }
    this.cancelAutoScroll()
    this.clearTarget()
    this.dragged = null
    this.dropTarget = null
    this.pointerDrag = null
    this.pendingPointer = null
    this.lastDownTarget = null
  },

  destroyed() {
    this.cleanup()
    this.el.removeEventListener("dragstart", this.onDragStart)
    this.el.removeEventListener("dragover", this.onDragOver)
    this.el.removeEventListener("drop", this.onDrop)
    this.el.removeEventListener("dragend", this.onDragEnd)
    this.el.removeEventListener("dragleave", this.onDragLeave)
    this.el.removeEventListener("pointerdown", this.onPointerDown)
    this.el.removeEventListener("pointermove", this.onPointerMove)
    this.el.removeEventListener("pointerup", this.onPointerUp)
    this.el.removeEventListener("pointercancel", this.onPointerCancel)
  },
}

export default IngredientReorder
