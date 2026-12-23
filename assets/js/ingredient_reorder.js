// Drag-and-drop ordering for the recipe import review and sectioned editor.
//
// Containers configure items, index attribute, event name, and optional section
// through data-reorder-* attributes. Nested scopes only handle their own drags.
// The server owns the order, so a drop pushes one event with the source and
// insertion indices. The handle is the only draggable element; inputs keep
// their normal text/select behavior.
//
// Desktop uses native HTML5 drag. Touch and pen use pointer events on the same
// handle. The handle opts out of touch panning in CSS, so dragging elsewhere in
// the list still scrolls the page normally.
const IngredientReorder = {
  mounted() {
    this.dragged = null
    this.dropTarget = null
    this.pointerDrag = null
    this.scrollFrame = null
    this.itemSelector = this.el.dataset.reorderItems || "tr[data-ingredient-row]"
    this.indexAttribute = this.el.dataset.reorderIndex || "data-ingredient-index"
    this.eventName = this.el.dataset.reorderEvent || "reorder_ingredient"

    this.handleFromEvent = (event) => {
      const handle = event.target.closest("[data-drag-handle]")
      if (!handle) return null
      if (handle.closest("[data-reorder-scope]") !== this.el) return null
      return handle
    }

    this.onDragStart = (event) => {
      const handle = this.handleFromEvent(event)
      if (!handle) return

      const row = this.itemFromTarget(handle)
      if (!row) return

      this.dragged = row
      row.classList.add("ingredient-dragging")
      event.dataTransfer.effectAllowed = "move"
      event.dataTransfer.setData("text/plain", this.itemIndex(row))
      if (event.dataTransfer.setDragImage) event.dataTransfer.setDragImage(row, 24, 24)
    }

    this.onDragOver = (event) => {
      if (!this.dragged) return

      const row = this.itemFromTarget(event.target)
      if (!row || row === this.dragged) return

      event.preventDefault()
      if (event.dataTransfer) event.dataTransfer.dropEffect = "move"
      this.setDropTarget(row, event.clientY)
    }

    this.onDrop = (event) => {
      if (!this.dragged || !this.dropTarget) return
      event.preventDefault()
      this.commitDrop()
    }

    this.onDragEnd = () => this.cleanup()

    this.onDragLeave = (event) => {
      if (!this.el.contains(event.relatedTarget)) this.clearTarget()
    }

    this.onPointerDown = (event) => {
      if (event.pointerType === "mouse") return

      const handle = this.handleFromEvent(event)
      if (!handle) return

      const row = this.itemFromTarget(handle)
      if (!row) return

      // The handle sets touch-action: none, so no scroll has started yet.
      event.preventDefault()
      this.pointerDrag = { handle, pointerId: event.pointerId }
      this.dragged = row
      row.classList.add("ingredient-dragging")
      handle.setPointerCapture(event.pointerId)
    }

    this.onPointerMove = (event) => {
      if (!this.pointerDrag || event.pointerId !== this.pointerDrag.pointerId) return
      event.preventDefault()

      const under = document.elementFromPoint(event.clientX, event.clientY)
      const row = this.itemFromTarget(under)

      if (row && row !== this.dragged) {
        this.setDropTarget(row, event.clientY)
      } else if (!row) {
        this.clearTarget()
        this.dropTarget = null
      }

      this.autoScroll(event.clientY)
    }

    this.onPointerUp = (event) => {
      if (!this.pointerDrag || event.pointerId !== this.pointerDrag.pointerId) return
      if (this.dragged && this.dropTarget) this.commitDrop()
      else this.cleanup()
    }

    this.onPointerCancel = () => this.cleanup()

    this.el.addEventListener("dragstart", this.onDragStart)
    this.el.addEventListener("dragover", this.onDragOver)
    this.el.addEventListener("drop", this.onDrop)
    this.el.addEventListener("dragend", this.onDragEnd)
    this.el.addEventListener("dragleave", this.onDragLeave)
    this.el.addEventListener("pointerdown", this.onPointerDown)
    this.el.addEventListener("pointermove", this.onPointerMove)
    this.el.addEventListener("pointerup", this.onPointerUp)
    this.el.addEventListener("pointercancel", this.onPointerCancel)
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
      if (section !== undefined) payload.section = Number.parseInt(section, 10)
      this.pushEvent(this.eventName, payload)
    }

    this.cleanup()
  },

  // Keeps the dragged row reachable when the review list is taller than the
  // viewport. Only runs while a touch drag is active.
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
  },

  cleanup() {
    if (this.dragged) this.dragged.classList.remove("ingredient-dragging")
    if (this.pointerDrag && this.pointerDrag.handle.hasPointerCapture(this.pointerDrag.pointerId)) {
      this.pointerDrag.handle.releasePointerCapture(this.pointerDrag.pointerId)
    }
    this.cancelAutoScroll()
    this.clearTarget()
    this.dragged = null
    this.dropTarget = null
    this.pointerDrag = null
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
