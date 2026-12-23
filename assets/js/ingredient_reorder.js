// Drag-and-drop ordering for the recipe import review.
//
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

    this.onDragStart = (event) => {
      const handle = event.target.closest("[data-drag-handle]")
      if (!handle) return

      const row = handle.closest("tr[data-ingredient-row]")
      if (!row) return

      this.dragged = row
      row.classList.add("ingredient-dragging")
      event.dataTransfer.effectAllowed = "move"
      event.dataTransfer.setData("text/plain", row.dataset.ingredientIndex)
      if (event.dataTransfer.setDragImage) event.dataTransfer.setDragImage(row, 24, 24)
    }

    this.onDragOver = (event) => {
      if (!this.dragged) return

      const row = this.rowFromTarget(event.target)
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

      const handle = event.target.closest("[data-drag-handle]")
      if (!handle) return

      const row = handle.closest("tr[data-ingredient-row]")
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
      const row = this.rowFromTarget(under)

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

  rowFromTarget(target) {
    const tr = target && target.closest && target.closest("tr")
    if (!tr) return null
    if (tr.matches("tr[data-ingredient-row]")) return tr
    const previous = tr.previousElementSibling
    return previous && previous.matches("tr[data-ingredient-row]") ? previous : null
  },

  setDropTarget(row, clientY) {
    const rect = row.getBoundingClientRect()
    const after = clientY > rect.top + rect.height / 2
    this.dropTarget = {row, after}
    this.markTarget(row, after)
  },

  // Moves the row once for a completed drag. The indices are resolved at drop
  // time so a server re-render mid-drag cannot desynchronise them.
  commitDrop() {
    const from = Number.parseInt(this.dragged.dataset.ingredientIndex, 10)
    const target = Number.parseInt(this.dropTarget.row.dataset.ingredientIndex, 10)
    let to = this.dropTarget.after ? target + 1 : target
    if (from < to) to -= 1

    if (Number.isInteger(from) && Number.isInteger(to) && from !== to) {
      this.pushEvent("reorder_ingredient", {from, to})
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
    this.el.querySelectorAll("tr[data-ingredient-row]").forEach((row) => {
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
