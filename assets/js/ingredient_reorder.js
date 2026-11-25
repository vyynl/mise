// Drag-and-drop ordering for the recipe import review.
//
// The server owns the order, so a drop pushes one event with the source and
// insertion indices. The handle is the only draggable element; inputs keep
// their normal text/select behavior.
const IngredientReorder = {
  mounted() {
    this.dragged = null
    this.dropTarget = null

    this.onDragStart = (event) => {
      const handle = event.target.closest("[data-drag-handle]")
      if (!handle) return

      const row = handle.closest("tr[data-ingredient-row]")
      if (!row) return

      this.dragged = row
      row.classList.add("ingredient-dragging")
      event.dataTransfer.effectAllowed = "move"
      event.dataTransfer.setData("text/plain", row.dataset.ingredientIndex)
      event.dataTransfer.setDragImage(row, 24, 24)
    }

    this.onDragOver = (event) => {
      if (!this.dragged) return

      const row = event.target.closest("tr[data-ingredient-row]")
      if (!row || row === this.dragged) return

      event.preventDefault()
      event.dataTransfer.dropEffect = "move"

      const rect = row.getBoundingClientRect()
      const after = event.clientY > rect.top + rect.height / 2
      this.dropTarget = {row, after}
      this.markTarget(row, after)
    }

    this.onDrop = (event) => {
      if (!this.dragged || !this.dropTarget) return
      event.preventDefault()

      const from = Number.parseInt(this.dragged.dataset.ingredientIndex, 10)
      const target = Number.parseInt(this.dropTarget.row.dataset.ingredientIndex, 10)
      let to = this.dropTarget.after ? target + 1 : target
      if (from < to) to -= 1

      if (Number.isInteger(from) && Number.isInteger(to) && from !== to) {
        this.pushEvent("reorder_ingredient", {from, to})
      }

      this.cleanup()
    }

    this.onDragEnd = () => this.cleanup()
    this.onDragLeave = (event) => {
      if (!this.el.contains(event.relatedTarget)) this.clearTarget()
    }

    this.el.addEventListener("dragstart", this.onDragStart)
    this.el.addEventListener("dragover", this.onDragOver)
    this.el.addEventListener("drop", this.onDrop)
    this.el.addEventListener("dragend", this.onDragEnd)
    this.el.addEventListener("dragleave", this.onDragLeave)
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
    this.clearTarget()
    this.dragged = null
    this.dropTarget = null
  },

  destroyed() {
    this.cleanup()
    this.el.removeEventListener("dragstart", this.onDragStart)
    this.el.removeEventListener("dragover", this.onDragOver)
    this.el.removeEventListener("drop", this.onDrop)
    this.el.removeEventListener("dragend", this.onDragEnd)
    this.el.removeEventListener("dragleave", this.onDragLeave)
  },
}

export default IngredientReorder
