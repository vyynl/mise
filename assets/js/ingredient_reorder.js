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
    this.itemSelector = this.el.dataset.reorderItems || "tr[data-ingredient-row]"
    this.indexAttribute = this.el.dataset.reorderIndex || "data-ingredient-index"
    this.eventName = this.el.dataset.reorderEvent || "reorder_ingredient"
    this.moveEvent = this.el.dataset.reorderMoveEvent || null
    this.acceptsMove = this.el.dataset.reorderAccept || null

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
      if (!row) return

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
        }
      }
    }

    this.onDragOver = (event) => {
      if (this.dragged) {
        const row = this.itemFromTarget(event.target)
        if (!row || row === this.dragged || this.scopeFor(row) !== this.el) return

        event.preventDefault()
        if (event.dataTransfer) event.dataTransfer.dropEffect = "move"
        this.setDropTarget(row, event.clientY)
        return
      }

      if (!this.canAcceptExternal()) return

      const row = this.itemFromTarget(event.target)
      const scopedRow = row && this.scopeFor(row) === this.el ? row : null
      event.preventDefault()
      if (event.dataTransfer) event.dataTransfer.dropEffect = "move"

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
      if (!row) return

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
  },

  updated() {
    this.syncDraggableItems()
  },

  syncDraggableItems() {
    this.el.querySelectorAll(this.itemSelector).forEach((item) => {
      item.setAttribute("draggable", "true")
    })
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
      const payload = {from, to}
      const section = this.el.dataset.reorderSection
      if (section !== undefined) {
        const parsed = Number.parseInt(section, 10)
        payload.section = Number.isNaN(parsed) ? section : parsed
      }
      this.pushEvent(this.eventName, payload)
    }

    this.cleanup()
  },

  commitExternalDrop() {
    if (!activeExternalDrag) return

    const targetRow = this.dropTarget && this.dropTarget.row
    const section = this.el.dataset.reorderSection

    this.pushEvent(activeExternalDrag.eventName, {
      recipe_id: activeExternalDrag.itemId,
      chapter_id: section === undefined ? "unassigned" : section,
      target_recipe_id: targetRow ? this.moveId(targetRow) : null,
      placement: targetRow ? (this.dropTarget.after ? "after" : "before") : "end",
    })

    activeExternalDrag = null
    this.cleanup()
  },

  // Keeps the dragged row reachable when the list is taller than the viewport.
  autoScroll(clientY) {
    const margin = 48
    let delta = 0

    if (clientY < margin) delta = clientY - margin
    else if (clientY > window.innerHeight - margin) delta = clientY - (window.innerHeight - margin)

    if (delta === 0) {
      this.cancelAutoScroll()
      return
    }

    if (this.scrollFrame) return

    const step = () => {
      window.scrollBy(0, delta)
      this.scrollFrame = window.requestAnimationFrame(step)
    }

    this.scrollFrame = window.requestAnimationFrame(step)
  },

  cancelAutoScroll() {
    if (this.scrollFrame) window.cancelAnimationFrame(this.scrollFrame)
    this.scrollFrame = null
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
